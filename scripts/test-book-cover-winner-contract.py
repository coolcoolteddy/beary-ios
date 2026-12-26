#!/usr/bin/env python3
"""Cover winner/source contracts and synthetic policy model; no native disk claim."""
from pathlib import Path
import hashlib, unittest
APP=Path(__file__).resolve().parents[1]/"ios/App/App"
SYNC=(APP/"BearyBookSync.swift").read_text()
STORE=(APP/"BearyDiaryBookStore.swift").read_text()
def digest(data): return hashlib.sha256(data).hexdigest()

class Contract(unittest.TestCase):
    def test_only_actual_winner_enters_stage(self):
        fn=SYNC.split("static func coverApplications",1)[1].split("/// 全集交换合并",1)[0]
        self.assertIn("outcome.bookUpserts",fn)
        self.assertLess(fn.index("outcome.forcePushBookIds.contains"),fn.index("flatMap(readCover)"))
        self.assertIn("winners[record.bookId]?.first == book(from: record)",fn)
        self.assertIn("BearyCrypto.sha256Hex(bytes) == hash",fn)
        self.assertIn("persistedLiveMatches(current, record: record)",fn)
        self.assertIn("versionedCoverFileName",fn)
        seam=SYNC.split("private func applyExchangeResult",1)[1].split("// MARK: - 触发",1)[0]
        self.assertIn("Self.coverApplications",seam)
        self.assertIn("expectedBaseline: localState, verifiedCovers: covers",seam)
        self.assertNotIn("saveCoverImage(",seam)
        self.assertNotIn("setCoverImageFileName(",seam)
    def test_no_clobber_and_atomic_pointer_publication(self):
        stage=STORE.split("private static func stageImmutableCover",1)[1].split("enum EditorCover",1)[0]
        self.assertIn("FileManager.default.linkItem",stage)
        self.assertNotIn("writeAtomically(to: destination)",stage)
        self.assertIn("loadVerifiedImmutableCover",stage)
        fn=STORE.split("static func applySyncedBooks",1)[1].split("/// 本地已同步日记全量",1)[0]
        self.assertLess(fn.index("editorCommitLock.lock()"),fn.index("completeExportState"))
        self.assertIn("admission == editorClearGeneration",fn)
        self.assertIn("!BearyLocalClearDurableState.hasUnresolved",fn)
        self.assertIn("return editorClearDepth == 0 ? editorClearGeneration : nil",STORE)
        local_editor=STORE.split("static func saveEditorBook(",1)[1].split("static let allThemeRawValues",1)[0]
        self.assertNotIn("BearyLocalClearDurableState.hasUnresolved",local_editor)
        self.assertIn("!BearyLocalClearDurableState.hasUnresolved",SYNC)
        settings=(APP/"BearySettingsViewControllerDelete.swift").read_text()
        self.assertIn("BearyLocalClearDurableState.hasUnresolved",settings)
        self.assertIn("BearyLocalClearDurableState.markUnresolved()",settings)
        self.assertIn("admittedAtCapture: !BearyLocalClearDurableState.hasUnresolved",SYNC)
        self.assertIn("expectedBaseline == nil || expectedBaseline == state",fn)
        self.assertLess(fn.index("stageImmutableCover"),fn.index("saveState(accountId: accountId, state: state)"))
        self.assertIn("completeExportState(accountId: accountId) == baseline",fn)
        self.assertIn("completeExportState(accountId: accountId) == state",fn)
        self.assertIn("staged.allSatisfy",fn)
        self.assertNotIn("deleteCoverImage",fn)
    def test_synthetic_policy(self):
        def decide(local_stamp,remote_stamp,old,claimed,remote_data,exact_pointer=False):
            if remote_stamp<local_stamp:return "ignore"
            if remote_stamp==local_stamp:
                if old and digest(old)==claimed:return "same"
                if not exact_pointer:return "deny"
            bytes_=old if old and digest(old)==claimed else remote_data
            return "stage" if bytes_ and digest(bytes_)==claimed else "deny"
        old=b"synthetic old";new=b"synthetic new";h=digest(new)
        self.assertEqual(decide(2,1,old,h,new),"ignore")
        self.assertEqual(decide(2,2,old,h,new),"deny")
        self.assertEqual(decide(2,2,old,digest(old),None),"same")
        self.assertEqual(decide(2,3,old,h,new),"stage")
        self.assertEqual(decide(2,3,old,h,old),"deny")
        self.assertEqual(decide(2,3,old,h,None),"deny")
        self.assertEqual(decide(2,2,None,h,new,True),"stage")

if __name__=="__main__": unittest.main()
