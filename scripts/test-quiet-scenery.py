"""Offline resource and wiring checks for Today, without device or user data."""
import json
import struct
import re
import zlib
from pathlib import Path

app = Path(__file__).resolve().parents[1] / "ios/App/App"
root = app / "QuietMotion"
scenes = json.loads((root / "manifest.json").read_bytes())["scenes"]
expected = set("eve lisbon qingming iceland duanwu morocco children dongzhi valentine diwali chongyang tanabata china usa japan germany canada korea qixi christmas newyear easter lantern midautumn muertos halloween spring".split())
assert set(scenes) == expected
renderer = (app / "QuietLandscape.swift").read_text(encoding="utf8")
paper = (app / "TodayPaper.swift").read_text(encoding="utf8")
project = (app.parent / "App.xcodeproj/project.pbxproj").read_text(encoding="utf8")
assert "QuietMotion in Resources" in project and "QuietLandscape.swift in Sources" in project
assert '["japan", "spring", "christmas"].contains(id)' in renderer
assert [p["file"] for p in scenes["easter"]["layers"]] == [
    "22_1-hills.png", "22_1-hedge.png", "22_1-meadow.png", "22_1-rabbit.png", "22_1-flowers-eggs.png"
]
assert "egg" not in renderer.lower()
assert "BearyFestival.eligiblePickerFestivals" in paper and "calendar.startOfDay" in paper
assert paper.index("diwali[year]") < paper.index("festivals.contains(.dongzhi)") < paper.index("festivals.first")
for token in ("URLSession", "BearyPlus", "SessionManager", "randomElement", "GestureRecognizer"):
    assert token not in renderer + paper
for token in ("link?.invalidate()", "motion.stopDeviceMotionUpdates()", "isReduceMotionEnabled", "self.generation == stamp"):
    assert token in renderer
for token in ("part.dx * offset.x", "part.dy * offset.y", "x: -24, y: -16", "blendMode: .destinationIn",
              "offset = .zero", "target = .zero", "self.refresh()", "BearyMotion.allowsPersistentAnimation"):
    assert token in renderer
assert "wash(" not in renderer and "pigment(" not in renderer
probe = (app.parent / "BearyScreenshotTests/BearyScreenshotTests.swift").read_text(encoding="utf8")
probe = probe.split("func testTodayLocalScenery()")[1].split("func testTwilight")[0]
fixtures = json.loads(probe.split("let expected = ")[1].split("let files")[0])
dates = json.loads(paper.split("let samples = ")[1].split("var index")[0])
assert len(dates) == len(fixtures) >= 35 and set(fixtures) == expected
assert fixtures[15:18] == ["halloween", "usa", "halloween"]
assert fixtures[-4:] == ["muertos", "diwali", "eve", "spring"]
assert "layers.joined" in paper and "XCTUnwrap(files[name])" in probe
assert re.findall(r"20[23][0-9]: ([0-9]{4})", paper) == (
    "1020 1108 1029 1017 1105 1026 1114 1102 1022 1110 1030 1018 1107".split()
)
files = {"paper.png"}
actions = {}
for name, scene in scenes.items():
    layers = scene["layers"]
    assert len(set(p["dx"] for p in layers)) >= 3
    names = ",".join(p["file"] for p in layers)
    assert f'"{name}": "{names}"' in probe
    for layer in layers:
        path = layer["file"]
        assert path not in files
        files.add(path)
        if f'"{path}"' in renderer:
            actions[name] = path
        for x in (-1, 0, 1):
            for y in (-1, 0, 1):
                left = -24 + x * layer["dx"]
                top = -16 + y * layer["dy"]
                assert left <= 0 and top <= 0 and left + 824 >= 776 and top + 275 >= 243
assert actions == {"japan": "15_15-veranda.png", "spring": "27_27-lantern.png", "christmas": "20_20-room.png"}
assert len(files) == 90 and files == {p.relative_to(root).as_posix() for p in root.rglob("*.png")}
for path in files:
    data = (root / path).read_bytes()
    assert data[:8] == bytes.fromhex("89504e470d0a1a0a")
    assert struct.unpack(">II", data[16:24]) == (824, 275)
    cursor = 8
    while cursor < len(data):
        size = int.from_bytes(data[cursor:cursor+4], "big")
        end = cursor + 8 + size
        assert zlib.crc32(data[cursor+4:end]) == int.from_bytes(data[end:end+4], "big")
        cursor = end + 4
    assert cursor == len(data) and data[-8:-4] == b"IEND"
print(len(scenes), "scenes,", len(files), "PNGs, 9 poses, 3 interactions, Easter depth only")
