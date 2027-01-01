#!/usr/bin/env python3
"""Launch and film only a new, named proof simulator. No upload, no tests."""
import json
import os
import re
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
            # The simulator is deleted when the capture exits. Keep only
            # known synthetic stage diagnostics, never arbitrary file content.
            reason = "App rejected clip admission or a navigation stage"
            with failure.open("rb") as stream:
                detail = stream.read(161).decode("ascii", errors="replace")
            if re.fullmatch(
                r"review (?:seed=(?:identity|images)|fixture-current=false|selected-or-controller=false|"
                r"moment-hidden=(?:true|false) prints-hidden=(?:true|false) ids=[0-3]|"
                r"ids=[0-3] mounted=[0-2] decoded=[0-2])", detail
            ):
                reason += ": " + detail
            raise RuntimeError(reason)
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
        def capture(stage, filename, wait):
            await_marker(tmp, stage, time.monotonic() + wait)
            target = output / filename
            run(*SIM, "io", device, "screenshot", str(target), timeout=10)
            with target.open('rb') as stream:
                prefix = stream.read(8)
            if target.stat().st_size < 1024 or prefix != b'\x89PNG\r\n\x1a\n':
                raise RuntimeError("Invalid capture for " + stage)
            (tmp / ("BearyParity161Clip-saved-" + stage)).touch(exist_ok=False)

        capture("today", "today.png", 6)
        capture("postcard-open", "postcard-open.png", 8)
        capture("postcard-closed", "postcard-closed.png", 6)
        capture("paper-detail", "paper-detail.png", 8)
        capture("paper-return", "paper-return.png", 8)
        capture("review", "review.png", 12)
        await_marker(tmp, "tabs-complete", time.monotonic() + 18)
        capture("batch-three", "selected.png", 10)
        capture("batch-folded", "folded.png", 8)
        capture("done", "diary-after.png", 10)
        capture("drawer", "drawer.png", 6)
        capture("new-book", "new-book.png", 8)
        await_marker(tmp, "capture-complete", time.monotonic() + 5)

        # Continue the same recorder through the original isolated composer relaunch.
        # Do not accept permission dialogs, alter layers, or write diary content here.
        run(*SIM, "terminate", device, "com.teddyhn.beary")
        run(*SIM, "privacy", device, "revoke", "location", "com.teddyhn.beary")
        run(*SIM, "launch", device, "com.teddyhn.beary",
            "-BearyScreenshotPage", "composer", "-BearyScreenshotSeed",
            "-BearyParity161", "-BearyParity161Clip", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh-Hans")
        await_marker(tmp, "editor", time.monotonic() + 20)
        run(*SIM, "io", device, "screenshot", str(output / "editor.png"), timeout=10)
        (tmp / "BearyParity161Clip-go-weather").touch(exist_ok=False)
        await_marker(tmp, "weather-mounted", time.monotonic() + 14)
        await_marker(tmp, "weather-finished", time.monotonic() + 8)
        run(*SIM, "io", device, "screenshot", str(output / "weather-rest.png"), timeout=10)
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


if __name__ == "__main__":
    main()
