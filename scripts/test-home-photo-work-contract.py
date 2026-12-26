#!/usr/bin/env python3
"""Synthetic routing and Swift wiring only. No files from an image cache."""
from itertools import product
from pathlib import Path

app = Path(__file__).resolve().parents[1] / 'ios/App/App'
source = (app / 'BearyNativeImagePrefetch.swift').read_text(encoding='utf-8')
loader = (app / 'BearyNativeImageLoading.swift').read_text(encoding='utf-8')


def route(memory, hashed, media, own, disk, reuse):
    probes = 0

    def present():
        nonlocal probes
        probes += 1
        return (hashed and media) or own or disk

    if memory:
        return (memory, 'full'), probes
    if hashed and not present():
        return ('note-miss', 'placeholder'), probes
    if (reuse and hashed) or present():
        return ('full',), probes
    return ('tiny', 'full'), probes


for case in product((None, 'full', 'tiny'), *[(False, True)] * 4):
    old, before = route(*case, False)
    new, after = route(*case, True)
    assert old == new and after <= min(1, before), case
assert route(None, True, True, False, False, False)[1] == 2
assert route(None, True, True, False, False, True)[1] == 1

# The shortcut is sound only after the missing-hash branch has returned.
missing = loader.split('func isUnsyncedLocalImage(', 1)[1].split('func hasLocalImageBytes(', 1)[0]
for key in ('localMediaFileURL', 'BearyOwnMediaStore.hasImage', 'fileExists', 'notePhotoCacheMiss'):
    assert key in missing
blur = source.split('func bearySetImageWithBlurUp(', 1)[1].split('let tinyTask =', 1)[0]
assert blur.index('cachedImage(') < blur.index('isUnsyncedLocalImage(')
post = blur.split('isUnsyncedLocalImage(url: url)', 1)[1]
assert post.index('bearyShowUnsyncedBlurPlaceholder()') < post.index('return')
assert 'contentHashKey(forImageURL: url) != nil || BearyImageLoader.shared.hasLocalImageBytes(url: url)' in ' '.join(post.split())
assert 'bearyLoadFullForBlurUp(url: url, downsampleToWidth: downsampleToWidth' in post
print('photo: 48 synthetic routes, memory and missing-media priority preserved')
