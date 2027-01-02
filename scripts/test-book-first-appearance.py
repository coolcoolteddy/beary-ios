#!/usr/bin/env python3
"""Linux Swift benchmark of production diary-book read logic; UIKit and accounts are fixtures."""
import sys
from pathlib import Path
from tempfile import TemporaryDirectory
from subprocess import run

root = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(__file__).resolve().parents[1]
app = root / "ios/App/App"

def src(file, start, end):
    text = (app / (file + ".swift")).read_text()
    begin = text.index(start)
    return text[begin:text.index(end, begin)]

entry = src("BearyAPIModels","struct Entry: Codable", "/// 标签完整版")
reload = src("BearyDiaryBookEntriesViewController","    private func reload()", "    private func refreshEmptyState()")
# NSString localizedStringWithFormat is Apple-only; count value stays tested.
reload = reload.replace('NSString.localizedStringWithFormat(NSLocalizedString("books.count", comment: "") as NSString, entries.count) as String', 'String(entries.count)')
page = "BearyDiaryBookEntriesViewController"
store = "BearyEntrySyncStore"
harness = r'''
import Foundation
extension Data { func writeAtomically(to url: URL) throws { try write(to:url, options:.atomic) } }
extension FileManager { static func ensureDirectory(at url:URL) throws { try FileManager.default.createDirectory(at:url,withIntermediateDirectories:true) } }
struct BearyDiarySongSync: Codable {}
enum BearyBeijingDay {
    static func timeZone(tzName: String?) -> TimeZone { .autoupdatingCurrent }
    static func calendar(tzName: String?) -> Calendar { .current }
    static func dayKey(ofMs: Int, tzName: String?) -> String? { nil }
}
''' + src("BearyAPIModels","struct EmoteCount:", "extension Quote") + entry + r'''
struct BearyDiaryBook { let id: String }
''' + src("BearyDiaryBookCoverView","enum BearyDiaryBookFilter","// The approved") + r'''
extension String { var droppingJSONSuffix: String { String(dropLast(".json".count)) } }
extension Date { init(millisecondsSince1970: Int) { self.init(timeIntervalSince1970: Double(millisecondsSince1970) / 1000) } }
extension FileManager {
''' + src("BearyColors","    func fileNames(in directory:", "    /// 拷／移覆盖目标") + r'''
}
enum BearyEntrySyncStore {
    static var directory: URL!
    static var reads = 0
    static let sharedPlainDecoder = JSONDecoder(), coderLock = NSLock()
    static func accountDir(accountId: Int) -> URL? { directory }
    static func backupDir(accountId: Int) -> URL? { directory.appendingPathComponent("backup") }
    static func resetCache() { dayCache = DayReadCache(); reads = 0 }
''' + src(store,"    private static func decodePlain<T:", "    /// schema 信封编解码") + src(
    store,"    private static func dayKeys(in directory:", "    /// D23：活盘任一日文件"
) + src(store,"    struct DayCacheKey:", "    /// A convenience quote") .replace(
    'static func loadAllEntries(accountId: Int, requireComplete: Bool = false) -> [Entry]? {',
    'static func loadAllEntries(accountId: Int, requireComplete: Bool = false) -> [Entry]? {\n        reads += 1'
) + src(store,"    static func loadReadableEntries(accountId: Int, requireCompletionMarker:", "    /// 按 id 取回日记") + src(
    store,"    static let completionMarkerName", "    /// Exposure proof"
) + src(store,"    static func isDayKey(_ key:", "    // MARK: - 分批同步进度") + r'''
}
enum BearyAuxStoreGuard {
''' + src("BearyProfileAssetsSync","    static func lastGoodURL(for url:", "    /// 成功写盘后存一份 last-good") + r'''
}
enum BearyDiaryBookStore {
    struct State: Codable { var assignments: [String:String] = [:] }
    static func fileURL(accountId: Int) -> URL? { BearyEntrySyncStore.directory.appendingPathComponent("books.json") }
''' + src("BearyDiaryBookStore","    static func completeExportState(accountId:", "    static func loadStateStrict") + src(
    "BearyDiaryBookStore","    static func visibleLocalEntries(accountId:", "\n}"
) + r'''
}
enum BearyPlusGate { static func canUsePlusFeature(user: Int?) -> Bool { false } }
enum SessionManager { static let shared = Self.sharedInstance; private static let sharedInstance = Instance(); struct Instance { let currentUser: Int? = nil } }
enum BearyDiaryPin { static let maxPinnedCount = 3 }
enum BearyBookmarkStore { static func currentOwner() -> Int { 1 } }
struct Picker { func bound(to: Int) -> Picker { self } }
final class Table { var reloadCount = 0; func reloadData() { reloadCount += 1 } }
final class Label { var text: String? }
extension Int { var id: Int { self } }
class Host {
    func viewDidLoad() {}
    func viewWillAppear(_ animated: Bool) {}
}
final class Page: Host {
    var responsePicker = Picker(), lockMenu = Picker()
    var filter: BearyDiaryBookFilter
    var entries: [Entry] = []
    var assignmentUnavailable = false
    let tableView = Table(), headerCountLabel = Label()
    init(filter: BearyDiaryBookFilter) { self.filter = filter }
    func refreshEmptyState() {}
    func installBatchSelect() {}
    override func viewDidLoad() {
        super.viewDidLoad()
''' + src(page,"        colCap.isActive = BearyDesktop.isWide(view.bounds.width)\n","    private func installBatchSelect()").split("\n",1)[1] + src(
    page,"    override func viewWillAppear", "    override func viewDidDisappear"
) + reload + src(page,"    private func pinnedFirstOrder(", "    /// 置顶／取消置顶行迁移") + r'''
}
func makeFixture(days: Int) throws -> URL {
    let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        .appendingPathComponent("fixture-\(days)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    var assignments: [String:String] = [:]
    for day in 0..<days {
        var entries: [Entry] = []
        let key = String(format:"%04d-%02d-%02d", 2024+day/336, 1+(day%336)/28, 1+day%28)
        for row in 0..<4 {
            let i = day*4+row, id = "fiction-\(i)"
            let entry = Entry(id:id, authorId:1, content:String(repeating:"fixture only ",count:80),
                              title:"Fixture \(i)", createdAt:i, updatedAt:i,
                              pinned: i%9==0 ? 1 : 0, pinnedAt:i,
                              archived:i%13==0 ? 1 : 0, faceLocked:i%17==0 ? 1 : 0)
            entries.append(entry)
            if i%2 == 0 { assignments[id] = "A" }
        }
        try BearyStoreSchema.encodeArray(entries, encoder:BearyJSON.encoder)!.write(to:directory.appendingPathComponent(key+".json"))
    }
    try JSONEncoder().encode(BearyDiaryBookStore.State(assignments:assignments)).write(to:directory.appendingPathComponent("books.json"))
    try JSONEncoder().encode(BearyEntrySyncStore.EntrySyncCompletion(accountId:-1,entryCount:days*4,syncedAtMs:1))
        .write(to:directory.appendingPathComponent("complete.marker"))
    return directory
}
func median(_ xs: [Double]) -> Double { xs.sorted()[xs.count/2] }
@main struct Main {
    static func main() throws {
        var failed = false
        let s = BearyEntrySyncStore.self
        for days in [30, 365] {
            s.directory = try makeFixture(days:days)
            for warm in [false,true] {
                var times:[Double]=[]
                var readCounts:[Int]=[]
                for i in 0..<13 {
                    s.resetCache()
                    if warm { _ = s.loadAllEntries(accountId:-1); s.reads = 0 }
                    let page = Page(filter:.book(.init(id:"A")))
                    let start = DispatchTime.now().uptimeNanoseconds
                    page.viewDidLoad()
                    page.viewWillAppear(false)
                    let elapsed = Double(DispatchTime.now().uptimeNanoseconds-start)/1e6
                    if i>0 { times.append(elapsed); readCounts.append(s.reads) }
                    precondition(page.entries.count > 0 && page.entries.allSatisfy { $0.isContentVisible && (Int($0.id!.split(separator:"-").last!)! % 2 == 0) })
                    precondition(page.headerCountLabel.text == String(page.entries.count))
                }
                print("days=\(days) entries=\(days*4) warm=\(warm) archiveReads=\(Set(readCounts)) medianMS=\(median(times)) [min=\(times.min()!), max=\(times.max()!)]")
                if readCounts.contains(where:{$0 != 1}) { failed = true }
            }
        }
        s.directory = URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent("fixture-30")
        s.resetCache()
        let page = Page(filter:.book(.init(id:"A")))
        page.viewDidLoad()
        let catalog = s.directory.appendingPathComponent("books.json")
        // A preloaded page may not retain an obsolete selection. First appearance
        // must reflect the newest assignment map and the current privacy flags.
        let ids = ["fiction-2":"A"]
        try JSONEncoder().encode(BearyDiaryBookStore.State(assignments:ids)).write(to:catalog)
        page.viewWillAppear(true)
        precondition(page.entries.compactMap(\.id) == ["fiction-2"])
        precondition(page.headerCountLabel.text == "1")
        if s.reads != 1 || page.tableView.reloadCount != 1 { failed = true }
        // Actual second appearance re-reads archive after an entry became locked.
        let day = s.directory.appendingPathComponent("2024-01-01.json")
        var rows = BearyStoreSchema.decodeArray(Entry.self, from:try Data(contentsOf:day), decoder:BearyJSON.decoder)!.items
        rows[2].faceLocked=1
        try BearyStoreSchema.encodeArray(rows,encoder:BearyJSON.encoder)!.write(to:day, options:.atomic)
        page.viewWillAppear(true)
        precondition(page.entries.isEmpty && page.headerCountLabel.text == "0")
        if s.reads != 2 || page.tableView.reloadCount != 2 { failed = true }
        // Unclassified list must not mistake a damaged catalogue for empty assignments.
        try Data("corrupt".utf8).write(to:catalog)
        let unclassified = Page(filter:.uncategorized)
        unclassified.viewDidLoad(); unclassified.viewWillAppear(false)
        precondition(unclassified.entries.isEmpty && unclassified.assignmentUnavailable && unclassified.headerCountLabel.text == "—")
        print("PASS preloaded page freshness, detail return privacy refresh, unreadable catalogue fail closed")
        if failed { print("FAIL duplicate initial reload"); exit(1) }
        print("PASS exactly one load per appearance")
    }
}
'''
with TemporaryDirectory() as tmp:
    fixture, executable = Path(tmp)/"Fixture.swift", Path(tmp)/"fixture"
    fixture.write_text(harness)
    run(["swiftc", "-O", "-parse-as-library", str(app/"BearyJSON.swift"), str(fixture), "-o", str(executable)],check=True)
    run([str(executable)], cwd=tmp, check=True)
