#!/usr/bin/env python3
"""Source/catalog proof; compiled iOS plural resources need native validation."""
import json
import re
from pathlib import Path
root = Path(__file__).resolve().parents[1] / "ios/App/App"
catalog = json.loads((root / "Localizable.xcstrings").read_text())["strings"]
all_plural = {key for key, entry in catalog.items()
              if any("plural" in item.get("variations", {}) for item in entry.get("localizations", {}).values())}
expected = {
    "people.mentions_format": ("row.mentionsCount", "Mentioned %d time", "Mentioned %d times", "提到 %d 次"),
    "people.unnamed.photos_format": ("group.photos.count", "%d photo", "%d photos", "%d 张照片"),
    "people.detail.photos_format": ("photoRefs.count", "%d photo", "%d photos", "%d 张照片"),
}
assert {key for key in all_plural if key.startswith("people.")} == set(expected)
# Review F shows the diary-entry count, using the already translated shared count key.
expected["profile.heatmap.day_count_format"] = ("count", "%d diary entry", "%d diary entries", "%d \u7bc7\u65e5\u8bb0")
source = (root / "BearyPeople.swift").read_text()
assert set(re.findall(r'NSLocalizedString\(\s*"([^"]+)"', source)) & all_plural == set(expected)
normalized = re.sub(r"\s+", "", source)
for key, (argument, one, other, zh) in expected.items():
    local = catalog[key]["localizations"]
    plural = local["en"]["variations"]["plural"]
    assert plural["one"]["stringUnit"]["value"] == one
    assert plural["other"]["stringUnit"]["value"] == other
    assert local["zh-Hans"]["stringUnit"]["value"] == zh
    assert f'NSString.localizedStringWithFormat(NSLocalizedString("{key}",comment:"")asNSString,{argument})asString' in normalized
    assert f'String(format:NSLocalizedString("{key}"' not in normalized
assert 'row.mentionsCount==0?""' in normalized
assert 'countLabel.isHidden=countText.isEmpty' in normalized
assert 'ifphotoRefs.isEmpty{cell.textLabel?.text=NSLocalizedString("people.detail.no_photos",comment:"")' in normalized
print("All three existing People plural keys and the reused Review diary count key use localized formatting; catalog and empty labels preserved")
