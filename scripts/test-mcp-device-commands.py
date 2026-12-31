"""Offline source contracts for the paired device command path. No live user data."""
from pathlib import Path
import hashlib
import shutil
import subprocess
import unittest

APP = Path(__file__).resolve().parents[1] / "ios/App/App"


def swift(name):
    return (APP / (name + ".swift")).read_text(encoding="utf-8-sig")


CODE = swift("BearyMCPDeviceCommands")
STORE = swift("BearyEntrySyncStore")
DRAFT = swift("BearyDraftStore")


class DeviceCommands(unittest.TestCase):
    def ordered(self, source, *tokens):
        start = 0
        for token in tokens:
            position = source.find(token, start)
            self.assertGreaterEqual(position, 0, token)
            start = position + len(token)

    def test_local_scope_only(self):
        self.ordered(CODE, "static func execute(", "guard admitted()", "handoffLocalOwner()",
                     "owner == SessionManager.localAccountId", "captureLocalMutation()",
                     "guard current()", 'type == "create_diary_entry"', 'guard scope == "write"',
                     "payload.count == 1", 'payload["content"] as? String',
                     "text.utf16.count <= 5_000", "withLocalMutation(ticket)", "importDraft(id:")
        for token in ["currentOwner() == identity", "currentClearEpoch == epoch",
                      "purgeGeneration(forAccountId: owner) == purge", "acceptsLocalMutation(ticket)",
                      "!BearyLocalClearDurableState.hasUnresolved", "!BearyPaths.restoreAdmission.blocked"]:
            self.assertIn(token, CODE)
        for forbidden in ["URLSession", "UserDefaults", "BearyWatchBridge", "BearyPublishCenter",
                          "BearyAPI.shared", "print(", "NSLog(", ".kick(", "UIPasteboard"]:
            self.assertNotIn(forbidden, CODE)

    def test_read_proof_and_strict_visibility(self):
        self.ordered(CODE, "MCPResultProof.capture(", "reads.async", "let response = read(",
                     "DispatchQueue.main.async", "guard current(), proof.submit({ completion(response)")
        self.ordered(STORE.split("struct MCPResultProof {", 1)[1], "strictOrdinaryExportOwners",
                     "strictPeopleTrashIds", "strictPeopleBlockedIds", "current()",
                     "trash.union(blocked)", "BearyMCPEntryVisibility.visibleEntries", "source.submitExport")
        self.assertIn("!entry.isDeviceOnly && entry.isContentExposable", swift("BearyEntryVisibilityLogic"))
        self.ordered(CODE, "proof.entries()", "entry.isMine == true", "entry.authorId == proof.accountId",
                     "entry.isLocked != true", "copy.locationName = nil", "reader(eligible)",
                     '["id", "title", "date", "created_at", "updated_at"]',
                     'query["include_body"] as? Bool == true', "project($0, body: false)")

    def test_queries_are_closed(self):
        self.ordered(CODE, 'case "search_diary_entries":', 'case "get_entry":',
                     'guard payload["entry_id"] != nil', "default: return nil",
                     "guard keys.contains(key)", "CFBooleanGetTypeID()", "(1...50).contains(limit)",
                     "String(offset) == token")
        self.assertNotIn("BearyMCPCommandExecutor.execute", CODE)

    def test_insert_only_with_readback(self):
        self.ordered(CODE, "BearyDraftStore.currentAccountId == owner", "writeLock.try()",
                     "completeExportDrafts(forAccount: owner, requireOwnedFile: true)",
                     "$0.draftId == key || $0.clientReq == key", ".withoutOverwriting",
                     "BearyDraftStore.CommitFiles.live(owner)", "saveAll(existing + [draft]",
                     "affected: [draft]", "BearyEditorPreparedFile.stamp(url) == stamp",
                     "current()", "FileManager.replaceItemOrMove", "files.localSave(key)",
                     "completeExportDrafts(forAccount: owner, requireOwnedFile: true)",
                     "stored.publicationFingerprint == fingerprint", "stored.committedReceipt == nil",
                     '["ok": false, "error_code": "confirmation_required", "draft_saved": true]')
        self.ordered(DRAFT, "static let writeLock = NSRecursiveLock()", "static func saveAll(",
                     "guard restore(tmp, url)", "files.committed()")
        self.assertIn("BearyDraftStore.loadAllResult(forAccount: requestAccountId",
                      swift("BearyDraftBoxViewControllerRender"))

    def test_synthetic_command_identity_model(self):
        # Protocol model only. Not a replacement for native draft store tests.
        self.assertIn('Data(("beary.device.mcp:" + id).utf8)', CODE)
        self.assertIn('let key = "mcp_" + String(digest.prefix(48))', CODE)
        claimed = set()
        drafts = {"editor": "fixture", "watch": "fixture"}

        def attempt(command, text):
            digest = hashlib.sha256(("beary.device.mcp:" + command).encode()).hexdigest()
            key = "mcp_" + digest[:48]
            if digest not in claimed and key not in drafts:
                claimed.add(digest)
                drafts[key] = text
            return key

        a, b = "cmd_" + "a" * 32, "cmd_" + "b" * 32
        first = attempt(a, "fixture")
        second = attempt(b, "fixture")
        self.assertNotEqual(first, second)
        drafts[first] = "edited"
        attempt(a, "replacement")
        self.assertEqual(drafts[first], "edited")
        del drafts[first]
        attempt(a, "again")
        self.assertEqual(drafts, {"editor": "fixture", "watch": "fixture", second: "fixture"})

    @unittest.skipUnless(shutil.which("swiftc"), "Swift compiler unavailable")
    def test_swift_syntax(self):
        subprocess.run(["swiftc", "-frontend", "-parse", str(APP / "BearyMCPDeviceCommands.swift")], check=True)


if __name__ == "__main__":
    unittest.main(verbosity=2)
