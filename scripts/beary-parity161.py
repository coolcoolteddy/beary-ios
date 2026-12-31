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

CASE = "BearyScreenshotTests/BearyScreenshotTests/testParity161Navigation"
NAMES = set("diary today review diary-return review-return today-return diary-final detail batch today-settings settings avatar".split())


def run(*args, timeout=60):
    return sp.check_output(args, timeout=timeout, text=True).strip()


def export(src, dst):
    got = set()
    for group in json.loads((src / "manifest.json").read_text()):
        for item in group.get("attachments", []):
            match = re.match(r"parity161-([a-z-]+)(?=[._ ]|$)", item.get("suggestedHumanReadableName") or "")
            if not match:
                continue
            key = match[1]
            file = (src / item["exportedFileName"]).resolve(strict=True)
            if key not in NAMES or key in got or file.parent != src.resolve() or not file.is_file():
                raise ValueError("Unexpected attachment")
            dest = dst / (key + ".png")
            run("sips", "-s", "format", "png", file, "--out", dest)
            with dest.open("rb") as f:
                if f.read(8) != b"\x89PNG\r\n\x1a\n":
                    raise ValueError("Invalid PNG")
            got.add(key)
    if got != NAMES:
        raise ValueError(f"Missing pages: {NAMES - got}")


def wait_for(test, directory, pattern, seconds):
    deadline = time.monotonic() + seconds
    while test.poll() is None and time.monotonic() < deadline:
        matches = list(directory.glob(pattern))
        if len(matches) == 1:
            return matches[0]
        time.sleep(.1)
    raise RuntimeError(f"Missing capture signal: {pattern}")


def record(test, device, movie):
    apps = Path.home() / "Library/Developer/CoreSimulator/Devices" / device / "data/Containers/Data/Application"
    marker = wait_for(test, apps, "*/tmp/parity161-start", 120)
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
        (marker.parent / "parity161-ready").touch(exist_ok=False)
        wait_for(test, marker.parent, "parity161-stop", 105)
        if video.poll() is not None:
            raise RuntimeError("Recorder stopped prematurely")
        video.send_signal(signal.SIGINT)
        video.wait(timeout=15)
    finally:
        if video.poll() is None:
            video.kill()
            video.wait()
    run("xcrun", "swift", "-e", """
import AVFoundation
let asset = AVURLAsset(url: URL(fileURLWithPath: CommandLine.arguments.last!))
guard asset.duration.seconds >= 4, asset.duration.seconds < 110,
      let track = asset.tracks(withMediaType: .video).first else { exit(1) }
let reader = try AVAssetReader(asset: asset)
let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
reader.add(output)
guard reader.startReading() else { exit(1) }
var frames = 0
while output.copyNextSampleBuffer() != nil { frames += 1 }
guard reader.status == .completed, frames >= 60 else { exit(1) }
""", str(movie))


def capture(root, device):
    dest = f"platform=iOS Simulator,id={device},arch={platform.machine()}"
    derived = root / "Derived"
    result = root / "Run.xcresult"
    bounded = ["python3", "scripts/run-bounded-ci-command.py"]
    sp.run([*bounded, "960", "xcodebuild", "-project", "ios/App/App.xcodeproj", "-scheme",
            "BearyScreenshotTests", "-configuration", "Debug", "-destination", dest,
            "-derivedDataPath", derived, "-parallel-testing-enabled", "NO", "-only-testing:" + CASE,
            "CODE_SIGNING_ALLOWED=NO", "build-for-testing"], check=True)
    spec, = (derived / "Build/Products").glob("*.xctestrun")
    bundle = plistlib.loads(spec.read_bytes())
    targets = [t for c in bundle.get("TestConfigurations", []) for t in c.get("TestTargets", [])
               if t.get("BlueprintName") == "BearyScreenshotTests"]
    target, = targets or [bundle["BearyScreenshotTests"]]
    target.setdefault("EnvironmentVariables", {})["BEARY_PARITY_DEVICE"] = device
    spec.write_bytes(plistlib.dumps(bundle))
    dst = root / "evidence"
    dst.mkdir()
    test = sp.Popen([*bounded, "250", "xcodebuild", "-xctestrun", spec, "-destination", dest,
                     "-only-testing:" + CASE, "-parallel-testing-enabled", "NO",
                     "-resultBundlePath", result, "test-without-building"])
    try:
        record(test, device, dst / "tabs-detail.mov")
    finally:
        if test.wait() != 0:
            raise RuntimeError("Navigation test failed")
    src = root / "attachments"
    run("xcrun", "xcresulttool", "export", "attachments", "--path", result, "--output-path", src)
    export(src, dst)
    (dst / "commit.txt").write_text(run("git", "rev-parse", "HEAD") + "\n")


def main():
    root = Path(os.environ["RUNNER_TEMP"]) / "parity161"
    root.mkdir(mode=0o700)
    sim = ["xcrun", "simctl"]
    devices = json.loads(run(*sim, "list", "devices", "available", "--json"))["devices"]
    choices = [(r, v["deviceTypeIdentifier"]) for r, rows in devices.items()
                          if ".iOS-" in r for v in rows if v.get("isAvailable")
                          and v.get("name", "").startswith("iPhone") and v.get("deviceTypeIdentifier")]
    runtime, model = next((pair for pair in choices if pair[1].endswith(".iPhone-15-Pro") or pair[1].endswith(".iPhone-16")), choices[0])
    device = str(uuid.UUID(run(*sim, "create", "Beary-161-" + uuid.uuid4().hex, model, runtime))).upper()
    try:
        run(*sim, "bootstatus", device, "-b", timeout=120)
        print("Capture:", model, runtime, flush=True)
        capture(root, device)
    finally:
        try:
            sp.run([*sim, "shutdown", device], timeout=30)
        finally:
            run(*sim, "delete", device)


if __name__ == "__main__":
    main()
