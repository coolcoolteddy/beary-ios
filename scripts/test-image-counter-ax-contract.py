#!/usr/bin/env python3
from pathlib import Path
s = (Path(__file__).resolve().parents[1] / 'ios/App/App/BearyEntryImageViewerViewControllerUI.swift').read_text()
part = s.split('func updateCounter()',1)[1].split('func updateViewEntryAvailability()',1)[0]
assert 'counterLabel.accessibilityLabel = NSLocalizedString("profile.photos.title"' in part
assert 'counterLabel.accessibilityValue = String(format: NSLocalizedString("detail.image_counter_accessibility"' in part
assert 'argument: counterLabel.accessibilityValue' in part
assert 'counterLabel.accessibilityValue = counterLabel.accessibilityLabel' not in part
assert 'last != currentIndex' in part
print('image counter VoiceOver source contract passed')
