#!/usr/bin/env python3
from pathlib import Path
s = (Path(__file__).resolve().parents[1] / 'ios/App/App/BearyTimelineDrawerViewController.swift').read_text()
pan = s.split('private func handleClosePan',1)[1].split('default:',1)[0]
ended, cancel = pan.split('case .cancelled, .failed:',1)
assert 'case .ended:' in ended and 'finishInteractiveClose(velocity:' in ended
assert 'cancelInteractiveClose()' in cancel and 'finishInteractiveClose' not in cancel
restore = s.split('func cancelInteractiveClose()',1)[1].split('func beginInteractiveClose()',1)[0]
assert 'open(animated: true)' in restore
assert 'hapticOnSettle: true' not in restore
begin = s.split('func beginInteractiveClose()',1)[1].split('private func interruptSettleForGrab()',1)[0]
assert 'setCoverMotionSuspended(true)' in begin
ungrab = s.split('private func interruptSettleForGrab()',1)[1].split('func updateInteractiveClose(',1)[0]
assert 'settleAnimator = nil' in ungrab
already_open = s.split('func open(animated:',1)[1].split('let wasOpen = isOpen',1)[0]
assert 'if isOpen && progress >= BearyTimelineDrawerMetrics.progressOpen' in already_open
assert 'if settleAnimator == nil, !view.isHidden' in already_open
assert already_open.index('setCoverMotionSuspended(false)') < already_open.index('\n            return\n')
assert 'BearyHaptics' not in already_open

print('drawer interrupted close source contract passed')
