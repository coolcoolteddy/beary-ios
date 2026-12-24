#!/usr/bin/env python3
"""Synthetic source wiring only; no UIKit icon mutation or user data."""
from pathlib import Path
base = Path(__file__).resolve().parents[1] / 'ios/App'
source = (base / 'App/BearySettingsViewControllerGeneral.swift').read_text()
gate = (base / 'App/BearySettingsIconChange.swift').read_text()
controller = (base / 'App/BearySettingsViewController.swift').read_text()
project = (base / 'App.xcodeproj/project.pbxproj').read_text()
restore = source.split('private func performRestoreDefaults()',1)[1].split('private func requestSettingsIcon',1)[0]
manual = source.split('func appIconItemTapped(',1)[1].split('private func refreshAppIconSelection',1)[0]
assert 'guard !BearySettingsIconChange.shared.isPending' in restore and 'guard !BearySettingsIconChange.shared.isPending' in manual
assert restore.index('requestSettingsIcon(target)') < restore.index('outcome == .failed') < restore.index('settings.restore_defaults.done')
assert 'common.operation_failed_retry' in restore and 'common.operation_failed_retry' in manual
assert 'requestSettingsIcon(targetName)' in manual
assert source.count('app.setAlternateIconName(name, completionHandler: reply)') == 1
assert 'error == nil && current() == target' in gate
assert 'if outcome == .changed { BearyChristmasHat.noteManualIconSelection() }' in source
assert gate.index('DispatchQueue.main.async {') < gate.index('error == nil && current() == target')
assert 'guard self.active == token else { return }' in gate
assert 'import UIKit' not in gate and 'UIApplication' not in gate
assert project.count('BearySettingsIconChange.swift in Sources') == 4
assert 'E21B00000000000000000002 /* BearySettingsIconChange.swift in Sources */,' in project
assert 'E21B00000000000000000003 /* BearySettingsIconChange.swift in Sources */,' in project
assert 'handleSettingsIconReceipt(_:)' in controller
assert 'window.windowScene === scene' in restore
assert 'view.window?.windowScene === scene' in manual
assert 'notification.object as? UIWindowScene' in source
assert 'viewIfLoaded?.window?.windowScene === scene' in source
assert 'BearyBroadcast.post(name: BearySettingsIconChange.didFinishNotification, object: scene)' in source
assert 'current != renderedAppIconName' in source
assert 'refreshAppIconProjection()' in source.split('func refreshPersonalizeRowDetails()', 1)[1].split('func imageLayoutRowDetailText()', 1)[0]
assert 'refreshPersonalizeRowDetails()' in controller.split('override func viewWillAppear(', 1)[1].split('override func viewDidAppear(', 1)[0]
print('settings icon receipt source contract passed')
