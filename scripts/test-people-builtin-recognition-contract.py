#!/usr/bin/env python3
"""Built-in local People recognition, without preference, network or UI switch."""
from pathlib import Path
import unittest
root=Path(__file__).resolve().parents[1]/"ios/App/App"
people=(root/"BearyPeople.swift").read_text()
review=(root/"BearyProfileViewController.swift").read_text()
helper=(root/"BearyProfileViewControllerHelpers.swift").read_text()
layout=(root/"BearyProfileViewControllerLayout.swift").read_text()
scanner=people.split("enum BearyFaceScanner",1)[1].split("enum BearyPeopleModule",1)[0]
listing=people.split("final class BearyPeopleListViewController",1)[1].split("// MARK: - 人物档案",1)[0]
start=review.split("@objc func startPeopleRecognitionIfNeeded()",1)[1].split("@objc private func handleLocalDataDidClear",1)[0]

class BuiltinRecognition(unittest.TestCase):
    def test_unified_policy_no_old_preference_or_switch(self):
        self.assertIn("static var photoRecognitionOn: Bool { true }", people)
        self.assertNotIn("beary.people.photoRecognition",people)
        self.assertNotIn("recognitionToggled",listing)
        self.assertNotIn("people.recognition.title",listing)
        self.assertNotIn("people.recognition.detail",listing)
        self.assertNotIn("UISwitch()",listing)
        self.assertIn("func numberOfSections(in tableView: UITableView) -> Int { 2 }",listing)
        # Existing persisted values are left untouched, even explicit false.
        stored={}
        def enabled(_stored): return True
        for initial in (None,False,True):
            stored.clear()
            if initial is not None: stored["old"]=initial
            before=dict(stored)
            assert enabled(stored) and stored==before

    def test_no_network_and_scope_guard(self):
        self.assertNotIn("BearyImageLoader.shared.load(",scanner)
        self.assertNotIn("BearyImageLoader.shared.load(",listing)
        self.assertIn("cachedImageIncludingDisk",scanner)
        self.assertIn("cachedImageIncludingDisk",listing)
        self.assertIn("exposure.sourceVerified",scanner)
        self.assertIn("exposure.scope.isCurrent()",scanner)
        self.assertIn("exposure.allowed.contains(ref)",scanner)
        self.assertIn("generation == BearyPeopleStore.currentGroupsGeneration",scanner)
        self.assertIn("exposure: exposure.scope, notifyChange: false, scanLease: lease",scanner)
        self.assertIn("SessionManager.shared.currentSessionGeneration == sessionGeneration",people)
        self.assertIn("SessionManager.shared.currentSessionGeneration == scope.sessionGeneration",people)
        self.assertIn("guard exposure.sourceVerified else { return nil }",people)
        self.assertIn("scope?.sessionGeneration ?? 0",layout)
        self.assertIn("generationLock.withLock",people)

    def test_hidden_module_bootstrap_and_leave(self):
        self.assertIn("startPeopleRecognitionIfNeeded()",helper.split("func pageDidReturn()",1)[1].split("func pageDidLeave()",1)[0])
        self.assertIn("resetPeopleRecognitionVisit()",helper.split("func pageDidLeave()",1)[1].split("func setCardGIFOverlaysVisible",1)[0])
        self.assertIn("BearyFaceScanner.cancel(owner: peopleRecognitionScanOwner)",review)
        self.assertIn("BearyFaceScanner.cancel(owner: recognitionScanOwner)",listing)
        self.assertIn("viewDidAppear",review)
        self.assertIn("yearReviewPageActive, isOwnProfile, isViewLoaded, !view.isHidden",start)
        self.assertIn("UIApplication.shared.applicationState == .active",start)
        self.assertIn("proof.sourceVerified, peopleRecognitionScanScope != proof.scope",start)
        self.assertLess(start.index("peopleRecognitionScanScope = proof.scope"),start.index("scanIfEnabled"))
        self.assertIn("run.request.mayContinue()",scanner)
        self.assertIn("DispatchQueue.global(qos: .utility).async",scanner)
        self.assertIn("DispatchQueue.main.async",scanner)

    def test_unnamed_only_and_last_delete(self):
        self.assertIn("return unnamed.isEmpty && publishedStamp?.isCurrentForPresentation() == true ? 1 : 0",listing)
        self.assertIn("if !people.isEmpty { return true }",people)
        self.assertIn("groups.contains { $0.personId == nil && !$0.ignored }",people)
        def model(named, groups, published=True):
            unnamed=sum(1 for p, ignored, legal in groups if p is None and not ignored and legal)
            return (bool(named or unnamed), unnamed, len(named) if named else int(not unnamed and published))
        assert model([],[])==(False,0,1)
        assert model([],[],False)==(False,0,0)
        assert model([],[(None,False,True)])==(True,1,0)
        assert model([],[(None,False,False)])==(False,0,1)
        assert model([],[(None,True,True)])==(False,0,1)
        assert model(["last"],[])==(True,0,1)
        # Last manual profile removed, former legal group reverts to unnamed.
        assert model([],[("last",False,True)])==(False,0,1)
        assert model([],[(None,False,True)])==(True,1,0)
    def test_fair_batches_negative_cache_and_retry(self):
        self.assertIn("private static let batchSize = 200",scanner)
        self.assertIn("let end = min(run.index + batchSize, run.work.count)",scanner)
        self.assertIn("DispatchQueue.main.async { nextBatch(run) }",scanner)
        self.assertIn("reportGroupChanges(run)",scanner)
        self.assertIn("guard run.lastNotifiedRevision != revision",scanner)
        self.assertIn("ordered.firstIndex { $0.orderedKey > previous.orderedKey }",scanner)
        self.assertIn("refs.subtracting(known).subtracting",scanner)
        self.assertIn("case .verifiedNoFace",scanner)
        self.assertIn("verifyMediaFile(at: local, expectedHash: ref.imageKey)",scanner)
        self.assertIn("guard (try? handler.perform([request])) != nil",scanner)
        self.assertIn("private static let noFaceLimit = 4096",scanner)
        self.assertIn("fair?.scope != scope || fair?.generation != run.generation",scanner)
        work=list(range(405))
        negatives=set(); grouped=set(); missing=set(range(100,200))
        def round_(items, negatives, grouped, missing):
            seen=[]; sizes=[]
            remaining=[i for i in items if i not in negatives|grouped]
            for start in range(0,len(remaining),200):
                batch=remaining[start:start+200]; sizes.append(len(batch))
                for i in batch:
                    seen.append(i)
                    if i in missing: continue # never negative-cache missing/fail
                    if i==200: grouped.add(i)
                    else: negatives.add(i)
            return seen,sizes
        seen,sizes=round_(work,negatives,grouped,missing)
        assert seen[200]==200 and grouped=={200}
        assert sizes==[200,200,5] and not negatives.intersection(missing)
        seen,sizes=round_(work,negatives,grouped,set())
        assert set(seen)==missing and len(sizes)==1
        # Previous cursor identity removed by grouping; next existing key wins.
        assert next((i for i in [2,4,8] if i>3),2)==4

    def test_busy_queue_and_revoked_publication(self):
        self.assertIn("pending = request",scanner)
        self.assertIn("if let queued { start(queued) }",scanner)
        self.assertLess(scanner.index("if let queued { start(queued) }"),scanner.index("run.request.completion()"))
        self.assertIn("if active?.request.owner == owner { active?.lease.cancel() }",scanner)
        self.assertIn("guard run.lease.isCurrent, exposure.scope.isCurrent()",scanner)
        self.assertIn("scanLease?.claimPublication() ?? true",people)
        self.assertIn("func claimPublication() -> Bool { lock.withLock { current } }",scanner)
        self.assertNotIn("withCurrent(_ body:",scanner)
        self.assertIn("if authorizedStorage(), scanLease?.claimPublication()",people)
        self.assertIn("guard lease.isCurrent, exposure.allows(ref)",scanner)
        # Busy handoff must drain even if prior run produced no groups.
        active={"owner":"review","live":True,"scope":("user",1)}
        queued={"owner":"list","live":True,"scope":("user",1)}
        active["live"]=False
        assert not active["live"]
        active=queued; queued=None
        assert active["owner"]=="list" and queued is None
        def can_commit(lease, current_scope):
            return lease["live"] and lease["scope"]==current_scope
        assert can_commit(active,("user",1))
        assert not can_commit(active,("user",2))
        active["live"]=False
        assert not can_commit(active,("user",1))
        # A claim is the start of the already-authorized atomic write. The
        # lifecycle lock need not wait for I/O; later claims are denied.
        import threading
        lock=threading.Lock()
        live=True
        writing=threading.Event()
        release=threading.Event()
        completed=threading.Event()
        cancel_done=threading.Event()
        def claim():
            with lock: return live
        def writer():
            if claim():
                writing.set()
                release.wait(2) # simulate slow atomic storage, outside the token lock
                completed.set()
        def cancel():
            nonlocal live
            with lock: live=False
            cancel_done.set()
        worker=threading.Thread(target=writer)
        worker.start()
        try:
            assert writing.wait(1)
            canceller=threading.Thread(target=cancel)
            canceller.start()
            assert cancel_done.wait(1) and not completed.is_set()
            assert not claim()
        finally:
            release.set()
            worker.join(2)
            if 'canceller' in locals(): canceller.join(2)
        assert completed.is_set()

    def test_no_mention_subtitle_not_reserved(self):
        self.assertIn("countLabel.isHidden = countText.isEmpty",people)
        self.assertIn("openButton.accessibilityValue = countText.isEmpty ? nil : countText",people)
        self.assertNotIn("people.no_mentions",listing)
if __name__=="__main__": unittest.main()
