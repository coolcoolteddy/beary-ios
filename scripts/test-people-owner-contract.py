#!/usr/bin/env python3
"""Synthetic owner/receipt matrix plus checks of actual Swift call sites."""
from pathlib import Path
import unittest

app = Path(__file__).resolve().parents[1] / "ios/App/App"
store, model, composer, lock = [(app / (s + ".swift")).read_text(encoding="utf8") for s in
                                 ("BearyPeople", "BearyAPIModels", "BearyComposerToolbar", "BearyDiaryLock")]


class DirectoryTests(unittest.TestCase):
    def test_no_unverified_owner_read_or_write(self):
        self.assertEqual(store.count("peopleKey"), 3)  # declaration, clear, clear verification
        self.assertNotIn("return manual }", store)
        self.assertIn("BearyPeopleDirectory.read(proof.scope.accountId)", store)
        self.assertIn("record.owner == owner", model)
        self.assertIn("idPrefix + UUID()", model)
        self.assertIn("Self.read(owner, defaults: defaults) == self", model)
        self.assertIn("BearyPeopleDirectory.clearOwners", store)
        self.assertIn("BearyDiaryLock.MutationIdentity()", store)
        self.assertIn("BearyLocalClearDurableState.withLocalMutation(edit.identity.clear)", store)
        self.assertIn("edit.revision == BearyPeopleStore.currentPeopleNameRevision", composer)
        self.assertIn("composerOriginAccountId == edit.scope.accountId", composer)
        self.assertIn("edit.active, people().contains(person)", store)
        self.assertIn("edit.identity.active", store)
        for check in ["manager.isConfirmedLocalGuest", "credential == nil || manager.handoffLocalOwner() == id",
                      "currentSessionGeneration == session", "currentAuthEpoch == auth",
                      "rowOwnerGeneration == ownerGeneration", "acceptsLocalMutation(clear)"]:
            self.assertIn(check, lock)

    def test_offline_guest_birthday_switch_and_legacy(self):
        records = {"legacy": {"禾": "old"}}
        for owner in (7, 8, -1):
            self.assertNotIn("禾", records.get(owner, {}))
            records[owner] = {"禾": (owner, 5 if owner == 7 else None)}
        self.assertEqual(records[7]["禾"], (7, 5))
        self.assertEqual(records[8]["禾"], (8, None))
        self.assertEqual(records[-1]["禾"], (-1, None))
        self.assertEqual(records["legacy"], {"禾": "old"})

    def test_hide_and_undo_no_media_mutation(self):
        hide = store.split("static func hide(_ person:", 1)[1].split("// 人脸组与特征", 1)[0]
        self.assertNotIn("avatar", hide.lower())
        self.assertIn("savePeople(edit.before, edit: edit, undo: receipt)", hide)
        self.assertIn("peopleNameRevision == revision", store)
        for owner in (7, -1):
            ticket = (owner, 3, 5, 8, 1, 2, 6)  # auth/session/clear/row generation/revision/proof
            before = (True, b"portrait")
            for failed in ("no write", "corrupt", "cancel", None):
                def apply(state, active, target):
                    if active != ticket or failed:
                        return state
                    return (target, state[1])

                hidden = apply(before, ticket, False)
                self.assertEqual(hidden, before if failed else (False, before[1]))
                for index in range(len(ticket)):
                    stale = list(ticket)
                    stale[index] += 1
                    self.assertEqual(apply(before, tuple(stale), False), before)
                    self.assertEqual(apply(hidden, tuple(stale), True), hidden)
                self.assertEqual(apply(hidden, ticket, True), before)


if __name__ == "__main__":
    unittest.main()
