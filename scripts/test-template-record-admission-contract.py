#!/usr/bin/env python3
"""Source contracts + synthetic record model; not native CloudKit execution."""
from pathlib import Path
import dataclasses, json, unittest, math
ROOT = Path(__file__).resolve().parents[1] / "ios/App/App"
SYNC = (ROOT / "BearyTemplateSync.swift").read_text()
STORE = (ROOT / "BearyDiaryTemplateStore.swift").read_text()
CK = (ROOT / "BearyCloudKitSync.swift").read_text()
MAP = (ROOT / "BearyCloudKitMapping.swift").read_text()

@dataclasses.dataclass(frozen=True)
class Row:
    id: str
    stamp: int
    deleted: int
    payload: str

def live(id="a", name="Synthetic", body="Content", created=1., updated=2.):
    return Row(id,int(max(created,updated)*1000),0,json.dumps(dict(id=id,name=name,body=body,createdAt=created,updatedAt=updated),sort_keys=True))
def tomb(id="a", when=2.):
    return dataclasses.replace(live(id,"","",when,when),deleted=1)
def admit(r):
    try:
        p=json.loads(r.payload)
        sec=(p["createdAt"],p["updatedAt"])
        if any(not math.isfinite(s) or s < 0 or s*1000 >= 2**63 for s in sec): return False
        return (r.id and not r.id.startswith("preset-") and p["id"]==r.id
            and int(max(sec)*1000)==r.stamp
            and ((r.deleted==1 and p["name"]==p["body"]=="" and sec[0]==sec[1])
                or (r.deleted==0 and p["name"].strip() and p["body"].strip())))
    except (ValueError,KeyError,TypeError,OverflowError): return False

def merge(rows):
    by={}
    for r in rows:
        if not admit(r): continue
        if r.id not in by or (r.stamp,r.deleted,r.payload) > (by[r.id].stamp,by[r.id].deleted,by[r.id].payload):
            by[r.id]=r
    return list(by.values())

class Contract(unittest.TestCase):
    def test_bad_high_never_wins(self):
        a=live()
        bad=dataclasses.replace(a,stamp=999999,payload="{bad")
        for invalid in [bad,dataclasses.replace(a,stamp=999999),dataclasses.replace(a,deleted=1),
                        dataclasses.replace(a,deleted=2),dataclasses.replace(a,id="other")]:
            self.assertEqual(merge([a,invalid]),[a]);self.assertEqual(merge([invalid,a]),[a])
        fn=SYNC.split("static func mergedSet",1)[1].split("private static func snapshot",1)[0]
        self.assertIn("guard template(from: record) != nil else { continue }",fn)
        self.assertLess(fn.index("guard template"), fn.index("byId[record.templateId]"))
    def test_real_tombstone_and_newer_live(self):
        a=live(); b=tomb()
        self.assertEqual(merge([a,b]),[b])
        newer=live(updated=3.)
        self.assertEqual(merge([a,b,newer]),[newer])
        self.assertEqual(merge([newer,b]),[newer])
        self.assertEqual(merge([b,a]),[b])
        self.assertIn("deletedAt: template.updatedAt",SYNC)
        self.assertIn("template.createdAt == template.updatedAt",SYNC)
    def test_malformed_timestamp_and_ck_mapper(self):
        self.assertIn("scaled < Double(Int64.max)",SYNC)
        self.assertIn("seconds.isFinite",SYNC)
        self.assertIn("updatedAtMs(of: template) == record.updatedAt",SYNC)
        self.assertIn('record.recordID.recordName == templateRecordName(templateId: templateId)',MAP)
        self.assertIn('let deleted = exactInteger("deleted"), deleted == 0 || deleted == 1',MAP)
        self.assertIn('value == NSNumber(value: integer)',MAP)
        self.assertIn('CFGetTypeID(value) != CFBooleanGetTypeID()',MAP)
        self.assertIn('BearyTemplateSync.template(from: result) == nil ? nil : result',MAP)
    def test_same_gate_ck_push_and_pull(self):
        push=CK.split("private func pushThenPullTemplates",1)[1].split("// MARK:",1)[0]
        self.assertIn("BearyCloudKitRecord.templateRecord(from: $0)",push)
        self.assertIn("if existing != nil && remote == nil { complete = false; continue }",push)
        self.assertIn("BearyTemplateSync.mergedSet",push)
        self.assertIn("existing.copy() as? CKRecord",push)
        verify=CK.split("static func validatedTemplates",1)[1].split("private func mirrorRecord",1)[0]
        self.assertIn("BearyCloudKitRecord.templateRecord(from: record)",verify)
        self.assertIn("complete = false",verify)
        self.assertIn("isComplete: pushComplete && remote.isComplete",CK)
        self.assertIn("exchange.isComplete && Self.hasVerifiedCoverage",SYNC)
        self.assertIn("synced: applied && confirmed && current()",SYNC)
    def test_partial_return_receipt_and_dual_migration_model(self):
        a=live(); newer=live(updated=3.); deletion=tomb()
        def covered(sent, remote):
            actual={r.id:r for r in merge(remote)}
            return all(admit(row) and row.id in actual and merge([row,actual[row.id]])[0]==actual[row.id] for row in sent)
        self.assertFalse(covered([a],[]))
        self.assertFalse(covered([newer],[a]))
        self.assertFalse(covered([a],[dataclasses.replace(a,stamp=99999,payload="{broken")]))
        self.assertTrue(covered([a],[deletion]))
        self.assertTrue(covered([a],[newer]))
        self.assertTrue(covered([a],[a]))
        def normalize(lives, tombs, remote):
            active=[r for r in merge(lives+tombs+remote) if r.deleted==0]
            history=merge(tombs+[r for r in remote if r.deleted==1])
            return active,history
        self.assertEqual(normalize([a],[deletion],[]),([],[deletion]))
        self.assertEqual(normalize([newer],[deletion],[]),([newer],[deletion]))
        self.assertEqual(normalize([newer],[deletion],[a]),([newer],[deletion]))

    def test_local_preservation_actual_write_and_owner(self):
        fn=SYNC.split("func applyExchangeResult",1)[1].split("func serveExchange",1)[0]
        self.assertIn("withSyncStateTransaction",fn)
        self.assertIn("let local = Self.snapshot(of: current) else { return false }",fn)
        self.assertIn("guard let template = Self.template(from: record) else { return false }",fn)
        self.assertIn("guard isCurrent() else { return false }",fn)
        self.assertIn("loadStateStrict(accountId: accountId) == state",fn)
        self.assertIn("if state != normalizedCurrent",fn)
        self.assertNotIn("if merged != local",fn)
        self.assertIn("for tombstone in current.tombstones",fn)
        self.assertIn("for record in verified where record.deleted == 1",fn)
        self.assertIn("verified.count == records.count",fn)
        self.assertIn("let record = Self.record(for: template) else { return nil }",SYNC)
        self.assertIn("liveIds.insert(template.id).inserted",SYNC)
        self.assertIn("identity.isCurrentLANPeer()",SYNC)
        self.assertIn("identity.commit(transport: transport)",SYNC)
        self.assertIn("self.currentRunId == runId",SYNC)
        self.assertIn("BearyCloudKitCheckpointStore.currentClearEpoch == clear",SYNC)
        for operation in ["saveState","loadStateStrict","saveTemplate","renameTemplate","deleteTemplate","mergeLegacyTemplates","mergeGuestTemplates"]:
            method=STORE.split("static func "+operation+"(",1)[1].split("}",1)[0]
            self.assertIn("stateLock.lock()",method)
            self.assertIn("defer { stateLock.unlock()",method)

if __name__=="__main__": unittest.main()
