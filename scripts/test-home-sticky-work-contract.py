#!/usr/bin/env python3
"""Model sticky push-off with a synthetic text measure. UIKit needs a device."""
from pathlib import Path

src = (Path(__file__).resolve().parents[1] / 'ios/App/App/BearyTimelineHeader.swift').read_text(encoding='utf-8')


def offset(distance, height):
    return min(0, max(distance - height, -height))


# Same title while scrolling, then split view, Dynamic Type, locale and last section.
key = None
reads = 0
for title, width, font, height in [('A', 390, 'body', 32), ('A', 200, 'body', 52),
                                    ('A', 200, 'AX', 90), ('B', 200, 'AX', 64)]:
    for distance in range(100, -20, -1):
        if key != (title, width, font):
            key, cached = (title, width, font), height
            reads += 1
        assert offset(distance, cached) == offset(distance, height)
assert reads == 4
assert offset(0, 52) == -52 and offset(52, 52) == 0

sticky = src.split('func updateStickyHeader()', 1)[1].split('func hideStickyHeader()', 1)[0]
assert sticky.index('if next < count') < sticky.index('let headerHeight =')
assert 'stickyHeaderView.height(' in sticky
measure = src.split('func height(title:', 1)[1].split('@objc', 1)[0]
for check in ('cached.title == title', 'cached.width == width', 'cached.font == font'):
    assert measure.index(check) < measure.index('return cached.height')
assert measure.index('return cached.height') < measure.index('.boundingRect(') < measure.index('lastMeasurement =')
assert 'guard width > 32' in measure and 'BearyDynamicType.daySectionHeaderFont()' in measure
print('sticky: 480 synthetic offsets, four distinct contiguous measurements')
