#!/usr/bin/env python3
"""Run a CI command with a wall-clock deadline, including its process group.

xcodebuild can wedge before XCTest starts, where XCTest's own timeout cannot
help. On timeout emit a durable failure and kill this command group only.
"""
import os
import signal
import subprocess
import sys


def run(seconds, command):
    # macOS/Linux: the group excludes this supervising shell and other jobs.
    posix = os.name == "posix"
    child = subprocess.Popen(command, start_new_session=posix)
    try:
        return child.wait(timeout=seconds)
    except subprocess.TimeoutExpired:
        print(f"CI deadline exceeded ({seconds}s): {command[0]}", file=sys.stderr, flush=True)
        try:
            if posix:
                os.killpg(child.pid, signal.SIGTERM)
            else:
                child.terminate()
        except ProcessLookupError:
            pass
        try:
            child.wait(timeout=5)
        except subprocess.TimeoutExpired:
            pass
        # A descendant may still be alive after the group leader exits.
        try:
            if posix:
                os.killpg(child.pid, signal.SIGKILL)
            elif child.poll() is None:
                child.kill()
        except ProcessLookupError:
            pass
        child.wait(timeout=5)
        return 124


if __name__ == "__main__":
    if len(sys.argv) < 3 or not sys.argv[1].isdigit() or int(sys.argv[1]) <= 0:
        raise SystemExit("usage: run-bounded-ci-command.py SECONDS COMMAND [ARGS...]")
    code = run(int(sys.argv[1]), sys.argv[2:])
    raise SystemExit(code if code >= 0 else 128 - code)
