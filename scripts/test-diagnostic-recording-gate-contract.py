#!/usr/bin/env python3
"""Production source wiring and synthetic concurrent lifecycle model (no real logs)."""
from pathlib import Path
from threading import Condition, Event, Thread

root = Path(__file__).resolve().parents[1] / "ios/App/App"
app = (root / "BearyAPIAppLog.swift").read_text()
diag = (root / "BearyChromeDiagnostics.swift").read_text()
metric = (root / "BearyMetricKitDiagnostics.swift").read_text()
ui = (root / "BearyDiagnosticsViewController.swift").read_text()
gate = app.split("final class BearyDiagnosticRecordingGate", 1)[1].split("enum BearyAppLog", 1)[0]
write = gate.split("func withWrite(", 1)[1].split("func setEnabled(", 1)[0]
setting = gate.split("func setEnabled(", 1)[1]
assert write.index("stateLock.lock()") < write.index("guard enabled, !pending, epoch == ticket") < write.index("activeWrites.enter()")
assert write.index("activeWrites.enter()") < write.index("stateLock.unlock()", write.index("activeWrites.enter()")) < write.index("defer { activeWrites.leave() }") < write.index("body()")
assert setting.index("guard !pending") < setting.index("pending = true") < setting.index("epoch &+= 1") < setting.index("activeWrites.notify(queue: settingQueue)")
assert setting.index("stateLock.unlock()", setting.index("epoch &+= 1")) < setting.index("activeWrites.notify") < setting.index("self.persist(value)") < setting.index("self.enabled = actual") < setting.index("self.pending = false") < setting.index("completion(actual)")
assert ".sync" not in gate and "activeWrites.wait" not in gate
event = app.split("static func event(", 1)[1].split("static func api(", 1)[0]
assert event.index("gate.capture()") < event.index("queue.async") < event.index("gate.withWrite(ticket)") < event.index("appendLine(") < event.index("trimIfNeeded()")
assert app.count("appendLine(") == 2
assert "event(\"api " in app
assert diag.index("shared.capture()") < diag.index("ensureWatchdogStarted(ticket: ticket)")
assert diag.index("shared.withWrite(ticket)") < diag.index("appendLine(")
assert diag.count("appendLine(") == 2
assert diag.count("!BearyDiagnosticRecordingGate.shared.isCurrent(ticket) || generation != watchdogGeneration") == 2
assert "watchdogStarted && watchdogTicket == ticket" in diag
assert "enqueueLine(ticket: ticket, stage: \"watchdog-main-silent\"" in diag
assert "enqueueLine(ticket: ticket, stage: \"watchdog-main-silent still-silent 2s\"" in diag
receive = metric.split("func didReceive(_ payloads: [MXDiagnosticPayload])", 1)[1].split("// MARK: 白名单", 1)[0]
assert receive.index("shared.capture()") < receive.index("queue.async") < receive.index("shared.withWrite(ticket)") < receive.index("Self.write(") < receive.index("Self.prune(")
switch = ui.split("private func recordSwitchChanged(", 1)[1].split("@objc private func closeTapped", 1)[0]
assert switch.index("sender.setOn(gate.committedEnabled") < switch.index("sender.isEnabled = false") < switch.index("gate.setEnabled(requested)")
assert "if actual != requested" in switch and "common.operation_failed_retry" in switch
assert "settingDidChange" in ui
assert "UserDefaults.standard.set(sender.isOn" not in ui

# Source proof is backed by native XCTest fixtures in BearyCoreTests; this
# model checks the concurrent state contract in environments without Swift.
class GateModel:
    def __init__(self, enabled=True):
        self.enabled = enabled
        self.pending = False
        self.epoch = 0
        self.active = 0
        self.cv = Condition()

    def capture(self):
        with self.cv:
            return self.epoch if self.enabled and not self.pending else None

    def write(self, ticket, action):
        with self.cv:
            if not self.enabled or self.pending or ticket != self.epoch:
                return False
            self.active += 1
        try:
            action()
        finally:
            with self.cv:
                self.active -= 1
                self.cv.notify_all()
        return True

    def begin(self, value, persist, committed):
        with self.cv:
            if self.pending:
                return False
            self.pending = True
            self.epoch += 1

        def finish():
            with self.cv:
                self.cv.wait_for(lambda: self.active == 0)
            actual = persist(value)
            with self.cv:
                self.enabled, self.pending = actual, False
            committed.set()
        Thread(target=finish).start()
        return True


g = GateModel()
old = g.capture()
admitted, release, stopped = Event(), Event(), Event()
fixture_records = []


def original_write():
    admitted.set()
    assert release.wait(2)
    fixture_records.append("already admitted")


worker = Thread(target=lambda: g.write(old, original_write))
worker.start()
assert admitted.wait(2)
assert g.begin(False, lambda desired: desired if fixture_records == ["already admitted"] else True, stopped)
assert g.pending and g.enabled and g.capture() is None and not stopped.is_set()
assert not g.begin(True, lambda desired: desired, Event())
assert not g.write(old, lambda: fixture_records.append("stale"))
release.set()
worker.join(2)
assert stopped.wait(2) and not g.enabled and not g.pending
assert fixture_records == ["already admitted"]
reopened = Event()
assert g.begin(True, lambda desired: desired, reopened)
assert reopened.wait(2)
fresh = g.capture()
assert fresh != old and not g.write(old, lambda: fixture_records.append("stale"))
# A failed operation must leave the drain; a failed setting retires its epoch.
try:
    g.write(fresh, lambda: (_ for _ in ()).throw(IOError("synthetic")))
except IOError:
    pass
failed = Event()
assert g.begin(False, lambda _: True, failed)
assert failed.wait(2) and g.enabled and g.capture() != fresh
assert not g.write(fresh, lambda: fixture_records.append("stale"))
assert g.write(g.capture(), lambda: fixture_records.append("fresh"))
assert fixture_records == ["already admitted", "fresh"]
print("diagnostic recording writer authority / drain source and synthetic concurrency contract passed")
