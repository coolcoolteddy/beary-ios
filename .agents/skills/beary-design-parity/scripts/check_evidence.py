#!/usr/bin/env python3
"""Offline readiness check only. A complete folder is not visual approval."""
import argparse
import json
import re
import subprocess
import sys
from pathlib import Path

from PIL import Image, ImageChops, ImageStat


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def file_at(root, path):
    require(isinstance(path, str) and path and not Path(path).is_absolute(), "relative path required")
    p = (root / path).resolve()
    require(root in p.parents and p.is_file() and p.stat().st_size > 0, "missing/unsafe: " + path)
    return p


def read_image(path):
    with Image.open(path) as image:
        require(image.format in {"PNG", "JPEG"} and image.width * image.height <= 24_000_000, "not a bounded screenshot")
        image.load()
        return image.convert("RGB")


def read_movie(path):
    require(path.suffix.lower() in {".mov", ".mp4"}, "MOV/MP4 expected")
    raw = subprocess.run(["ffprobe", "-v", "error", "-protocol_whitelist", "file",
                          "-f", "mov", "-select_streams", "v:0", "-count_frames",
                          "-show_entries", "stream=width,height,duration,nb_read_frames",
                          "-of", "json", str(path)], timeout=60, capture_output=True, check=True)
    stream = json.loads(raw.stdout)["streams"][0]
    require(int(stream["nb_read_frames"]) >= 3, "not enough frames")
    return float(stream["duration"]), (stream["width"], stream["height"])


def inspect(manifest, commit):
    root = manifest.resolve().parent
    meta = json.loads(manifest.read_text(encoding="utf-8"))
    errors, rows, movies = [], {}, {}
    require(re.fullmatch("[0-9a-f]{40}", commit), "pass a full SHA")
    require(meta.get("synthetic_only") is True, "synthetic data only")
    require(meta["capture_status"] == "success", "capture incomplete or failed")
    require(meta["reference_version"].strip() and meta["device"].strip(), "pin reference and device")
    require(file_at(root, meta["commit_file"]).read_text().strip() == commit, "stale capture SHA")
    require(isinstance(meta["screens"], dict) and meta["screens"], "screens required")
    require(isinstance(meta["motions"], dict), "motions must be a mapping")
    require(meta["motions"] or meta.get("static_only_reason", "").strip(), "missing motion coverage")
    if meta.get("profile") == "beary-161":
        status = json.loads(file_at(root, meta["status_file"]).read_text(encoding="utf-8"))
        stages = {"navigation", "detail", "batch", "settings"}
        require(status["simulator"] == meta["device"] and status["runtime"] == meta["runtime"], "wrong simulator or runtime")
        require(set(status["stages"]) == stages and all(status["stages"][s] == [] for s in stages), "incomplete capture stages")
        required = set(("diary today review diary-return review-return today-return diary-final "
                        "detail detail-return batch-single batch batch-return today-settings settings avatar avatar-return").split())
        require(required.issubset(meta["screens"].keys()), "missing mandatory screens")
        routes = {a + "-" + b for a in ("today", "diary", "review")
                  for b in ("today", "diary", "review") if a != b}
        routes.update(("detail-open", "detail-back", "batch-lift", "batch-exit", "settings-open", "settings-avatar", "avatar-back"))
        require(routes.issubset(meta["motions"].keys()), "missing mandatory motion routes")
    dimensions = {}
    actuals = set()
    for key, pair in meta["screens"].items():
        try:
            ref, native = (file_at(root, pair[k]) for k in ("reference", "actual"))
            require(ref != native and native not in actuals, "same file used twice")
            actuals.add(native)
            left, right = read_image(ref), read_image(native)
            require(left.size == right.size, "viewport differs: %s vs %s" % (left.size, right.size))
            require(all(any(lo < hi for lo, hi in img.getextrema()) for img in (left, right)), "flat image")
            dimensions[key] = right.size
            diff = ImageChops.difference(left, right)
            rows[key] = {"size": right.size, "difference_bounds_px": diff.getbbox(),
                         "mean_channel_delta_0_255": [round(v, 2) for v in ImageStat.Stat(diff).mean]}
        except (KeyError, ValueError, OSError, TypeError, Image.DecompressionBombError) as error:
            errors.append(key + ": " + str(error))
    intervals = set()
    for key, cue in meta["motions"].items():
        try:
            src = file_at(root, cue["video"])
            require(".incomplete." not in src.name, "incomplete video")
            if meta.get("profile") == "beary-161":
                stage = key.split("-")[0]
                expected = ("settings" if stage == "avatar" else stage if stage in {"settings", "batch", "detail"} else "navigation")
                require(src.name == expected + ".mov", "wrong motion source")
            if src not in movies:
                movies[src] = read_movie(src)
            duration, size = movies[src]
            require(size in dimensions.values(), "video and stills differ in size")
            start, mid, end = cue["seconds"]
            require(0 <= start < mid < end <= duration, "supply ordered start, middle and end within clip")
            require((src, start, end) not in intervals, "duplicate clip range")
            intervals.add((src, start, end))
            require(cue["expected"].strip(), "missing approved behavior")
        except (KeyError, ValueError, OSError, TypeError, IndexError, subprocess.SubprocessError) as error:
            errors.append(key + ": " + str(error))
    if meta.get("profile") == "beary-161" and len(set(dimensions.values())) != 1:
        errors.append("expected one simulator viewport")
    return {"status": "BLOCKED" if errors else "REVIEW_REQUIRED",
            "commit": commit, "screens": rows, "clips": len(intervals), "errors": errors}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("manifest", type=Path)
    parser.add_argument("--commit", required=True)
    args = parser.parse_args()
    try:
        result = inspect(args.manifest, args.commit)
    except (ValueError, OSError, KeyError, TypeError, AttributeError, IndexError) as error:
        result = {"status": "BLOCKED", "errors": [str(error)]}
    print(json.dumps(result, ensure_ascii=False, indent=2))
    # Zero means ready for independent review, never a merge or release check.
    return 2 if result["status"] == "BLOCKED" else 0


if __name__ == "__main__":
    sys.exit(main())
