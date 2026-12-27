#!/usr/bin/env python3
"""ZIP source wiring + synthetic decode-count / format-priority model.
The Python fixture models dispatch, not the Swift parser or native memory use.
"""
import io
import json
import unittest
import zipfile
from collections import Counter
from pathlib import Path

source = (Path(__file__).resolve().parents[1] / "ios/App/App/BearyDiaryImport.swift").read_text()
probe = source.split("let reuseGenericJSONProbe", 1)[1].split("// 2. Markdown ZIP", 1)[0]
fallback = source.split("// 3b. 通用猜 JSON", 1)[1].split("// 4. 嵌套包", 1)[0]
gate = source.split("private static func genericZIPJSONResult(", 1)[1].split("private static func parseGenericJSON(", 1)[0]
assert all(f'lower.hasSuffix("{ext}")' in probe for ext in (".md", ".html", ".htm", ".csv"))
assert probe.count("JSONSerialization.jsonObject(with: entryData)") == 1
assert "reuseGenericJSONProbe && provisionalGenericJSON == nil" in probe
assert "autoreleasepool" in probe and "autoreleasepool" in fallback
assert probe.index("BearyImportProtection.uniqueJSONKeys(entryData)") < probe.index("parseDayOne(rawEntries")
assert probe.index("BearyImportProtection.wrapperAllowsRows(dict)") < probe.index("parseDayOne(rawEntries")
assert "return (rejectedJSONProtection(object), nil)" in probe
assert probe.index("if let dayOne = probe.dayOne { return dayOne }") < probe.index("provisionalGenericJSON = probe.generic")
assert "needsGeneric ? genericZIPJSONResult(object, data: entryData) : nil" in probe
assert fallback.index("if reuseGenericJSONProbe") < fallback.index("if let result = provisionalGenericJSON { return result }") < fallback.index("} else {") < fallback.index("JSONSerialization.jsonObject")
assert "genericZIPJSONResult(object, data: fileData)" in fallback
assert gate.index("!BearyImportProtection.uniqueJSONKeys(data)") < gate.index("return rejectedJSONProtection(object)") < gate.index("return parseGenericJSON(object)")
assert source.index("let rejectedLines = rejectedZIPJSONLines(in: textFiles)") < source.index("let reuseGenericJSONProbe") < source.index("// 2. Markdown ZIP") < source.index("// 3. 通用 HTML") < source.index("// 3a. 通用猜 CSV") < source.index("// 3b. 通用猜 JSON")


def archive(files):
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w") as writer:
        for name, content in files:
            writer.writestr(name, content)
    with zipfile.ZipFile(io.BytesIO(buffer.getvalue())) as reader:
        return [(name.lower(), reader.read(name)) for name in reader.namelist()]


def model(files, optimized):
    """Only route contracts and one candidate count; not Foundation decoding."""
    counts = Counter()
    files = archive(files)
    competing = any(name.endswith((".md", ".html", ".htm", ".csv")) for name, _ in files)
    reuse = optimized and not competing

    def decode(name, raw):
        counts[name] += 1
        duplicate = False

        def pairs(items):
            nonlocal duplicate
            d = {}
            for key, value in items:
                duplicate |= key in d
                d[key] = value
            return d
        try:
            obj = json.loads(raw, object_pairs_hook=pairs)
        except (ValueError, UnicodeDecodeError):
            return None, False
        return obj, duplicate

    def rows(obj):
        if isinstance(obj, list) and all(isinstance(x, dict) for x in obj):
            return obj
        if isinstance(obj, dict):
            for key in ("entries", "diaries", "posts", "items"):
                if isinstance(obj.get(key), list) and all(isinstance(x, dict) for x in obj[key]):
                    return obj[key]
        return None

    def protected_wrapper(obj):
        return isinstance(obj, dict) and "security_settings" in obj

    def generic(name, obj, duplicate):
        r = rows(obj)
        if r is None:
            return None
        if duplicate or protected_wrapper(obj):
            return "rejected", name
        # A structurally recognized array returns even when every row is skipped.
        return "generic", name, tuple((x.get("text"), x.get("faceLocked", False)) for x in r if "security_settings" not in x)

    candidate = None
    for name, raw in files:
        if not name.endswith(".json"):
            continue
        obj, duplicate = decode(name, raw)
        if isinstance(obj, dict) and isinstance(obj.get("entries"), list) and any(isinstance(x, dict) and isinstance(x.get("creationDate"), str) for x in obj["entries"]):
            return (("rejected" if duplicate or protected_wrapper(obj) else "dayOne"), name), counts
        if reuse and candidate is None:
            candidate = generic(name, obj, duplicate)
    for extset in ((".md",), (".html", ".htm"), (".csv",)):
        for name, raw in files:
            if name.endswith(extset) and raw == b"recognized synthetic":
                return ("other", name), counts
    if reuse:
        return candidate, counts
    for name, raw in files:
        if name.endswith(".json"):
            obj, duplicate = decode(name, raw)
            result = generic(name, obj, duplicate)
            if result is not None:
                return result, counts
    return None, counts


class ProbeTests(unittest.TestCase):
    def compare(self, files):
        old, old_counts = model(files, False)
        new, new_counts = model(files, True)
        self.assertEqual(old, new)
        return old, old_counts, new_counts

    def test_json_only_all_read_once(self):
        result, old, new = self.compare([
            ("broken.json", b"{"),
            ("unknown.json", b'{"unmapped":"fixture"}'),
            ("ordinary.json", b'[{"date":"2026-01-01","text":"fixture","faceLocked":true}]'),
            ("later.json", b'[{"date":"2026-01-02","text":"later fixture"}]'),
        ])
        self.assertEqual(result, ("generic", "ordinary.json", (("fixture", True),)))
        self.assertEqual(old["ordinary.json"], 2)
        self.assertTrue(all(n == 1 for n in new.values()))

    def test_later_dayone_overrides_first_fallback(self):
        result, _, new = self.compare([
            ("generic.json", b'[]'),
            ("dayone.json", b'{"entries":[{"creationDate":"2026-01-01","text":"fixture"}]}'),
        ])
        self.assertEqual(result, ("dayOne", "dayone.json"))
        self.assertEqual(new, {"generic.json": 1, "dayone.json": 1})

    def test_first_rejection_is_a_result_not_nil(self):
        for raw in (b'{"items":[{"text":"fixture"}],"security_settings":false}',
                    b'{"items":[{"faceLocked":true,"faceLocked":false}]}'):
            with self.subTest(raw=raw):
                result, _, new = self.compare([("rejected.json", raw), ("later.json", b'[]')])
                self.assertEqual(result, ("rejected", "rejected.json"))
                self.assertEqual(new, {"rejected.json": 1, "later.json": 1})
                result, _, _ = self.compare([("rejected.json", raw),
                    ("dayone.json", b'{"entries":[{"creationDate":"2026-01-01"}]}')])
                self.assertEqual(result, ("dayOne", "dayone.json"))

    def test_protected_dayone_still_outranks_generic(self):
        result, _, _ = self.compare([("first.json", b'[]'),
            ("dayone.json", b'{"entries":[{"creationDate":"2026-01-01"}],"security_settings":true}')])
        self.assertEqual(result, ("rejected", "dayone.json"))

    def test_mixed_priority_and_delayed_fallback(self):
        for ext in ("md", "html", "htm", "csv"):
            with self.subTest(ext=ext):
                result, old, new = self.compare([("generic.json", b'[]'), (f"higher.{ext}", b"recognized synthetic")])
                self.assertEqual(result, ("other", f"higher.{ext}"))
                self.assertEqual(old, new)
                result, old, new = self.compare([("generic.json", b'[]'), (f"higher.{ext}", b"unrecognized fixture")])
                self.assertEqual(result, ("generic", "generic.json", ()))
                self.assertEqual(old, new)
                self.assertEqual(new["generic.json"], 2)

    def test_unknown_and_corrupt_still_no_result(self):
        result, old, new = self.compare([("unknown.json", b'{"fixture":"unknown"}'), ("broken.json", b'{')])
        self.assertIsNone(result)
        self.assertEqual(old, {"unknown.json": 2, "broken.json": 2})
        self.assertEqual(new, {"unknown.json": 1, "broken.json": 1})


if __name__ == "__main__":
    unittest.main()
