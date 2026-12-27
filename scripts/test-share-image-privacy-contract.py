#!/usr/bin/env python3
"""Static contracts and synthetic state-machine checks. No user data/media."""
from pathlib import Path
import unittest
ROOT = Path(__file__).resolve().parents[1] / "ios/App/App"

def eligible(entry, owner):
    return not entry["archive"] and not entry["placeholder"] and not entry["sample"] and entry["owner"] == owner

class Scope:
    def __init__(self, owner, revision, lock_revision):
        self.owner, self.revision, self.lock_revision = owner, revision, lock_revision
        self.live = True
    def permit(self, entry, owner, revision, revealed):
        return (self.live and owner == self.owner and revision == self.revision
                and eligible(entry, owner) and (not entry["locked"] or revealed == (owner, entry["id"], self.lock_revision)))

class Contract(unittest.TestCase):
    def test_archive_deny_even_revealed(self):
        e = dict(id="synthetic", owner=7, archive=True, placeholder=False, sample=False, locked=True)
        s = Scope(7, 3, 2)
        self.assertFalse(s.permit(e, 7, 3, (7, e["id"], 2)))

    def test_ordinary_lock_and_revocation(self):
        e = dict(id="synthetic", owner=7, archive=False, placeholder=False, sample=False, locked=True)
        s = Scope(7, 3, 2)
        self.assertFalse(s.permit(e, 7, 3, None))
        self.assertFalse(s.permit(e, 7, 3, (8, e["id"], 2)))
        self.assertTrue(s.permit(e, 7, 3, (7, e["id"], 2)))
        self.assertFalse(s.permit(e, 7, 4, (7, e["id"], 2)))
        s.live = False
        self.assertFalse(s.permit(e, 7, 3, (7, e["id"], 2)))

    def test_sources_fail_closed(self):
        s = (ROOT / "BearyShareImage.swift").read_text()
        for token in ["!entry.isArchived", "strictReceiptEntries", "matches.count == 1",
                      "strictPeopleBlockedIds", "strictPeopleTrashIds", "currentAuthEpoch",
                      "currentSessionGeneration", "currentClearEpoch", "purgeGeneration",
                      "BearyPeoplePublicationFence.shared.current()", "lease.isLive", "scope.verified(verified)",
                      "scope.current(verified)", "scope.current(entry)", "activityItems: [source]",
                      "allowRevealed: true, verifiedLockState: verified.isFaceLocked"]:
            self.assertIn(token, s)
        self.assertNotIn("activityItems: [image]", s)
        self.assertIn("UIImage()", s.split("activityViewControllerPlaceholderItem", 1)[1].split("func activityViewController", 1)[0])
        self.assertIn("guard activityType != nil, Thread.isMainThread, scope.current(entry)", s)
        self.assertIn("UIApplication.didBecomeActiveNotification", s)
        self.assertIn("scope.whenActive(verified)", s)
        self.assertIn("tokens.removeAll()", s)
        self.assertIn("actual.faceLockedAt == expected.faceLockedAt", s)

    def test_existing_reveal_scoped(self):
        s = (ROOT / "BearyDiaryLock.swift").read_text()
        for token in ["struct RevealKey", "lockRevision: entry.faceLockedAt", "accountId: account",
                      "currentSessionGeneration", "currentAuthEpoch", "currentClearEpoch",
                      "backgroundGeneration &+= 1", "accessInFlight: [RevealKey", "revealKey(entry: entry) == key"]:
            self.assertIn(token, s)
        hot = s.split("static func isRevealed", 1)[1].split("private static func markRevealed", 1)[0]
        self.assertLess(hot.index("revealedEntryIds.contains(where:"), hot.index("revealKey(entry: entry)"))

if __name__ == "__main__":
    unittest.main()
