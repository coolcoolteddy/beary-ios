"""Source contracts for the single-row archive list. Native I/O cases live in XCTest."""
from pathlib import Path
import unittest

app = Path(__file__).resolve().parents[1] / "ios/App/App"


def source(name):
    return (app / (name + ".swift")).read_text(encoding="utf8")


def between(text, start, end):
    return text.split(start, 1)[1].split(end, 1)[0]


class ArchiveRowContracts(unittest.TestCase):
    def ordered(self, text, *tokens):
        for token in tokens:
            self.assertIn(token, text)
            text = text.split(token, 1)[1]

    def test_original_grant_to_button_and_accessibility(self):
        presenter = source("BearyChromePostRegistration")
        gate = source("BearyDiaryVaultGate")
        view = source("BearyArchivedViewController")
        self.ordered(presenter, "func presentArchived()", "requestArchiveList", "vc.vaultScope = grant", "self.present(vc")
        self.ordered(gate, "func requestArchiveList", "let original =", "requestAccess {", "original.active", "Grant(original)")
        self.ordered(view, "func loadArchived()", "vaultScope?.openPage()", "page = source", "loadAllEntries(",
                     "self.page === source", "source.snapshotCurrent")
        self.assertIn("#selector(unarchiveTapped(_:))", view)
        self.assertIn("self.unarchiveTapped(unarchiveButton)", view)
        self.assertNotIn("upsertEntry(", view)
        tap = between(view, "func unarchiveTapped(", "private func removeRow")
        self.ordered(tap, "$0.button === sender", "renderedPublication == source.publication", "source.unarchive(entry)",
                     "self.page === source", "if let saved", "self.removeRow(", "kickForCurrentUser", "onUnarchived?(saved)")
        self.assertNotIn("SessionManager", tap)
        self.ordered(view, "func viewWillDisappear(", "retireLoad()")
        self.ordered(view, "func closeTapped()", "vaultScope?.invalidate()", "retireLoad()")

    def test_same_scope_to_receipt(self):
        scope = between(source("BearyDiaryLock"), "struct MutationIdentity", "private static func revealKey")
        for proof in ("handoffLocalOwner()", "isConfirmedLocalGuest", "currentSessionGeneration == session",
                      "currentAuthEpoch == auth", "BearyCrypto.sha256Hex($0)", "== credential",
                      "purgeGeneration(forAccountId: accountId) == purge", "currentClearEpoch == cloud",
                      "acceptsLocalMutation(clear)", "backgroundGeneration == background",
                      "rowOwnerGeneration == ownerGeneration"):
            self.assertIn(proof, scope)
        self.ordered(scope, "captureLocalMutation()", "init?(grant:", "RowSnapshot.capture()",
                     "func invalidate()", "retirePreparedRow()", "live = false",
                     "func unarchive(", "snapshotCurrent", "runDiaryDiskWriteResult", "withLocalMutation(owner.clear)",
                     "commitUnarchive(", "authorized: { self.active }", "self.source.current(at: receipt.publication)",
                     "completion(receipt.entry)")
        self.assertNotIn("captureLocalMutation()", scope.split("func unarchive(", 1)[1])

    def test_same_publication_lock_and_real_readback(self):
        store = source("BearyEntrySyncStore")
        terminal = between(store, "fileprivate func installRow(", "fileprivate func notifyInstalledRow")
        self.ordered(terminal, "lock.withLock", "writers == 0", "generation == publication",
                     "retirement == checked", "Darwin.rename(", "generation &+= 1")
        for unavailable in ("Data(", "authorized()", "onChange(", "DispatchQueue", "FileManager"):
            self.assertNotIn(unavailable, terminal)
        core = between(store, "static func commitUnarchive(", "static func testUnarchive(")
        self.ordered(core, "strictPeopleBlockedIds", "!blocked.contains(id)", "strictPeopleTrashIds",
                     "!trash.contains(id)", "private static func installUnarchive(",
                     "strictReceiptEntries(in: directory", "?.count == 1", "primaryDayBytes(at: primary)",
                     "sameModels([displayed], [original])", "writeAtomically(to: staged)",
                     "primaryDayBytes(at: primary) == bytes", "fence.beforeRowCheck", "guard authorized()",
                     "performIfPeopleExposureCurrent", "fence.installRow(", "guard let installed",
                     "actual == intended", "sameModels(readback, rows)", "fence.current() == installed", "return RowReceipt(")
        for forbidden in ("upsertEntry(", "saveDay(", "loadDay(", "backupDir(", "removeItem(at: primary"):
            self.assertNotIn(forbidden, core)

    def test_authority_setters_retire_before_mutation(self):
        for file, statement in (
            ("SessionManager", "_sessionGeneration = newValue"),
            ("SessionManager", "_currentUser = newValue"),
            ("SessionManager", "HTTPCookieStorage.shared.setCookie(cookie)"),
            ("SessionManager", "store.deleteCookie(c)"),
            ("BearyAPICore", "_authEpoch += 1"),
            ("BearyDraftStore", "localMutationGeneration &+= 1"),
            ("BearyEntrySyncRefetch", "purgeGenerationByAccount[accountId, default: 0] += 1"),
            ("BearyCloudKitSync", "clearEpoch += 1"),
            ("BearyEntrySyncStore", "writeSequence += 1"),
            ("BearyDiaryLock", "backgroundGeneration &+= 1"),
        ):
            prior, _ = source(file).split(statement, 1)
            self.assertIn("retirePreparedRow(", prior[-100:], file)


if __name__ == "__main__":
    unittest.main()
