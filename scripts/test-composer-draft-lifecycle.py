"""Synthetic scheduler and source contracts. No UIKit or disk writes."""
import os
import re
import subprocess
import unittest
from pathlib import Path

APP = Path(__file__).resolve().parents[1] / "ios/App/App"
def source(name):
    if ref := os.environ.get("DRAFT_TEST_REF"):
        return subprocess.check_output(["git", "show", f"{ref}:ios/App/App/{name}.swift"],
                                       cwd=APP.parents[2]).decode()
    return (APP / (name + ".swift")).read_text(encoding="utf-8")

D, C, P, S, T, L = map(source, ("BearyComposerDraft", "BearyComposerViewController",
    "BearyComposerPublish", "SceneDelegate", "BearyComposerText", "BearyComposerLayout"))

def method(source, name):
    return source.split("func " + name + "(", 1)[1].split("\n    }", 1)[0]

schedule = method(D, "scheduleDraftSave")
flush = method(D, "flushDraftBeforeBackground")

def burst(step, wall_jump=0, stall=0):
    # Extract the actual intervals. Drive both scheduling rules on the same timeline.
    old = re.search(r"min\(([\d.]+), max\(([\d.]+), (\d+) - elapsed", schedule)
    if old:
        quiet, floor, cap = (round(float(n)*1000) for n in old.groups())
    else:
        cap = int(re.search(r"limit = now \+ \.seconds\((\d+)\)", D)[1])*1000
        quiet = int(re.search(r"now \+ \.milliseconds\((\d+)\)", D)[1])
        assert "min(limit," in D and "deadline == limit" in D
    first = due = None
    fires = []
    for t in range(0, 12001, step):
        if 4950 <= t < 4950 + stall:
            continue
        wall = t + (wall_jump if t > 2000 else 0)
        if due is not None and due <= t:
            fires.append(max(due, 4950 + stall if 4950 <= due < 4950 + stall else due))
            first = None
        if first is None:
            first = wall if old else t
        due = t + min(quiet, max(floor, cap - (wall - first))) if old else min(first + cap, t + quiet)
    return fires

class DraftLifecycle(unittest.TestCase):
    maxDiff = 300
    def test_rapid_committed_input(self):
        for step in [15, 16, 17, 18, 19, 20, 40, 80, 500]:
            for jump in [0, -3600000, 3600000]:
                with self.subTest(step=step, jump=jump):
                    fires = burst(step, jump)
                    print("interval", step, "wall delta", jump, "deadlines", fires[:3], "total", len(fires))
                    self.assertEqual(len(fires), 24 if step == 500 else 2)
                    self.assertEqual(fires[0], 400 if step == 500 else 5000)
        self.assertEqual(burst(20, stall=2100)[0], 7050)

    def test_late_composer_reply(self):
        for name in ["flushDraftBeforeBackground", "flushEditCheckpointBeforeBackground"]:
            if "func "+name+"(" not in D:
                continue
            body = method(D, name)
            # On A expiry, A is ended. Set current task to B and release A.
            late = body.split("saveEditCheckpointNow {" if name.startswith("flushEdit") else "saveDraftNow {")[-1]
            ended = ["A"]
            if "endBackgroundTask(self.backgroundDraftTask)" in late:
                ended.append("B")
            with self.subTest(entry=name):
                self.assertEqual(ended, ["A"])
        self.assertTrue("draftFlight === flight" in D)
        self.assertIn("flight.revision == draftRevision", D)
        self.assertIn("guard !finished", D)
        self.assertIn("task = .invalid", D)

    def test_scene_expiry_and_double_callback(self):
        scene = method(S, "flushComposerDraftForBackground")
        # Two outstanding callbacks for A. Expire A, start B, deliver A twice.
        count = 1
        if "noteComposerDraftFlushFinished" in scene:
            for _ in range(2):
                count = max(0, count-1)
        self.assertEqual(count, 1)
        self.assertNotIn("composerDraftFlushOutstanding", S)
        self.assertIn("observedScene === scene", scene)
        self.assertIn("window?.windowScene === scene", scene)
        self.assertEqual(S.count("flushComposerDraftForBackground(scene)"), 2)
        self.assertIn("flushPendingDraftSaveForBackground()", scene)
        self.assertIn("flushDraftBeforeBackground()", method(D,"flushPendingDraftSaveForBackground"))

    def test_notification_and_exit_routes(self):
        for signal in ["willResignActiveNotification", "didEnterBackgroundNotification"]:
            self.assertTrue("#selector(flushDraftBeforeBackground), name: UIApplication."+signal in C)
        self.assertIn("flushDraftBeforeBackground()", method(D, "flushDraftBeforeLanguageChange"))
        self.assertIn("setDraftExitSaving(true)", method(D, "saveDraftVersionedForExit"))
        self.assertIn("!isDraftExitSaving", flush)
        self.assertIn("flight.protect()", flush)
        self.assertIn("!flight.finished || flight.succeeded", flush)
        self.assertIn("saveDraftNow(background: true)", flush)
        self.assertIn("saveEditCheckpointNow(background: background)", method(D, "saveDraftNow"))
        self.assertTrue("draftFlight = nil" in method(D, "beginDraftDocumentReplacement"))
        self.assertTrue("draftFlight = nil" in method(C, "retireClearedEditDocument"))
        self.assertTrue("draftFlight = nil" in method(D, "clearDraftAndFiles"))

    def test_exact_writer_and_ui(self):
        draft, edit = method(D, "saveDraftNow"), method(P, "saveEditCheckpointNow")
        self.assertEqual(edit.count("completion: finish"), 2)
        self.assertIn("guard flight.finish(ok)", edit)
        self.assertEqual(draft.count("beginDraftSaveFlight("), 2)
        self.assertIn("previous.revision == draftRevision, !previous.succeeded", draft)
        self.assertIn("let deletingId = retryDeletionId ?? draftIdValue", draft)
        self.assertLess(draft.index("flight.finish(deleted)"), draft.index("if deleted {"))
        self.assertLess(draft.index("flight.finish(savedCurrentDraft)"), draft.index("self.proveHandoffDraft"))
        self.assertEqual(draft.count("self.acceptsDraftFlight(flight)"), 4)
        for token in ("self.request == attempt", "self.expired = true", "succeeded = ok && !expired",
                      "flight.finished", "flight.revision.scope.editing", "!flight.failurePresented",
                      "owner: BearyBookmarkStore.currentOwner()", "version: editorEditVersion",
                      "change: draftChangeSerial", "document: draftDocumentIdentity.generation"):
            self.assertTrue(token in D, token)
        self.assertNotIn("Date()", schedule)
        self.assertIn("!self.hasMarkedText", schedule)
        self.assertIn("self.draftTimer === timer", schedule)
        self.assertTrue("guard !finished, !expired, task == .invalid" in D)
        self.assertTrue("task = .invalid\n            if id != .invalid" in D)
        self.assertTrue("endBackgroundTask" not in S[S.index("private func findPresentedComposer"):
                                                     S.index("func sceneWillEnterForeground")])

    def test_marked_and_writer_boundaries(self):
        self.assertIn("headlineField.markedTextRange", T)
        for src, name in [(T,"textViewDidChange"), (L,"headlineDidChange")]:
            body = method(src, name)
            self.assertLess(body.index("editorEditVersion += 1"), body.index("scheduleDraftSave()"))
        self.assertIn("!hasMarkedText", schedule)
        self.assertIn("!hasMarkedText", flush)
        draft, edit = method(D,"saveDraftNow"), method(P,"saveEditCheckpointNow")
        self.assertLess(draft.index("guard !hasMarkedText"), draft.index("if draftClientReq == nil"))
        self.assertLess(edit.index("guard !hasMarkedText"), edit.index("isEditDirtyVsOriginal()"))
        self.assertEqual(draft.count("BearyDraftStore.ioQueue.async"), 1)
        self.assertEqual(edit.count("BearyDraftStore.ioQueue.async"), 1)
        self.assertIn("hadPreviousSavedVersion: foundCurrentDraft", draft)
        self.assertIn("hadPreviousSavedVersion: !deleted", draft)
        self.assertIn("performAdmittedAsyncMutation(ticket: ticket)", edit)
        self.assertIn("saveDraftNow { [weak self] result", method(P, "performCloseSave"))
        self.assertIn("draftTimer?.invalidate()", method(D, "setDraftExitSaving"))

class Events(unittest.TestCase):
    """Small deterministic model. Guard tokens and routes are checked against Swift above.
    Each queue callback retains exactly one ticket, never the editor or the latest task.
    """
    def test_interleavings(self):
        if "class DraftFlight {" not in D:
            self.skipTest("legacy shared task is covered by the red replay")
        end = []
        next_id = iter(range(1, 10000))

        class Ticket:
            def __init__(self, revision):
                self.revision = revision
                self.task = self.done = None
                self.expired = False

            def protect(self, valid=True):
                if not self.task and self.done is None and not self.expired and valid:
                    self.task = next(next_id)

            def retire(self, ok=None):
                if self.done is not None or (ok is None and self.expired):
                    return
                if ok is None:
                    self.expired = True
                else:
                    self.done = ok and not self.expired
                if self.task:
                    end.append(self.task)
                    self.task = None

        class Editor:
            def __init__(self, mode):
                self.revision = [mode, 1, 1, 1, 1]  # mode, doc, session, version, serial
                self.current = None
                self.valid = True
                self.writes = []

            def accepts(self, ticket):
                return (self.valid and ticket is self.current and not ticket.expired and
                        ticket.revision == tuple(self.revision))

            def flush(self, marked=False, valid=True, exiting=False):
                if not self.valid:
                    return
                if self.current:
                    self.current.protect(valid)
                if marked or exiting:
                    return
                if self.current and self.accepts(self.current) and self.current.done is not False:
                    return
                self.current = Ticket(tuple(self.revision))
                self.writes.append(self.current)
                self.current.protect(valid)

        for mode in ["draft", "checkpoint"]:
            for mutate in [None, 1, 2, 3, 4]:
                for old_ok in (True, False):
                    a, other = Editor(mode), Editor(mode)
                    a.flush()
                    old = a.current
                    old_id = old.task
                    a.flush(marked=True)
                    a.flush(exiting=True)
                    self.assertEqual(len(a.writes), 1)
                    if mutate is None:
                        old.retire()
                    else:
                        a.revision[mutate] += 1
                        self.assertFalse(a.accepts(old))
                    a.flush()
                    b = a.current
                    self.assertIsNot(b, old)
                    other.flush()
                    other_id, b_id = other.current.task, b.task
                    for result in [old_ok, None, not old_ok]:
                        old.retire(result)
                        self.assertFalse(a.accepts(old))
                        self.assertEqual((b.task, other.current.task), (b_id, other_id))
                    self.assertEqual(end.count(old_id), 1)
                    a.flush()
                    self.assertEqual(len(a.writes), 2)
                    b.retire(False)
                    a.flush(valid=False)
                    retry = a.current
                    self.assertIsNone(retry.task)
                    a.flush()
                    self.assertIs(a.current, retry)
                    retry.retire(True)
                    a.flush()
                    self.assertEqual(len(a.writes), 3)
                    a.valid = False
                    self.assertFalse(a.accepts(retry))
                    detached = other.current
                    del other
                    detached.retire(True)
                    detached.retire()
                    self.assertEqual(end.count(other_id), 1)
        self.assertEqual(len(end), len(set(end)))
        print("20 lifecycle permutations, exactly-once ends", len(end))

    def test_ime_deferral(self):
        if "class DraftSaveTimer {" not in D:
            self.skipTest("legacy scheduler")
        quiet = int(re.search(r"now \+ \.milliseconds\((\d+)\)", D)[1])
        cap = int(re.search(r"limit = now \+ \.seconds\((\d+)\)", D)[1])*1000
        for mode, writer in (("draft", method(D, "saveDraftNow")),
                             ("checkpoint", method(P, "saveEditCheckpointNow"))):
            at_schedule = "!hasMarkedText" in schedule.split("timer.arm")[0]
            at_fire = "!self.hasMarkedText" in schedule.split("timer.arm")[1]
            at_flush = "!hasMarkedText" in flush.split("saveDraftNow")[0]
            at_writer = "guard !hasMarkedText" in writer
            for field in ("body", "headline"):
                field_guard = ("headlineField" if field == "headline" else "textView") + ".markedTextRange != nil"
                guarded = field_guard in T.split("var hasMarkedText:", 1)[1].split("\n    }", 1)[0]
                for before in (False, True):
                    for committed in (False, True):
                        limit = cap if before else None
                        due = quiet if before else None
                        writes = []
                        # While marked, changes, resign and background cannot save or clear.
                        for t in range(100, 9100, 15):
                            if not (guarded and at_schedule):
                                limit = limit or t + cap
                                due = min(t + quiet, limit)
                            if due is not None and t >= due:
                                if not (guarded and at_fire):
                                    writes.append((t, mode, field, "marked timer"))
                                due = None
                            if t in (1000, 7000) and not (guarded and at_flush and at_writer):
                                writes.append((t, mode, field, "marked flush"))
                        self.assertIsNone(due)
                        self.assertEqual(writes, [])
                        # Replay an actual unmarked change event (including cancellation).
                        now = 9100
                        due = min(limit or now + cap, now + quiet)
                        writes.append((max(due, now), mode, field, "new" if committed else "original"))
                        self.assertEqual(writes[0][0], 9100 if before else 9500)
                        self.assertEqual(len(writes), 1)

    def test_delete_retry_target(self):
        draft = method(D, "saveDraftNow")
        self.assertTrue("previous.revision == draftRevision, !previous.succeeded" in draft)
        self.assertTrue("deletionId: deletingId" in draft)
        uses_old_id = "let deletingId = retryDeletionId ?? draftIdValue" in draft
        for same, success, expected in [(True, False, "old"), (False, False, "new"), (True, True, "new")]:
            target = "old" if uses_old_id and same and not success else "new"
            self.assertEqual(target, expected)

if __name__ == "__main__":
    unittest.main(verbosity=2)
