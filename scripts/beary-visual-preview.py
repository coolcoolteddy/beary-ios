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



# Labels and launch arguments are fixed here. Never pass PR paths to simctl.
PAGES = {
    "diary": ("timeline",), "today": ("timeline", "-BearyPileToday"),
    "review": ("profile",), "settings": ("settings",), "detail": ("detail",),
    "composer": ("composer",), "search": ("search",), "trash": ("trash",),
    "drafts": ("draftbox",), "benefits": ("plusbenefits",), "tags": ("tagpicker",),
    "people": ("people",), "editor": ("settingsEditor",), "sync": ("settingsSync",)
}
ROUTES = {
    "test01Timeline": "diary", "test13Settings": "settings", "test05Detail": "detail",
    "test16Composer": "composer", "test12Search": "search", "test15Trash": "trash",
    "test17DraftBox": "drafts", "test29PlusBenefits": "benefits", "test35TagPicker": "tags",
    "test62PeopleList": "people", "test61SettingsEditor": "editor", "test41SettingsSync": "sync"
}

def page_plan(paths):
    pages = set()
    for path in paths:
        if not path.startswith("ios/App/App/"):
            continue
        cases = select([path])
        pages.update(ROUTES[k] for k in cases if k in ROUTES)
        if any(key in path for key in ("Chrome", "TabBar", "BearyColors", "BearyDynamicType")):
            pages.update(("diary", "today", "review"))
        if any(key in path for key in ("Today", "QuietLandscape", "QuietMotion/")):
            pages.add("today")
        if any(key in path for key in ("BatchSelect", "DiaryCard", "PaperDecorations", "ImageStrip")):
            pages.update(("today", "diary"))
        if any(key in path for key in ("ReviewWeek", "ReviewInk", "ReviewMoment", "ProfileViewController", "Heatmap")):
            pages.add("review")
    return sorted(pages)

def static_frames(root):
    import plistlib
    import time
    import uuid
    # Must be the disposable simulator created in this job, never 'booted'.
    device = str(uuid.UUID(os.environ["BEARY_VISUAL_UDID"])).upper()
    name = "Beary-Visual-" + os.environ["GITHUB_RUN_ID"] + "-" + os.environ["GITHUB_RUN_ATTEMPT"]
    def sim(*args, timeout=12, check=True):
        return subprocess.run(["xcrun", "simctl", *args], check=check, capture_output=True, timeout=timeout)
    devices = json.loads(sim("list", "devices", "--json").stdout)["devices"]
    if not any(d.get("udid") == device and d.get("name") == name and d.get("state") == "Booted"
               for runtime, group in devices.items() if ".iOS-" in runtime for d in group):
        raise RuntimeError("dedicated device required")
    apps = root / "DerivedData/Build/Products/Debug-iphonesimulator"
    bundle = "com.teddyhn.beary"
    app, = [a for a in apps.glob("*.app") if (a / "Info.plist").is_file() and
            plistlib.loads((a / "Info.plist").read_bytes()).get("CFBundleIdentifier") == bundle]
    sim("install", device, str(app), timeout=45)
    pages = (root / "pages").read_text().splitlines()
    dest = root / "first"
    dest.mkdir(exist_ok=True)
    missing = []
    for item in pages:
        page, *flags = PAGES[item]
        try:
            sim("launch", "--terminate-running-process", device, bundle, "-BearyScreenshotPage", page,
                "-BearyScreenshotSeed", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh-Hans", *flags)
            time.sleep(3)
            tmp = root / ("pending-" + item + ".png")
            sim("io", device, "screenshot", "--type=png", str(tmp))
            with tmp.open("rb") as data:
                if data.read(8) != b"\x89PNG\r\n\x1a\n":
                    raise ValueError("invalid screenshot")
            # Unreviewed: even a valid screenshot may show a skeleton or an alert.
            tmp.replace(dest / ("pending-" + item + ".png"))
        except (OSError, ValueError, subprocess.SubprocessError):
            missing.append(item)
        finally:
            sim("terminate", device, bundle, check=False)
    if missing:
        raise RuntimeError("Missing native frames: " + ", ".join(missing))

def plan(root):
    paths = subprocess.check_output(
        ["git", "diff", "--no-renames", "--name-only", "-z", "HEAD^1", "HEAD"]
    ).decode("utf-8", errors="replace").split("\0")
    cases = select(paths)
    root.mkdir(mode=0o700)
    pages = page_plan(paths)
    (root / "pages").write_text("\n".join(pages))
    (root / "cases").write_text("".join(f"{method}\n" for method in cases))
    with open(os.environ["GITHUB_OUTPUT"], "a") as output:
        print(f"count={len(cases) + len(pages)}", file=output)
    report = evidence_report(paths, cases)
    print(report)
    if summary := os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(summary, "a") as output:
            print(report, file=output)


def export(root):
    src = root / "attachments"
    dst = root / "png"
    dst.mkdir(exist_ok=True)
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
        {"plan": plan, "static": static_frames, "export": export}[sys.argv[1]](Path(os.environ["RUNNER_TEMP"]) / "beary-visual")

