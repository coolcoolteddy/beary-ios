#!/usr/bin/env python3
"""Select seeded UI tests, then copy only their named image attachments."""
import json
import os
from pathlib import Path
import re
import subprocess
import sys

# Match the most specific rule per Swift file; never pass a PR filename to xcodebuild.
RULES = [
    ("TimelineDrawer", "test40TimelineDrawer", "40-timeline-drawer"),
    ("SettingsEditor", "test61SettingsEditor", "61-settings-editor"),
    ("QuietLandscape", "testTodayLocalScenery", "Today"),
    ("PlusBenefits", "test29PlusBenefits", "29-plusbenefits"),
    ("SettingsSync", "test41SettingsSync", "41-settings-sync"),
    ("QuietMotion/", "testTodayLocalScenery", "Today"),
    ("YearReview", "test25YearReview", "25-yearreview"),
    ("PeopleList", "test62PeopleList", "62-people-list"),
    ("TagPicker", "test35TagPicker", "35-tagpicker"),
    ("Timeline", "test01Timeline", "01-timeline"),
    ("Settings", "test13Settings", "13-settings"),
    ("Composer", "test16Composer", "16-composer"),
    ("DraftBox", "test17DraftBox", "17-draftbox"),
    ("Detail", "test05Detail", "05-detail"),
    ("Search", "test12Search", "12-search"),
    ("Trash", "test15Trash", "15-trash"),
    ("Today", "testTodayLocalScenery", "Today"),
]


def select(paths):
    cases = {}
    for path in paths:
        if not path.startswith("ios/App/App/"):
            continue
        name = path[len("ios/App/App/"):]
        if not (name.endswith(".swift") or name.startswith("QuietMotion/")):
            continue
        for key, method, label in RULES:
            if key in name:
                cases[method] = label
                break
    return cases


def plan(root):
    paths = subprocess.check_output(
        ["git", "diff", "--no-renames", "--name-only", "-z", "HEAD^1", "HEAD"]
    ).decode("utf-8", errors="replace").split("\0")
    cases = select(paths)
    root.mkdir(mode=0o700)
    (root / "cases").write_text("".join(f"{method}\n" for method in cases))
    with open(os.environ["GITHUB_OUTPUT"], "a") as output:
        print(f"count={len(cases)}", file=output)
    print("Seeded UI cases:", list(cases))


def export(root):
    src = root / "attachments"
    dst = root / "png"
    dst.mkdir()
    methods = (root / "cases").read_text().splitlines()
    wanted = {label for _, method, label in RULES if method in methods}
    captured = set()
    today_indices = set()
    manifest = json.loads((src / "manifest.json").read_text())
    for group in manifest:
        for entry in group.get("attachments", []):
            name = entry.get("suggestedHumanReadableName") or ""
            for label in wanted:
                pattern = r"Today-([0-9]+)-[a-z]+" if label == "Today" else re.escape(label)
                match = re.match(pattern + r"(?=[._ ]|$)", name)
                if not match:
                    continue
                photo = (src / entry["exportedFileName"]).resolve()
                if photo.parent != src.resolve() or not photo.is_file():
                    raise ValueError("Unexpected screenshot attachment path")
                destination = dst / (match.group(0) + ".png")
                subprocess.run(["sips", "-s", "format", "png", str(photo),
                                "--out", str(destination)], check=True)
                with destination.open("rb") as image:
                    if image.read(8) != b"\x89PNG\r\n\x1a\n":
                        raise ValueError("Invalid image")
                if label == "Today":
                    today_indices.add(int(match.group(1)))
                captured.add(label)
                break
    if "Today" in wanted and today_indices != set(range(35)):
        raise RuntimeError("Incomplete Today scenery evidence (expected 35 dates)")
    if captured != wanted:
        raise RuntimeError(f"Missing screenshots: {sorted(wanted - captured)}")


if __name__ == "__main__":
    {"plan": plan, "export": export}[sys.argv[1]](Path(os.environ["RUNNER_TEMP"]) / "beary-visual")
