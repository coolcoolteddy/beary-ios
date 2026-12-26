"""Source contracts for production wiring. File behavior is covered by BearyPendingFileReceiptTests."""
from pathlib import Path
import unittest


app = Path(__file__).resolve().parents[1] / "ios/App/App"


def source(part):
    return (app / ("BearyEntrySync" + part + ".swift")).read_text(encoding="utf-8")


class PendingRefetchTests(unittest.TestCase):
    def ordered(self, body, *parts):
        offset = 0
        for part in parts:
            found = body.find(part, offset)
            self.assertGreaterEqual(found, 0, part)
            offset = found + len(part)

    def test_no_id_only_retirement(self):
        for part in ["Diary", "Helpers", "Refetch"]:
            self.assertNotRegex(source(part), r"(remove|save|load)PendingPublishRefetch\(")
        self.assertNotIn("upsertEntry(", source("Refetch"))
        self.ordered(source("Helpers"), "func upsertPublished", "RefetchOwner(",
                     "RowSnapshot.capture()", "fetchEntryOnRoad(", "source?.current() == true",
                     "road.current()", "fetched.id == entryId", "upsertEntry(")

    def test_original_ownership_and_fresh_attempt(self):
        self.ordered(source("Kick"), "let refetchOwner = RefetchOwner(", "queue.async",
                     "if refetchOwner.current()", "drainPendingRefetch(owner: refetchOwner")
        self.ordered(source("Refetch"), "func drainPendingRefetch", "pendingFile(",
                     "force || $0.attempts <", "RowSnapshot.capture()", "refetchOriginals(",
                     "strictPeopleBlockedIds", "strictPeopleTrashIds", "originals.count == 1",
                     "sequence: diaryWriteSequence", "let road: RefetchRoad = refetchRoad(", "RefetchRoad.permitsPending(",
                     "road.current() else { continue }", "work.index(after: index)", "refetchAttempts.begin(",
                     "owner.current() && source.current()", "self.diaryWriteSequence == sequence",
                     "road.current()", "readCommittedEntry(", "owner.commit(source, road: road",
                     "self.fetchNext(rest, file: next", "legTimeoutSeconds", "fetchEntryOnRoad(",
                     "self?.queue.async", "self?.refetchAttempts.finish(")
        self.ordered(source("Refetch"), "func begin(", "guard active[accountId] == nil",
                     "let attempt = UUID()", "active[accountId] = (attempt", "guard current()",
                     "file.settle(item", "primary: primary()", "commit: commit", "advance(next)")

    def test_scoped_owner(self):
        body = source("Refetch").partition("private func fetchNext(")[2].partition("private func startRefetch(")[0]
        self.ordered(body, "owner: RefetchOwner", "let road: RefetchRoad = refetchRoad(",
                     "accountId: owner.accountId)", "startRefetch(", "owner: owner")
        self.assertNotIn("accountId: accountId", body)
        self.assertIn("func refetchRoad(id: String, accountId: Int) -> RefetchRoad", source("Road"))

    def test_no_offline_echo(self):
        self.ordered(source("Road"), "static func permitsPending(", "BearyLANIdMap.isLanId(original.id)",
                     "if kind == .local { return original.isDeviceOnly && !peerOnly }",
                     "if original.isDeviceOnly { return false }", "if peerOnly { return kind == .lan }",
                     "return kind == .lan || kind == .iCloud")
        self.ordered(source("Store"), "func matchesRefetch", "RefetchRoad.permitsPending(",
                     "if kind == .local", "func settle(", "RefetchRoad.permitsPending(",
                     "sameModels([original], [primary])", "if matchesRefetch(")

    def test_watchdog_single_winner(self):
        self.ordered(source("Refetch"), "legTimeoutSeconds", "refetchAttempts.timeout(",
                     "fetchEntryOnRoad(", "refetchAttempts.finish(", "func timeout(",
                     "finish(accountId: accountId, attempt: attempt, result: .failure(.network(URLError(.timedOut))))",
                     "func finish(", "slot.id == attempt", "active.removeValue(forKey: accountId)", "slot.complete(result)")
        self.ordered(source("Store"), "func settle(", "guard item.attempts < publishRefetchMaxAttempts",
                     "current.bytes == bytes, sameFile()", "commit({ sameFile() })", "return self",
                     "next[index].attempts += 1", "return replace(next, commit: commit)")

    def test_ck_projection(self):
        mapping = (app / "BearyCloudKitMapping.swift").read_text(encoding="utf-8")
        self.ordered(mapping, "func refetchDefaults(", "entry.tags?.isEmpty", "entry.images?.isEmpty",
                     "entry.imgDims?.isEmpty", "entry.liveVideos?.isEmpty", "entry.archived == 0",
                     "entry.faceLocked == 0", "func refetchProjection(", "refetchDefaults(original)",
                     'expected.content = original.content ?? ""', "private static func writeEntryFields(",
                     '["content": entry.content ?? ""]', "!tags.isEmpty", "!images.isEmpty",
                     "!imgDims.isEmpty", "!liveVideos.isEmpty", "archived != 0", "faceLocked != 0")
        self.ordered(source("Store"), "func matchesRefetch", "sameModels([original], [primary])",
                     "if kind == .iCloud", "BearyCloudKitRecord.refetchProjection(original)",
                     "BearyCloudKitRecord.refetchDefaults(fetched)")

    def test_commit_is_fenced(self):
        self.ordered(source("Refetch"), "matchesRefetchOwner", "currentSessionGeneration == session",
                     "rowOwnerGeneration == owner", "acceptsLocalMutation(mutation)", "currentClearEpoch == clear",
                     "== purge", "== bucket", "withLocalMutation(mutation)", "installRefetch(",
                     "withRefetchEpochs(", "tryPerformIfActive", "road.withSameConnection")
        self.ordered(source("Road"), "struct RefetchRoad", "identity?.isCurrent(transport: transport)",
                     "lan.lock.try()", "lan.currentConnection === connection", "peerDeviceId == peer")
        self.ordered(source("Store"), "func installRefetch", "source.current(), authorized()",
                     "performIfPeopleExposureCurrent", "writers == 0", "retirement == checked", "return install()")

    def test_exact_receipt_or_keep(self):
        self.ordered(source("Store"), "func matchesRefetch", "case .success(let fetched)",
                     "fetched.id == original.id", "fetched.createdAt == created", "fetched.updatedAt == version",
                     "sameModels([original], [primary])", "sameModels([expected], [fetched])",
                     "func settle(", "items.firstIndex(of: item)", "if matchesRefetch(", "next.remove(at: index)",
                     "guard item.attempts < publishRefetchMaxAttempts else {", "commit({ sameFile() })", "return self",
                     "next[index].attempts += 1", "return replace(next, commit: commit)")

    def test_strict_queue_and_atomic_install(self):
        self.ordered(source("Store"), "struct PendingFile", "decodeArrayForCompleteExport",
                     "count == rows.count", "memberCount(data) == memberCount(encoded)",
                     "static func read(", '".bad-"', "errno == ENOENT", "FileHandle(forReadingFrom:",
                     "held.st_dev == live.st_dev", "held.st_ino == live.st_ino", "enqueuedAtMs + 1",
                     "func replace(", "Self.decode(data) == rows", "current.bytes == bytes, sameFile()",
                     "commit({ sameFile() && Darwin.rename(", "result.bytes == data")

    def test_full_swap_carries_pending_bytes(self):
        self.ordered(source("Store"), "guard stagePendingRefetch(from: liveDir, to: staging)",
                     "moveItem(at: liveDir, to: backup)", "moveItem(at: staging, to: liveDir)",
                     "static func stagePendingRefetch", 'publishRefetchFileName + ".bad-"',
                     "copyItem(at: source, to: target)", "Data(contentsOf: source) == Data(contentsOf: target)")


if __name__ == "__main__":
    unittest.main()
