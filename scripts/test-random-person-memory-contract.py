#!/usr/bin/env python3
"""Synthetic source, asynchronous revocation and exposure contract; no real data."""
from pathlib import Path
from dataclasses import dataclass, replace
import json
import unittest

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "ios/App/App"
read = lambda name: (APP / name).read_text()
random = read("BearyProfileViewControllerRandom.swift")
controller = read("BearyProfileViewController.swift")
modules = read("BearyProfileViewControllerModules.swift")
stats = read("BearyProfileViewControllerStats.swift")
people = read("BearyPeople.swift")
model = read("BearyAPIModels.swift")
worker = random.split("private struct BearyRandomPersonMemoryResult", 1)[1].split("// O-2", 1)[0]
refresh = random.split("@objc func refreshRandomPersonMemory()", 1)[1].split("func applyRandomEntryContent", 1)[0]
owner = random.split("private func randomMemoryCurrentOwner", 1)[1].split("private func setRandomPersonMemory", 1)[0]
shuffle = random.split("@objc func randomShuffleTapped()", 1)[1].split("func animateRandomSwap", 1)[0]
display = random.split("func applyRandomEntryContent", 1)[1].split("func renderRandom", 1)[0]
clear = random.split("private func setRandomPersonMemory", 1)[1].split("@objc func refreshRandomPersonMemory", 1)[0]
scope = people.split("struct ExposureScope", 1)[1].split("struct Exposure {", 1)[0]
cached = people.split("static func currentNamedMemoryExposure()", 1)[1].split("static func requestExposure()", 1)[0]

@dataclass(frozen=True)
class Entry:
    id: str = "fictional"
    author: int = 7
    title: str = "A walk"
    body: str = "@Alex and Jamie"
    version: int = 4
    exposed: bool = True
    mine: bool = True

def project(shown, actual, names, current_owner=(7, 5, 8), source_owner=(7, 5, 8),
            scope_owner=(7, 5, 8), current=True, verified=True, clearing=False,
            target=True, valid_guest=True, unchanged=True):
    if (clearing or not current or not verified or not target or not valid_guest
        or current_owner != source_owner or source_owner != scope_owner
        or not shown or not actual or shown != actual or not shown.exposed
        or not shown.mine or shown.author != current_owner[0] or not unchanged):
        return None
    body = shown.title + "\n" + shown.body
    return list(dict.fromkeys(name.strip() for name in names if name.strip()
                              and (("@" + name) in body or name in body)))

class View:
    def __init__(self):
        self.generation = 0
        self.key = None
        self.active = True
        self.revoked = False
        self.result = None
        self.ax = "date, body"
        self.queued = 0

    def request(self, key):
        if not self.active or self.key == key:
            return None
        self.generation += 1
        self.key = key
        self.result = None
        self.queued += 1
        self.ax = "Memory revisit" if self.revoked else "date, body"
        return self.generation

    def revoke(self):
        self.generation += 1
        self.key = None
        self.revoked = True
        self.result = None
        self.ax = "Memory revisit"

    def lose_proof(self):
        # Even a successfully-proven no-person result has a retained key.
        if self.key is not None or self.result is not None:
            self.revoke()

    def publish(self, generation, key, proof, current_owner, archive_fence, names_revision, text):
        if (self.active and generation == self.generation and key == self.key and proof
            and key == (current_owner, archive_fence, names_revision)):
            self.revoked = False
            self.result = text
            self.ax = "date, " + ((text + ", ") if text else "") + "body"

class RandomPersonMemory(unittest.TestCase):
    def test_existing_named_relation_not_recognition(self):
        self.assertIn("BearyPeopleStore.mentionSourceText(for: fresh)", worker)
        self.assertEqual(worker.count("mentionSourceText(for: fresh)"), 1)
        self.assertIn("BearyPeopleStore.mentions(person.name, inSourceText: body)", worker)
        self.assertIn('body.contains("@" + name) || body.contains(name)', people)
        self.assertIn("return mentions(person.name, inSourceText: mentionSourceText(for: entry))", people)
        for forbidden in ("BearyFace", "visibleGroups", "addPerson", "savePeople", "requestExposure"):
            self.assertNotIn(forbidden, worker + refresh)
        self.assertIn("fresh.isContentExposable", worker)
        self.assertIn("entry.isContentExposable", owner)
        self.assertIn("blockedIds.contains(id)", model)
        self.assertIn("trash.union(tombstones)", people)
        self.assertIn("seen.insert(name).inserted", worker)
        e = Entry()
        self.assertEqual(project(e, e, ["Jamie", "", "Alex", "Jamie", "Taylor"]), ["Jamie", "Alex"])
        self.assertEqual(project(e, e, ["Taylor"]), [])
        self.assertEqual(project(e, e, []), [])
        e2=replace(e,title="@Morgan",body="")
        self.assertEqual(project(e2,e2,["Morgan"]),["Morgan"])

    def test_worker_full_proof_and_hot_path_without_archive_or_scan(self):
        for guard in ("proof.sourceVerified", "proof.scope == key.scope",
                      "fresh.authorId == key.owner.accountId",
                      "entry.authorId == key.owner.accountId",
                      "fresh.updatedAt == entry.updatedAt", "fresh.title == entry.title",
                      "fresh.content == entry.content", "key.peopleRevision == BearyPeopleStore.currentPeopleNameRevision"):
            self.assertIn(guard, worker)
        for guard in ("owner == reviewBookmarkCorpusOwner", "owner.accountId == viewerUserIdValue",
                      "owner.accountId == modulesProfileId", "isConfirmedLocalGuest",
                      "currentWalkEntry?.id == id", "randomMemoryPageIsActive"):
            self.assertIn(guard, owner)
        for guard in ("proof.scope.accountId == owner.accountId", "proof.scope.authEpoch == owner.authEpoch",
                      "proof.scope.sessionGeneration == owner.sessionGeneration", "self.randomMemoryDisplayRevision == key.displayRevision",
                      "self.randomMemoryWork === work", "self.randomMemoryRequestKey == key",
                      "self.randomMemoryCurrentOwner(for: entry) == key.owner",
                      "key.scope.isCurrentInProcess()", "key.peopleRevision == BearyPeopleStore.currentPeopleNameRevision"):
            self.assertIn(guard, refresh)
        self.assertIn("BearyPeopleStore.presentationQueue.async",refresh)
        self.assertIn("DispatchQueue.main.async",refresh)
        self.assertEqual(worker.count("proof.scope.isCurrent()"),2)
        self.assertLess(worker.index("formatter.string(from: names)"),worker.rindex("proof.scope.isCurrent()"))
        for h in (owner,refresh,cached):
            for token in ("archiveRevision(", "proof.entries", "peopleForNamedMemory(", "BearyPeopleStore.people(", ".scope.isCurrent()"):
                self.assertNotIn(token,h)
        self.assertIn("cachedExposure.scope.isCurrentInProcess()",cached)
        self.assertIn("BearyEntrySyncStore.archiveRevision(accountId: accountId) == archiveRevision",scope)
        self.assertIn("BearyPeoplePublicationFence.shared.current() == publicationGeneration",scope)
        self.assertIn("currentPeopleExposureRevision() == tombstoneRevision",scope)
        self.assertIn("currentWriteSequence() == trashSequence",scope)
        self.assertIn("exposureGeneration == generation",scope)
        e=Entry()
        for kwargs in (dict(current=False), dict(verified=False), dict(clearing=True), dict(target=False),
                       dict(valid_guest=False), dict(unchanged=False), dict(current_owner=(7, 9, 10)),
                       dict(scope_owner=(7, 5, 9)), dict(source_owner=(8, 5, 8))):
            self.assertIsNone(project(e,e,["Alex"],**kwargs))
        for actual in (None,replace(e,exposed=False),replace(e,author=9),replace(e,mine=False),
                       replace(e,version=5),replace(e,body="@Morgan")):
            self.assertIsNone(project(e,actual,["Alex"]))

    def test_name_snapshot_mutations_and_cancellation(self):
        snapshot=people.split("static func peopleForNamedMemory(",1)[1].split("private static func notifyPeopleNamesChanged",1)[0]
        self.assertEqual(snapshot.count("currentPeopleNameRevision == expectedRevision"),2)
        self.assertIn("JSONDecoder().decode([BearyPerson].self, from: snapshot)",snapshot)
        save=people.split("static func savePeople(",1)[1].split("@discardableResult",1)[0]
        deleted=people.split("static func clearAllLocalData()",1)[1].split("static func scheduleBirthdayReminder",1)[0]
        for block in (save,deleted):
            self.assertIn("peopleNameLock.withLock",block)
            self.assertIn("peopleNameRevision &+= 1",block)
            self.assertIn("notifyPeopleNamesChanged()",block)
        self.assertIn("guard randomMemoryRequestKey != key",refresh)
        self.assertIn("randomMemoryWork?.cancel()",clear)
        self.assertIn("guard !work.isCancelled else { return nil }",worker)
        view=View(); old=((7,1,1),2,3); token=view.request(old)
        for _ in range(500): self.assertIsNone(view.request(old))
        self.assertEqual(view.queued,1)
        renamed=((7,1,1),2,4); t2=view.request(renamed)
        view.publish(token,old,True,*renamed,"old")
        self.assertIsNone(view.result)
        view.publish(t2,renamed,True,*renamed,"new")
        self.assertEqual(view.result,"new")
        view.revoke()
        view.publish(t2,renamed,True,*renamed,"late")
        self.assertEqual(view.ax,"Memory revisit")
        view.active=False
        self.assertIsNone(view.request(renamed))
        view.active=True
        t3=view.request(renamed)
        view.publish(t3,renamed,False,*renamed,None)
        self.assertEqual(view.ax,"Memory revisit")
        view.publish(t3,renamed,True,*renamed,None)
        self.assertEqual(view.ax,"date, body")
        self.assertFalse(view.revoked)

    def test_hidden_and_ax_full_privacy_revocation(self):
        self.assertIn("trailingLabel: randomPersonMemoryLabel",modules)
        self.assertIn("label.lineBreakMode = .byTruncatingTail",controller)
        self.assertIn("label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)",controller)
        self.assertIn("label.isAccessibilityElement = false",controller)
        self.assertIn("label.isHidden = true",controller.split("let randomPersonMemoryLabel",1)[1].split("var randomMemoryAccessibilityParts",1)[0])
        self.assertIn("randomPersonMemoryLabel.text = shown",clear)
        self.assertIn("randomPersonMemoryLabel.isHidden = shown == nil",clear)
        self.assertIn("parts.insert(shown, at: 1)",clear)
        self.assertIn("randomMemoryAXRevoked = true",clear)
        self.assertIn("randomWalkSwapEntryId = nil",clear)
        revoked=clear.split("if randomMemoryAXRevoked {",1)[1].split("var parts",1)[0]
        self.assertIn('randomContentStack.accessibilityLabel = NSLocalizedString("profile.random_walk_title", comment: "")',revoked)
        self.assertIn("return",revoked)
        self.assertIn("self.randomMemoryAXRevoked = false",refresh)
        self.assertIn("randomMemoryDisplayedEntry = nil",clear)
        self.assertIn("randomMemoryDisplayedEntry = entry",display)
        self.assertNotIn("let fresh = proof.entries",display)
        self.assertIn("randomMemoryAccessibilityParts = [meta, randomTitle, duplicateBody ? \"\" : body.string]",display)
        for name in ("bearyPeoplePrivacySourcesDidChange","bearyLocalEntriesDidChange","BearyLocalClearDurableState.didBeginNotification","bearyPeopleNamesDidChange"):
            token = ("." if not name.startswith("BearyLocal") else "")+name
            self.assertEqual(controller.count("name: "+token+", object: nil"),2)
        self.assertIn("yearReviewPageActive = false\n        clearRandomPersonMemory()",controller)
        self.assertIn("notification: .announcement, argument: announcement",random)
        self.assertIn("if !self.randomMemoryAXRevoked, let announcement = self.randomContentStack.accessibilityLabel",random)
        self.assertIn("if !randomMemoryAXRevoked, let announcement = randomContentStack.accessibilityLabel",random)
        self.assertIn("resetRandomPersonMemoryPresentation(privacyInvalidation: true)",stats)
        self.assertGreaterEqual(modules.count("resetRandomPersonMemoryPresentation()"),2)
        self.assertIn("refreshRandomPersonMemory()\n        refreshFooter()",controller)
        self.assertIn("yearReviewPageActive = true\n        refreshRandomPersonMemory()",controller)
        self.assertIn("UIApplication.shared.applicationState == .active",random)

    def test_lost_proof_revokes_previously_proven_empty_relation(self):
        predicate=random.split("private var hasRandomMemoryProjection",1)[1].split("private func cancelRandomPersonMemoryWork",1)[0]
        self.assertIn("randomMemoryRequestKey != nil",predicate)
        self.assertIn("randomMemoryWork != nil",predicate)
        self.assertIn("randomPersonMemoryLabel.text != nil",predicate)
        unavailable=refresh.split("guard let proof = BearyPeopleStore.currentNamedMemoryExposure()",1)[1].split("let key = BearyRandomPersonMemoryKey",1)[0]
        self.assertIn("if hasRandomMemoryProjection { clearRandomPersonMemory() }",unavailable)
        self.assertIn("setRandomPersonMemory(nil)",unavailable)
        # On direct rerender, inspect old key/proof before canceling the key.
        self.assertLess(display.index("if let previous = randomMemoryRequestKey"),display.index("cancelRandomPersonMemoryWork()"))
        self.assertIn("currentNamedMemoryExposure()?.scope != previous.scope",display)
        self.assertIn("!previous.scope.isCurrentInProcess()",display)
        self.assertIn("previous.owner != BearyBookmarkStore.currentOwner()",display)
        self.assertNotIn("setRandomPersonMemory(nil)",display)

        v=View(); key=((7,1,1),2,3)
        v.lose_proof()
        self.assertEqual(v.ax,"date, body")  # initial no proof
        first=v.request(key)
        v.publish(first,key,True,*key,None)
        self.assertIsNone(v.result)
        self.assertEqual(v.ax,"date, body")
        v.lose_proof()
        self.assertTrue(v.revoked)
        self.assertEqual(v.ax,"Memory revisit")
        v.publish(first,key,True,*key,"late")
        self.assertEqual(v.ax,"Memory revisit")
        fresh=v.request(key)
        v.publish(fresh,key,True,*key,None)
        self.assertFalse(v.revoked)
        self.assertEqual(v.ax,"date, body")

    def test_entire_pool_and_existing_marker(self):
        self.assertIn("let pool = BearyProfilePersonalLogic.visibleEntries(modulesCorpus",shuffle)
        self.assertIn("memoryEntry(pool: pool, excludingId: currentWalkEntry?.id)",shuffle)
        self.assertNotIn("BearyPeopleStore",shuffle)
        self.assertNotIn("randomPersonMemory",shuffle)
        self.assertNotIn(".filter",shuffle)
        self.assertIn("animateRandomSwap(to: next)",shuffle)
        self.assertIn("bindReviewBookmarkMarker(randomBookmarkMarker",display)
        self.assertIn("currentWalkEntry = fresh\n            randomBookmarkEntrySourceOwner = reviewBookmarkCorpusOwner",random)
        self.assertIn("let locale = BearyLocalizedDate.locale",refresh)
        strings=json.loads((APP/"Localizable.xcstrings").read_text())["strings"]
        key=strings["profile.random.person_memory"]["localizations"]
        self.assertEqual(key["zh-Hans"]["stringUnit"]["value"],"和%@的记忆")
        self.assertEqual(key["en"]["stringUnit"]["value"],"Memories with %@")

if __name__=="__main__":
    unittest.main()
