import CryptoKit
import Foundation

/// 主屏幕小组件共享快照（App 写、小组件读；不走网络）。
///
/// 口径：
/// - 共享容器走 App Groups（group.com.teddyhn.beary），快照是该容器内唯一的
///   beary-widget-snapshot.json；小组件只读快照、可见许可和引用的缩略图。
/// - Plus 门不在小组件里算：App 侧按 BearyPlusGate.canUsePlusFeature 求值后把
///   isPlus 写进快照（见 BearyWidgetSnapshotWriter），小组件只按快照里的值
///   决定锁态／内容态——Widget extension 的 Bundle.main 里没有
///   BearyDistributionChannel，门逻辑放 App 侧才是对的。
/// - 快照带 dayKey：条目日期与 dayKey 不符（次日预生成条目、久未开 App）时
///   小组件按降级渲染——热力窗口滚动、无橙圈，中／大号骨架，不露旧摘录。
/// - 隐私剥离在写盘源头做（2026-12-14 回顾三尺寸定版）：非 Plus 不写
///   memory／history 与付费统计；摘录开关关时不写标题／摘录／缩略图／篇 id，
///   只写日期与篇数类。快照里没有的东西，无障碍也读不到。
/// - 缩略图是 App Group 内独立 JPEG 文件（预缩放 ≤216px、去 EXIF），
///   快照只存文件名，不塞 Base64；旧图由写盘方清理。
struct BearyWidgetSnapshot: Codable, Equatable {
    /// 快照结构版本（以后改字段即 +1，旧快照读到版本不对即丢弃）。
    var version: Int
    /// 快照写盘时刻（毫秒）。
    var updatedAtMs: Int
    /// 快照对应的本地日（YYYY-MM-DD，设备日历）；热力／节奏串以此日为末日锚点。
    var dayKey: String
    /// 快照所属账号桶（游客 -1）；切号／登出时写盘方先擦旧快照再写新态。
    var accountId: Int
    /// App 侧求好的 Plus 门结果（见文件头）。
    var isPlus: Bool
    /// 摘录 opt-in 开关（设置 → 隐私，默认关）；关时 memory／history 只有日期。
    var showExcerpts: Bool
    /// 近 35 天写作热力：35 字符等级串（'0'...'3'，最旧→今天，今天是末字符）。
    var heatmap: String
    /// 最近四周节奏：28 字符等级串（最旧→今天）；非 Plus 为空串。
    var rhythm: String
    /// 本月篇数（可见篇）；非 Plus 为 0（付费统计剥离）。
    var monthCount: Int
    /// 当前连续天数（今天或昨天起连续；小号免费，与 Plus 无关）。
    var currentStreak: Int
    /// 最长连续天数（断链时次要展示，不显连写 0 天；与 currentStreak 同口径）。
    var longestStreak: Int
    /// 今年篇数（可见篇）；非 Plus 为 0。
    var yearCount: Int
    /// 本周篇数（周一起，小号免费）。
    var weekCount: Int
    /// 今天是否已写（可见篇）。
    var wroteToday: Bool
    /// 记忆回访（中号主卡、大号那年今日缺席时回落）；非 Plus 为 nil，
    /// 无合格篇为 nil（小组件显空态，不编造）。
    var memory: BearyWidgetMemoryEntry?
    /// 那年今日（同月同日往年最近一年首篇）；非 Plus 为 nil。
    var history: BearyWidgetHistoryEntry?
    /// 隐私 b（2026-12-20）：App 锁遮蔽时刻（毫秒）。nil＝未开 App 锁
    /// 或 App 前台已解锁，快照照常渲染；非 nil 时条目日期到达该时刻起
    /// 小组件只渲染锁定占位（不带篇数／时间／图）。写盘方在进后台时
    /// 写入「后台时刻＋免验时长」、锁屏挂上时写入过去时刻并同时剥离
    /// 快照内容本身；解锁后重写为 nil。时间线预生成该时刻的占位条目，
    /// 到期条目不保留内容，实际缓存切换时机由系统决定。
    var appLockRedactAfterMs: Int?
    /// Each visible publication has its own receipt. Old timeline entries cannot borrow a later grant.
    var publicationID: UUID? = nil

    fileprivate var thumbnailNames: Set<String> {
        Set([memory?.thumbnailFileName, history?.thumbnailFileName].compactMap { $0 })
    }

    /// 连写按条目日期重算（快照过期时）：快照日写了、过期 1 天时
    /// 昨天仍是锚点，连写不变；快照日没写或过期 ≥2 天，中间已有
    /// 整天没写，断链回 0。快照自相矛盾（热力末日与 wroteToday
    /// 对不上、写了却连写 0、负数、热力串长度不对）算不出，回 nil，
    /// 调用方保留快照值并标截至日期，不冒充今天。
    func displayStreak(staleDays: Int) -> Int? {
        if currentStreak < 0 { return 0 }
        guard heatmap.count == 35,
              let lastDay = heatmap.last,
              (lastDay != "0") == wroteToday,
              !wroteToday || currentStreak > 0 else { return nil }
        if staleDays <= 0 { return currentStreak }
        if staleDays == 1 && wroteToday { return currentStreak }
        return 0
    }

    /// 条目日期是否已到遮蔽时刻。
    func isAppLockRedacted(at date: Date) -> Bool {
        Self.expired(appLockRedactAfterMs, at: date)
    }

    static func expired(_ deadline: Int?, at date: Date) -> Bool {
        guard let deadline else { return false }
        return date >= Date(timeIntervalSince1970: Double(deadline) / 1000)
    }

    /// 锁定占位副本：篇数／热力／节奏／回访／那年今日全剥离，
    /// 占位渲染与无障碍都读不到真实值（缓存残留防线）。
    func redactedForAppLock() -> BearyWidgetSnapshot {
        var copy = self
        copy.publicationID = nil
        copy.appLockRedactAfterMs = 0
        copy.isPlus = false
        copy.showExcerpts = false
        copy.heatmap = ""
        copy.rhythm = ""
        copy.monthCount = 0
        copy.currentStreak = 0
        copy.longestStreak = 0
        copy.yearCount = 0
        copy.weekCount = 0
        copy.wroteToday = false
        copy.memory = nil
        copy.history = nil
        return copy
    }
}

/// 记忆回访行。摘录开关关时只有 dayKey，其余字段一律 nil。
struct BearyWidgetMemoryEntry: Codable, Equatable {
    /// 该篇本地日（YYYY-MM-DD，按该篇自身时区）。
    var dayKey: String
    var entryId: String?
    /// 标题（无标题为 nil，小组件以摘录顶替主行）。
    var title: String?
    /// 正文开头纯文本（记号已剥、空白已折叠）；只有图片时为空串。
    var excerpt: String?
    var hasImages: Bool
    /// 缩略图文件名（App Group 内，basename）；无图／未就绪为 nil。
    var thumbnailFileName: String?
}

/// 那年今日行。摘录开关关时只有 year／dayKey，其余字段一律 nil。
struct BearyWidgetHistoryEntry: Codable, Equatable {
    var year: Int
    /// 该篇本地日（YYYY-MM-DD，按该篇自身时区）。
    var dayKey: String
    var entryId: String?
    var title: String?
    var excerpt: String?
    var hasImages: Bool
    var thumbnailFileName: String?
}

struct BearyWidgetShared {
    static let appGroupIdentifier = "group.com.teddyhn.beary"
    static let snapshotFileName = "beary-widget-snapshot.json"
    static let permitFileName = "beary-widget-visible.v1"
    // Negative evidence only. An old redacted snapshot may also have come
    // from a session mismatch or a failed write. It cannot assert a lock.
    private static let lockedMask = Data(#"{"state":"locked-v1"}"#.utf8)
    private static let lockedReceipt = Data("locked-v1\n".utf8)
    // v7 requires a new publication ID and a separate positive receipt.
    static let snapshotVersion = 7
    static let thumbnailPrefix = "widget-thumb-"

    static var live: Self {
        Self(directory: FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier))
    }

    private let directory: URL?
    private let writeData: (Data, URL) throws -> Void

    init(directory: URL?, writeData: @escaping (Data, URL) throws -> Void = { try $0.writeAtomically(to: $1) }) {
        self.directory = directory
        self.writeData = writeData
    }

    private var snapshotURL: URL? { directory?.appendingPathComponent(Self.snapshotFileName) }
    private var permitURL: URL? { directory?.appendingPathComponent(Self.permitFileName) }

    private func write(_ data: Data, to url: URL) throws {
        try writeData(data, url)
        excludeFromBackup(url)
    }

    private func excludeFromBackup(_ url: URL) {
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutable = url
        try? mutable.setResourceValues(values)
    }

    // A consistency receipt, not a secret. Hash the exact bytes, including
    // account, deadline and fresh publication ID. No second JSON encoding.
    private func permit(for bytes: Data) -> Data {
        Data("visible-v1\n".utf8) + Data(SHA256.hash(data: bytes))
    }

    private func stored() -> (snapshot: BearyWidgetSnapshot, bytes: Data)? {
        // Decode legacy references for removal only. Reads below enforce v7.
        guard let url = snapshotURL, let data = try? Data(contentsOf: url),
              let snapshot = try? JSONDecoder().decode(BearyWidgetSnapshot.self, from: data) else { return nil }
        return (snapshot, data)
    }

    enum Presentation: Equatable {
        case unavailable, locked, current

        var inlineCaptureText: String {
            if self == .locked { return NSLocalizedString("app_lock.locked", comment: "") }
            return NSLocalizedString("capture.widget.name", comment: "")
        }
    }

    private func verified(at date: Date?, now instant: Date?) -> (Presentation, BearyWidgetSnapshot?) {
        guard let snapshotURL, let permitURL, let bytes = try? Data(contentsOf: snapshotURL) else {
            return (.unavailable, nil)
        }
        if bytes == Self.lockedMask {
            let receipt = try? Data(contentsOf: permitURL)
            return (receipt == Self.lockedReceipt ? .locked : .unavailable, nil)
        }
        guard let snapshot = try? JSONDecoder().decode(BearyWidgetSnapshot.self, from: bytes),
              snapshot.version == Self.snapshotVersion, snapshot.publicationID != nil else {
            return (.unavailable, nil)
        }
        let expected = permit(for: bytes)
        guard let proof = try? Data(contentsOf: permitURL), proof == expected else {
            return (.unavailable, nil)
        }
        let now = instant ?? Date()
        guard !snapshot.isAppLockRedacted(at: max(date ?? now, now)) else { return (.locked, nil) }
        return (.current, snapshot)
    }

    func readSnapshot(now: Date? = nil) -> BearyWidgetSnapshot? {
        verified(at: nil, now: now).1
    }

    func presentation(for entry: BearyWidgetSnapshot?, at date: Date, now: Date? = nil) -> Presentation {
        let (state, live) = verified(at: date, now: now)
        if state == .current && live != entry { return .unavailable }
        return state
    }

    func isCurrent(_ entry: BearyWidgetSnapshot?, now: Date? = nil) -> Bool {
        guard let entry, entry.publicationID != nil else { return false }
        return readSnapshot(now: now) == entry
    }

    func thumbnailURL(fileName: String) -> URL? {
        guard fileName.hasPrefix(Self.thumbnailPrefix), !fileName.contains("/"),
              !fileName.contains(".."), fileName.hasSuffix(".jpg") else { return nil }
        return directory?.appendingPathComponent(fileName)
    }

    private func removeThumbnails(_ names: Set<String>) {
        for name in names {
            guard let url = thumbnailURL(fileName: name) else { continue }
            try? FileManager.default.removeItem(at: url)
        }
    }

    // Orphans from interrupted / legacy writes need a directory scan. List
    // off main, then recheck the current filenames in each small main turn.
    func sweepOrphans() {
        guard let directory else { return }
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
            .filter { thumbnailURL(fileName: $0) != nil }
        for start in stride(from: 0, to: names.count, by: 8) {
            let batch = Set(names[start...].prefix(8))
            DispatchQueue.main.async {
                let keep = self.stored()?.snapshot.thumbnailNames ?? []
                self.removeThumbnails(batch.subtracting(keep))
            }
        }
    }

    // All mutations below run in the app's short main-queue publication
    // transaction. No corpus reads, image requests or waits on the build queue.
    private func revoke() -> Bool {
        guard let url = permitURL else { return false }
        do {
            try FileManager.default.removeItem(at: url)
            return true
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            return true
        } catch {
            // A failed unlink need not mean that atomic replacement fails.
            do { try write(Data(), to: url); return true } catch { return false }
        }
    }

    fileprivate func withdraw(mask: Bool, confirmedLocked: Bool = false) {
        _ = revoke()
        guard let url = snapshotURL else { return }
        let previous = stored()?.snapshot
        defer { removeThumbnails(previous?.thumbnailNames ?? []) }
        if confirmedLocked, let permitURL {
            do {
                try write(Self.lockedMask, to: url)
                try write(Self.lockedReceipt, to: permitURL)
                return
            } catch { /* no usable pair, remove the snapshot below */ }
        } else if mask, let snapshot = previous, snapshot.version == Self.snapshotVersion,
           let bytes = try? JSONEncoder().encode(snapshot.redactedForAppLock()) {
            do { try write(bytes, to: url); return } catch { /* remove old bytes below */ }
        }
        do { try FileManager.default.removeItem(at: url) }
        catch let error as CocoaError where error.code == .fileNoSuchFile { return }
        catch { try? write(Data(), to: url) }
    }

    fileprivate func publish(_ snapshot: BearyWidgetSnapshot, thumbnails: [String: Data]) -> Bool {
        guard let url = snapshotURL, let permitURL, revoke() else {
            withdraw(mask: true)
            return false
        }
        let oldNames = stored()?.snapshot.thumbnailNames ?? []
        let keep = snapshot.thumbnailNames
        do {
            for name in keep {
                guard let target = thumbnailURL(fileName: name) else { throw CocoaError(.fileWriteInvalidFileName) }
                if let data = thumbnails[name] { try write(data, to: target) }
                else { excludeFromBackup(target) }
            }
            let data = try JSONEncoder().encode(snapshot)
            try write(data, to: url)
            removeThumbnails(oldNames.subtracting(keep))
            try write(permit(for: data), to: permitURL)
            return true
        } catch {
            withdraw(mask: false)
            removeThumbnails(keep.union(oldNames))
            return false
        }
    }

    fileprivate var storedAccount: Int? { stored()?.snapshot.accountId }
}

/// Only the app publishes. Main-queue isolation also serializes access to
/// the real lock overlay and SessionManager. Work leaving this gate gets
/// one ticket. Reentry after any newer transaction, including A→B→A, fails.
final class BearyWidgetPublication {
    struct Access: Equatable {
        let accountId: Int
        let session: Int
        let isPlus: Bool
        let showExcerpts: Bool
        let redactAfterMs: Int?

        init?(accountId: Int?, session: Int, isPlus: Bool, showExcerpts: Bool,
              locked: Bool, redactAfterMs: Int?, now: Date = Date()) {
            guard let accountId, accountId == -1 || accountId > 0, !locked else { return nil }
            guard !BearyWidgetSnapshot.expired(redactAfterMs, at: now) else { return nil }
            self.accountId = accountId
            self.session = session
            self.isPlus = isPlus
            self.showExcerpts = showExcerpts
            self.redactAfterMs = redactAfterMs
        }

        func matches(_ snapshot: BearyWidgetSnapshot) -> Bool {
            snapshot.accountId == accountId && snapshot.isPlus == isPlus && snapshot.showExcerpts == showExcerpts
        }
    }

    struct Ticket {
        let id: UUID
        let access: Access
        let previous: BearyWidgetSnapshot?
    }

    private let storage: () -> BearyWidgetShared
    private let reload: () -> Void
    private var generation = UUID()
    private var active: Access?
    private var pending = false
    private var firstRead = true

    init(storage: @escaping () -> BearyWidgetShared, reload: @escaping () -> Void) {
        self.storage = storage
        self.reload = reload
    }

    private func invalidate() {
        generation = UUID()
        active = nil
        pending = false
        firstRead = false
    }

    func acceptsCallback(_ id: UUID) -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
        return id == generation && active != nil
    }

    func clear() {
        dispatchPrecondition(condition: .onQueue(.main))
        invalidate()
        storage().withdraw(mask: false)
        reload()
    }

    func purge(accountId: Int) {
        dispatchPrecondition(condition: .onQueue(.main))
        let files = storage()
        if active?.accountId == accountId { invalidate() }
        if let stored = files.storedAccount, stored != accountId { return }
        firstRead = false
        files.withdraw(mask: false)
        reload()
    }

    func begin(_ access: Access?, confirmedLocked: Bool = false,
               privacyChangeOnly: Bool = false, now: Date = Date()) -> Ticket? {
        dispatchPrecondition(condition: .onQueue(.main))
        let former = active
        let first = firstRead
        let building = pending
        invalidate()
        let files = storage()
        let locked = confirmedLocked || BearyWidgetSnapshot.expired(access?.redactAfterMs, at: now)
        guard let access, !locked else {
            files.withdraw(mask: true, confirmedLocked: locked)
            reload()
            return nil
        }
        active = access
        var previous = files.readSnapshot(now: now)
        if let old = previous, access.matches(old),
           first || (former?.session == access.session && former?.accountId == access.accountId) {
            // Only a still-authorized projection may cross a grace change.
            if old.appLockRedactAfterMs != access.redactAfterMs {
                var adjusted = old
                adjusted.appLockRedactAfterMs = access.redactAfterMs
                adjusted.publicationID = UUID()
                previous = files.publish(adjusted, thumbnails: [:]) ? adjusted : nil
                reload()
            }
        } else {
            files.withdraw(mask: false)
            previous = nil
            reload()
        }
        // A synchronous lock/grace patch never needs to start an unrelated
        // journal scan. Replace a superseded build or a missing projection.
        if privacyChangeOnly && !building && previous != nil { return nil }
        pending = true
        return Ticket(id: generation, access: access, previous: previous)
    }

    @discardableResult
    func commit(_ snapshot: BearyWidgetSnapshot, thumbnails: [String: Data],
                ticket: Ticket, current: Access?, confirmedLocked: Bool = false, now: Date = Date()) -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
        guard ticket.id == generation, pending else { return false }
        pending = false
        let files = storage()
        let locked = confirmedLocked || BearyWidgetSnapshot.expired(current?.redactAfterMs, at: now)
        guard !locked, ticket.access == current, ticket.access.matches(snapshot), snapshot.version == BearyWidgetShared.snapshotVersion,
              snapshot.appLockRedactAfterMs == ticket.access.redactAfterMs,
              !snapshot.isAppLockRedacted(at: now) else {
            active = nil
            files.withdraw(mask: true, confirmedLocked: locked)
            reload()
            return false
        }
        if let old = ticket.previous, thumbnails.isEmpty, files.isCurrent(old, now: now) {
            var normalized = snapshot
            normalized.updatedAtMs = old.updatedAtMs
            normalized.publicationID = old.publicationID
            if normalized == old { return true }
        }
        var fresh = snapshot
        fresh.publicationID = ticket.id
        let published = files.publish(fresh, thumbnails: thumbnails)
        if !published { active = nil }
        reload()
        return published
    }
}
