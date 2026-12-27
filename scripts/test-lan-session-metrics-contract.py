from pathlib import Path
root = Path(__file__).resolve().parents[1] / "ios/App/App"
connection = (root / "BearyLANConnection.swift").read_text()
metrics = (root / "BearyLANMetrics.swift").read_text()
incoming = (root / "BearyLANSyncIncoming.swift").read_text()
outgoing = (root / "BearyLANSyncOutgoing.swift").read_text()
# One exact connection owns start, end, sample, and counters.
assert "private let metrics = BearyLANMetrics()" in connection
assert "private var bytesSent" not in connection and "private var bytesReceived" not in connection
assert "metrics.noteBytesSent(data.count)" in connection and "self.metrics.noteBytesReceived(data.count)" in connection
assert "self.metrics.takeThroughputSample()" in connection
assert "guard !closed, !failedFired, !metricsTerminalClaimed else { return }" in connection
assert "metrics.noteSessionStarted(direction: direction" in connection
assert "claimMetricsTerminalLocked(reason: metricsReason)" in connection
assert 'claimMetricsTerminalLocked(reason: "peer disconnected")' in connection
assert "metrics.noteSessionEnded(reason: reason)" in connection
fail = connection.split("private func failConnection(", 1)[1].split("private func failAllPending(", 1)[0]
assert fail.index("claimMetricsTerminalLocked(") < fail.index("lock.unlock()") < fail.index("failAllPending(")
close = connection.split("func close(metricsReason:", 1)[1]
assert close.index("closed = true") < close.index("claimMetricsTerminalLocked(") < close.index("stopSampler()")
assert "guard !self.metricsTerminalClaimed," in connection
assert "guard !metricsTerminalClaimed, sampler == nil else" in connection
assert "onThroughputSample" not in connection
assert metrics.count("guard !terminal else") >= 4

assert "connection.noteAdoptedSession(" in incoming and "connection.noteAdoptedSession(" in outgoing
assert "metrics.noteSessionStarted(" not in incoming + outgoing
assert "metrics.noteSessionEnded(" not in incoming + outgoing
assert "connection?.close(metricsReason: reason)" in outgoing
assert "guard !terminal, session == nil" in metrics and "guard !terminal else" in metrics
assert "session.baseline.sent" in metrics and "session.baseline.received" in metrics
# Preserve log-only interface; no new external action or sensitive field.
assert "session started direction=" in metrics and "session ended peer=" in metrics
assert "URLSession" not in metrics and "UserDefaults" not in metrics
print("LAN session exact connection ledger/source contract passed")
