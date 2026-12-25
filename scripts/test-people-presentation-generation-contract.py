#!/usr/bin/env python3
"""Cached presentation is atomic by one exposure/person/group generation."""
from pathlib import Path
import unittest
src = (Path(__file__).resolve().parents[1] / "ios/App/App/BearyPeople.swift").read_text()
stamp = src.split("struct PresentationStamp",1)[1].split("static let presentationQueue",1)[0]
listing = src.split("final class BearyPeopleListViewController",1)[1].split("// MARK: - 人物档案",1)[0]
row = listing.split("func tableView(_ tableView: UITableView, cellForRowAt",1)[1].split("let cell = UITableViewCell",1)[0]
detail = src.split("// MARK: - 人物档案",1)[1]
cell = src.split("private final class BearyPersonListCell",1)[1].split("final class BearyPeopleListViewController",1)[0]
class ProjectionGeneration(unittest.TestCase):
    def test_worker_publication_and_hot_path(self):
        for token in ("currentAuthEpoch == scope.authEpoch", "currentWriteSequence() == scope.trashSequence",
                      "currentPeopleExposureRevision() == scope.tombstoneRevision",
                      "BearyPeoplePublicationFence.shared.current() == scope.publicationGeneration",
                      "exposureGeneration == scope.generation", "groupsGeneration == BearyPeopleStore.currentGroupsGeneration",
                      "groupsRevision == BearyPeopleStore.currentGroupsRevision", "recognition == BearyPeopleStore.photoRecognitionOn"):
            self.assertIn(token, stamp)
        self.assertIn("isCurrentForPresentation() && scope.isCurrent()", stamp)
        self.assertIn("BearyPeopleStore.presentationQueue.async", listing)
        self.assertIn("self.projectionGeneration == generation", listing)
        self.assertIn("self.projectionKey == key", listing)
        self.assertIn("stamp.isFullyCurrent()", listing)
        self.assertIn("publishedStamp = nil", listing)
        self.assertNotIn("BearyPeopleStore.mentions(", row)
        self.assertNotIn("personPresentation(", row)
        self.assertNotIn("scope.isCurrent()", row)
        self.assertIn("photoRefs.prefix(3).filter", cell)
        self.assertIn("guard proof.scope.isCurrent() else { return }", cell)
        self.assertIn("self.presentationGeneration == generation", detail)
        self.assertIn("self.pendingStamp == stamp", detail)
        self.assertIn("PresentationIdentity(self.person) == identity", detail)
        self.assertIn("presentationIdentity = identity", detail)
        self.assertIn("self.pendingStamp = nil", detail)
        self.assertIn("self.refreshExposure()", detail)
        self.assertIn("case 1: return hasPublishedContent ? 1 : 0", detail)
        self.assertIn("case 2: return hasPublishedContent ? max(mentions.count, 1) : 0", detail)
        self.assertIn("if indexPath.section != 0, !hasPublishedContent", detail)
        self.assertIn("self.projectionKey = nil", listing)
        self.assertIn("cachedPresentation = nil", detail)
        self.assertIn("cachedPresentation?.mentions", detail)
        self.assertIn("cachedPresentation?.photoRefs", detail)
        self.assertIn("navigation.topViewController === self", listing)
        self.assertIn("navigation.transitionCoordinator == nil", listing)

    def test_synthetic_cancel_and_single_projection(self):
        generation=0
        published=None
        computations=0
        def begin():
            nonlocal generation,published
            generation+=1; published=None
            return generation
        def publish(token, owner, current_owner, refs):
            nonlocal published,computations
            computations+=1
            if token==generation and owner==current_owner:
                published=(token,refs[:3])
        old=begin()
        current=begin()
        publish(old,"old","new",list(range(200)))
        assert published is None
        publish(current,"new","new",list(range(200)))
        assert published==(current,[0,1,2])
        for _ in range(100):
            assert len(published[1])==3
        assert computations==2
        begin()
        assert published is None
    def test_synthetic_pending_birthdays_and_stale_worker(self):
        pending = (1, ("p1", "小禾"))
        person = ("p1", "小禾", "12-25", True)
        # Birthday/reminder is changed while the snapshot is in flight; the
        # exact person identity for mentions/photos is still current.
        person = (person[0], person[1], "3-12", False)
        assert pending[1] == person[:2]
        published = pending
        pending = None
        assert published == (1, ("p1", "小禾"))
        # Old worker must not erase a newer pending slot.
        pending = (3, person[:2])
        if pending == (2, person[:2]):
            pending = None
        assert pending[0] == 3
        # Only a matching failed worker clears its slot and may reschedule.
        if pending == (3, person[:2]):
            pending = None
        assert pending is None
        published = None
        assert not published  # pending is not authoritative empty
    def test_synthetic_route_twice(self):
        stack=["list"]
        def open_():
            if stack[-1]=="list":
                stack.append("detail")
        open_();open_()
        assert stack==["list","detail"]
if __name__ == "__main__":
    unittest.main()
