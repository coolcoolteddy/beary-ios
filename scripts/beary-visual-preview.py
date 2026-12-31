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
]

# The general Today rule used to launch all 35 landscape dates for any
# Today file. Those frames cannot prove Today layout or interactions.
# Keep the expensive scenery probe for existing scenery-specific rules only.
# No changes to automatic workflow path filters or test budget.
# A report describes evidence still needed, not tests that passed.
EVIDENCE = [
    (("ReviewMoment", "ReviewWeek", "ReviewInk", "ReviewPaper", "ReviewPrint",
      "ProfileViewController", "Heatmap", "ReviewForeground", "ReviewHeat", "BearyColors", "BearyDynamicType"),
     "review", "Review main layout, lower modules, seven-day/heatmap interaction"),
    (("DiaryCard", "PaperCard", "PaperStack", "JournalCard", "EntryCard",
      "DiaryPaper", "PaperEdge", "DiaryRow", "BookmarkMarker", "PaperSelection",
      "BatchSelection", "BatchSelect", "MultiSelect", "Timeline", "Today", "PaperDecorations",
      "BookmarkStore", "InlineImageGridView", "ImageStrip", "BearyColors", "BearyDynamicType"),
     "paper", "Today and Diary cards, ordering, pin and selection gestures"),
    (("Chrome", "TabBar", "RootTab", "Transition", "Today", "ReviewWeek",
      "TimelineDrawer", "ProfileViewController", "BearyColors", "BearyDynamicType"),
     "three-pages", "Today / Diary / Review switching, shared date/selection and negative-screen gesture"),
    (("Settings", "Avatar", "Identity", "Nickname", "ProfileEdit", "BearyColors", "BearyDynamicType"),
     "settings-detail", "Settings entry, avatar and nickname editor, shared-element return"),
    (("Detail", "Composer", "PaperCard", "DiaryCard", "ChromePages", "PaperDecorations", "BearyColors", "BearyDynamicType"),
     "detail", "Card to Detail and editor opening, closing and reverse transitions"),
]


def required_evidence(paths):
    missing = {}
    for path in paths:
        if not path.startswith("ios/App/App/"):
            continue
        asset = ".xcassets/" in path or path.lower().endswith((".ttf", ".otf", ".lottie", ".svg", ".png", ".webp", ".json", ".pdf"))
        if asset:
            missing["art"] = "Inspect changed visual resources in the real interface, including both appearances"
        if not asset and not path.endswith(".swift"):
            continue
        if any(t in path for t in ("TabDawn", "TabPages", "TabMemories", "DiaryWordmark")):
            missing["three-pages"] = "Tab artwork, selection, transitions and return"
        if any(t in path for t in ("Numeral", "ReviewInk", "AnnualPaper")):
            missing["ink"] = "Check stroke crossings, true counters and motion at 2x and 3x"
        for tokens, key, description in EVIDENCE:
            if any(token in path for token in tokens):
                missing[key] = description
    return missing


def evidence_report(paths, cases):
    lines = ["## Seeded screenshot selection (not acceptance)",
             "Selected screenshot methods: " + (", ".join(cases) or "none")]
    missing = required_evidence(paths)
    if missing:
        lines.append("### 另需原生证据 / Native evidence still required")
        lines.extend("- " + name + ": " + description for name, description in sorted(missing.items()))
        lines.append("No screenshot in this job establishes approved-preview parity or interaction correctness.")
        lines.append("The legacy test07Profile is skipped; test56BottomTabBarPrototype uses the old two-tab contract.")
    return "\n".join(lines)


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
    report = evidence_report(paths, cases)
    print(report)
    if summary := os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(summary, "a") as output:
            print(report, file=output)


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
    if sys.argv[1] == "report":
        # Read changed repo-relative paths from stdin. No simulator, GitHub CI,
        # credentials, or network needed; works even for paths outside the
        # original automatic workflow trigger.
        paths = sys.stdin.read().splitlines()
        print(evidence_report(paths, select(paths)))
    else:
        {"plan": plan, "export": export}[sys.argv[1]](Path(os.environ["RUNNER_TEMP"]) / "beary-visual")

