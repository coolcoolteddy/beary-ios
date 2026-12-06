import UIKit

// ===== 日记本（2026-12-06 Li 定，本地优先改造）=====
// 多本分类（工作一本、生活一本这种）；纯本地分类，不走服务端。
// 本存在哪：账号桶单文件 Application Support/beary_diary_books_<uid>.json，
// {books:[...], assignments:{entryId: bookId}}；Entry 模型与服务端字段一律不动。
// 封面：复用现有的 16 款景深封面主题（FestivalTheme），只裁不新画——
// 有海报的 13 款取 <theme>-poster.png 按 aspectFill 裁进圆角框；
// 万圣节／春节两款走真的 BearyFestivalWallpaperView 静态缩略图；
// 默认档为纯底色占位。
// 测试 target 只编本文件＋少数存储文件：本文件只认 rawValue 字符串与
// 调用方传入的 accountId，不碰 FestivalTheme／SessionManager（两者都不在
// 测试 target 里）；封面取图与当前账号 id 的拼装都在 App 侧。
// 部署目标 iOS 15.0、Swift 5.0——只用闭包回调，不用 async/await，不用 if-let 简写。

struct BearyDiaryBook: Codable, Equatable {
    var id: String
    var name: String
    /// 封面主题：BearyProfileViewController.FestivalTheme 的 rawValue。
    var coverTheme: String
    var createdAt: Double
}

enum BearyDiaryBookStore {

    /// 景深背景选择页同款 16 档顺序（默认＋六地＋九节日），存 FestivalTheme rawValue；
    /// 本文件进测试 target，只认 rawValue 字符串——FestivalTheme 本体只在 App 侧用。
    static let allThemeRawValues: [String] = ["none", "halloween", "spring", "china", "usa", "japan", "germany", "canada", "korea", "qixi", "christmas", "newyear", "easter", "lantern", "midautumn", "muertos"]

    struct State: Codable, Equatable {
        var books: [BearyDiaryBook] = []
        /// entry_id → 本 id；删本时指向它的映射一并清掉，日记回未分类。
        var assignments: [String: String] = [:]
    }

    static func fileURL(accountId: Int) -> URL? {
        guard let base = FileManager.appSupportDirectory else { return nil }
        return base.appendingPathComponent("beary_diary_books_\(accountId).json")
    }

    static func loadState(accountId: Int) -> State {
        guard let url = fileURL(accountId: accountId),
              let data = try? Data(contentsOf: url),
              let state = try? JSONDecoder().decode(State.self, from: data) else { return State() }
        return state
    }

    static func loadBooks(accountId: Int) -> [BearyDiaryBook] {
        return loadState(accountId: accountId).books
    }

    /// 写盘＋回读校验（与 BearyEntrySyncStore.saveDay 同款口径）。
    @discardableResult
    static func saveState(accountId: Int, state: State) -> Bool {
        guard let url = fileURL(accountId: accountId),
              let data = try? JSONEncoder().encode(state) else { return false }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {
            return false
        }
        guard let roundTripped = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(State.self, from: roundTripped),
              decoded == state else { return false }
        return true
    }

    @discardableResult
    static func createBook(accountId: Int, name: String, coverTheme: String) -> BearyDiaryBook? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var state = loadState(accountId: accountId)
        let book = BearyDiaryBook(id: UUID().uuidString, name: trimmed, coverTheme: coverTheme, createdAt: Date().timeIntervalSince1970)
        state.books.append(book)
        guard saveState(accountId: accountId, state: state) else { return nil }
        return book
    }

    @discardableResult
    static func renameBook(accountId: Int, bookId: String, name: String, coverTheme: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        var state = loadState(accountId: accountId)
        guard let index = state.books.firstIndex(where: { $0.id == bookId }) else { return false }
        state.books[index].name = trimmed
        state.books[index].coverTheme = coverTheme
        return saveState(accountId: accountId, state: state)
    }

    /// 删本：本与其 entry 映射一起清掉，日记回未分类，不删日记本身。
    @discardableResult
    static func deleteBook(accountId: Int, bookId: String) -> Bool {
        var state = loadState(accountId: accountId)
        guard state.books.contains(where: { $0.id == bookId }) else { return false }
        state.books.removeAll(where: { $0.id == bookId })
        state.assignments = state.assignments.filter({ $0.value != bookId })
        return saveState(accountId: accountId, state: state)
    }

    /// 写日记时选本：发布成功后按 entryId 落映射；bookId 为 nil 即不归属任何本。
    @discardableResult
    static func assign(accountId: Int, entryId: String, bookId: String?) -> Bool {
        guard !entryId.isEmpty else { return false }
        var state = loadState(accountId: accountId)
        if let bookId = bookId {
            guard state.books.contains(where: { $0.id == bookId }) else { return false }
            state.assignments[entryId] = bookId
        } else {
            state.assignments.removeValue(forKey: entryId)
        }
        return saveState(accountId: accountId, state: state)
    }

    static func bookId(forEntryId entryId: String, accountId: Int) -> String? {
        return loadState(accountId: accountId).assignments[entryId]
    }

    /// 本地已同步日记全量：完整快照优先，不完整时退回可读日并集；
    /// 两者皆无时为空数组（本内列表只展示本地已落盘的日记，不走网络）。
    static func localEntries(accountId: Int) -> [Entry] {
        if let all = BearyEntrySyncStore.loadAllEntries(accountId: accountId) {
            return all
        }
        return BearyEntrySyncStore.loadReadableEntries(accountId: accountId) ?? []
    }
}
