#!/usr/bin/env python3
"""Quote positive-cache contract; execute extracted Swift when a compiler is installed."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
from collections import OrderedDict

ROOT = Path(__file__).resolve().parents[1]
SOURCE = (ROOT / "ios/App/App/BearyNativeHelpers.swift").read_text(encoding="utf8")
RESOLVER = SOURCE.split("enum BearyQuoteLocalResolver {", 1)[1].split("\n}\n", 1)[0]


class QuoteCacheContract(unittest.TestCase):
    def test_all_positive_cache_paths_share_bounded_lru(self):
        self.assertIn("private static var cache = PositiveCache()", RESOLVER)
        self.assertIn("private static let capacity = 48", RESOLVER)
        self.assertEqual(RESOLVER.count("cache.entry(for: quoteId)"), 2)
        self.assertEqual(RESOLVER.count("cache.insert(local, for: quoteId)"), 1)
        self.assertIn("if local.isContentVisible {\n                        cache.insert", RESOLVER)
        self.assertIn("cache.remove(quoteId)", RESOLVER)
        self.assertIn("cache = PositiveCache()", RESOLVER)
        self.assertIn("guard let entry = entries[id] else { return nil }", RESOLVER)
        self.assertIn("recency.removeAll { $0 == id }", RESOLVER)
        self.assertIn("recency.append(id)", RESOLVER)
        self.assertIn("entries.removeValue(forKey: recency.removeFirst())", RESOLVER)
        self.assertIn("recency.count == Self.capacity", RESOLVER)

    def test_existing_resolution_and_invalidation_routing(self):
        for token in (
            "if inFlight[quoteId] != nil {\n            inFlight[quoteId]?.append(completion)",
            "inFlight[quoteId] = [completion]",
            "DispatchQueue.global(qos: .userInitiated).async",
            "accountId: SessionManager.localAccountId, byIds: [quoteId]",
            ".first(where: { $0.id == quoteId })",
            "DispatchQueue.main.async",
            "let callbacks = inFlight.removeValue(forKey: quoteId) ?? []",
            "result = .hidden", "result = .missing", "callbacks.forEach { $0(result) }",
        ):
            self.assertIn(token, RESOLVER)
        self.assertLess(RESOLVER.index("if let cached = cache"), RESOLVER.index("if inFlight"))
        invalidation = RESOLVER.split("static func invalidate(quoteId:", 1)[1]
        self.assertNotIn("inFlight", invalidation)

    def test_independent_lru_behavior_model(self):
        cache = OrderedDict()
        for index in range(1000):
            if index == 48:
                cache.move_to_end(0)
            cache[index] = index
            if len(cache) > 48:
                cache.popitem(last=False)
            self.assertLessEqual(len(cache), 48)
            if index == 48:
                self.assertIn(0, cache)
                self.assertNotIn(1, cache)
        self.assertEqual(list(cache), list(range(952, 1000)))
        self.assertEqual(cache.pop(952), 952)
        cache.clear()
        self.assertEqual(len(cache), 0)

    @unittest.skipUnless(shutil.which("swift"), "Swift executable not available")
    def test_extracted_actual_swift_with_synthetic_entries(self):
        body = RESOLVER.split("private struct PositiveCache {", 1)[1].split(
            "\n    private static var cache", 1)[0]
        # Keep the production implementation unchanged; only substitute Entry's payload.
        script = "struct Entry: Equatable { let value: Int }\nstruct PositiveCache {" + body
        script += """
var cache = PositiveCache()
for i in 0..<48 { cache.insert(Entry(value: i), for: String(i)) }
precondition(cache.entry(for: "0") == Entry(value: 0))
cache.insert(Entry(value: 48), for: "48")
precondition(cache.entry(for: "1") == nil)
precondition(cache.entry(for: "0") == Entry(value: 0))
for i in 49..<1000 { cache.insert(Entry(value: i), for: String(i)) }
for i in 0..<952 { precondition(cache.entry(for: String(i)) == nil) }
for i in 952..<1000 { precondition(cache.entry(for: String(i)) == Entry(value: i)) }
cache.insert(Entry(value: 9000), for: "952")
precondition(cache.entry(for: "952") == Entry(value: 9000))
cache.insert(Entry(value: 1000), for: "1000")
precondition(cache.entry(for: "953") == nil)
cache.remove("952")
precondition(cache.entry(for: "952") == nil)
cache.remove("absent")
cache = PositiveCache()
for i in 0...1000 { precondition(cache.entry(for: String(i)) == nil) }
"""
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "quote_cache.swift"
            path.write_text(script, encoding="utf8")
            subprocess.run(["swift", str(path)], check=True, timeout=60)


if __name__ == "__main__":
    unittest.main()
