#!/usr/bin/env python3
"""Static production hookup + synthetic LRU policy; no Swift runtime claimed."""
from pathlib import Path

root = Path(__file__).resolve().parents[1]
s = (root / "ios/App/App/BearyEntrySyncStore.swift").read_text()
cache = s.split("struct DayReadCache {", 1)[1].split("private static var dayCache", 1)[0]
load = s.split("static func loadDay(accountId:", 1)[1].split("static func loadAllEntries(", 1)[0]
assert "init(capacity: Int = 512)" in cache
assert "records[key] == nil, records.count >= capacity" in cache
assert "records.min(by: { $0.value.lastAccess < $1.value.lastAccess })" in cache
assert "records.removeValue(forKey: oldest)" in cache and "removeAll()" not in cache
assert "record.fingerprint == fingerprint" in cache
assert "record.lastAccess = clock" in cache and "records[key] = record" in cache
assert not any(term in cache for term in ("FileManager", "Data(contentsOf", "NSLock()", "sorted("))
assert "primaryDirectory: primary?.path" in load and "backupDirectory: backup?.path" in load
assert "dayFileFingerprint(primary: primary, backup: backup" in load
assert load.index("let fingerprint =") < load.index("dayCacheLock.lock()") < load.index("dayCache.lookup(cacheKey, fingerprint: fingerprint)") < load.index("dayCacheLock.unlock()") < load.index("return cached.entries")
assert load.index("loadDayFile(dayKey: dayKey, directory: primary)") < load.index("loadDayFile(dayKey: dayKey, directory: backup)") < load.index("dayCache.store(cacheKey, fingerprint: fingerprint, entries: result)")
assert "entry.isMine = true" in load and "entry.placeholder = nil" in load
assert "legacyAccountDir(accountId: localBucketAccountId)" in s
assert "static let localBucketAccountId = -1" in s
assert "return part(primary) + \"|\" + part(backup)" in s


class Model:
    def __init__(self, capacity):
        self.capacity = capacity
        self.clock = 0
        self.records = {}

    def lookup(self, key, fingerprint):
        record = self.records.get(key)
        if record is None or record[0] != fingerprint:
            return None
        self.clock += 1
        self.records[key] = (record[0], record[1], self.clock)
        return self.records[key]

    def store(self, key, fingerprint, entries):
        if key not in self.records and len(self.records) >= self.capacity:
            self.records.pop(min(self.records, key=lambda k: self.records[k][2]))
        self.clock += 1
        self.records[key] = (fingerprint, entries, self.clock)


def key(day, primary="fixture/a", backup="fixture/a.bak"):
    return primary, backup, day


cache_model = Model(512)
for day in range(512):
    cache_model.store(key(day), "initial", [])
for day in range(512, 2048):
    assert cache_model.lookup(key(0), "initial") is not None
    cache_model.store(key(day), "initial", [])
    assert len(cache_model.records) == 512
assert cache_model.lookup(key(0), "initial") is not None
assert cache_model.lookup(key(1), "initial") is None
assert cache_model.lookup(key(2047), "initial") is not None
cache_model.store(key(2047), "changed", None)
assert len(cache_model.records) == 512
assert cache_model.lookup(key(2047), "initial") is None
assert cache_model.lookup(key(2047), "changed")[1] is None
assert cache_model.lookup(key(2047, primary="fixture/b"), "changed") is None
assert cache_model.lookup(key(2047, backup="fixture/b.bak"), "changed") is None
print("day cache source wiring and bounded synthetic LRU contract passed")
