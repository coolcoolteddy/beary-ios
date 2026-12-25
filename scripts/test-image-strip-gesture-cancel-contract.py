#!/usr/bin/env python3
from pathlib import Path
s = (Path(__file__).resolve().parents[1] / 'ios/App/App/BearyImageStrip.swift').read_text()
pinch = s.split('final class BearyImageStripPinch', 1)[1].split('func reset', 1)[0]
assert 'if gesture.state == .ended { joined = progress >= 0.5 }' in pinch
assert pinch.count('joined = progress >= 0.5') == 1
assert 'if gesture.state == .ended && wasJoined != joined' in pinch
assert 'let target: CGFloat = joined ? 1 : 0' in pinch
assert 'stack.spacing = BearySpace.sm - BearySpace.sm * target' in pinch
assert 'self.applyCornerRadius(slots, progress: target)' in pinch
pan = s.split('private func reduceMotionPanChanged', 1)[1].split('private func goToPage', 1)[0]
ended, cancelled = pan.split('case .cancelled, .failed:', 1)
assert 'case .ended:' in ended and 'delta <= -width / 2' in ended
assert 'goToPage(panStartPage, in: scrollView)' in cancelled
assert 'translation(' not in cancelled
print('image strip cancellation source contract passed')
