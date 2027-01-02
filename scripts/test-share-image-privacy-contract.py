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

    def test_logical_owner_and_original_clear_are_not_physical_bucket(self):
        source = (ROOT / "BearyShareImage.swift").read_text()
        block = source.split("private struct BearyShareImageScope", 1)[1].split("private final class BearyShareImageActivitySource", 1)[0]
        self.assertNotIn("BearyDraftStore.currentAccountId == owner", block)
        for token in ("BearyDraftStore.currentAccountId == SessionManager.localAccountId",
                      "let identity = BearyDiaryLock.MutationIdentity()",
                      "owner: identity.accountId", "identity.active && scope.storageCurrent()",
                      "guard Thread.isMainThread, identity.active, identity.accountId == owner",
                      "acceptsLocalMutation(identity.clear)", "rowOwnerGeneration == ownerGeneration"):
            self.assertIn(token, block)
        for marker in ("private final class BearyShareImageLease", "func whenActive(",
                       "private final class BearyShareImageActivitySource", "private func observePrivacy("):
            observer = source.split(marker, 1)[1].split("for name in", 1)[1].split("addObserver(forName:", 1)[0]
            self.assertIn("BearyLocalClearDurableState.didBeginNotification", observer)
            self.assertIn("BearyAPI.authEpochDidChange", observer)

        # Independent fictional action identity model. Physical -1 permits
        # local file lookup only. It neither grants a logical owner nor
        # replaces the original scope when returning to foreground.
        def admitted(owner, bound, physical=-1, credential=True, guest=False):
            return physical == -1 and ((owner > 0 and (not credential or bound == owner))
                    or (owner == -1 and guest and not credential))

        self.assertTrue(admitted(42, 42))
        self.assertTrue(admitted(42, None, credential=False))  # offline local profile
        self.assertTrue(admitted(-1, None, credential=False, guest=True))
        self.assertFalse(admitted(42, 99))
        self.assertFalse(admitted(42, None))
        self.assertFalse(admitted(-1, None, credential=False, guest=False))
        self.assertFalse(admitted(42, 42, physical=42))
        # The previous archive / reveal gate still applies to every delivery.
        e = dict(id="fictional", owner=42, archive=False, placeholder=False, sample=False, locked=True)
        scope = Scope(42, 1, 8)
        self.assertFalse(scope.permit(e, 42, 1, None))
        self.assertTrue(scope.permit(e, 42, 1, (42, e["id"], 8)))
        self.assertFalse(scope.permit(dict(e, archive=True), 42, 1, (42, e["id"], 8)))
        self.assertFalse(scope.permit(e, 42, 2, (42, e["id"], 8)))
        scope.live = False  # clear/credential/background excursion, same owner again
        self.assertFalse(scope.permit(e, 42, 1, (42, e["id"], 8)))

    def test_exact_presenter_intent_outlives_only_explicit_handoff(self):
        source = (ROOT / "BearyShareImage.swift").read_text()
        lease = source.split("private final class BearyShareImageLease", 1)[1].split("private struct BearyShareImageScope", 1)[0]
        for token in ("weakToStrongObjects()", "private weak var presenter", "private weak var surface",
                      "accepted.setObject(lease, forKey: presenter)", "previous?.invalidate()",
                      "Self.accepted.object(forKey: presenter) === self",
                      "accepted.removeObject(forKey: presenter)", "live = false", "Self.didRetire"):
            self.assertIn(token, lease)
        self.assertLess(lease.index("accepted.setObject(lease, forKey: presenter)"),
                        lease.index("previous?.invalidate()"))
        self.assertIn("surface.presentingViewController != nil", lease)
        self.assertIn("lease.isPresentedIntent", source)
        self.assertIn("capture(from: presenter)", source)
        self.assertIn("if !handingOffToActivity { scope.lease.invalidate() }", source)
        self.assertIn("handingOffToActivity = true", source)
        self.assertIn("scope.lease.bindSurface(sheet)", source)
        self.assertIn("scope.lease.bindSurface(activity)", source)
        self.assertIn("object: scope.lease, queue: .main", source)
        self.assertIn("image = nil\n        scope.lease.invalidate()", source)
        tap = source.split("static func show(from presenter:", 1)[1]
        self.assertIn("guard scope.lease.isPresentedIntent", tap)
        self.assertIn("guard granted, let presenter, scope.lease.isPresentedIntent", tap)
        self.assertIn("scope.current(verified)", tap)
        render = source.split("private func beginShareRender()", 1)[1].split("// MARK: - 弹出", 1)[0]
        self.assertIn("scope.verified(verified) != nil else { scope.lease.invalidate(); return }", render)
        self.assertIn("scope.whenActive(verified)", render)
        self.assertIn("scope.lease.invalidate()", render)
        self.assertTrue(render.index("scope.current(verified)") < render.index("BearyShareSheet.present(activity"))

        # Independent fictional event traces. Even two valid source receipts
        # and the same presenter do not let an earlier tap win a later tap.
        from itertools import permutations
        class Presenter:
            def __init__(self): self.current = None
            def begin(self, label):
                if self.current: self.current.live = False
                self.current = Intent(self, label)
                return self.current
        class Intent:
            def __init__(self, parent, label):
                self.parent, self.label, self.live, self.handoff = parent, label, True, False
            def can_deliver(self): return self.live and self.parent.current is self
            def close(self):
                if not self.handoff: self.live = False

        for sequence in permutations(("A-disk", "A-auth", "A-render", "B-tap")):
            host = Presenter(); a = host.begin("A"); b = None
            for event in sequence:
                if event == "B-tap": b = host.begin("B")
                elif b is not None: self.assertFalse(a.can_deliver())
            self.assertFalse(a.can_deliver()); self.assertTrue(b.can_deliver())
        host = Presenter()
        a = host.begin("A"); a.close(); self.assertFalse(a.can_deliver())
        a = host.begin("A"); a.handoff = True; a.close(); self.assertTrue(a.can_deliver())
        b = host.begin("B"); self.assertFalse(a.can_deliver()); self.assertTrue(b.can_deliver())
        a.live = False  # delayed old cancel cannot retire B
        self.assertTrue(b.can_deliver())
        other = Presenter(); self.assertTrue(other.begin("C").can_deliver())
        self.assertTrue(b.can_deliver())

    def test_real_host_departure_cannot_revive_original_share(self):
        source = (ROOT / "BearyShareImage.swift").read_text()
        lease = source.split("private final class BearyShareImageLease", 1)[1].split("private struct BearyShareImageScope", 1)[0]
        departure = lease.split("static func hostDidDisappear", 1)[1].split("var isPresentedIntent", 1)[0]
        self.assertIn("accepted.object(forKey: host)", departure)
        self.assertIn("controller.isBeingDismissed || controller.isMovingFromParent", departure)
        self.assertIn("nav.topViewController !== host", departure)
        self.assertIn("surface.presentingViewController != nil", departure)
        self.assertIn("!surface.isBeingDismissed { return }", departure)
        self.assertIn("lease.invalidate()", departure)
        self.assertIn("nav.topViewController !== presenter", lease)
        for caller in ("BearyTimelineViewController.swift", "BearyDetailViewController.swift",
                       "BearyTagEntriesViewController.swift", "BearyDiaryBookEntriesViewController.swift"):
            code = (ROOT / caller).read_text()
            disappear = code.split("override func viewDidDisappear", 1)[1].split("\n    }", 1)[0]
            self.assertIn("BearyShareImageOptionsViewController.hostDidDisappear(self)", disappear)
        timeline = (ROOT / "BearyTimelineViewController.swift").read_text().split("func pageDidLeave()",1)[1].split("\n    }",1)[0]
        self.assertIn("BearyShareImageOptionsViewController.retireHost(self)", timeline)
        chrome = (ROOT / "BearyChromeEntry.swift").read_text()
        for marker in ("func closeSplitDetail()", "if let old = splitDetailVC"):
            self.assertIn("BearyShareImageOptionsViewController.retireHost(", chrome.split(marker,1)[1].split("\n        }",1)[0])
        # A stale promotion must not retire a replacement. Leaving the originating
        # page must retire the active share before the split view becomes hidden.
        promote = chrome.split("private func schedulePromoteSplitPaneToModal(", 1)[1].split("\n    }", 1)[0]
        origin = "guard let origin = self.splitPaneOriginPage, self.currentPage == origin else {"
        self.assertIn(origin, promote)
        self.assertLess(promote.index("isCurrent() else { return }"), promote.index(origin))
        self.assertLess(promote.index(origin), promote.index("detach()"))
        away = promote.split(origin, 1)[1].split("}", 1)[0]
        self.assertEqual(away.split(), ["self.parkSplitPane()", "return"])
        park = chrome.split("func parkSplitPane()", 1)[1].split("\n    }", 1)[0]
        retire = "BearyShareImageOptionsViewController.retireHost(splitDetailVC)"
        hide = "splitDetailVC?.view.isHidden = true"
        self.assertIn(retire, park)
        self.assertIn(hide, park)
        self.assertLess(park.index(retire), park.index(hide))
        self.assertIn("retireShareNavigationOrigin()", chrome.split("func presentDetail(entry:",1)[1].split("let detail =",1)[0])
        self.assertIn("retireShareNavigationOrigin()", chrome.split('DiagFile.mark("presentComposer-authed")',1)[1].split("let c =",1)[0])
        self.assertIn("retireShareNavigationOrigin()", chrome.split("private func presentComposerForEditVerified",1)[1].split("let c =",1)[0])
        routes = (ROOT / "BearyChromePostRegistration.swift").read_text()
        self.assertIn("retireShareNavigationOrigin()\n        let (nav, tagEdgeDismiss)", routes)
        self.assertIn("retireShareNavigationOrigin()\n        let (nav, collectionsEdgeDismiss)", routes)
        # A native biometric prompt is not a host disappearance event, and
        # own adapted options/activity are not genuine navigation.
        self.assertNotIn("willResignActiveNotification", lease)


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
