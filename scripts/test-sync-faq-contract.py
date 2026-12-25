#!/usr/bin/env python3
"""Check actual localized FAQ and the already-existing sync/paired-device paths.
No network, actual account, or diary data is accessed.
"""
from pathlib import Path
import json
root = Path(__file__).resolve().parents[1]
app = root / "ios/App/App"
catalog = json.loads((app / "Localizable.xcstrings").read_text())["strings"]
def copy(key, lang):
    return catalog[key]["localizations"][lang]["stringUnit"]["value"]

for n in range(1, 15):
    for lang in ("en", "zh-Hans"):
        assert copy(f"settings.faq.q{n}", lang)
        assert copy(f"settings.faq.a{n}", lang)
for lang in ("en", "zh-Hans"):
    a3 = copy("settings.faq.a3", lang)
    a4 = copy("settings.faq.a4", lang)
    assert "Apple ID" in a3 and "Apple ID" in a4
    if lang == "en":
        assert "same local network" in a3 and "pair them" in a3 and "sync on both phones" in a3
        assert "sync has finished on the old one" in a3
        assert "check what is excluded" in a3 and "import the backup" in a3
        assert "same local network" in a4 and "devices are paired" in a4
        assert "Settings → Sync" in a4 and "Pull down" in a4 and "same sync option" in a4
    else:
        assert "同一局域网" in a3 and "开启同步并配对" in a3 and "同一 Apple ID" in a3
        assert "确认旧机同步完成" in a3 and "留意未包含项" in a3 and "新手机导入" in a3
        assert "同一局域网并已配对" in a4 and "同一 Apple ID" in a4
        assert "设置 → 同步" in a4 and "下拉同步" in a4 and "同一种同步方式" in a4
        assert "无法迁移" not in a3
assert "(1...14).map" in (app / "BearyFAQViewController.swift").read_text()
assert "privateCloudDatabase" in (app / "BearyCloudKitSync.swift").read_text()
lan = (app / "BearyLANSyncViewController.swift").read_text()
assert "viewModel.pairedDevices" in lan and "BearyLANPairingSheetViewController" in lan
assert "openSyncSettingsPage" in (app / "BearySettingsViewControllerLayout.swift").read_text()
print("sync FAQ source and bilingual prerequisite contract passed")
