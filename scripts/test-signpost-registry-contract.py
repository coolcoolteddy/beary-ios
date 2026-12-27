#!/usr/bin/env python3
"""Signpost registry contract: every BearyPerf interval name lives in the
BearyLog.swift registry table, call sites use constants only, and every
registered name has at least one call site. Static text contract; actual
interval timing is measured in Instruments on device."""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "ios/App/App"
REGISTRY_FILE = APP / "BearyLog.swift"

CONST_RE = re.compile(r"static let (\w+): StaticString = \"([^\"]+)\"")
NAME_RE = re.compile(r"^[a-z][a-zA-Z]*(\.[a-z][a-zA-Z]*)+$")
CALL_RE = re.compile(r"BearyPerf\.(begin|measure)\(([^)]*)\)")
USE_RE = re.compile(r"BearyPerf\.Name\.(\w+)|(?<![\w.])Name\.(\w+)")


def registry():
    source = REGISTRY_FILE.read_text()
    table = source.split("enum Name {", 1)[1].split("\n    }", 1)[0]
    return dict(CONST_RE.findall(table))


def swift_sources():
    return {p.name: p.read_text() for p in sorted(APP.glob("*.swift"))}


class SignpostRegistryContracts(unittest.TestCase):
    def test_registry_names_unique_and_well_formed(self):
        names = registry()
        self.assertGreaterEqual(len(names), 19)
        self.assertEqual(len(names), len(set(names.values())),
                         "duplicate interval name in registry")
        for const, value in names.items():
            self.assertRegex(value, NAME_RE, f"{const} = {value!r}")

    def test_no_bare_string_call_sites(self):
        for file_name, source in swift_sources().items():
            for kind, arg in CALL_RE.findall(source):
                self.assertNotIn(
                    '"', arg,
                    f"{file_name}: BearyPerf.{kind} takes a bare string "
                    f"literal; register it in BearyPerf.Name first")

    def test_every_registered_name_is_used(self):
        used = set()
        for file_name, source in swift_sources().items():
            for external, internal in USE_RE.findall(source):
                if external:
                    used.add(external)
                elif file_name == REGISTRY_FILE.name:
                    # Bare Name.x is only BearyPerf's own table reference
                    # inside BearyLog.swift (cold-launch interval).
                    used.add(internal)
        for const in registry():
            self.assertIn(const, used,
                          f"BearyPerf.Name.{const} registered but never used")

    def test_no_unregistered_name_used(self):
        registered = set(registry())
        for file_name, source in swift_sources().items():
            for external, _ in USE_RE.findall(source):
                if external:
                    self.assertIn(
                        external, registered,
                        f"{file_name}: BearyPerf.Name.{external} not in registry")

    def test_cold_launch_interval_is_paired(self):
        sources = swift_sources()
        joined = "\n".join(sources.values())
        self.assertIn("BearyPerf.beginColdLaunch()", joined)
        # First screen shown, scene disconnect, and the non-window-scene
        # early return each close the cold-launch interval.
        self.assertGreaterEqual(joined.count("BearyPerf.endColdLaunch()"), 3)


if __name__ == "__main__":
    unittest.main()
