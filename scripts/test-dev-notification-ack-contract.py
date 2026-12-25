#!/usr/bin/env python3
"""Developer-only notification test must wait for system scheduling acknowledgement."""
from pathlib import Path
root=Path(__file__).resolve().parents[1]/"ios/App/App"
notifications=(root/"BearyLocalNotifications.swift").read_text()
developer=(root/"BearyDeveloperModeViewController.swift").read_text()
fire=notifications.split("func testFire(",1)[1].split("// MARK: - 刷新",1)[0]
assert "completion: @escaping (Bool) -> Void" in fire
assert fire.count("completion(error == nil)")==1
assert fire.index("center.add(request) { error in") < fire.index("completion(error == nil)")
assert "UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)" in fire
assert "beary.local.test-" in fire
controller=developer.split("private func fireNotificationTest(",1)[1].split("// MARK: - 难触发状态",1)[0]
assert controller.index("isAuthorized(settings)") < controller.index("testFire(kind: kind) {")
assert controller.index("testFire(kind: kind) {") < controller.index('NSLocalizedString("devmode.test_notification_sent"')
assert "let message = accepted" in controller and ": BearyRepeatedCopy.operationFailedRetry" in controller
assert "self.viewIfLoaded?.window != nil" in controller
print("notification test acknowledgement source contract passed")
