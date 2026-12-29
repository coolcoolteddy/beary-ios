"""Exercise the actual migration scans with synthetic rows and a serial sync queue.

Run with Python 3 and Swift. No app launch, user directories or network services.
"""
import subprocess
from pathlib import Path

APP = Path(__file__).resolve().parents[1] / "ios/App/App"


def source(name):
    return (APP / f"Beary{name}.swift").read_text(encoding="utf-8")


def method(name, declaration):
    text = source(name)
    start = text.index("    " + declaration)
    return text[start:text.index("\n    }", start) + 6] + "\n"


def fixture():
    migration = source("DiaryVaultSheetViewController")
    start = migration.index("enum BearyHistoricalMediaMigration {")
    # Stop at the end of the two scans. Never run the historical URL converter.
    sweep = migration.index("    private static func sweep(", start)
    scan = migration[start:migration.index("    ///", start)] + """
    static func drain() { queue.sync {} }
    static func preserveAndScanMediaCache() -> [String: [Int]] { dims }
""" + migration[sweep:migration.index("        guard accountId > 0 else", sweep)] + "    }\n}\n"
    store = "".join(method("EntrySyncStore", "static func " + name + "(") for name in (
        "isContentHashMediaKey", "overlayingLocalHashMedia",
        "recoverHashMediaFromBackup", "rescueOrphanHashMedia"))
    return """
import Foundation
struct Entry {
    var id: String? = "fixture", updatedAt: Int? = 1, createdAt: Int? = 1
    var images: [String]?, imgDims: [String: [Int]]?, liveVideos: [String: String]?
    var videoKey: String?, videoPosterKey: String?, videoUrl: String?, videoPosterUrl: String?
    var localOrigin: Bool?
    var isLocalOnly: Bool { localOrigin == true }
}
extension Date { static var nowMs: Int { 1000 } }
enum BearyLog { static func debug(tag: String, _ format: String, _ args: CVarArg...) {} }
let hash = String(repeating: "a", count: 64)
var live = [Entry()], backup = [Entry()], dims = [String: [Int]]()
var writes = 0, failWrite = false
// R7 also surrounds both store scans with a lease. This fixture models admission only.
enum BearyForwardGate {
    static func enter() -> Bool { true }
    static func leave() {}
}
enum BearyEntrySyncStore {
    static let localBucketAccountId = -1
    static func accountDir(accountId: Int) -> Int? { 1 }
    static func backupDir(accountId: Int) -> Int? { 2 }
    static func dayKeys(in directory: Int) -> [String] { ["day"] }
    static func loadDayFile(dayKey: String, directory: Int) -> [Entry]? { directory == 1 ? live : backup }
    static func saveDay(accountId: Int, dayKey: String, entries: [Entry]) -> Bool {
        dispatchPrecondition(condition: .onQueue(BearyEntrySync.shared.queue))
        writes += 1
        if !failWrite { live = entries }
        return !failWrite
    }
""" + store + "}\n" + scan + """
final class BearyEntrySync {
    static let shared = BearyEntrySync()
    let queue = DispatchQueue(label: "fixture.entry")
    var diaryWriteSequence = 0
    var purgeGenerationByAccount = [Int: Int]()
    let purgeGenerationLock = NSLock()
""" + method("EntrySyncRefetch", "func purgeGeneration(") + method(
        "EntrySyncHelpers", "func runDiskWrite(") + method(
        "EntrySyncHelpers", "func runDiaryDiskWrite(") + "}\n"


if __name__ == "__main__":
    tests = """
let sync = BearyEntrySync.shared
func check(_ name: String, _ expected: Int) {
    writes = 0
    let before = sync.queue.sync { sync.diaryWriteSequence }
    BearyHistoricalMediaMigration.run(accountId: 17)
    BearyHistoricalMediaMigration.drain()
    let delta = sync.queue.sync { sync.diaryWriteSequence } - before
    print(name, "writes", writes, "sequence delta", delta)
    precondition(delta == expected && writes == expected, name)
}
check("empty", 0)
dims = [hash: [2,3]]
check("unreferenced bytes without matching rows", 0)
live = [Entry(imgDims: ["old": [2,3]]), Entry(id: "other", imgDims: ["old": [2,3]])]
check("ambiguous dimensions", 0)
live.removeLast()
failWrite = true
check("orphan write failed", 1)
failWrite = false
check("orphan restored", 1)
check("orphan rescan", 0)
live = [Entry()]
backup = [Entry(images: [hash])]
failWrite = true
check("backup write failed", 1)
failWrite = false
check("backup restored", 1)
check("backup rescan", 0)
"""
    subprocess.run(["swift", "-"], input=fixture() + tests, text=True, check=True)
