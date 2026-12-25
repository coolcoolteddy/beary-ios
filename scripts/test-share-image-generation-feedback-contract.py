#!/usr/bin/env python3
import json
from pathlib import Path
root = Path(__file__).resolve().parents[1] / 'ios/App/App'
source = (root / 'BearyShareImage.swift').read_text()
part = source.split('private func beginShareRender()', 1)[1].split('// MARK: - 弹出', 1)[0]
nil_branch = part.split('guard let image = image else', 1)[1].split('let activity = UIActivityViewController', 1)[0]
assert 'NSLocalizedString("share_image.generation_failed"' in nil_branch
assert 'timeline.toast.image_save_failed' not in nil_branch
assert 'return' in nil_branch
assert part.index('guard let image = image else') < part.index('let activity = UIActivityViewController')
catalog = json.loads((root / 'Localizable.xcstrings').read_text())['strings']
def value(key, locale):
    return catalog[key]['localizations'][locale]['stringUnit']['value']
for locale in ('zh-Hans','en'):
    assert value('share_image.generation_failed', locale)
    assert value('share_image.generation_failed', locale) != value('timeline.toast.image_save_failed', locale)
print('share-image generation feedback source contract passed')
