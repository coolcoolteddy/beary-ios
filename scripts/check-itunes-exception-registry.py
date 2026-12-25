#!/usr/bin/env python3
"""Fail when an itunes.apple.com direct connect is unregistered or the
registry entry is missing trigger / send / receive / fallback.

The registry lives in docs/local-first.md under 「直连例外：itunes.apple.com」.
Exit 0 when every production Swift occurrence is covered by a complete entry
and every such line carries a local-first allow comment. Exit 1 otherwise.
"""
from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
REGISTRY = ROOT / "docs/local-first.md"
HOST = "itunes.apple.com"
SECTION_TITLE = "## 直连例外：itunes.apple.com"
REQUIRED_FIELDS = ("host", "trigger", "send", "receive", "fallback")
SWIFT_ROOTS = (
    ROOT / "ios/App/App",
    ROOT / "ios/App/BearyWidget",
    ROOT / "ios/App/BearyWatch",
    ROOT / "ios/App/BearyWatchWidget",
    ROOT / "ios/App/BearyShareExtension",
)
ALLOW_RE = re.compile(r"//\s*local-first:\s*allow\s+\S")
FIELD_RE = re.compile(r"^-\s*(host|trigger|send|receive|fallback):\s*(.*)$")


def registry_section(text: str) -> str | None:
    start = text.find(SECTION_TITLE)
    if start < 0:
        return None
    rest = text[start + len(SECTION_TITLE):]
    nxt = re.search(r"^## ", rest, re.M)
    return rest if nxt is None else rest[: nxt.start()]


def field_values(section: str) -> dict[str, str]:
    values: dict[str, str] = {}
    for line in section.splitlines():
        match = FIELD_RE.match(line.strip())
        if not match:
            continue
        values[match.group(1)] = match.group(2).strip()
    return values


def swift_hits() -> list[tuple[str, int, str]]:
    hits: list[tuple[str, int, str]] = []
    for root in SWIFT_ROOTS:
        if not root.is_dir():
            continue
        for path in sorted(root.rglob("*.swift")):
            try:
                lines = path.read_text(encoding="utf-8").splitlines()
            except OSError as exc:
                print(f"无法读取 {path}: {exc}", file=sys.stderr)
                raise SystemExit(2)
            rel = path.relative_to(ROOT).as_posix()
            for index, line in enumerate(lines, start=1):
                if HOST in line:
                    hits.append((rel, index, line))
    return hits


def main() -> int:
    if not REGISTRY.is_file():
        print(f"缺少登记文件 {REGISTRY.relative_to(ROOT)}", file=sys.stderr)
        return 1
    text = REGISTRY.read_text(encoding="utf-8")
    section = registry_section(text)
    hits = swift_hits()
    problems: list[str] = []

    if hits and section is None:
        problems.append(
            f"代码里有 {HOST} 直连，但 {REGISTRY.relative_to(ROOT)} 没有「{SECTION_TITLE}」"
        )
    if section is not None:
        values = field_values(section)
        for field in REQUIRED_FIELDS:
            if not values.get(field):
                problems.append(f"登记不完整：缺少 {field}")
        if values.get("host") and values["host"] != HOST:
            problems.append(f"登记 host 应为 {HOST}，实际为 {values['host']}")

    for rel, lineno, line in hits:
        if not ALLOW_RE.search(line):
            problems.append(f"{rel}:{lineno} 的 {HOST} 直连缺少 local-first allow 注释")

    if problems:
        print("itunes.apple.com 例外登记校验失败：", file=sys.stderr)
        for problem in problems:
            print(f"  - {problem}", file=sys.stderr)
        return 1

    print(
        f"itunes.apple.com 例外登记校验通过："
        f"{len(hits)} 处直连，trigger/send/receive/fallback 齐全。"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
