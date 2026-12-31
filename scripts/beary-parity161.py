"""Manual, single-use simulator run. No raw xcresult, logs or app data in artifacts."""
import json
import os
from pathlib import Path
import platform
import plistlib
import re
import signal
import subprocess as sp
import time
import uuid

PREFIX = "BearyScreenshotTests/BearyScreenshotTests/testParity161"
STAGES = {
    "navigation": (220, set("diary today review diary-return review-return today-return diary-final".split())),
    "detail": (140, set("detail detail-return".split())),
    "batch": (220, set("batch-single batch batch-return".split()) | {
        f"{page}-{size}-{state}" for page in ("diary", "today")
        for size in ("three", "eight", "many")
        for state in ("stack", "folded", "deselect", "open") if state != "open" or size == "eight"
    }),
    "settings": (190, set("today-settings settings avatar avatar-return".split())),
}


def run(*args, timeout=60):
    return sp.check_output(args, timeout=timeout, text=True).strip()


def export(src, dst, wanted):
    got = set()
    for group in json.loads((src / "manifest.json").read_text()):
        for item in group.get("attachments", []):
            match = re.match(r"parity161-([a-z-]+)(?=[._ ]|$)", item.get("suggestedHumanReadableName") or "")
            if not match:
                continue
            key = match[1]
            file = (src / item["exportedFileName"]).resolve(strict=True)
            if key not in wanted or key in got or file.parent != src.resolve() or not file.is_file():
                raise ValueError("Unexpected attachment")
            dest = dst / (key + ".png")
            run("sips", "-s", "format", "png", file, "--out", dest)
            with dest.open("rb") as f:
                if f.read(8) != b"\x89PNG\r\n\x1a\n":
                    raise ValueError("Invalid PNG")
            got.add(key)
    if got != wanted:
        raise ValueError(f"Missing pages: {wanted - got}")


def wait_for(test, directory, pattern, seconds):
    deadline = time.monotonic() + seconds
    while test.poll() is None and time.monotonic() < deadline:
        matches = list(directory.glob(pattern))
        if len(matches) == 1:
            return matches[0]
        time.sleep(.1)
    raise RuntimeError(f"Missing capture signal: {pattern}")


def record(test, device, movie, stage, limit):
    apps = Path.home() / "Library/Developer/CoreSimulator/Devices" / device / "data/Containers/Data/Application"
    marker = wait_for(test, apps, f"*/tmp/parity161-{stage}-start", limit)
    video = sp.Popen(["xcrun", "simctl", "io", device, "recordVideo", "--codec=h264", str(movie)],
                     stdout=sp.PIPE, stderr=sp.STDOUT, text=True)
    try:
        # simctl prints this line after the recorder opens. Do not miss the first tap.
        import select
        deadline = time.monotonic() + 12
        buf = b""
        while b"Recording started" not in buf:
            if time.monotonic() >= deadline or video.poll() is not None:
                raise RuntimeError("Recorder not ready")
            if select.select([video.stdout], [], [], .2)[0]:
                buf += os.read(video.stdout.fileno(), 4096)
        (marker.parent / f"parity161-{stage}-ready").touch(exist_ok=False)
        try:
            wait_for(test, marker.parent, f"parity161-{stage}-stop", limit)
            if video.poll() is not None:
                raise RuntimeError("Recorder stopped prematurely")
        finally:
            if video.poll() is None:
                video.send_signal(signal.SIGINT)
                video.wait(timeout=15)
    finally:
        if video.poll() is None:
            video.kill()
            video.wait()
    run("xcrun", "swift", "-e", """
import AVFoundation
let asset = AVURLAsset(url: URL(fileURLWithPath: CommandLine.arguments.last!))
guard asset.duration.seconds >= 4, asset.duration.seconds < 240,
      let track = asset.tracks(withMediaType: .video).first else { exit(1) }
let reader = try AVAssetReader(asset: asset)
let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
reader.add(output)
guard reader.startReading() else { exit(1) }
var frames = 0
while output.copyNextSampleBuffer() != nil { frames += 1 }
guard reader.status == .completed, frames >= 60 else { exit(1) }
""", str(movie))



def stage(root, device, spec, stage, limit, wanted):
    dst = root / "evidence"
    result = root / f"{stage}.xcresult"
    dest = f"platform=iOS Simulator,id={device},arch={platform.machine()}"
    bundle = plistlib.loads(spec.read_bytes())
    targets = [t for c in bundle.get("TestConfigurations", []) for t in c.get("TestTargets", [])
               if t.get("BlueprintName") == "BearyScreenshotTests"]
    target, = targets or [bundle["BearyScreenshotTests"]]
    target.setdefault("EnvironmentVariables", {})["BEARY_PARITY_DEVICE"] = device
    stage_spec = spec.with_name(f"parity161-{stage}.xctestrun")
    stage_spec.write_bytes(plistlib.dumps(bundle))
    test = sp.Popen(["python3", "scripts/run-bounded-ci-command.py", str(limit),
                     "xcodebuild", "-xctestrun", stage_spec, "-destination", dest,
                     "-only-testing:" + PREFIX + stage.capitalize(), "-parallel-testing-enabled", "NO",
                     "-resultBundlePath", result, "test-without-building"])
    errors = []
    movie = dst / f"{stage}.mov"
    try:
        record(test, device, movie, stage, limit)
    except Exception as exc:
        errors.append(f"record: {exc}")
        if movie.is_file():
            movie.rename(dst / f"{stage}.incomplete.mov")
    finally:
        if test.wait() != 0:
            errors.append("UI TEST FAILED")
    # Independently salvage screenshots from completed or failed cases.
    try:
        src = root / f"attachments-{stage}"
        if not result.is_dir():
            raise RuntimeError("Missing result bundle")
        run("xcrun", "xcresulttool", "export", "attachments", "--path", result, "--output-path", src)
        export(src, dst, wanted)
    except Exception as exc:
        errors.append(f"PNG: {exc}")
    return errors


def main():
    # Leave setup/upload/cleanup headroom in the 24-minute manual job.
    deadline = time.monotonic() + 1200
    root = Path(os.environ["RUNNER_TEMP"]) / "parity161"
    root.mkdir(mode=0o700)
    dst = root / "evidence"
    dst.mkdir()
    (dst / "commit.txt").write_text(run("git", "rev-parse", "HEAD") + "\n")
    sim = ["xcrun", "simctl"]
    devices = json.loads(run(*sim, "list", "devices", "available", "--json"))["devices"]
    choices = [(r, v["deviceTypeIdentifier"]) for r, rows in devices.items()
               if ".iOS-" in r for v in rows if v.get("isAvailable")
               and v.get("name", "").startswith("iPhone") and v.get("deviceTypeIdentifier")]
    runtime, model = next((p for p in choices if p[1].endswith(".iPhone-15-Pro") or p[1].endswith(".iPhone-16")), choices[0])
    device = None
    report = {name: ["Not started"] for name in STAGES}

    def create():
        udid = str(uuid.UUID(run(*sim, "create", "Beary-161-" + uuid.uuid4().hex, model, runtime))).upper()
        try:
            run(*sim, "bootstatus", udid, "-b", timeout=100)
        except BaseException:
            cleanup(udid)
            raise
        return udid

    def cleanup(udid):
        if udid:
            try:
                sp.run([*sim, "shutdown", udid], timeout=30)
            finally:
                run(*sim, "delete", udid)

    def save():
        (dst / "status.json").write_text(json.dumps({"simulator": model, "runtime": runtime, "stages": report}, indent=2))

    try:
        device = create()
        derived = root / "Derived"
        destination = f"platform=iOS Simulator,id={device},arch={platform.machine()}"
        sp.run(["python3", "scripts/run-bounded-ci-command.py", "560", "xcodebuild",
                "-project", "ios/App/App.xcodeproj", "-scheme", "BearyScreenshotTests",
                "-configuration", "Debug", "-destination", destination,
                "-derivedDataPath", derived, "-parallel-testing-enabled", "NO",
                "CODE_SIGNING_ALLOWED=NO", "build-for-testing"], check=True)
        spec, = (derived / "Build/Products").glob("*.xctestrun")
        for name, (limit, wanted) in STAGES.items():
            report[name] = ["Not completed"]
            save()
            try:
                if deadline - time.monotonic() < (160 if name == "settings" else 90):
                    raise RuntimeError("Insufficient job time for another complete recording")
                if name == "settings":
                    # Do NOT use the synthetic seeded container for local identity.
                    old, device = device, None
                    cleanup(old)
                    device = create()
                available = int(deadline - time.monotonic()) - 70
                if available < 60:
                    raise RuntimeError("Remaining time reserved for exporting and cleanup")
                report[name] = stage(root, device, spec, name, min(available, limit), wanted)
            except Exception as exc:
                report[name] = [str(exc)]
            save()
    finally:
        cleanup(device)
    if set(report) != set(STAGES) or any(report.values()):
        raise RuntimeError("Incomplete native parity evidence; inspect status.json")


if __name__ == "__main__":
    main()
