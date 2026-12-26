#!/usr/bin/env python3
"""Static Handoff identity wiring and synthetic intent model; no real NSUserActivity/store."""
from pathlib import Path
import unittest
from dataclasses import dataclass, replace

ROOT = Path(__file__).resolve().parents[1] / "ios/App/App"
SCENE = (ROOT / "SceneDelegate.swift").read_text()
NAV = (ROOT / "BearyNavigator.swift").read_text()
CHROME = (ROOT / "BearyChromeTopBar.swift").read_text()
ENTRY = (ROOT / "BearyChromeEntry.swift").read_text()
VC = (ROOT / "BearyComposerViewController.swift").read_text()
DRAFT = (ROOT / "BearyComposerDraft.swift").read_text()
FIFO = (ROOT / "BearyDailyReminderProjection.swift").read_text()
STORE = (ROOT / "BearyDraftStore.swift").read_text()
SESSION = (ROOT / "SessionManager.swift").read_text()

@dataclass(frozen=True)
class Scope:
    account: int = 10
    session: int = 1
    auth: int = 2
    purge: int = 0
    clear: int = 0

def resolve(requested, rows, captured, actual, before, after):
    found = [row for row in rows if row["id"] == requested]
    if captured != actual or before != after or len(found) != 1:
        return None
    row = found[0]
    if row.get("deviceOnly") or row.get("published"): return None
    return row

class Contract(unittest.TestCase):
    def test_cold_and_warm_activity_same_private_parser(self):
        cold = SCENE.split("connectionOptions.userActivities",1)[1].split("connectionOptions.shortcutItem",1)[0]
        warm = SCENE.split("func scene(_ scene: UIScene, continue userActivity",1)[1].split("func sceneDidEnterBackground",1)[0]
        helper = SCENE.split("private func handleUserActivity(",1)[1].split("func scene(_ scene: UIScene, continue",1)[0]
        self.assertIn("handleUserActivity(activity, chrome: chrome)", cold)
        self.assertIn("handleUserActivity(userActivity, chrome: chrome)", warm)
        self.assertIn("BearyHandoffDraftTarget.draftId", helper)
        self.assertNotIn('URL(string: "beary://editor")', helper)
        self.assertIn("case handoffDraft(BearyHandoffDraftTarget)", NAV)
        parser = NAV.split("static func parse(url:",1)[1].split("var webURL",1)[0]
        self.assertNotIn("handoffDraft(", parser)

    def test_exact_local_id_and_current_owner_no_fallback(self):
        open_fn = CHROME.split("func openHandoffDraft(",1)[1].split("// D12",1)[0]
        self.assertIn("completeExportDrafts(forAccount: target.accountId, requireOwnedFile: true)", open_fn)
        self.assertIn("filter { $0.draftId == target.draftId }", open_fn)
        self.assertIn("matches?.count == 1", open_fn)
        self.assertIn("target.isRevisionCurrent", open_fn)
        self.assertIn("target.isCurrent", open_fn)
        self.assertIn("version == BearyDraftStore.currentCommittedVersion()", open_fn)
        self.assertIn("!exact.deviceOnly", open_fn)
        self.assertIn("exact.committedReceipt == nil", open_fn)
        self.assertIn("remaining > 0", open_fn)
        self.assertIn('NSLocalizedString("draftbox.load_failed_title"', open_fn)
        a = {"id":"a","body":"synthetic A"}; b = {"id":"b","body":"synthetic B"}
        owner = Scope()
        self.assertEqual(resolve("b",[a,b],owner,owner,2,2),b)
        self.assertIsNone(resolve("b",[a],owner,owner,2,2))
        self.assertIsNone(resolve("b",[b,b],owner,owner,2,2))
        self.assertIsNone(resolve("b",[b],owner,owner,2,3))
        for fields in ("account","session","auth","purge","clear"):
            self.assertIsNone(resolve("b",[b],owner,replace(owner,**{fields:99}),2,2))

    def test_locked_and_modal_fifo_and_cold_owner(self):
        self.assertIn("pendingDeepLinkRoutes.append(route, owner: target.routeOwner)", CHROME)
        self.assertIn("case .handoffDraft = next, isComposerPresented()", CHROME)
        self.assertIn("pendingUnresolvedHandoff = (draftId, scope)", CHROME)
        self.assertIn("resolveHandoffOwner(draftId: unresolved.id", CHROME)
        self.assertIn("scope.admits(currentToken: session.currentSessionToken()", CHROME)
        self.assertIn("hasCurrentConfirmedMeCredential", CHROME)
        self.assertIn("auth == authEpoch + 1 && session == generation + 1", NAV)
        self.assertIn("token == currentToken, clear == clearEpoch", NAV)
        self.assertIn("session.handoffLocalOwner()", NAV)
        self.assertIn("restoredLocalProfileBinding?.token == token", SESSION)
        self.assertIn("items.append(.ready(route, owner, nil))", FIFO)
        self.assertIn("case .ready(_, let captured, _): return captured.map", FIFO)

    def test_exact_initial_composer_does_not_restore_latest(self):
        self.assertIn("handoffVersion == BearyDraftStore.currentCommittedVersion()", ENTRY)
        self.assertIn("c.initialHandoffDraft = (openingDraft, handoffTarget, handoffVersion)", ENTRY)
        self.assertEqual(ENTRY.count("if handoffTarget == nil, let draft = openingDraft"),2)
        section = VC.split("} else if let handed = initialHandoffDraft {",1)[1].split("updateCountLabel()",1)[0]
        self.assertIn("handed.version == BearyDraftStore.currentCommittedVersion()", section)
        self.assertIn("loadDraftFromBox(handed.draft)", section)
        self.assertIn("initialHandoffRejected = true", section)
        self.assertIn("} else {\n            restoreDraft()", section)

    def test_donor_only_real_id_and_revocation(self):
        self.assertIn("if savedCurrentDraft { self.proveHandoffDraft(draft", DRAFT)
        self.assertIn("if let draft { proveHandoffDraft(draft, accountId: accountId) }", DRAFT)
        proof = VC.split("func proveHandoffDraft(",1)[1].split("override func viewDidAppear",1)[0]
        self.assertIn("completeExportDrafts(forAccount: target.accountId, requireOwnedFile: true)", proof)
        self.assertIn("matches?.count == 1", proof)
        self.assertIn("!draft.deviceOnly", proof)
        self.assertIn("self.draftDocumentIdentity.matches(document)", proof)
        self.assertIn('activity.userInfo = ["draftId": proof.target.draftId]', VC)
        self.assertNotIn('activity.userInfo = ["draftId": currentDraftId]', VC)
        self.assertIn("if oldValue != currentDraftId { invalidateHandoffDonation(clearProof: true) }", VC)
        self.assertIn("handleHandoffClear", VC)
        self.assertIn("proof.version == BearyDraftStore.currentCommittedVersion()", VC)
        self.assertIn("before == version", proof)
        self.assertIn("version == BearyDraftStore.currentCommittedVersion()", proof)
        self.assertIn("expectedDraft.quoteReferenceOnly", proof)
        self.assertIn("requiredFingerprint == fingerprint", proof)
        self.assertIn("handleHandoffCommittedWrite", VC)
        self.assertIn("previous.version != BearyDraftStore.currentCommittedVersion()", VC)
        self.assertIn("post(name: committedWriteNotification", STORE)
        self.assertIn("if requireOwnedFile && url != current", STORE)
        self.assertIn("invalidateHandoffDonation(clearProof: true)\n        draftDocumentIdentity.replace()", DRAFT)

    def test_shared_editor_clear_ticket_and_scene_authority(self):
        self.assertIn("let localClearTicket = BearyLocalClearDurableState.captureLocalMutation()", NAV)
        self.assertIn("BearyLocalClearDurableState.acceptsLocalMutation(localClearTicket)", NAV)
        self.assertIn("handoffOrigin = BearyHandoffDraftTarget.current(draftId:", VC)
        self.assertIn("guard editDocumentClearIsCurrent, let origin = handoffOrigin, origin.isCurrent", VC)
        self.assertIn("self.editDocumentClearIsCurrent, self.handoffOrigin?.isCurrent == true", VC)
        self.assertIn("BearyLocalClearDurableState.didBeginNotification, BearyAPI.authEpochDidChange", VC)
        self.assertIn("retireClearedEditDocument()", VC)
        self.assertIn("if draft == nil { autoFillWeatherIfNeeded() }", DRAFT)
        self.assertIn("if videoPreviewPlayer?.presentingViewController == nil { invalidateVideoPreview() }", VC)
        self.assertIn("guard observedScene === scene, ownsHandoffRoute", SCENE)
        self.assertGreaterEqual(CHROME.count("ownsHandoffRoute == true"), 4)
        self.assertIn("!isDraftExitSaving", VC)
        self.assertIn("guard validateInitialHandoffPresentation()", VC)
        self.assertIn("proof.version != BearyDraftStore.currentCommittedVersion()", VC)
        self.assertIn("view.isHidden = true", VC)
        self.assertIn("guard !initialHandoffRejected", DRAFT)

    def test_parked_split_pane_revocation_and_no_io_restore(self):
        self.assertIn("splitComposerVC?.setHandoffPaneParked(true)", ENTRY)
        self.assertEqual(ENTRY.count("splitComposerVC?.setHandoffPaneParked(false)"), 2)
        self.assertIn("(vc as? BearyComposerViewController)?.setHandoffPaneParked(true)", ENTRY)
        self.assertIn("(vc as? BearyComposerViewController)?.setHandoffPaneParked(false)", ENTRY)
        parked = VC.split("func setHandoffPaneParked", 1)[1].split("private var isHandoffActuallyVisible", 1)[0]
        self.assertIn("invalidateHandoffDonation(clearProof: false)", parked)
        self.assertIn("refreshHandoffDonation()", parked)
        self.assertNotIn("requestHandoffProof", parked)
        visible = VC.split("private var isHandoffActuallyVisible", 1)[1].split("func satisfiesHandoffTarget", 1)[0]
        self.assertIn("node.isHidden || node.alpha <= 0", visible)
        self.assertIn("ancestor = node.superview", visible)

    def test_already_open_id_requires_current_exact_certificate(self):
        route = CHROME.split("private func openRouteWhenReady", 1)[1].split("// 冷启动锁", 1)[0]
        self.assertIn("current.satisfiesHandoffTarget(target)", route)
        self.assertNotIn("current.currentDraftId == target.draftId", route)
        self.assertIn("enqueuePendingDeepLink(route)", route)
        proof = VC.split("func satisfiesHandoffTarget", 1)[1].split("private func refreshHandoffDonation", 1)[0]
        for token in ("isHandoffActuallyVisible", "editDocumentClearIsCurrent", "handoffOrigin?.isCurrent", "proof.target == target", "draftDocumentIdentity.matches(proof.document)", "proof.version == BearyDraftStore.currentCommittedVersion()"):
            self.assertIn(token, proof)
        self.assertNotIn("requestHandoffProof", proof)

    def test_credential_resolution_and_certificate_model(self):
        def admits(token, auth, generation, clear, confirmed):
            return token == "synthetic" and clear == 3 and ((auth,generation)==(1,2)
                    or (auth,generation)==(2,3) and confirmed)
        self.assertTrue(admits("synthetic",2,3,3,True))
        self.assertFalse(admits("synthetic",2,3,3,False))
        self.assertFalse(admits("different",2,3,3,True))
        self.assertFalse(admits("synthetic",3,4,3,True))
        self.assertFalse(admits("synthetic",2,3,4,True))
        def certificate(document, version, digest, incoming):
            return (document,version,digest)==incoming
        self.assertTrue(certificate(2,5,"original",(2,5,"original")))
        for newer in [(3,5,"original"),(2,6,"original"),(2,5,"replacement")]:
            self.assertFalse(certificate(2,5,"original",newer))

if __name__ == "__main__": unittest.main()
