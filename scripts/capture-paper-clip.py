#!/usr/bin/env python3
"""Launch and film only a new, named proof simulator. No upload, no tests."""
import json
import os
from pathlib import Path
import select
import signal
import subprocess as sp
import sys
import time
import uuid

SIM = ["xcrun", "simctl"]


def run(*args, timeout=30):
    return sp.check_output(args, timeout=timeout, text=True).strip()


def await_marker(tmp, name, deadline):
    marker = tmp / ("BearyParity161Clip-" + name)
    failure = tmp / "BearyParity161Clip-failed"
    while time.monotonic() < deadline:
        if failure.exists():
            raise RuntimeError("App rejected clip admission or a navigation stage")
        if marker.exists():
            return
        time.sleep(.1)
    raise TimeoutError(f"Missing {name} marker")


def main():
    if len(sys.argv) != 4 or os.environ.get("CI") != "true":
        raise SystemExit("usage in disposable CI: capture_clip.py UUID BUILT_APP OUTPUT_DIR")
    device = str(uuid.UUID(sys.argv[1])).upper()
    app = Path(sys.argv[2]).resolve(strict=True)
    output = Path(sys.argv[3]).resolve()
    temp = Path(os.environ["RUNNER_TEMP"]).resolve()
    if temp not in output.parents:
        raise SystemExit("Output must be isolated below RUNNER_TEMP")
    data = json.loads(run(*SIM, "list", "devices", "booted", "--json"))["devices"]
    chosen = [v for rows in data.values() for v in rows if v.get("udid", "").upper() == device]
    if len(chosen) != 1 or not chosen[0]["name"].startswith("Beary-161-Clip-") or chosen[0]["state"] != "Booted":
        raise SystemExit("Not the designated disposable clip simulator")
    # Refuse already installed Beary rather than touching an existing container.
    present = sp.run([*SIM, "get_app_container", device, "com.teddyhn.beary", "data"],
                     capture_output=True, timeout=20)
    if present.returncode == 0:
        raise SystemExit("Beary was already installed: refuse this device")
    output.mkdir(exist_ok=False)
    run(*SIM, "install", device, str(app), timeout=60)
    container = Path(run(*SIM, "get_app_container", device, "com.teddyhn.beary", "data"))
    tmp = container / "tmp"
    (output / "commit.txt").write_text(run("git", "rev-parse", "HEAD") + "\n")
    run(*SIM, "launch", device, "com.teddyhn.beary",
        "-BearyScreenshotPage", "timeline", "-BearyScreenshotSeed",
        "-BearyParity161", "-BearyPile3", "-BearyParity161Clip",
        "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh-Hans")
    await_marker(tmp, "ready", time.monotonic() + 95)
    video = sp.Popen([*SIM, "io", device, "recordVideo", "--codec=h264", str(output / "native.mov")],
                     stderr=sp.STDOUT, stdout=sp.PIPE)
    complete = False
    try:
        deadline = time.monotonic() + 12
        buf = b""
        while b"Recording started" not in buf:
            if video.poll() is not None or time.monotonic() >= deadline:
                raise RuntimeError("No recorder handshake")
            if select.select([video.stdout], [], [], .2)[0]:
                buf += os.read(video.stdout.fileno(), 4096)
        # Preserve a proved initial frame BEFORE sending the first navigation signal.
        run(*SIM, "io", device, "screenshot", str(output / "diary-before.png"))
        (tmp / "BearyParity161Clip-go").touch(exist_ok=False)
        await_marker(tmp, "started", time.monotonic() + 4)
        for page in ("today", "review"):
            await_marker(tmp, page, time.monotonic() + 5)
            run(*SIM, "io", device, "screenshot", str(output / (page + ".png")))
        await_marker(tmp, "tabs-complete", time.monotonic() + 18)
        await_marker(tmp, "batch-three", time.monotonic() + 10)
        run(*SIM, "io", device, "screenshot", str(output / "selected.png"))
        await_marker(tmp, "batch-folded", time.monotonic() + 8)
        time.sleep(.5)
        run(*SIM, "io", device, "screenshot", str(output / "folded.png"))
        await_marker(tmp, "done", time.monotonic() + 10)
        run(*SIM, "io", device, "screenshot", str(output / "diary-after.png"))
        await_marker(tmp, "drawer", time.monotonic() + 6)
        run(*SIM, "io", device, "screenshot", str(output / "drawer.png"))
        complete = True
    finally:
        if video.poll() is None:
            video.send_signal(signal.SIGINT)
            try:
                video.wait(timeout=15)
            except sp.TimeoutExpired:
                video.kill()
                video.wait()
        else:
            complete = False
        if not complete and (output / "native.mov").is_file():
            (output / "native.mov").rename(output / "native.incomplete.mov")
    if not complete or (output / "native.mov").stat().st_size < 10_000:
        raise RuntimeError("Incomplete capture")
    print("Clip captured; inspect footage, not merely marker success.")

    # Same isolated, seed-only app. Inspect the actual compact metadata row
    # without touching or accepting any system permission dialog.
    run(*SIM, "terminate", device, "com.teddyhn.beary")
    run(*SIM, "privacy", device, "revoke", "location", "com.teddyhn.beary")
    run(*SIM, "launch", device, "com.teddyhn.beary",
        "-BearyScreenshotPage", "composer", "-BearyScreenshotSeed",
        "-BearyParity161", "-BearyParity161Clip", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh-Hans")
    await_marker(tmp, "editor", time.monotonic() + 16)
    run(*SIM, "io", device, "screenshot", str(output / "editor.png"))

if __name__ == "__main__":
    main()
