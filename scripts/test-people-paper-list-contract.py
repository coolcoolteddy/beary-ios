#!/usr/bin/env python3
"""People paper row privacy and interaction source + synthetic projection checks."""
from pathlib import Path
import unittest
root = Path(__file__).resolve().parents[1] / "ios/App/App"
source = (root / "BearyPeople.swift").read_text()
projection = source.split("static func personPresentation",1)[1].split("static func visibleEntries",1)[0]
deck = source.split("private final class BearyPersonPaperDeck",1)[1].split("private final class BearyPersonListCell",1)[0]
cell = source.split("private final class BearyPersonListCell",1)[1].split("final class BearyPeopleListViewController",1)[0]
listing = source.split("final class BearyPeopleListViewController",1)[1].split("// MARK: - 人物档案",1)[0]
detail = source.split("// MARK: - 人物档案",1)[1]
class PeoplePaperList(unittest.TestCase):
    def test_shared_authority_and_order(self):
        for invariant in ("entry.isContentExposable",
                          "mentionedIds.contains(id) || groupRefs.contains(ref)",
                          "exposure.allowed.contains(ref)", "seenImages.insert(key).inserted",
                          "$0.personId == person.id && !$0.ignored", "recognition"):
            self.assertIn(invariant, projection)
        self.assertIn("for entry in exposure.entries", projection)
        self.assertIn("BearyPeopleStore.personPresentation(of: person, in: proof,", listing)
        self.assertIn("photoLimit: 3", listing)
        self.assertIn("let portraits = BearyPeopleStore.detailGroupProjection(in: proof)?.portraits", listing)
        self.assertIn("BearyPeopleStore.personPresentation(of: target, in: proof,", detail)
        self.assertIn("cachedPresentation?.photoRefs", detail)
    def test_reuse_async_and_revocation(self):
        self.assertIn("tableView.visibleCells.compactMap { $0 as? BearyPersonListCell }.forEach { $0.revokePhotos() }", listing)
        self.assertIn("validateVisibleProof()", listing)
        self.assertIn("self.exposure?.scope == proof.scope", listing)
        self.assertIn("self.rowsByPersonID[person.id]?.person == person", listing)
        self.assertIn("self.projectionGeneration == generation", listing)
        self.assertIn("self.publishedStamp == stamp", listing)
        self.assertIn("stamp.isCurrentForPresentation()", listing)
        self.assertIn("self.binding == token", cell)
        self.assertIn("self.representedPersonID == person.id", cell)
        self.assertIn("isCurrent(), proof.allowed.contains(ref), self.deck.refs.contains(ref)", cell)
        self.assertIn("photoRefs.prefix(3).filter", cell)
        self.assertIn("cachedImageIncludingDisk", cell)
        self.assertNotIn("BearyImageLoader.shared.load(", cell)
        self.assertIn("initial.text = String(person.name.prefix(1))", cell)
        self.assertNotIn("featureData", cell)
        self.assertNotIn("featureSource", cell)
    def test_native_paging_and_accessibility(self):
        for invariant in ("static let maxPhotos = 3", "scroll.isPagingEnabled = true",
                          "scroll.isDirectionalLockEnabled = true", "scroll.isScrollEnabled = self.refs.count > 1",
                          "accessibilityIncrement()", "accessibilityDecrement()", "accessibilityActivate()"):
            self.assertIn(invariant, deck)
        self.assertIn("nameLabel.numberOfLines = 0", cell)
        self.assertIn("adjustsFontForContentSizeCategory = true", cell)
        self.assertIn("accessibilityElements = [openButton, deck]", cell)
        self.assertIn("deck.isHidden = true", cell)
        self.assertIn("photoPositions[person.id]", listing)
        self.assertIn("trailingSwipeActionsConfigurationForRowAt", listing)
    def test_synthetic_latest_unique_allowed(self):
        entries = [("new", ["a","b"], True), ("locked", ["private"], False),
                   ("old", ["a","c"], True), ("other", ["x"], True)]
        allowed = {("new","a"),("new","b"),("old","a"),("old","c"),("other","x")}
        mentions = {"new", "locked"}
        groups = {("old","a"),("old","c"),("locked","private")}
        def project(recognition, current):
            if not current: return []
            seen=set(); refs=[]
            for eid, photos, exposed in entries:
                if not exposed: continue
                for key in photos:
                    ref=(eid,key)
                    if ref in allowed and (eid in mentions or (recognition and ref in groups)) and key not in seen:
                        refs.append(ref); seen.add(key)
            return refs[:3]
        self.assertEqual(project(True, True), [("new","a"),("new","b"),("old","c")])
        self.assertEqual(project(False, True), [("new","a"),("new","b")])
        self.assertEqual(project(True, False), [])
if __name__ == "__main__":
    unittest.main()
