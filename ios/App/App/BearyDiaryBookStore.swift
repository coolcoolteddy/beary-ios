import UIKit

// ===== 日记本（2026-12-06 Li 定，本地优先改造）=====
// 多本分类（工作一本、生活一本这种）；纯本地分类，不走服务端。
// 本存在哪：账号桶单文件 Application Support/beary_diary_books_<uid>.json，
// {books:[...], assignments:{entryId: bookId}}；Entry 模型与服务端字段一律不动。
// 封面：复用现有的 16 款景深封面主题（FestivalTheme），只裁不新画——
// 有海报的 13 款取 <theme>-poster.png 按 aspectFill 裁进圆角框；
// 万圣节／春节两款走真的 BearyFestivalWallpaperView 静态缩略图；
// 默认档为纯底色占位。
// 自定义封面（2026-12-08 Li 定，2026-12-10 Li 定随本同步）：图片（系统选图、
// Mantis 固定 1:1 裁切、缩到 512px 存本地 beary_diary_book_covers_<uid>/；
// 编辑器封面采用版本化文件名，旧下载／同步缓存沿用 <bookId>.jpg，
// 保存后上传 R2 拿 key 随本同步）与纯色（#RRGGBB 存模型，随本同步）；
// 显示优先级：自定义图片 ＞ 自定义纯色 ＞ 主题 ＞ 默认占位。
// 本地图片文件只是 key 对应图的缓存：远端 key 变了就清掉重下，不当独立真相。
// 默认两本（2026-12-09 Li 定，2026-12-10 Li 改补播口径）：首次打开合集页时
// 按名字补齐缺的生活／工作（已有本的用户也补）；封面从 15 款有图主题里
// 随机抽（排除 none），两本默认本封面不同；defaultsSeeded 持久标记，
// 补完置位，删本后不重播。
// 默认本身份（2026-12-13 八本事故修）：播种用固定 id，不再随机 UUID。
// defaultsSeeded 只是本机桶标记，拦不住跨设备／游客桶与账号桶／重装各自
// 播种；随机 id 的同名默认本经服务端／iCloud 同步与游客并入只按 id 去重，
// 于是互相回灌累积。固定 id 后各源播出的是同一本，同步合并天然去重
// （与示例日记固定 spec.id 同口径）。存量随机 id 重复本由播种入口顺手
// 合并清理（见 deduplicateDefaultBooks）。
// 测试 target 只编本文件＋少数存储文件：本文件只认 rawValue 字符串与
// 调用方传入的 accountId，不碰 FestivalTheme／SessionManager（两者都不在
// 测试 target 里）；封面取图与当前账号 id 的拼装都在 App 侧。
// 部署目标 iOS 15.0、Swift 5.0——只用闭包回调，不用 async/await，不用 if-let 简写。

enum BearyBookPaperStyle: Int, CaseIterable {
    case none = 0, dots, lines, grid, letter, cross, cotton, ripple
}

struct BearyDiaryBook: Codable, Equatable {
    var id: String
    var name: String
    /// 封面主题：BearyProfileViewController.FestivalTheme 的 rawValue。
    var coverTheme: String
    /// 自定义封面图片文件名（beary_diary_book_covers_<uid>/ 下）；nil = 未设置。
    /// 老文件无此字段时缺省 nil（Codable 默认值兜底）。
    var customCoverImageFileName: String? = nil
    /// 自定义封面图片的 R2 key（POST /beary/api/images/upload 回包的 key，
    /// 形如 <uid>/<ts>_<rand8>.jpg）；nil = 未上传／未设置。随本同步，
    /// 老文件无此字段时缺省 nil。
    var customCoverImageKey: String? = nil
    /// 自定义纯色封面（#RRGGBB）；nil = 未设置。老文件无此字段时缺省 nil。
    var customCoverColorHex: String? = nil
    /// 封面字体（2026-12-09 Li 定 25 款，2026-12-14 实现）：字体目录 id
    /// （见 BearyBookCoverFont，如 "songti"／"georgia"；"system"／"sf" 为
    /// 显式选的系统字体）。nil = 从未选过，封面不印本名、保持旧样子；
    /// 选过（含系统）才把本名按该字体印在封面上。老文件无此字段缺省 nil。
    var coverFont: String? = nil
    // Optional raw storage keeps old catalogs readable and distinguishes an
    // old device's omission from an explicitly chosen plain sheet.
    var paperStyleValue: Int? = nil
    var paperStyle: BearyBookPaperStyle {
        get { paperStyleValue.flatMap(BearyBookPaperStyle.init(rawValue:)) ?? .none }
        set { paperStyleValue = newValue.rawValue }
    }
    var createdAt: Double
    /// 最后改动（秒；0 = 老文件无此字段，同步时退回 createdAt）。
    /// 建本时与 createdAt 相同，改名时刷新；同步 last-write-wins 按它判定。
    var updatedAt: Double = 0
    /// 本顺序（数组下标；建本时取当时本数，同步时随服务端 sort_order 走）。
    var sortOrder: Int = 0
}

enum BearyDiaryBookStore {

    // Editor and verified sync publication share the local-clear fence.
    // Legacy cache/backup/assignment writers do not all join this authority.
    private static let editorCommitLock = NSRecursiveLock()
    private static var editorClearGeneration: UInt64 = 0
    private static var editorClearDepth = 0
    private static var inboxReceiptGeneration: UInt64 = 0

    static func editorAdmission() -> UInt64? {
        editorCommitLock.lock()
        defer { editorCommitLock.unlock() }
        return editorClearDepth == 0 ? editorClearGeneration : nil
    }

    static func beginEditorClear() {
        editorCommitLock.lock()
        editorClearGeneration &+= 1
        editorClearDepth += 1
        paperProjection = nil
        DispatchQueue.main.async { BearyBroadcast.post(name: paperStyleDidChange) }
        editorCommitLock.unlock()
    }

    static func endEditorClear() {
        editorCommitLock.lock()
        editorClearDepth -= 1
        editorCommitLock.unlock()
    }

    static func versionedCoverFileName(bookId: String, hash: String) -> String {
        BearyCrypto.sha256Hex(bookId) + "-" + hash + ".jpg"
    }

    private static func loadVerifiedImmutableCover(accountId: Int, fileName: String) -> Data? {
        guard let url = coverImageDirectory(accountId: accountId)?.appendingPathComponent(fileName),
              let before = BearyDraftImageStore.VideoFileFingerprint.read(url),
              let data = loadCoverImageData(accountId: accountId, fileName: fileName),
              BearyDraftImageStore.VideoFileFingerprint.read(url) == before else { return nil }
        return data
    }

    /// Both editor and sync stage content-addressed bytes before publishing
    /// a pointer. Existing (even corrupt) destinations are never replaced.
    private static func stageImmutableCover(accountId: Int, fileName: String,
                                            data: Data, isCurrent: () -> Bool) -> Bool {
        guard isCurrent(), !data.isEmpty,
              let dir = coverImageDirectory(accountId: accountId) else { return false }
        let destination = dir.appendingPathComponent(fileName)
        let temporary = dir.appendingPathComponent(".stage-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temporary) }
        do {
            try FileManager.ensureDirectory(at: dir)
            if FileManager.default.fileExists(atPath: destination.path) {
                return isCurrent() && loadVerifiedImmutableCover(accountId: accountId, fileName: fileName) == data
            }
            guard isCurrent() else { return false }
            try data.writeAtomically(to: temporary)
            guard isCurrent() else { return false }
            // Atomic no-clobber: a concurrent identical writer is harmless;
            // a different/corrupt file is not ours to overwrite.
            do { try FileManager.default.linkItem(at: temporary, to: destination) }
            catch {
                return isCurrent() && loadVerifiedImmutableCover(accountId: accountId, fileName: fileName) == data
            }
            return isCurrent() && loadVerifiedImmutableCover(accountId: accountId, fileName: fileName) == data
        } catch { return false }
    }

    enum EditorCover {
        static func acceptsPhotoResult(_ request: UUID, active: UUID?,
                                       ownerIsCurrent: Bool, hasPlus: Bool) -> Bool {
            request == active && permitsPhotoWrite(ownerIsCurrent: ownerIsCurrent, hasPlus: hasPlus)
        }

        case preserve, theme, color(String), image(Data)

        static func permitsPhotoWrite(ownerIsCurrent: Bool, hasPlus: @autoclosure () -> Bool) -> Bool {
            ownerIsCurrent && hasPlus()
        }
    }

    /// Image dirtiness belongs to the editor presentation, not one nested
    /// custom-cover sheet. Reopening and confirming the same new image must
    /// not silently turn it into the original stock cover.
    enum EditorCoverIntent: Equatable {
        case original, image, color, theme

        func acceptingCustom(hasImage: Bool, imageChanged: Bool,
                             previousWasCustom: Bool) -> EditorCoverIntent {
            guard hasImage else { return .color }
            return imageChanged || self == .image || !previousWasCustom ? .image : .original
        }
    }

    enum EditorPublication {
        case notAttempted, unknown, confirmed
    }

    /// A presentation owns exactly one ID and remembers a potentially committed
    /// receipt. A failed readback must not turn a retry into another book.
    final class EditorTransaction {
        let bookId: String
        let original: BearyDiaryBook?
        let admission: UInt64?
        private(set) var lastAttempt: BearyDiaryBook?

        init(book: BearyDiaryBook?, admission: UInt64?) {
            original = book
            bookId = book?.id ?? UUID().uuidString
            self.admission = admission
        }

        /// Shared with the real store and isolated failure fixtures. The cover
        /// bytes are verified before the one metadata publication; old cover
        /// bytes are never overwritten. A failed write/readback is not success.
        func commit(name: String, theme: String, font: String?, cover: EditorCover,
                    paperStyle: BearyBookPaperStyle? = nil,
                    isCurrent: () -> Bool, load: () -> State?, stage: (String, Data) -> Bool,
                    publish: (State, State) -> EditorPublication, readCover: (String) -> Data?,
                    didCommit: (BearyDiaryBook) -> Void) -> BearyDiaryBook? {
            let trimmed = name.trimmed
            guard !trimmed.isEmpty, isCurrent(), var state = load() else { return nil }
            let baseline = state
            let index = state.books.firstIndex { $0.id == bookId }
            let current = index.map { state.books[$0] }
            // Never resurrect an edited book deleted since presentation. A
            // same-ID retry is allowed only for our exact previous attempt.
            guard current == original || (lastAttempt != nil && current == lastAttempt) else { return nil }
            // An unknown first publication may have committed and then been
            // deleted. Absence cannot prove that it was never created.
            guard original != nil || lastAttempt == nil || current != nil else { return nil }
            let now = Date().timeIntervalSince1970
            var book = current ?? BearyDiaryBook(id: bookId, name: trimmed, coverTheme: theme, createdAt: now)
            book.name = BearyDiaryBookStore.uniqueBookName(trimmed, in: state.books, excludingId: bookId)
            book.coverTheme = theme
            if let font = font { book.coverFont = font }
            if let paperStyle { book.paperStyle = paperStyle }
            if index == nil { book.sortOrder = state.books.count }
            book.updatedAt = now
            switch cover {
            case .preserve:
                guard let original = original else { return nil }
                book.customCoverImageFileName = original.customCoverImageFileName
                book.customCoverImageKey = original.customCoverImageKey
                book.customCoverColorHex = original.customCoverColorHex
            case .theme:
                book.customCoverImageFileName = nil
                book.customCoverImageKey = nil
                book.customCoverColorHex = nil
            case .color(let hex):
                book.customCoverImageFileName = nil
                book.customCoverImageKey = nil
                book.customCoverColorHex = hex
            case .image(let data):
                guard !data.isEmpty else { return nil }
                // Versioned immutable sidecar. The historical fixed-name
                // cache writers can never overwrite the previous cover here.
                let file = BearyDiaryBookStore.versionedCoverFileName(bookId: bookId, hash: BearyCrypto.sha256Hex(data))
                if readCover(file) != data {
                    guard isCurrent(), stage(file, data), isCurrent(),
                          readCover(file) == data else { return nil }
                }
                book.customCoverImageFileName = file
                book.customCoverImageKey = nil
                book.customCoverColorHex = nil
            }
            if let index = index { state.books[index] = book }
            else { state.books.append(book) }
            guard isCurrent() else { return nil }
            let outcome = publish(baseline, state)
            switch outcome {
            case .notAttempted: return nil
            case .unknown:
                lastAttempt = book
                return nil
            case .confirmed:
                lastAttempt = book
            }
            // No backup recovery or unrelated primary may certify this save.
            guard isCurrent(), load() == state else { return nil }
            if case .image(let data) = cover {
                guard let file = book.customCoverImageFileName, readCover(file) == data else { return nil }
            }
            // Old pointers and uncertain staged bytes are deliberately not
            // reclaimed here: other existing writers do not share this lock.
            guard isCurrent() else { return nil }
            didCommit(book)
            return book
        }
    }

    /// UI save only: admission is held across the local metadata receipt and
    /// sidecar staging. Clearing the local bucket invalidates old editors.
    static func saveEditorBook(accountId: Int, transaction: EditorTransaction,
                               name: String, theme: String, font: String?, cover: EditorCover,
                               paperStyle: BearyBookPaperStyle? = nil,
                               ownerIsCurrent: () -> Bool) -> BearyDiaryBook? {
        editorCommitLock.lock()
        defer { editorCommitLock.unlock() }
        func isCurrent() -> Bool {
            editorClearDepth == 0 && transaction.admission == editorClearGeneration && ownerIsCurrent()
        }
        guard isCurrent() else { return nil }
        return transaction.commit(name: name, theme: theme, font: font, cover: cover,
            paperStyle: paperStyle, isCurrent: isCurrent,
            load: { completeExportState(accountId: accountId) },
            stage: { file, data in
                stageImmutableCover(accountId: accountId, fileName: file, data: data, isCurrent: isCurrent)
            },
            publish: { baseline, proposed in
                // A missing/corrupt primary with recovery remnants is not
                // a new empty book store. Inspect the actual primary again.
                guard isCurrent(), completeExportState(accountId: accountId) == baseline,
                      isCurrent() else { return .notAttempted }
                return saveState(accountId: accountId, state: proposed) ? .confirmed : .unknown
            },
            readCover: { isCurrent() ? loadVerifiedImmutableCover(accountId: accountId, fileName: $0) : nil },
            didCommit: { _ in
                if isCurrent() { BearyBookSync.shared.noteLocalChange(accountId: accountId) }
            })
    }

    /// 景深背景选择页同款 16 档顺序（默认＋六地＋九节日），存 FestivalTheme rawValue；
    /// 本文件进测试 target，只认 rawValue 字符串——FestivalTheme 本体只在 App 侧用。
    static let allThemeRawValues: [String] = ["none", "halloween", "spring", "china", "usa", "japan", "germany", "canada", "korea", "qixi", "christmas", "newyear", "easter", "lantern", "midautumn", "muertos"]

    /// 默认两本的固定 id（播种专用；用户手动建本仍走随机 UUID）。
    /// 跨设备／跨桶播种同 id，同步与并入按 id 去重，不再累积同名本。
    static let defaultLifeBookId = "default-book-life"
    static let defaultWorkBookId = "default-book-work"

    /// 免费额度计数（2026-12-20 修）：文案口径是默认两本（生活／工作）外
    /// 再 1 本，默认本不占额。旧计数拿全部本数比上限 1，默认两本一播种
    /// 就超额、免费实际一本都建不了。默认本按固定 id 认，存量随机 id 的
    /// 默认本按默认名认（与 deduplicateDefaultBooks 同名只留一本同口径）；
    /// 改过名的默认本靠固定 id 仍不占额。名字由调用方按 catalog 传入。
    static func extraBookCount(in books: [BearyDiaryBook], lifeName: String, workName: String) -> Int {
        // 每槽最多认一本默认：固定 id 在位时同名自定义本照常占额，
        // 同名重复本（同步带入、去重未跑）也只免一本，不绕额度。
        let lifeIndex = books.firstIndex(where: { $0.id == defaultLifeBookId || $0.name == lifeName })
        let workIndex = books.indices.first(where: {
            $0 != lifeIndex && (books[$0].id == defaultWorkBookId || books[$0].name == workName)
        })
        let excluded = (lifeIndex == nil ? 0 : 1) + (workIndex == nil ? 0 : 1)
        return books.count - excluded
    }

    struct State: Codable, Equatable {
        var books: [BearyDiaryBook] = []
        /// entry_id → 本 id；删本时指向它的映射一并清掉，日记回未分类。
        var assignments: [String: String] = [:]
        /// entry_id → 映射最后改动（毫秒；解绑也记一笔，同步时按它推墓碑）。
        /// 老文件无此字段时缺省空字典（同步按“本地无改动”处理，只拉不推）。
        var assignmentUpdatedAt: [String: Int64] = [:]
        /// 默认两本已播种标记（2026-12-09 Li 定）：置位后不再播种；
        /// 删掉默认本也不重建。老文件无此字段时缺省 false。
        var defaultsSeeded: Bool = false
    }

    static func fileURL(accountId: Int) -> URL? {
        legacyFileURL(accountId: BearyEntrySyncStore.localBucketAccountId)
    }

    /// 存量账号文件（单桶迁移源，日常读写不走这里）。
    static func legacyFileURL(accountId: Int) -> URL? {
        guard let base = BearyPaths.restoredStoreRoot else { return nil }
        return base.appendingPathComponent("beary_diary_books_\(accountId).json")
    }

    /// 自定义封面图片目录（Application Support/beary_diary_book_covers_<uid>/）。
    static func coverImageDirectory(accountId: Int) -> URL? {
        legacyCoverImageDirectory(accountId: BearyEntrySyncStore.localBucketAccountId)
    }

    static func legacyCoverImageDirectory(accountId: Int) -> URL? {
        guard let base = BearyPaths.restoredStoreRoot else { return nil }
        return base.appendingPathComponent("beary_diary_book_covers_\(accountId)")
    }

    /// 读自定义封面图片文件：读不到返回 nil（调用方退回主题／纯色封面）。
    static func loadCoverImageData(accountId: Int, fileName: String) -> Data? {
        guard let url = coverImageDirectory(accountId: accountId)?.appendingPathComponent(fileName) else { return nil }
        return try? Data(contentsOf: url)
    }

    /// 下载／同步缓存用自定义封面图片（JPEG 数据已由调用方按封面方形裁好）：文件名固定
    /// <bookId>.jpg；成功返回文件名，失败返回 nil（旧文件不动）。
    @discardableResult
    static func saveCoverImage(accountId: Int, bookId: String, data: Data) -> String? {
        guard let dir = coverImageDirectory(accountId: accountId) else { return nil }
        let fileName = bookId + ".jpg"
        let url = dir.appendingPathComponent(fileName)
        do {
            try FileManager.ensureDirectory(at: dir)
            try data.writeAtomically(to: url)
        } catch {
            return nil
        }
        guard (try? Data(contentsOf: url)) != nil else { return nil }
        return fileName
    }

    /// 删自定义封面图片文件（换封面／改回主题／删本时调；文件已不在不报错）。
    static func deleteCoverImage(accountId: Int, fileName: String) {
        guard let url = coverImageDirectory(accountId: accountId)?.appendingPathComponent(fileName) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// 只补记本地封面图片文件名（远端 key 的图下载落盘后调）：不碰 updatedAt、
    /// 不记同步改动——文件名只是 key 对应图的缓存指针，不是内容改动。
    /// 本不存在或写盘失败返回 false。
    @discardableResult
    static func setCoverImageFileName(accountId: Int, bookId: String, fileName: String) -> Bool {
        guard var state = loadStateStrict(accountId: accountId) else { return false }
        guard let index = state.books.firstIndex(where: { $0.id == bookId }) else { return false }
        state.books[index].customCoverImageFileName = fileName
        return saveState(accountId: accountId, state: state)
    }

    /// 展示读：严格读的基础上，损坏且无 last-good 可恢复时回
    /// 空状态展示（原文件已隔离保留、已提示）；写路径一律走
    /// loadStateStrict，损坏中止写入，不拿空集整表覆盖。
    static func loadState(accountId: Int) -> State {
        loadStateStrict(accountId: accountId) ?? State()
    }

    static func loadBooks(accountId: Int) -> [BearyDiaryBook] {
        return loadState(accountId: accountId).books
    }

    /// 写盘＋回读校验（与 BearyEntrySyncStore.saveDay 同款口径）。
    /// 写前守卫：现有文件在却解不出时先隔离并中止本次写入，
    /// 不整表覆盖坏文件；写成功后存一份 last-good 供自愈。
    @discardableResult
    static func saveState(accountId: Int, state: State) -> Bool {
        editorCommitLock.lock()
        defer { editorCommitLock.unlock() }
        inboxReceiptGeneration &+= 1
        // A failed write/readback can already have replaced the primary.
        // Invalidate the visual projection on every attempt.
        paperProjection = nil
        defer { DispatchQueue.main.async { BearyBroadcast.post(name: paperStyleDidChange) } }
        // D23：高版本文件只读不写（先于损坏守卫判，免得把高版本当损坏隔离）。
        guard let url = fileURL(accountId: accountId),
              BearyStoreSchema.mayWrite(to: url),
              let data = BearyStoreSchema.encodeObject(state, encoder: JSONEncoder()) else { return false }
        guard BearyAuxStoreGuard.mayOverwriteFile(at: url, validate: {
            (try? JSONDecoder().decode(State.self, from: $0)) != nil
        }) else { return false }
        do {
            try FileManager.ensureDirectory(at: url.deletingLastPathComponent())
            try data.writeAtomically(to: url)
        } catch {
            return false
        }
        guard let roundTripped = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(State.self, from: roundTripped),
              decoded == state else { return false }
        BearyAuxStoreGuard.saveLastGood(data, for: url)
        if let stamp = BearyDraftImageStore.VideoFileFingerprint.read(url),
           Set(decoded.books.map(\.id)).count == decoded.books.count {
            paperProjection = PaperProjection(path: url.path, stamp: stamp,
                assignments: decoded.assignments,
                styles: Dictionary(uniqueKeysWithValues: decoded.books.map { ($0.id, $0.paperStyle) }))
        } else { paperProjection = nil }
        return true
    }

    /// 严格读状态：文件不存在回空状态；文件在却解不出来时先
    /// 隔离原文件、再用 last-good 自愈恢复（恢复成功回恢复的
    /// 状态），无 last-good 可恢复回 nil——调用方据此中止
    /// 本次写入/并入，不把坏文件当空覆盖。并入同样用它区分
    /// 「真没有」与「坏了」，照空并入会清源后真丢映射。
    static func completeExportState(accountId: Int) -> State? {
        guard let url = fileURL(accountId: accountId) else { return nil }
        return BearyAuxStoreGuard.completeExportFile(State.self, at: url, empty: State())
    }

    static func loadStateStrict(accountId: Int) -> State? {
        guard let url = fileURL(accountId: accountId) else { return nil }
        guard FileManager.default.fileExists(atPath: url.path) else { return State() }
        if let data = try? Data(contentsOf: url),
           let state = try? JSONDecoder().decode(State.self, from: data) {
            return state
        }
        // D23：高版本文件解不出是版本问题不是损坏：不隔离、不自愈覆盖，
        // 原文件保留，写路径由 saveState 守卫拒绝（只读）。
        editorCommitLock.lock()
        defer { editorCommitLock.unlock() }
        if let data = try? Data(contentsOf: url) {
            if BearyStoreSchema.isNewerThanSupported(data) { return nil }
            if let current = try? JSONDecoder().decode(State.self, from: data) { return current }
        }
        inboxReceiptGeneration &+= 1
        // Recovery may replace the primary catalog without going through
        // saveState. Retire its cached paper assignments in the same lock.
        paperProjection = nil
        defer { DispatchQueue.main.async { BearyBroadcast.post(name: paperStyleDidChange) } }
        BearyAuxStoreGuard.quarantineFile(at: url)
        guard BearyAuxStoreGuard.restoreLastGood(for: url, validate: {
            (try? JSONDecoder().decode(State.self, from: $0)) != nil
        }), let data = try? Data(contentsOf: url),
           let healed = try? JSONDecoder().decode(State.self, from: data) else { return nil }
        return healed
    }

    // MARK: - 片5：本地桶（-1）日记本并入账号
    //
    // 游客建的本与指派随条目一起并入：books 同 id 去重、目标优先；
    // assignments 目标已有优先，指向不存在的本或示例篇的指派不并；
    // 自定义封面文件随本拷贝（目标同名优先）。拷贝式并入、源不清，
    // 全部成功后由条目腿调 clearLocalBucketSource 清源；任一步失败
    // 返回 false，源保留下次登录重试（幂等）。并入有变化时记一笔
    // 本地改动，BookSync 随后 kick 把并入的本／指派推上账号同步。

    /// 单桶迁移：存量账号日记本并入单桶。同 id 去重；同名不同 id
    /// 合并到已有本（指派改指）；名字冲突但内容不同（封面等）时改名
    /// 追加，不丢本。指派冲突按 assignmentUpdatedAt 新者胜。源文件
    /// 不删（迁移留存 30 天由迁移引擎统一改名备份）。
    @discardableResult
    static func mergeLegacyBucket(from sourceAccountId: Int, excludingEntryIds: Set<String>) -> Bool {
        let targetAccountId = BearyEntrySyncStore.localBucketAccountId
        if sourceAccountId == targetAccountId { return true }
        guard let sourceURL = legacyFileURL(accountId: sourceAccountId) else { return false }
        guard FileManager.default.fileExists(atPath: sourceURL.path) else { return true }
        guard let sourceData = try? Data(contentsOf: sourceURL),
              let source = try? JSONDecoder().decode(State.self, from: sourceData),
              var target = loadStateStrict(accountId: targetAccountId) else { return false }
        if source.books.isEmpty && source.assignments.isEmpty { return true }
        var changed = false
        var idMap: [String: String] = [:]
        for book in source.books {
            if target.books.contains(where: { $0.id == book.id }) {
                idMap[book.id] = book.id
                continue
            }
            if let sameName = target.books.first(where: { $0.name == book.name }),
               sameName.coverTheme == book.coverTheme,
               sameName.customCoverImageKey == book.customCoverImageKey,
               sameName.customCoverColorHex == book.customCoverColorHex {
                idMap[book.id] = sameName.id
                continue
            }
            var merged = book
            if target.books.contains(where: { $0.name == merged.name }) {
                var suffix = 2
                while target.books.contains(where: { $0.name == duplicateBookName(book.name, suffix: suffix) }) { suffix += 1 }
                merged.name = duplicateBookName(book.name, suffix: suffix)
            }
            merged.sortOrder = target.books.count
            // 封面文件先拷（目标同名优先），拷失败整项判负保留源重试。
            if let fileName = merged.customCoverImageFileName,
               let sourceDir = legacyCoverImageDirectory(accountId: sourceAccountId),
               let targetDir = coverImageDirectory(accountId: targetAccountId) {
                let sourceFile = sourceDir.appendingPathComponent(fileName)
                let destination = targetDir.appendingPathComponent(fileName)
                if FileManager.default.fileExists(atPath: sourceFile.path),
                   !FileManager.default.fileExists(atPath: destination.path) {
                    do {
                        try FileManager.ensureDirectory(at: targetDir)
                        try FileManager.default.copyItem(at: sourceFile, to: destination)
                    } catch { return false }
                }
            }
            target.books.append(merged)
            idMap[book.id] = merged.id
            changed = true
        }
        let knownBookIds = Set(target.books.map { $0.id })
        for (entryId, bookId) in source.assignments {
            if excludingEntryIds.contains(entryId) { continue }
            let mapped = idMap[bookId] ?? bookId
            guard knownBookIds.contains(mapped) else { continue }
            if let existing = target.assignments[entryId], existing != mapped {
                let sourceStamp = source.assignmentUpdatedAt[entryId] ?? 0
                let targetStamp = target.assignmentUpdatedAt[entryId] ?? 0
                if sourceStamp <= targetStamp { continue }
            } else if target.assignments[entryId] == mapped {
                continue
            }
            target.assignments[entryId] = mapped
            if let stamp = source.assignmentUpdatedAt[entryId] {
                target.assignmentUpdatedAt[entryId] = max(stamp, target.assignmentUpdatedAt[entryId] ?? 0)
            }
            changed = true
        }
        if source.defaultsSeeded && !target.defaultsSeeded {
            target.defaultsSeeded = true
            changed = true
        }
        guard changed else { return true }
        return saveState(accountId: targetAccountId, state: target)
    }

    @discardableResult
    static func mergeLocalBucket(into targetAccountId: Int, excludingEntryIds: Set<String>) -> Bool {
        let sourceAccountId = BearyEntrySyncStore.localBucketAccountId
        if targetAccountId == sourceAccountId { return true }
        guard targetAccountId != sourceAccountId,
              let source = loadStateStrict(accountId: sourceAccountId),
              var target = loadStateStrict(accountId: targetAccountId) else { return false }
        if source.books.isEmpty && source.assignments.isEmpty { return true }
        var changed = false
        let targetBookIds = Set(target.books.map { $0.id })
        var mergedBooks: [BearyDiaryBook] = []
        for book in source.books where !targetBookIds.contains(book.id) {
            var merged = book
            merged.sortOrder = target.books.count + mergedBooks.count
            mergedBooks.append(merged)
        }
        // 封面文件先拷后写状态：拷失败整项判负、源保留重试，
        // 不写指向缺文件的状态。
        for book in mergedBooks {
            guard let fileName = book.customCoverImageFileName else { continue }
            guard let sourceDir = coverImageDirectory(accountId: sourceAccountId),
                  let targetDir = coverImageDirectory(accountId: targetAccountId) else { return false }
            let sourceURL = sourceDir.appendingPathComponent(fileName)
            let destination = targetDir.appendingPathComponent(fileName)
            if FileManager.default.fileExists(atPath: destination.path) { continue }
            guard FileManager.default.fileExists(atPath: sourceURL.path) else { continue }
            do {
                try FileManager.ensureDirectory(at: targetDir)
                try FileManager.default.copyItem(at: sourceURL, to: destination)
            } catch {
                return false
            }
        }
        if !mergedBooks.isEmpty {
            target.books.append(contentsOf: mergedBooks)
            changed = true
        }
        let knownBookIds = Set(target.books.map { $0.id })
        for (entryId, bookId) in source.assignments {
            if excludingEntryIds.contains(entryId) { continue }
            if target.assignments[entryId] != nil { continue }
            guard knownBookIds.contains(bookId) else { continue }
            target.assignments[entryId] = bookId
            if let stamp = source.assignmentUpdatedAt[entryId] {
                target.assignmentUpdatedAt[entryId] = stamp
            }
            changed = true
        }
        if source.defaultsSeeded && !target.defaultsSeeded {
            target.defaultsSeeded = true
            changed = true
        }
        guard changed else { return true }
        guard saveState(accountId: targetAccountId, state: target) else { return false }
        BearyBookSync.shared.noteLocalChange(accountId: targetAccountId)
        return true
    }

    /// 并入全部成功后清源：删 -1 桶日记本状态文件与封面目录。
    static func clearLocalBucketSource() {
        // 单桶后 -1 即活桶，清源等于删活数据；保留空实现防旧调用误删。
    }

    /// 重名后缀名：走 catalog 格式（zh「名（2）」／en「Name (2)」）。
    /// 本文件编进无宿主单测 target、catalog 不在测试包内，NSLocalizedString
    /// 取不到值时回 key 本身——key 没有数字占位，后缀怎么递增候选名都不
    /// 变，两处 while 都会死循环。value 给旧硬编码格式作缺省，取不到
    /// catalog 时回落它，保证候选名随 suffix 变化在任何 bundle 下成立。
    static func duplicateBookName(_ name: String, suffix: Int) -> String {
        let format = NSLocalizedString("common.duplicate_name_format", value: "%@（%d）", comment: "")
        return String(format: format, name, suffix)
    }

    /// 同名后缀：name 未被占用（排除 excludingId 本身）原样回；
    /// 被占用依次试「name（2）」「name（3）」…（与旧桶合并
    /// 同名后缀同款写法）。
    static func uniqueBookName(_ name: String, in books: [BearyDiaryBook], excludingId: String?) -> String {
        let taken = Set(books.filter { $0.id != excludingId }.map { $0.name })
        guard taken.contains(name) else { return name }
        var suffix = 2
        while taken.contains(duplicateBookName(name, suffix: suffix)) { suffix += 1 }
        return duplicateBookName(name, suffix: suffix)
    }

    @discardableResult
    static func createBook(accountId: Int, name: String, coverTheme: String, customCoverImageFileName: String? = nil, customCoverImageKey: String? = nil, customCoverColorHex: String? = nil, fixedId: String? = nil, coverFont: String? = nil) -> BearyDiaryBook? {
        let trimmed = name.trimmed
        guard !trimmed.isEmpty else { return nil }
        guard var state = loadStateStrict(accountId: accountId) else { return nil }
        // 固定 id 已在位即视为已建（播种幂等）：回现有本，不再添一本。
        if let fixedId = fixedId, let existing = state.books.first(where: { $0.id == fixedId }) {
            return existing
        }
        let now = Date().timeIntervalSince1970
        // 同名自动后缀（手动建本）：已有同名本时新本叫「名（2）」、
        // 依次递增，不拦创建也不出两本同名。固定 id 播种不走后缀
        //（默认本同名合并口径见 deduplicateDefaultBooks）。
        let finalName = fixedId == nil
            ? uniqueBookName(trimmed, in: state.books, excludingId: nil)
            : trimmed
        var book = BearyDiaryBook(id: fixedId ?? UUID().uuidString, name: finalName, coverTheme: coverTheme, createdAt: now)
        book.customCoverImageFileName = customCoverImageFileName
        book.customCoverImageKey = customCoverImageKey
        book.customCoverColorHex = customCoverColorHex
        book.coverFont = coverFont
        book.updatedAt = now
        book.sortOrder = state.books.count
        state.books.append(book)
        guard saveState(accountId: accountId, state: state) else { return nil }
        // 日记本同步：本地改动成功落盘即记一笔，防抖后推上服务端。
        BearyBookSync.shared.noteLocalChange(accountId: accountId)
        return book
    }

    /// 存量重复默认本合并清理（2026-12-13 八本事故）：同名（恰为默认名）
    /// 多于一本时只留一本——优先固定 id，其次指派篇数多的，再次最早建的；
    /// 其余本的指派改指保留本（日记归属不丢，本的唯一内容就是指派映射），
    /// 本删除并记墓碑推同步，其他设备拉到后同样收敛。手动建的同名本与
    /// 播种本同名同形、无法区分，一并合并（默认名下只留一本是产品口径）。
    /// 每次播种入口顺手跑：无重复时零写盘；旧版设备再推回随机 id 重复本，
    /// 下次打开抽屉仍会清掉。写盘失败返回 false，下次重试。
    @discardableResult
    static func deduplicateDefaultBooks(accountId: Int, lifeName: String, workName: String) -> Bool {
        guard var state = loadStateStrict(accountId: accountId) else { return false }
        let groups: [(name: String, fixedId: String)] = [(lifeName, defaultLifeBookId), (workName, defaultWorkBookId)]
        var removed: [BearyDiaryBook] = []
        var movedAssignments = false
        let nowMs = Int64((Date().timeIntervalSince1970 * 1000).rounded())
        for group in groups {
            let sameName = state.books.filter { $0.name == group.name }
            guard sameName.count > 1 else { continue }
            let assignmentCounts = Dictionary(grouping: state.assignments.values, by: { $0 }).mapValues { $0.count }
            let keeper = sameName.sorted(by: {
                let leftFixed = $0.id == group.fixedId
                let rightFixed = $1.id == group.fixedId
                if leftFixed != rightFixed { return leftFixed }
                let leftCount = assignmentCounts[$0.id] ?? 0
                let rightCount = assignmentCounts[$1.id] ?? 0
                if leftCount != rightCount { return leftCount > rightCount }
                if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
                return $0.id < $1.id
            }).first
            guard let keeper = keeper else { continue }
            for duplicate in sameName where duplicate.id != keeper.id {
                for (entryId, bookId) in state.assignments where bookId == duplicate.id {
                    state.assignments[entryId] = keeper.id
                    state.assignmentUpdatedAt[entryId] = nowMs
                    movedAssignments = true
                }
                removed.append(duplicate)
            }
        }
        guard !removed.isEmpty else { return true }
        let removedIds = Set(removed.map { $0.id })
        state.books.removeAll(where: { removedIds.contains($0.id) })
        guard saveState(accountId: accountId, state: state) else { return false }
        for book in removed {
            if let fileName = book.customCoverImageFileName {
                deleteCoverImage(accountId: accountId, fileName: fileName)
            }
            deleteCoverImage(accountId: accountId, fileName: book.id + ".jpg")
            // 墓碑推同步：其他设备拉到后删掉同一本，不再回灌。
            BearyBookSync.shared.noteLocalDelete(bookId: book.id, accountId: accountId)
        }
        if movedAssignments {
            BearyBookSync.shared.noteLocalChange(accountId: accountId)
        }
        return true
    }

    /// 默认两本播种（2026-12-09 Li 定，2026-12-10 Li 改补播口径）：
    /// 首次打开合集页时按名字查，缺生活／工作哪本补哪本（已有本的用户也补，
    /// 不再只限空列表）；补完置标记，只播种一次，删本也不重建。
    /// 只给缺失的默认本分配纯色，不改存量封面。
    /// 封面渲染复用现有静态裁图路径（BearyDiaryBookCoverView），不加视差。
    /// 身份（2026-12-13 修）：播种用固定 id，跨设备／跨桶同 id 去重；
    /// 入口先合并清理存量同名重复本（已播种桶也清，八本存量靠它收敛）；
    /// 状态文件坏了（严格读 nil）直接停手，不拿空状态播种覆盖真数据。
    @discardableResult
    static func ensureDefaultBooksSeeded(accountId: Int, lifeName: String, workName: String) -> Bool {
        guard deduplicateDefaultBooks(accountId: accountId, lifeName: lifeName, workName: workName) else { return false }
        guard var state = loadStateStrict(accountId: accountId) else { return false }
        guard state.defaultsSeeded == false else { return true }
        // 缺哪本按固定 id 与名字双查：同步已拉到默认本（固定 id 或存量随机
        // id 同名）就不补；切语言后名字变了，固定 id 在位也不重复播种。
        var missing: [(name: String, fixedId: String)] = []
        if !state.books.contains(where: { $0.id == defaultLifeBookId || $0.name == lifeName }) {
            missing.append((lifeName, defaultLifeBookId))
        }
        if !state.books.contains(where: { $0.id == defaultWorkBookId || $0.name == workName }) {
            missing.append((workName, defaultWorkBookId))
        }
        if !missing.isEmpty {
            for item in missing {
                let color = item.fixedId == defaultLifeBookId ? "#F3E7D7" : "#A8C3BC"
                guard createBook(accountId: accountId, name: item.name, coverTheme: "none",
                                 customCoverColorHex: color, fixedId: item.fixedId) != nil else { return false }
            }
            // createBook 每次都重读重写；重读一次再置标记，别覆盖它刚写的状态。
            guard let reloaded = loadStateStrict(accountId: accountId) else { return false }
            state = reloaded
        }
        state.defaultsSeeded = true
        return saveState(accountId: accountId, state: state)
    }

    @discardableResult
    static func renameBook(accountId: Int, bookId: String, name: String, coverTheme: String, customCoverImageFileName: String? = nil, customCoverImageKey: String? = nil, customCoverColorHex: String? = nil, coverFont: String? = nil) -> Bool {
        let trimmed = name.trimmed
        guard !trimmed.isEmpty else { return false }
        guard var state = loadStateStrict(accountId: accountId) else { return false }
        guard let index = state.books.firstIndex(where: { $0.id == bookId }) else { return false }
        let oldFileName = state.books[index].customCoverImageFileName
        // 改名撞上别的本同名：自动后缀（排除自己，内部同名回写
        // 如补封面 key 时名字不变）。
        state.books[index].name = uniqueBookName(trimmed, in: state.books, excludingId: bookId)
        state.books[index].coverTheme = coverTheme
        state.books[index].customCoverImageFileName = customCoverImageFileName
        state.books[index].customCoverImageKey = customCoverImageKey
        state.books[index].customCoverColorHex = customCoverColorHex
        // 封面字体 nil = 保留原值：同步回写（补 R2 key 等）不传字体时不
        // 把已选字体清掉；清回不印没有入口，选系统字体是显式 "system"。
        if let coverFont = coverFont {
            state.books[index].coverFont = coverFont
        }
        state.books[index].updatedAt = Date().timeIntervalSince1970
        guard saveState(accountId: accountId, state: state) else { return false }
        // 封面换成主题／纯色时，旧自定义图片文件随之清掉，不留孤儿文件；
        // 同名覆盖（<bookId>.jpg）不删。
        if let oldFileName = oldFileName, oldFileName != customCoverImageFileName {
            deleteCoverImage(accountId: accountId, fileName: oldFileName)
        }
        // 日记本同步：本地改动成功落盘即记一笔，防抖后推上服务端。
        BearyBookSync.shared.noteLocalChange(accountId: accountId)
        return true
    }

    /// 删本：本与其 entry 映射一起清掉，日记回未分类，不删日记本身。
    @discardableResult
    static func deleteBook(accountId: Int, bookId: String) -> Bool {
        guard var state = loadStateStrict(accountId: accountId) else { return false }
        guard state.books.contains(where: { $0.id == bookId }) else { return false }
        let coverFileName = state.books.first(where: { $0.id == bookId })?.customCoverImageFileName
        state.books.removeAll(where: { $0.id == bookId })
        state.assignments = state.assignments.filter({ $0.value != bookId })
        guard saveState(accountId: accountId, state: state) else { return false }
        if let coverFileName = coverFileName {
            deleteCoverImage(accountId: accountId, fileName: coverFileName)
        }
        // 兜底：文件名按 <bookId>.jpg 固定，模型里没记名时（远端图下载后、
        // 补记前被删）也清掉，不留孤儿文件；文件不在不报错。
        deleteCoverImage(accountId: accountId, fileName: bookId + ".jpg")
        // 日记本同步：记一笔待删（落盘在同步状态文件里），下轮先推墓碑；
        // 服务端删本时会一并把该本的映射写墓碑，其他设备拉到后日记回未分类。
        BearyBookSync.shared.noteLocalDelete(bookId: bookId, accountId: accountId)
        return true
    }

    /// 写日记时选本：发布成功后按 entryId 落映射；bookId 为 nil 即不归属任何本。
    @discardableResult
    static func assign(accountId: Int, entryId: String, bookId: String?,
                       didWrite: () -> Void = {}) -> Bool {
        guard !entryId.isEmpty else { return false }
        guard var state = loadStateStrict(accountId: accountId) else { return false }
        if let bookId = bookId {
            guard state.books.contains(where: { $0.id == bookId }) else { return false }
        }
        if state.assignments[entryId] == bookId, state.assignmentUpdatedAt[entryId] != nil { return true }
        if let bookId = bookId {
            state.assignments[entryId] = bookId
        } else {
            state.assignments.removeValue(forKey: entryId)
        }
        // 指派与解绑都记一笔改动时间（毫秒），同步推墓碑/指派都按它判定新旧。
        state.assignmentUpdatedAt[entryId] = Int64((Date().timeIntervalSince1970 * 1000).rounded())
        guard saveState(accountId: accountId, state: state) else { return false }
        didWrite()
        // 日记本同步：本地改动成功落盘即记一笔，防抖后推上服务端。
        BearyBookSync.shared.noteLocalChange(accountId: accountId)
        return true
    }

    private static func strictInboxCatalog(accountId: Int, ownerIsCurrent: () -> Bool) -> State? {
        guard let url = fileURL(accountId: accountId) else { return nil }
        guard ownerIsCurrent(),
              let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let names = try? FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path),
              !names.contains(where: { $0.hasPrefix(url.lastPathComponent + ".corrupt-") ||
                  $0.hasPrefix(url.lastPathComponent + ".lastgood.corrupt-") }),
              let bytes = try? Data(contentsOf: url),
              !BearyStoreSchema.isNewerThanSupported(bytes),
              let state = completeExportState(accountId: accountId),
              (try? Data(contentsOf: url)) == bytes,
              Set(state.books.map(\.id)).count == state.books.count,
              ownerIsCurrent() else { return nil }
        return state
    }

    static func completeInboxAssignment(accountId: Int, entryId: String, bookId: String?, bookName: String?,
                                        ownerIsCurrent: () -> Bool = { true }) -> Bool {
        guard bookId != nil || bookName != nil else { return true }
        return completeAssignment(accountId: accountId, entryId: entryId, bookId: bookId,
                                  bookName: bookName, publication: false, ownerIsCurrent: ownerIsCurrent)
    }

    private static func completeAssignment(accountId: Int, entryId: String, bookId: String?, bookName: String?,
                                           publication: Bool, ownerIsCurrent: () -> Bool) -> Bool {
        editorCommitLock.lock()
        defer { editorCommitLock.unlock() }
        guard editorClearDepth == 0, ownerIsCurrent() else { return false }
        // A request naming a book needs positive, current physical catalog
        // evidence. The display/recovery reader cannot prove absence.
        func receipt() -> State? { strictInboxCatalog(accountId: accountId, ownerIsCurrent: ownerIsCurrent) }
        guard let state = receipt() else { return false }
        // Preserve a real local assignment or explicit local unassignment.
        if let assigned = state.assignments[entryId] {
            return state.books.contains(where: { $0.id == assigned }) && receipt() == state
        }
        if let changed = state.assignmentUpdatedAt[entryId] {
            return changed > 0 && receipt() == state
        }
        let byID = state.books.filter { $0.id == bookId }
        let byName = state.books.filter { $0.name == bookName }
        guard byID.count <= 1, byName.count <= 1 else { return false }
        guard let book = byID.first ?? byName.first else {
            if publication, let bookId {
                return deletedDraftBook(accountId: accountId, bookId: bookId, ownerIsCurrent: ownerIsCurrent)
            }
            // A real complete catalog has no such book; do not invent it.
            return receipt() == state
        }
        guard receipt() == state, ownerIsCurrent() else { return false }
        var proposed = state
        proposed.assignments[entryId] = book.id
        proposed.assignmentUpdatedAt[entryId] = Int64(Date.nowMs)
        guard saveState(accountId: accountId, state: proposed),
              receipt() == proposed else { return false }
        BearyBookSync.shared.noteLocalChange(accountId: accountId)
        return ownerIsCurrent()
    }

    struct InboxAssignmentRequest {
        let entryId: String
        let bookId: String?
        let bookName: String?
    }

    struct InboxAssignmentProof {
        fileprivate let generation: UInt64?
        fileprivate let clear: UInt64?
        var isCurrent: Bool { submitIfCurrent { true } }
        func submitIfCurrent(_ start: () -> Bool) -> Bool {
            if generation == nil && clear == nil { return start() }
            guard let generation, let clear, BearyDiaryBookStore.editorCommitLock.try() else { return false }
            defer { BearyDiaryBookStore.editorCommitLock.unlock() }
            guard BearyDiaryBookStore.editorClearDepth == 0,
                  BearyDiaryBookStore.editorClearGeneration == clear,
                  BearyDiaryBookStore.inboxReceiptGeneration == generation else { return false }
            return start()
        }
    }

    // Unlike an optional inbox assignment, even an empty book list needs a receipt.
    // Read-only export projection: only the caller's already admitted diary
    // IDs get book names. Use the same book/clear receipt as the other strict
    // assignment readers; no repair, default seeding, cover read or write.
    static func pdfBookNames(accountId: Int, entryIds: Set<String>,
                             current: () -> Bool) -> (names: [String:String], receipt: InboxAssignmentProof)? {
        guard current(), let receipt = captureMCPBooks(), receipt.isCurrent,
              let state = completeExportState(accountId: accountId),
              Set(state.books.map(\.id)).count == state.books.count,
              receipt.isCurrent, current() else { return nil }
        let namesByBook = Dictionary(uniqueKeysWithValues: state.books.map { ($0.id,$0.name) })
        var names: [String:String] = [:]
        for id in entryIds {
            guard let book = state.assignments[id], let name = namesByBook[book],
                  !name.isEmpty else { continue }
            names[id] = name
        }
        guard receipt.isCurrent, current() else { return nil }
        return (names,receipt)
    }

    static func captureMCPBooks() -> InboxAssignmentProof? {
        guard editorCommitLock.try() else { return nil }
        defer { editorCommitLock.unlock() }
        guard editorClearDepth == 0 else { return nil }
        return InboxAssignmentProof(generation: inboxReceiptGeneration, clear: editorClearGeneration)
    }

    static func confirmInboxAssignments(accountId: Int, requests: [InboxAssignmentRequest],
                                        ownerIsCurrent: () -> Bool) -> InboxAssignmentProof? {
        let requested = requests.filter { $0.bookId != nil || $0.bookName != nil }
        guard !requested.isEmpty else {
            return ownerIsCurrent() ? InboxAssignmentProof(generation: nil, clear: nil) : nil
        }
        editorCommitLock.lock()
        defer { editorCommitLock.unlock() }
        guard editorClearDepth == 0,
              let state = strictInboxCatalog(accountId: accountId, ownerIsCurrent: ownerIsCurrent) else { return nil }
        for request in requested {
            if let assigned = state.assignments[request.entryId] {
                guard state.books.contains(where: { $0.id == assigned }) else { return nil }
                continue
            }
            if let changed = state.assignmentUpdatedAt[request.entryId] {
                guard changed > 0 else { return nil }
                continue
            }
            // Missing assignment is a genuine no-op only if the same
            // positively read catalog still has no requested destination.
            guard !state.books.contains(where: { $0.id == request.bookId || $0.name == request.bookName }) else { return nil }
        }
        guard strictInboxCatalog(accountId: accountId, ownerIsCurrent: ownerIsCurrent) == state else { return nil }
        return InboxAssignmentProof(generation: inboxReceiptGeneration, clear: editorClearGeneration)
    }

    // Preserve the draft's original ID in its fingerprint until all sidecars
    // finish. A new assignment or explicit unassignment beats a stale retry.
    static func completePublicationBook(accountId: Int, entryId: String, bookId: String,
                                        admission: UInt64?, ownerIsCurrent: () -> Bool) -> Bool {
        guard !entryId.isEmpty, !bookId.isEmpty, let admission else { return false }
        return completeAssignment(accountId: accountId, entryId: entryId, bookId: bookId,
                                  bookName: nil, publication: true) {
            admission == editorClearGeneration && ownerIsCurrent()
        }
    }

    static func deletedDraftBook(accountId: Int, bookId: String, ownerIsCurrent: () -> Bool) -> Bool {
        editorCommitLock.lock()
        defer { editorCommitLock.unlock() }
        let generation = inboxReceiptGeneration
        guard editorClearDepth == 0,
              let state = strictInboxCatalog(accountId: accountId, ownerIsCurrent: ownerIsCurrent),
              !state.books.contains(where: { $0.id == bookId }),
              let proof = BearyBookSync.durableDeletion(accountId: accountId, bookId: bookId),
              strictInboxCatalog(accountId: accountId, ownerIsCurrent: ownerIsCurrent) == state,
              BearyBookSync.durableDeletion(accountId: accountId, bookId: bookId) == proof else { return false }
        return generation == inboxReceiptGeneration && editorClearDepth == 0 && ownerIsCurrent()
    }

    static let paperStyleDidChange = Notification.Name("beary.book.paperStyleDidChange")
    private struct PaperProjection {
        let path: String
        let stamp: BearyDraftImageStore.VideoFileFingerprint?
        let assignments: [String: String]
        let styles: [String: BearyBookPaperStyle]
    }
    private static var paperProjection: PaperProjection?
    private static let paperRefreshLock = NSLock()
    private static var paperRefreshPending = false

    private static func refreshPaperProjection(accountId: Int) {
        paperRefreshLock.lock()
        guard !paperRefreshPending else { paperRefreshLock.unlock(); return }
        paperRefreshPending = true
        paperRefreshLock.unlock()
        DispatchQueue.global(qos: .utility).async {
            editorCommitLock.lock()
            var refreshed = false
            if editorClearDepth == 0, let url = fileURL(accountId: accountId) {
                if paperProjection?.path == url.path {
                    // A preceding confirmed writer filled the cache while this
                    // request waited for the lock. Notify its waiting readers.
                    refreshed = true
                } else if let stamp = BearyDraftImageStore.VideoFileFingerprint.read(url),
                          let state = completeExportState(accountId: accountId),
                          Set(state.books.map(\.id)).count == state.books.count,
                          BearyDraftImageStore.VideoFileFingerprint.read(url) == stamp {
                    paperProjection = PaperProjection(path: url.path, stamp: stamp,
                        assignments: state.assignments,
                        styles: Dictionary(uniqueKeysWithValues: state.books.map { ($0.id, $0.paperStyle) }))
                    refreshed = true
                } else if BearyLegacyRetirement.absent(url) {
                    // Definitively absent, not a failed read. Cache the empty
                    // catalog until the next writer or clear invalidation.
                    paperProjection = PaperProjection(path: url.path, stamp: nil,
                        assignments: [:], styles: [:])
                    refreshed = true
                }
            }
            editorCommitLock.unlock()
            paperRefreshLock.lock()
            paperRefreshPending = false
            paperRefreshLock.unlock()
            if refreshed { DispatchQueue.main.async { BearyBroadcast.post(name: paperStyleDidChange) } }
        }
    }

    /// A nonblocking presentation lookup. Only the first cache miss or a
    /// catalog change schedules a coalesced background projection.
    static func paperStyle(forEntryId id: String, accountId: Int) -> BearyBookPaperStyle? {
        guard !id.isEmpty else { return nil }
        guard editorCommitLock.try() else {
            refreshPaperProjection(accountId: accountId)
            return nil
        }
        defer { editorCommitLock.unlock() }
        guard editorClearDepth == 0, let url = fileURL(accountId: accountId) else { return nil }
        guard paperProjection?.path == url.path else {
            refreshPaperProjection(accountId: accountId)
            return nil
        }
        guard let book = paperProjection?.assignments[id] else { return nil }
        return paperProjection?.styles[book]
    }

    static func bookId(forEntryId entryId: String, accountId: Int) -> String? {
        return loadState(accountId: accountId).assignments[entryId]
    }

    /// 日记本同步专用：一次读改写应用远端合并且（本新增/覆盖 + 删本 + 映射
    /// 指派/解绑），不经过 create/rename/delete/assign 的同步通知（避免远端
    /// 合并且回推成“本地改动”造成往返）。成功返回 true；写盘失败返回 false
    /// （调用方下次 kick 重试）。调用方已保证：指派的本在合并且后的本地
    /// 本列表里（未知本的指派不进本方法）；解绑以 bookId == nil 表示。
    static func applySyncedBooks(
        bookUpserts: [BearyDiaryBook],
        deletedBookIds: [String],
        assignmentChanges: [BearyBookAssignmentChange],
        forAccount accountId: Int,
        expectedBaseline: State? = nil,
        verifiedCovers: [BearyBookSync.CoverApplication] = [],
        admission: UInt64? = nil,
        ownerIsCurrent: () -> Bool = { true }
    ) -> Bool {
        editorCommitLock.lock()
        defer { editorCommitLock.unlock() }
        func isCurrent() -> Bool {
            editorClearDepth == 0 && !BearyLocalClearDurableState.hasUnresolved
                && (expectedBaseline == nil || admission == editorClearGeneration)
                && ownerIsCurrent()
        }
        guard isCurrent(), verifiedCovers.isEmpty || expectedBaseline != nil,
              var state = completeExportState(accountId: accountId),
              expectedBaseline == nil || expectedBaseline == state else { return false }
        let baseline = state
        for book in bookUpserts {
            if let index = state.books.firstIndex(where: { $0.id == book.id }) {
                // 自定义封面随本同步（2026-12-10 Li 定）：远端赢时 key 与纯色
                // 以远端为准（merged 就是远端本）；本地图片文件只是 key 对应
                // 图的缓存——只有本地已存 key 与远端 key 相同（同图）才保留，
                // 否则清掉，封面视图按远端 key 重新下载。
                // 例外：双端都无 key 时，本地封面尚未同步过（旧版只存本地），
                // 远端“无封面”只是不知情、不是一次清除——保留本地图与纯色，
                // 推本时自愈上传；本地 key 一旦有值，远端即为真相。
                let local = state.books[index]
                var merged = book
                // 封面字体：远端无此字段（服务端尚未带／旧版设备推的本）
                // 只是不知情，不是清除——保留本地已选字体；远端显式值
                // （含 "system"）以远端为准，iCloud 带得过来。
                if merged.coverFont == nil {
                    merged.coverFont = local.coverFont
                }
                if merged.paperStyleValue == nil {
                    merged.paperStyleValue = local.paperStyleValue
                }
                if let localKey = local.customCoverImageKey, localKey == book.customCoverImageKey,
                   let fileName = local.customCoverImageFileName {
                    merged.customCoverImageFileName = fileName
                } else if local.customCoverImageKey == nil && book.customCoverImageKey == nil,
                          (local.customCoverImageFileName != nil || local.customCoverColorHex != nil) {
                    merged.customCoverImageFileName = local.customCoverImageFileName
                    if let localHex = local.customCoverColorHex {
                        merged.customCoverColorHex = localHex
                    }
                } else {
                    merged.customCoverImageFileName = nil
                }
                state.books[index] = merged
            } else {
                state.books.append(book)
            }
        }
        for bookId in deletedBookIds {
            state.books.removeAll(where: { $0.id == bookId })
            state.assignments = state.assignments.filter({ $0.value != bookId })
        }
        for change in assignmentChanges {
            if let bookId = change.bookId {
                state.assignments[change.entryId] = bookId
            } else {
                state.assignments.removeValue(forKey: change.entryId)
            }
            state.assignmentUpdatedAt[change.entryId] = change.updatedAt
        }
        // 同步拉到默认本（固定 id）或其墓碑，即视为已播种：本机不再补播，
        // 删掉默认本的决定也不会被新设备播种复活（按 id 判，不按名字，
        // 手动同名本不误置）。
        let defaultIds: Set<String> = [defaultLifeBookId, defaultWorkBookId]
        if bookUpserts.contains(where: { defaultIds.contains($0.id) })
            || deletedBookIds.contains(where: { defaultIds.contains($0) }) {
            state.defaultsSeeded = true
        }
        // 顺序以服务端 sort_order 为准（同顺序按创建时间、再按 id 决胜，
        // 两台同时建本撞顺序时不乱序）。
        state.books.sort(by: {
            if $0.sortOrder != $1.sortOrder { return $0.sortOrder < $1.sortOrder }
            if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
            return $0.id < $1.id
        })
        // Attach only admitted winner/repair covers to the final model in
        // the same receipt, never write the previous pointer's file.
        var staged: [(String, Data)] = []
        for cover in verifiedCovers {
            guard isCurrent(), let hash = cover.record.coverHash,
                  cover.record.deleted == 0, BearyCrypto.sha256Hex(cover.bytes) == hash,
                  let index = state.books.firstIndex(where: { $0.id == cover.record.bookId }),
                  state.books.filter({ $0.id == cover.record.bookId }).count == 1,
                  BearyBookSync.updatedAtMs(of: state.books[index]) == cover.record.updatedAt else { return false }
            if cover.isRepair {
                guard baseline.books.first(where: { $0.id == cover.record.bookId }) == state.books[index],
                      BearyBookSync.persistedLiveMatches(state.books[index], record: cover.record),
                      state.books[index].customCoverImageFileName == versionedCoverFileName(bookId: cover.record.bookId, hash: hash)
                else { return false }
            } else {
                guard bookUpserts.contains(BearyBookSync.book(from: cover.record)) else { return false }
            }
            let fileName = versionedCoverFileName(bookId: cover.record.bookId, hash: hash)
            guard stageImmutableCover(accountId: accountId, fileName: fileName,
                                      data: cover.bytes, isCurrent: isCurrent) else { return false }
            state.books[index].customCoverImageFileName = fileName
            staged.append((fileName, cover.bytes))
        }
        // A failed/unknown primary receipt must not reclaim either old or
        // staged bytes. Nonparticipating writers remain a separate HOLD.
        guard isCurrent(), completeExportState(accountId: accountId) == baseline,
              isCurrent() else { return false }
        if state != baseline {
            guard saveState(accountId: accountId, state: state) else { return false }
        }
        return isCurrent() && completeExportState(accountId: accountId) == state
            && staged.allSatisfy { loadVerifiedImmutableCover(accountId: accountId, fileName: $0.0) == $0.1 }
            && isCurrent()
    }

    /// 本地已同步日记全量：完整快照优先，不完整时退回可读日并集；
    /// 两者皆无时为空数组（本内列表只展示本地已落盘的日记，不走网络）。
    static func localEntries(accountId: Int) -> [Entry] {
        if let all = BearyEntrySyncStore.loadAllEntries(accountId: accountId) {
            return all
        }
        // 只读投影：标记缺失也读可读日（与搜索同口径），不恒空。
        return BearyEntrySyncStore.loadReadableEntries(accountId: accountId, requireCompletionMarker: false) ?? []
    }

    /// JSON 导出用本地篇与完整性（本地化批4支13）：完整存档
    /// （loadAllEntries 认）才算 complete；只读得出可读日并集、或
    /// 盘上有文件却读不出来（hasUnreadableLocalArchive 含标记缺失），
    /// 都是部分态，导出文件须如实标 complete=false；目录与标记全无
    /// 是真空（本机没有本地篇可并），算完整。同步读盘，后台队列调。
    /// 示例 ID 不属于用户导出内容，但完整性仍依据真实存档，不以
    /// 投影后的篇数猜测读盘成功。暗格篇由 JSON 分享最终出口排除，
    /// 上锁和只留本机篇也在最终出口排除；原始存档与其他读取入口不改。
    static func localExportEntries(accountId: Int) -> (entries: [Entry], complete: Bool) {
        if let all = BearyEntrySyncStore.loadAllEntries(accountId: accountId) {
            return (all.filter { !$0.isSample }, true)
        }
        if let readable = BearyEntrySyncStore.loadReadableEntries(accountId: accountId, requireCompletionMarker: false) {
            return (readable.filter { !$0.isSample }, false)
        }
        if BearyEntrySyncStore.hasUnreadableLocalArchive(accountId: accountId, includeMissingMarker: true) {
            return ([], false)
        }
        return ([], true)
    }

    /// Full-package export never falls back to a display projection.
    static func completeExportEntries(accountId: Int) -> [Entry]? {
        guard let dir = BearyEntrySyncStore.accountDir(accountId: accountId) else { return nil }
        if let entries = BearyEntrySyncStore.loadAllEntries(accountId: accountId, requireComplete: true) {
            return entries
        }
        // No completion marker and no diary files is a genuinely new/empty archive.
        // A backup/staging directory or unreadable existing archive is not proof of emptiness.
        for candidate in [dir, BearyEntrySyncStore.backupDir(accountId: accountId),
                          BearyEntrySyncStore.stagingDir(accountId: accountId)].compactMap({ $0 }) {
            do {
                guard try FileManager.default.contentsOfDirectory(atPath: candidate.path).isEmpty else { return nil }
            } catch let error as NSError
                where error.domain == NSCocoaErrorDomain
                    && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
                continue
            } catch { return nil }
        }
        return BearyEntrySyncStore.hasUnreadableLocalArchive(accountId: accountId, includeMissingMarker: true) ? nil : []
    }

    /// JSON 导出合并（本地化批4支13）：服务端篇与本地篇按 id 去重，
    /// 同 id 本地版胜——本地版带 deviceOnly／faceLocked／transcript
    /// 等服务端没有的字段，且离线编辑未同步的正文只在本地。无 id 的
    /// 篇无法判重，两边都保留。结果按 createdAt 降序、id 降序
    /// （与服务端分页序一致）。
    static func mergedExportEntries(serverEntries: [Entry], localEntries: [Entry]) -> [Entry] {
        var byId: [String: Entry] = [:]
        var noId: [Entry] = []
        for entry in serverEntries where !entry.isSample {
            if let id = entry.id, !id.isEmpty {
                if byId[id] == nil { byId[id] = entry }
            } else {
                noId.append(entry)
            }
        }
        for entry in localEntries where !entry.isSample {
            if let id = entry.id, !id.isEmpty {
                byId[id] = entry
            } else {
                noId.append(entry)
            }
        }
        return (Array(byId.values) + noId).sorted { a, b in
            if a.createdAt != b.createdAt { return (a.createdAt ?? 0) > (b.createdAt ?? 0) }
            return (a.id ?? "") > (b.id ?? "")
        }
    }

    static func ordinaryExportAllows(_ row: Entry) -> Bool {
        guard let id = row.id, !id.isEmpty, id.trimmingCharacters(in: .whitespacesAndNewlines) == id, row.isContentExposable, !row.isDeviceOnly,
              (row.updatedAt ?? row.createdAt ?? 0) > 0 else { return false }
        // Legacy rows omit false flags. Reject inconsistent or unknown values.
        return (row.faceLocked ?? 0) == 0 && (row.archived ?? 0) == 0
            && (row.faceLocked != nil || row.faceLockedAt == nil)
            && (row.archived != nil || row.archivedAt == nil)
    }

    // The caller has read the raw local primary under its original authority.
    // A normalized complete read must describe the same identities and count.
    static func ordinaryExportLocalProofAllows(primary: [Entry], complete: [Entry]?, isCurrent: () -> Bool) -> Bool {
        guard isCurrent(), let complete, primary.count == complete.count else { return false }
        let ids = primary.compactMap(\.id)
        let completeIDs = complete.compactMap(\.id)
        guard ids.count == primary.count, completeIDs.count == complete.count,
              ids.allSatisfy({ !$0.isEmpty }), Set(ids).count == primary.count,
              Set(completeIDs).count == complete.count, Set(ids) == Set(completeIDs) else { return false }
        let completeByID = Dictionary(uniqueKeysWithValues: zip(completeIDs, complete))
        return primary.allSatisfy { row in
            guard let id = row.id, let confirmed = completeByID[id] else { return false }
            return row.createdAt == confirmed.createdAt && row.updatedAt == confirmed.updatedAt
                && row.archived == confirmed.archived && row.faceLocked == confirmed.faceLocked
                && row.deviceOnly == confirmed.deviceOnly
        } && isCurrent()
    }

    // A server page cannot borrow the strict local bucket's ownership proof.
    static func ordinaryExportServerAllows(_ row: Entry, accountId: Int) -> Bool {
        row.authorId == accountId && row.isMine != false
            && row.faceLocked == 0 && row.archived == 0
            && ordinaryExportAllows(row)
    }

    /// JSON sharing has one final diary projection, even if a caller passes
    /// an unfiltered legacy list. The reserved IDs, not the text, identify
    /// examples; legitimate journals with identical text stay in the export.
    static func jsonShareEntries(_ entries: [Entry]) -> [Entry] {
        entries.filter(ordinaryExportAllows)
    }

    /// 展示用本地日记：默认过滤暗格（isArchived）与上锁
    /// （isFaceLocked）篇，与记忆页、搜索的过滤口径一致。合集
    /// 计数、本内列表、标签统计走默认口径，暗格/上锁篇的正文与
    /// 篇数都不在这些页面露出。includingFaceLocked 时只滤暗格、
    /// 上锁篇照显（标签页与时间线统一：上锁行显泡泡占位，不露
    /// 正文）；导出等需要全量的路径仍走 localEntries 自行决定。
    static func visibleLocalEntries(accountId: Int, includingFaceLocked: Bool = false) -> [Entry] {
        visibleLocalEntriesWithCompleteness(accountId: accountId, includingFaceLocked: includingFaceLocked).entries
    }

    /// 同上并带本地完整性：完整存档（loadAllEntries 认完成标记）
    /// 才 complete=true，此时本地集可作纠正依据（旧行本地已
    /// 暗格/去标签即不在集内）；只有可读日是部分集，只能并
    /// 独有/叠新版，不能凭缺席删行。
    static func visibleLocalEntriesWithCompleteness(accountId: Int, includingFaceLocked: Bool = false) -> (entries: [Entry], complete: Bool) {
        let filter: ([Entry]) -> [Entry] = { list in
            list.filter { includingFaceLocked ? !$0.isArchived : $0.isContentVisible }
        }
        if let all = BearyEntrySyncStore.loadAllEntries(accountId: accountId) {
            return (filter(all), true)
        }
        let readable = BearyEntrySyncStore.loadReadableEntries(accountId: accountId, requireCompletionMarker: false) ?? []
        return (filter(readable), false)
    }
}
