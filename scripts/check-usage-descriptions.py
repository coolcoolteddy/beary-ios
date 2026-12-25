#!/usr/bin/env python3
"""Fail CI when any Info.plist *UsageDescription key is missing a non-empty
Chinese or English localization.

The App currently declares eight permission purpose strings in Info.plist.
Each key must also appear in InfoPlist.xcstrings with non-empty zh-Hans and
en values. Info.plist itself must keep a non-empty fallback string.

Exit 0 when complete; exit 1 on any missing or empty value.
"""
from __future__ import annotations

import json
import plistlib
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
INFO_PLIST = ROOT / "ios/App/App/Info.plist"
INFO_PLIST_STRINGS = ROOT / "ios/App/App/InfoPlist.xcstrings"
REQUIRED_LANGS = ("zh-Hans", "en")


def usage_keys_from_plist(path: Path) -> dict[str, str]:
    with path.open("rb") as handle:
        payload = plistlib.load(handle)
    keys = {
        key: value
        for key, value in payload.items()
        if isinstance(key, str) and key.endswith("UsageDescription")
    }
    return keys


def localized_value(entry: object, language: str) -> str | None:
    if not isinstance(entry, dict):
        return None
    localizations = entry.get("localizations")
    if not isinstance(localizations, dict):
        return None
    localization = localizations.get(language)
    if not isinstance(localization, dict):
        return None
    unit = localization.get("stringUnit")
    if not isinstance(unit, dict):
        return None
    value = unit.get("value")
    if not isinstance(value, str):
        return None
    return value


def main() -> int:
    errors: list[str] = []
    if not INFO_PLIST.is_file():
        print(f"MISSING Info.plist: {INFO_PLIST}")
        return 1
    if not INFO_PLIST_STRINGS.is_file():
        print(f"MISSING InfoPlist.xcstrings: {INFO_PLIST_STRINGS}")
        return 1

    plist_keys = usage_keys_from_plist(INFO_PLIST)
    catalog = json.loads(INFO_PLIST_STRINGS.read_text(encoding="utf-8"))
    strings = catalog.get("strings")
    if not isinstance(strings, dict):
        print("InfoPlist.xcstrings is missing a strings object")
        return 1

    print(f"Info.plist *UsageDescription keys ({len(plist_keys)}):")
    for key in sorted(plist_keys):
        print(f"  - {key}")

    if len(plist_keys) != 8:
        errors.append(
            f"expected 8 *UsageDescription keys in Info.plist, found {len(plist_keys)}"
        )

    for key, plist_value in sorted(plist_keys.items()):
        if not isinstance(plist_value, str) or not plist_value.strip():
            errors.append(f"{key}: Info.plist value is missing or empty")
        entry = strings.get(key)
        if entry is None:
            errors.append(f"{key}: missing from InfoPlist.xcstrings")
            continue
        for language in REQUIRED_LANGS:
            value = localized_value(entry, language)
            if value is None:
                errors.append(f"{key}: missing {language} localization")
            elif not value.strip():
                errors.append(f"{key}: {language} localization is empty")

    extra_catalog_keys = sorted(
        key
        for key in strings
        if isinstance(key, str)
        and key.endswith("UsageDescription")
        and key not in plist_keys
    )
    for key in extra_catalog_keys:
        errors.append(f"{key}: present in InfoPlist.xcstrings but not in Info.plist")

    if errors:
        print("RESULT: FAIL -- UsageDescription localizations incomplete:")
        for item in errors:
            print(f"  - {item}")
        return 1

    print(
        "RESULT: OK -- all Info.plist *UsageDescription keys have non-empty "
        "zh-Hans and en localizations."
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
