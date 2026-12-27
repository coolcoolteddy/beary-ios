#!/usr/bin/env python3
"""Synthetic People projection and production wiring, no local user data."""
from pathlib import Path
import unittest
import unicodedata as ud

app = Path(__file__).resolve().parents[1] / "ios/App/App"
people = (app / "BearyPeople.swift").read_text(encoding="utf8")
models = (app / "BearyAPIModels.swift").read_text(encoding="utf8")
index = models.split("struct BearyMentionIndex {")[1].split("enum BearyPeopleExposurePolicy")[0]


def names(text):
    for token in ud.normalize("NFC", text).split():
        if not token.startswith("@") or "@" in token[1:]:
            continue
        name = token[1:]
        while name and ud.category(name[-1]).startswith("P"):
            name = name[:-1]
        if (len(name.encode("utf-16le")) <= 40 and any(c.isalpha() for c in name)
                and not any(ud.category(c)[0] in "PC" or c == "\ufffc" for c in name)):
            yield name


def project(rows, owner, current, manual=(), dismissed=()):
    result = {}
    if owner != current:
        return result
    for key, author, body, visible in rows:
        if not visible or author != owner[0]:
            continue
        for name in set(names(body)).difference(manual, dismissed):
            result.setdefault(name, set()).add(key)
    return result


class Mentions(unittest.TestCase):
    def test_source(self):
        for text in ("entry.isContentExposable", "entry.authorId == owner", "entry.isMine != false",
                     "name.utf16.count <= 20", "manualNames.contains", "dismissed.contains"):
            self.assertIn(text, index)
        for text in ("savePeople", "UserDefaults", "Vision", "featureData", "URLSession"):
            self.assertNotIn(text, index)
        for text in ("proof.sourceVerified", "BearyMentionIndex(entries: entries, owner: accountId)",
                     "BearyLocalClearDurableState.withLocalMutation", "removeObject(forKey: dismissedKey)",
                     "self.undoScope == scope", "validTarget = current != nil", "self.offerUndo",
                     "proof.scope.isCurrentInProcess()", "isConfirmedLocalGuest", "evidence.id == person.id"):
            self.assertIn(text, people)
        self.assertNotIn("people.no_mentions", people)

    def test_ambiguity_and_exact_entry_deduplication(self):
        owner = (7, 3, 2, 0)
        rows = [("1", 7, "@禾 @禾 @禾禾 @é @e\u0301", True),
                ("2", 7, "禾 @禾禾。 a@z.com @abc.def @@x @\ufffc", True)]
        self.assertEqual(project(rows, owner, owner), {"禾": {"1"}, "禾禾": {"1", "2"}, "é": {"1"}})
        self.assertEqual(project(rows, owner, owner, ["禾", "禾"], ["é"]), {"禾禾": {"1", "2"}})
        self.assertFalse(list(names("@" + "人" * 21)))

    def test_revoke_undo_owner_auth_session_clear_and_guest(self):
        for account in (-1, 42):
            scope = (account, 1, 1, 1)
            rows = [("ok", account, "@A", True), ("foreign", 6, "@B", True)]
            rows += [(s, account, "@Hidden", False) for s in ("lock", "vault", "trash", "purge", "sample")]
            self.assertEqual(project(rows, scope, scope, dismissed=["A"]), {})
            self.assertEqual(project(rows, scope, scope), {"A": {"ok"}})
            self.assertEqual(project(rows[1:], scope, scope), {})
            for i in range(len(scope)):
                changed = list(scope)
                changed[i] += 1
                self.assertEqual(project(rows, scope, tuple(changed)), {})


if __name__ == "__main__":
    unittest.main()
