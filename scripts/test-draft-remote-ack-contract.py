#!/usr/bin/env python3
"""Production receipt wiring plus synthetic deletion arbitration (never contacts services)."""
from pathlib import Path
from dataclasses import dataclass
import unittest
r=Path(__file__).resolve().parents[1]/"ios/App/App"
draft=(r/"BearyDraftSync.swift").read_text()
cloud=(r/"BearyCloudKitSync.swift").read_text()
transport=(r/"BearySyncTransport.swift").read_text()
store=(r/"BearyDraftStore.swift").read_text()
lan=(r/"BearyLANSyncTransport.swift").read_text()
def part(src,a,b): return src.split(a,1)[1].split(b,1)[0]

@dataclass(frozen=True)
class Row:
    id:str
    stamp:int
    deleted:bool
def project(rows,pending):
    return [x for x in rows if x.deleted or x.id not in pending or x.stamp>pending[x.id]]
def settle(rows, proofs, pending, absent, live):
    result=set()
    for p in proofs:
        if len([x for x in rows if x.id==p.id])!=1 or len([x for x in proofs if x.id==p.id])!=1 or p not in rows or p.id not in pending:
            continue
        if (p.deleted and p.stamp>=pending[p.id] and p.id in absent) or (not p.deleted and p.stamp>pending[p.id] and p.id in live):
            result.add(p.id)
    return result

class DraftRemoteAck(unittest.TestCase):
    def test_production_wiring(self):
        validate=part(cloud,"static func validatedDrafts(","/// 模板镜像逐条校验")
        self.assertIn("throws -> BearyDraftExchangeReceipt",validate)
        self.assertLess(validate.index("drafts.append(local)"),validate.index("confirmedRemote.append(draft)"))
        bad=part(validate,"guard let draft","BearySyncDecodeQuarantine.clear")
        self.assertNotIn("confirmedRemote.append",bad)
        verify=part(cloud,"static func verifiedDraftMirrorRecord(","static func validatedDrafts(")
        self.assertIn("BearyDraftSync.draft(from: draft) != nil",verify)
        self.assertIn("record.recordChangeTag",verify)
        self.assertIn("record.recordID.recordName == BearyCloudKitRecord.draftRecordName(draftId: expectedId)",verify)
        self.assertIn('flag.doubleValue == 0 || flag.doubleValue == 1',verify)
        push=part(cloud,"private func pushThenPullDrafts(","extension BearyCloudKitSync")
        self.assertIn("Self.verifiedDraftMirrorRecord($0, expectedId: draft.draftId)",push)
        self.assertIn("if existing != nil && remote == nil { continue }",push)
        self.assertIn("verifiedDraftMirrorRecord(record, expectedId: id)",validate)
        ck=part(cloud,"func syncDraftsWithReceipt(","private func pushThenPullDrafts")
        self.assertIn("try await pushThenPullDrafts(local)",ck)
        self.assertIn("Self.validatedDrafts(records: records",ck)
        self.assertIn("completion(.success(remote))",ck)
        self.assertIn("completion(result.map { BearyDraftExchangeReceipt.unproven($0) })",transport)
        self.assertNotIn("syncDraftsWithReceipt",lan)
        apply=part(draft,"private func applyExchangeResult(","// MARK: - 触发")
        for key in ("owner.isCurrent()","deletionLease(accountId: accountId) == lease",
                    "snapshot.version == expectedVersion","recordsForApply","BearyDraftStore.applySyncedDrafts",
                    "let committedVersion = expectedVersion &+ 1", "BearyDraftStore.strictDeletionSettlementDrafts(forAccount: accountId)","persistedById", "persistedAbsent",
                    "Self.tieKey(of: draft) == Self.tieKey(of: remote)",
                    "confirmedDeletionIDs", "BearyDraftStore.currentCommittedVersion() == committedVersion",
                    "Self.pendingDeleteMsMap(state) == lease.account", "Self.pendingDeleteMsMap(localState) == lease.local"):
            self.assertIn(key,apply)
        self.assertLess(apply.index("BearyDraftStore.applySyncedDrafts"),apply.index("confirmedDeletionIDs"))
        self.assertLess(apply.index("confirmedDeletionIDs"),apply.index("state.pendingDeletes.removeAll"))
        self.assertIn("confirmed.contains($0)",apply)
        self.assertNotIn("mergedIds.contains",apply)
        self.assertIn("state.pendingDeleteMs = lease.account.filter",apply)
        self.assertIn("receipt.confirmedRemoteRecords.contains(where: { pending[$0.draftId] != nil })",apply)
        self.assertIn("let maxMs = receipt.confirmedRemoteRecords.map",apply)
        self.assertIn("localState.pendingDeleteMs = lease.local.filter",apply)
        snapshot=part(draft,"private func versionedLocalSnapshot(","/// LAN negotiate")
        self.assertIn("let lease = deletionLease(accountId: accountId)",snapshot)
        self.assertIn("return (records, snapshot.version, lease)",snapshot)
        run=part(draft,"private func runTransport(","private func run(accountId")
        self.assertIn("transport.syncDraftsWithReceipt",run)
        self.assertIn("identity.commit(transport: transport)",run)
        self.assertIn("lease: snapshot.lease, owner: owner",run)
        self.assertIn("transport.transportKind != .iCloud",run)
        self.assertIn("self.deletionLease(accountId: accountId)?.stamps.isEmpty == true",run)
        peer=part(draft,"func serveExchange(remote:","private func applyExchangeResult")
        self.assertIn("applyExchangeResult(.unproven(merged)",peer)
        owner=part(draft,"struct BearyDraftExchangeOwner","/// Same-version media")
        self.assertIn("authEpoch = BearyAPI.shared.authEpoch",owner)
        self.assertIn("BearyAPI.shared.authEpoch == authEpoch",owner)
        self.assertNotIn("SessionManager.shared.currentAuthEpoch",owner)
        # App and hostless CoreTests compile the same BearyAPI; tests use a
        # SessionManager double that intentionally has no auth-epoch property.
        api=(r/"BearyAPI.swift").read_text()
        session=(r/"SessionManager.swift").read_text()
        project=(r.parent/"App.xcodeproj/project.pbxproj").read_text()
        self.assertIn("var authEpoch: Int",api)
        self.assertIn("var currentAuthEpoch: Int { api.authEpoch }",session)
        self.assertEqual(project.count("/* BearyAPI.swift in Sources */ = {isa = PBXBuildFile;"),2)
        self.assertEqual(project.count("/* BearyDraftSync.swift in Sources */ = {isa = PBXBuildFile;"),2)
        self.assertIn("currentSessionGeneration == sessionGeneration",owner)
        self.assertIn("BearyCloudKitCheckpointStore.currentClearEpoch == clearEpoch", owner)
        self.assertIn("clearEpoch = BearyCloudKitCheckpointStore.currentClearEpoch", owner)
    def test_physical_proof_and_journal_write_receipt(self):
        physical=part(store,"static func strictDeletionSettlementDrafts(","/// 读全部")
        self.assertIn("writeLock.lock()",physical)
        for evidence in (".bad-", ".corrupt-", "legacyV2FileURL", "legacyGlobalFileURL", "completeExportDrafts"):
            self.assertIn(evidence,physical)
        export=part(store,"static func completeExportDrafts(","/// Deletion settlement")
        self.assertIn("guard found == nil",export)
        self.assertIn("decodeArrayForCompleteExport",export)
        apply=part(draft,"private func applyExchangeResult(","// MARK: - 触发")
        self.assertLess(apply.index("guard !needsSettlement"),apply.index("BearyDraftStore.applySyncedDrafts"))
        self.assertLess(apply.index("BearyDraftStore.writeLock.lock()"),apply.index("if needsSettlement"))
        self.assertNotIn("syncSnapshot(forAccount: accountId)",apply.split("if needsSettlement",1)[1])
        self.assertLess(apply.index("guard saveState(localState"),apply.index("saveState(state, accountId: accountId) else"))
        journal=part(draft,"private func saveState(","// MARK: - 纯函数")
        self.assertIn("try data.writeAtomically(to: url)",journal)
        self.assertIn("try Data(contentsOf: url) == data",journal)
        self.assertIn("strictState(accountId: accountId) == state",journal)
        self.assertNotIn("try? data.writeAtomically",journal)
        # Physical ambiguity or failed primary write never confirms an otherwise lawful receipt.
        pending={"a":10}
        tomb=Row("a",10,True)
        def settle_physical(current,legacy,damaged,write_success):
            if damaged or (current is not None and legacy is not None): return pending
            physical=current if current is not None else legacy if legacy is not None else set()
            if not write_success:return pending
            return {k:v for k,v in pending.items() if k not in settle([tomb],[tomb],pending,set(pending)-physical,set())}
        self.assertEqual(settle_physical(None,{"a"},False,True),pending)
        self.assertEqual(settle_physical(set(),{"a"},False,True),pending)
        self.assertEqual(settle_physical(set(),None,True,True),pending)
        self.assertEqual(settle_physical(set(),None,False,False),pending)
        self.assertEqual(settle_physical(set(),None,False,True),{})
    def test_bad_cloud_and_actual_ack(self):
        tomb=Row("a",10,True)
        self.assertEqual(settle([tomb],[],{"a":10},{"a"},set()),set())
        self.assertEqual(settle([tomb],[tomb],{"a":10},{"a"},set()),{"a"})
        self.assertEqual(settle([tomb],[tomb],{"a":11},{"a"},set()),set())
        self.assertEqual(settle([tomb],[tomb],{"a":10},set(),set()),set())
        self.assertEqual(settle([tomb,tomb],[tomb],{"a":10},{"a"},set()),set())
        self.assertEqual(settle([tomb],[Row("a",11,True)],{"a":10},{"a"},set()),set())
    def test_live_version_and_both_journals(self):
        rows=[Row("a",9,False), Row("b",10,False), Row("c",11,False)]
        pending={k:10 for k in "abc"}
        self.assertEqual(project(rows,pending),[rows[-1]])
        self.assertEqual(settle(rows,rows,pending,set(),set()),set())
        self.assertEqual(settle(rows,rows,pending,set(),{"c"}),{"c"})
        # Both buckets' leases protect the newest same-ID deletion.
        two_buckets={"a":max(10,20)}
        self.assertEqual(settle([Row("a",10,True)],[Row("a",10,True)],two_buckets,{"a"},set()),set())
        self.assertEqual(settle([Row("a",20,True)],[Row("a",20,True)],two_buckets,{"a"},set()),{"a"})
    def test_lease_identity_failure_and_relaunch(self):
        # A stale owner, changed journal, or failed/changed local commit cannot
        # enter settlement; an unproven LAN/bad cloud reply retains the journal.
        tomb=Row("a",10,True)
        saved={"a":10}
        def commit(owner,leased,current,success,proof):
            if owner!="owner-A" or leased!=current or not success:return current
            return {k:v for k,v in current.items() if k not in settle([tomb],proof,current,{"a"},set())}
        self.assertEqual(commit("owner-B",saved,saved,True,[tomb]),saved)
        self.assertEqual(commit("owner-A",saved,{"a":11},True,[tomb]),{"a":11})
        self.assertEqual(commit("owner-A",saved,saved,False,[tomb]),saved)
        after=commit("owner-A",saved,saved,True,[])
        self.assertEqual(after,saved)
        # Reloading a retained pending journal still protects against stale live.
        self.assertEqual(project([Row("a",9,False)],dict(after)),[])
        self.assertEqual(commit("owner-A",after,after,True,[tomb]),{})

if __name__=="__main__": unittest.main()
