#!/usr/bin/env python3
"""Static production source checks + synthetic OS/expiry interleavings.
No UNUserNotificationCenter, user data, scheduled notification, or native task.
"""
from pathlib import Path
import unittest

APP = Path(__file__).resolve().parents[1] / "ios/App/App"
BG = (APP / "BearyBackgroundRefresh.swift").read_text()
SRC = (APP / "BearyLocalNotifications.swift").read_text()
RUN = BG.split("private static func runOnce", 1)[1]
REFRESH = SRC.split("func refreshAll(", 1)[1].split("/// 已删功能", 1)[0]
COMMIT = SRC.split("private func commitDesired(", 1)[1].split("// MARK: - 点按路由", 1)[0]
REMOVE = SRC.split("private func removeAllLocalPending(", 1)[1].split("/// 注销清本地通知", 1)[0]
REBUILD = SRC.split("private func rebuild(", 1)[1].split("/// 游客桶日文件直读", 1)[0]

class Attempt:
    """Single receipt snapshot and BG completion model, not a native runtime."""
    def __init__(self, desired, initial=()):
        self.desired, self.actual = set(desired), set(initial)
        self.inflight, self.errors = set(), []
        self.current, self.finished = True, False
        self.result, self.telemetry = [], None
    def submit(self, request):
        if self.current and not self.finished:
            self.inflight.add(request)
    def callback(self, request, success):
        self.inflight.discard(request)
        if success:
            self.actual.add(request)
        else:
            self.errors.append(request)
    def finish(self, result):
        if self.finished:
            return
        self.finished = True
        self.result.append(result == "success" and self.current)
        if result != "abandoned" and self.current:
            self.telemetry = self.result[-1]
    def verify(self):
        if self.inflight:
            return
        if not self.current:
            self.finish("abandoned")
        else:
            self.finish("success" if not self.errors and self.actual == self.desired else "failed")
    def cancel(self):
        self.current = False
        self.finish("abandoned")

class Contract(unittest.TestCase):
    def test_actual_call_chain_and_owner_fence(self):
        self.assertIn("refreshAll(force: true, isCancelled: isCancelled, completion: completion)", RUN)
        self.assertNotIn("recordLastRun", RUN)
        self.assertNotIn("completion(true)", RUN)
        for token in ("isCurrentGeneration(attempt.generation)", "currentAuthEpoch == attempt.auth",
                      "currentSessionGeneration == attempt.session", "currentClearEpoch == attempt.clear",
                      "!attempt.isCancelled()"):
            self.assertIn(token, SRC)
        self.assertIn("guard gen == generation", SRC.split("private func setLatestAccountId", 1)[1])
        self.assertIn("Thread.isMainThread", REFRESH)
        self.assertIn("hasCachedSession", REFRESH)
        self.assertIn("completion?(.abandoned)", REFRESH)
        self.assertIn("self.isCurrent(attempt) ? result : .abandoned", SRC)

    def test_authorized_and_denied_real_pending_receipt(self):
        for token in ("adds.enter()", "adds.leave()", "adds.notify", "getPendingNotificationRequests { actual",
                      "Set(managed.map(\\.identifier)) == desiredIds", "Self.isSameReminder",
                      "error == nil && matches", "guard current() else { break }"):
            self.assertIn(token, COMMIT)
        self.assertLess(COMMIT.index("adds.notify"), COMMIT.index("getPendingNotificationRequests { actual"))
        self.assertIn("getPendingNotificationRequests { remaining", REMOVE)
        self.assertIn("!remaining.contains", REMOVE)
        self.assertIn("cleared ? .succeeded : .failed", REMOVE)
        self.assertIn("disabledCleanup.notify", REBUILD)
        self.assertIn("self.complete(attempt, result: .failed)", REBUILD)
        self.assertEqual(BG.count("refreshTask.setTaskCompleted("), 1)
        self.assertIn("guard !finished else", BG)
        self.assertIn("!cancelled && result != .abandoned", BG)

    def test_delayed_and_failed_os_add(self):
        a = Attempt(["one", "two"])
        a.submit("one"); a.submit("two")
        a.callback("two", True); a.verify()
        self.assertEqual(a.result, [])
        a.callback("one", True); a.verify()
        self.assertEqual(a.result, [True])
        self.assertTrue(a.telemetry)
        b = Attempt(["one", "two"])
        b.submit("one"); b.submit("two")
        b.callback("one", True); b.callback("two", False); b.verify()
        self.assertEqual(b.result, [False]); self.assertFalse(b.telemetry)

    def test_os_silent_drop_wrong_owner_and_no_permission(self):
        a = Attempt(["account2:one"], ["account1:one"])
        a.verify(); self.assertEqual(a.result, [False])
        b = Attempt([], ["stale"])
        b.verify(); self.assertEqual(b.result, [False])
        c = Attempt([], [])
        c.verify(); self.assertEqual(c.result, [True])
        d = Attempt(["one"])
        d.submit("one"); d.callback("one", True)
        d.actual.clear() # OS does not retain the scheduled request.
        d.verify(); self.assertEqual(d.result, [False])

    def test_expiry_switch_clear_and_late_callbacks(self):
        for reason in ("watchdog", "system-expiry", "owner", "clear", "new-generation"):
            a = Attempt(["one", "two"])
            a.submit("one")
            a.cancel()
            a.submit("two")
            self.assertNotIn("two", a.inflight)
            a.callback("one", True)
            a.verify(); a.finish("success")
            self.assertEqual(a.result, [False], reason)
            self.assertIsNone(a.telemetry)
            # Already handed to OS is not promised to be withdrawn.
            self.assertIn("one", a.actual)
        b = Attempt([], [])
        b.verify(); b.cancel(); b.verify()
        self.assertEqual(b.result, [True])
        self.assertTrue(b.telemetry)

if __name__ == "__main__":
    unittest.main()
