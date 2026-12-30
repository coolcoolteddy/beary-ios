#!/usr/bin/env python3
"""Approved Settings glyphs and receipt presentation; synthetic source only."""
import hashlib
import json
import struct
from pathlib import Path

APP = Path(__file__).resolve().parents[1] / "ios/App/App"
ASSETS = APP / "Assets.xcassets"
layout = (APP / "BearySettingsViewControllerLayout.swift").read_text(encoding="utf-8")
storage = (APP / "BearySettingsStorage.swift").read_text(encoding="utf-8")
assert 'title: NSLocalizedString("settings.import_export.title", comment: ""), detailLabel: importExportDetailLabel, iconName: "icon_import_export", showChevron: true' in layout
assert layout.count('"icon_import_export"') == 1
assert (ASSETS / "icon_exchange.imageset/Contents.json").is_file()
assert (ASSETS / "icon_alert_circle.imageset/Contents.json").is_file()
assert 'let fullyOK = result.unrecoverableDayCount == 0 && !result.archiveIncomplete && indexRebuilt && cacheCleared' in storage
assert 'title: fullyOK ? NSLocalizedString("settings.repair.done.title", comment: "") : NSLocalizedString("settings.repair.done.incomplete_title", comment: "")' in storage
assert 'iconName: fullyOK ? "icon_check" : "icon_alert_circle"' in storage
assert 'subtitle: lines.joined(separator: "\\n")' in storage
catalog = json.loads((APP / "Localizable.xcstrings").read_bytes())["strings"]
for key, en, zh in [("settings.repair.done.title", "Repair Complete", "修复完成"),
                    ("settings.repair.done.incomplete_title", "Repair Incomplete", "修复未全部完成")]:
    assert catalog[key]["localizations"]["en"]["stringUnit"] == {"state": "translated", "value": en}
    assert catalog[key]["localizations"]["zh-Hans"]["stringUnit"] == {"state": "translated", "value": zh}
folder = ASSETS / "icon_import_export.imageset"
contents = json.loads((folder / "Contents.json").read_bytes())
expected = ["4ddabbcdde4b11b820736ab42d5cb57cfdc0c3dc129a1721c4266e3ff81660b0",
            "8126fb58a3099a882bef7d482a26ab582fcd0b7933b9e3757a571a9193ff87fe",
            "f32143d8369dae8729f64898d2bfc5d846739055afe0ea21abcffc28c1c33ecd"]
assert len(contents["images"]) == 3
for i, (image, digest) in enumerate(zip(contents["images"], expected), 1):
    assert image == {"idiom": "universal", "filename": f"icon-{18*i}.png", "template-rendering-intent": "template", "scale": f"{i}x"}
    data = (folder / image["filename"]).read_bytes()
    assert hashlib.sha256(data).hexdigest() == digest
    assert struct.unpack(">II", data[16:24]) == (18*i, 18*i)
print("settings import/export exact artwork and truthful repair result source contracts passed")
