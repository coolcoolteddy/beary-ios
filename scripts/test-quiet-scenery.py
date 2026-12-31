"""Offline resource and wiring checks for Today, without device or user data."""
import json
import struct
from pathlib import Path

app = Path(__file__).resolve().parents[1] / "ios/App/App"
root = app / "QuietMotion"
scenes = json.loads((root / "manifest.json").read_bytes())["scenes"]
expected = set("china usa japan germany canada korea qixi christmas newyear easter lantern midautumn muertos halloween spring".split())
assert set(scenes) == expected
renderer = (app / "QuietLandscape.swift").read_text(encoding="utf8")
paper = (app / "TodayPaper.swift").read_text(encoding="utf8")
project = (app.parent / "App.xcodeproj/project.pbxproj").read_text(encoding="utf8")
assert "QuietMotion in Resources" in project and "QuietLandscape.swift in Sources" in project
assert '["japan", "spring", "christmas"].contains(id)' in renderer
assert [p["name"] for p in scenes["easter"]["layers"]] == ["sky", "grass", "rabbit", "pink"]
assert "egg" not in renderer.lower()
assert not any("egg" in p.name.lower() for p in root.rglob("*"))
assert "BearyFestival.festival" in paper and "calendar.startOfDay" in paper
for token in ("URLSession", "BearyPlus", "SessionManager", "randomElement", "GestureRecognizer"):
    assert token not in renderer + paper
for token in ("link?.invalidate()", "motion.stopDeviceMotionUpdates()", "isReduceMotionEnabled", "self.generation == stamp"):
    assert token in renderer
files = {"A.png"}
actions = {}
for name, scene in scenes.items():
    assert '"' + name + '"' in paper
    for layer in scene["layers"]:
        if layer["name"] in {"bell", "lamp", "globe"}:
            actions[name] = layer["name"]
        files.add(layer["file"])
        with (root / layer["file"]).open("rb") as image:
            head = image.read(24)
        assert head[1:4] == b"PNG"
        width, height = struct.unpack(">II", head[16:])
        x, y, w, h = layer["src"]
        assert 0 <= x < x + w <= width and 0 <= y < y + h <= height, (name, layer)
assert actions == {"japan": "bell", "spring": "lamp", "christmas": "globe"}
assert files == {p.relative_to(root).as_posix() for p in root.rglob("*.png")}
print(len(scenes), "scenes,", len(files), "PNGs, 3 interactions, Easter depth only")
