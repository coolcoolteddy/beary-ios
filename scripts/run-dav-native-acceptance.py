#!/usr/bin/env python3
"""Run four physical DAV writer tests using an explicit CoreTests plan.

Each method gets a newly created simulator because the archive has one
physical bucket regardless of the method's synthetic logical account.
This script never erases or uses an existing simulator.
"""
import json
import os
from pathlib import Path
import plistlib
import re
import signal
import subprocess
import sys
import uuid

ROOT = Path(__file__).resolve().parent.parent
BOUNDED = ROOT / "scripts" / "run-bounded-ci-command.py"
TARGET = "BearyCoreTests"
TESTS = (
    "DAVTerminalReceiptTests/testSharedWriterRejectsStaleRowAndTrash",
    "DAVRestoreAuthorityTests/testSharedQueueRestoreInterruptionAndPermanentDelete",
    "DAVRestoreAuthorityTests/testR18EveryPhysicalCutOnSharedWriter",
    "DAVDayPublicationTests/testR24SharedDayPurgeAfterInterruptedEdit",
)


def command(seconds, *args, capture=False, check=True):
    proc = subprocess.run(
        [sys.executable, str(BOUNDED), str(seconds), *map(str, args)],
        text=True, stdout=subprocess.PIPE if capture else None, check=check,
        cwd=ROOT,
    )
    return proc.stdout.strip() if capture else proc.returncode


def list_devices():
    return json.loads(command(30, "xcrun", "simctl", "list", "devices", "--json", capture=True))["devices"]


def core_targets(root):
    targets = [
        t for c in root.get("TestConfigurations", []) for t in c.get("TestTargets", [])
        if t.get("BlueprintName") == TARGET
    ]
    if not targets and isinstance(root.get(TARGET), dict):
        targets = [root[TARGET]]
    return targets


def build_plan(run_tag):
    # The ordinary "test" action does not guarantee an exported .xctestrun.
    # Never select a previous build from the cached DerivedData directory.
    derived = ROOT / f"build-dav-native-{run_tag}"
    derived.mkdir(exist_ok=False)
    command(420, "xcodebuild", "-project", "ios/App/App.xcodeproj",
            "-scheme", TARGET, "-configuration", "Debug",
            "-destination", "generic/platform=iOS Simulator",
            "CODE_SIGNING_ALLOWED=NO", "-parallel-testing-enabled", "NO",
            "build-for-testing", "-derivedDataPath", derived)
    return find_run(derived / "Build" / "Products")


def find_run(products):
    matches = []
    for path in products.glob("*.xctestrun"):
        if path.name.startswith("BearyCoreTests-DAV-disposable-"):
            continue
        with path.open("rb") as f:
            root = plistlib.load(f)
        if len(core_targets(root)) == 1:
            matches.append(path)
    if len(matches) != 1:
        raise RuntimeError(f"Expected one existing CoreTests xctestrun, found {len(matches)}")
    return matches[0]


def isolated_run(original, device):
    with original.open("rb") as f:
        root = plistlib.load(f)
    targets = core_targets(root)
    if len(targets) != 1:
        raise RuntimeError("Ambiguous CoreTests runner")
    # Copy rather than mutate the original run. Relative __TESTROOT__
    # references are preserved by placing the copy beside the original.
    env = targets[0].setdefault("EnvironmentVariables", {})
    env["BEARY_DISPOSABLE_TEST_HOST"] = "1"
    env["BEARY_DAV_DISPOSABLE_SIMULATOR"] = device
    path = original.with_name(f"BearyCoreTests-DAV-disposable-{device}.xctestrun")
    with path.open("xb") as f:
        plistlib.dump(root, f)
    return path


def run_one(original, test, ordinal, run_tag):
    before = list_devices()
    known = {v["udid"].upper() for devices in before.values() for v in devices}
    runtime, device_type = next(
        (runtime, v["deviceTypeIdentifier"])
        for runtime, devices in before.items() if ".iOS-" in runtime
        for v in devices if v.get("isAvailable") and v.get("name", "").startswith("iPhone")
        and v.get("deviceTypeIdentifier")
    )
    name = f"Beary-DAV-Acceptance-{run_tag}-{ordinal}"
    raw = command(45, "xcrun", "simctl", "create", name, device_type, runtime, capture=True)
    device = str(uuid.UUID(raw)).upper()
    if not re.fullmatch(r"[0-9A-F-]{36}", device) or device in known:
        raise RuntimeError("simctl did not identify a newly created device")
    after = list_devices()
    found = [v for v in after.get(runtime, []) if v["udid"].upper() == device]
    # Only a verified new unique, shut down device can enter cleanup scope.
    if len(found) != 1 or found[0].get("name") != name or found[0].get("state") != "Shutdown" or found[0].get("deviceTypeIdentifier") != device_type:
        raise RuntimeError("New simulator identity/state mismatch; no existing simulator touched")
    run = None
    try:
        print(f"DAV isolated acceptance {ordinal}: {test} on {device}", flush=True)
        command(120, "xcrun", "simctl", "bootstatus", device, "-b")
        run = isolated_run(original, device)
        result = ROOT / "build" / f"DAVNative-{run_tag}-{ordinal}.xcresult"
        if result.exists():
            raise RuntimeError("Unexpected preexisting DAV result bundle")
        command(240, "xcodebuild", "-test-timeouts-enabled", "YES",
                "-default-test-execution-time-allowance", "180",
                "-maximum-test-execution-time-allowance", "180",
                "-xctestrun", run, "-destination", f"platform=iOS Simulator,id={device},arch={os.uname().machine}",
                f"-only-testing:{TARGET}/{test}", "-parallel-testing-enabled", "NO",
                "-resultBundlePath", result, "test-without-building")
        summary = json.loads(command(30, "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", result, capture=True))
        if (summary.get("passedTests"), summary.get("failedTests"), summary.get("skippedTests")) != (1, 0, 0):
            raise RuntimeError(f"DAV acceptance did not execute exactly one passing test: {summary}")
    finally:
        try:
            if run is not None:
                run.unlink()
        finally:
            # The sole device in scope is the UUID created and verified above.
            command(20, "xcrun", "simctl", "shutdown", device, check=False)
            command(30, "xcrun", "simctl", "delete", device)


def main():
    run_tag = f'{os.environ["GITHUB_RUN_ID"]}-{os.environ["GITHUB_RUN_ATTEMPT"]}-{uuid.uuid4().hex[:8]}'
    if not re.fullmatch(r"[A-Za-z0-9_-]{1,80}-1-[a-f0-9]{8}", run_tag):
        raise RuntimeError("Invalid CI run identity")
    original = build_plan(run_tag)
    for ordinal, test in enumerate(TESTS, 1):
        run_one(original, test, ordinal, run_tag)
    print("DAV isolated acceptance: 4 passed, 0 failed, 0 skipped", flush=True)


def interrupted(signum, _frame):
    raise SystemExit(128 + signum)


if __name__ == "__main__":
    # Allow ordinary CI cancellation to unwind the current verified device.
    signal.signal(signal.SIGTERM, interrupted)
    signal.signal(signal.SIGINT, interrupted)
    main()
