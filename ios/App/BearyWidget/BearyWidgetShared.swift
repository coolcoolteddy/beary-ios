import Foundation

/// 主屏幕小组件共享快照（App 写、小组件读；不走网络）。
///
/// 口径：
/// - 共享容器走 App Groups（group.com.teddyhn.beary），快照是该容器内唯一的
///   beary-widget-snapshot.json；小组件只读这个文件，不调网络接口、不读 App 沙盒。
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
    /// App 被杀／久未打开时到点自动切换，不靠 App 再运行。
    var appLockRedactAfterMs: Int?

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
        guard let redactAfterMs = appLockRedactAfterMs else { return false }
        return date.timeIntervalSince1970 * 1000 >= Double(redactAfterMs)
    }

    /// 锁定占位副本：篇数／热力／节奏／回访／那年今日全剥离，
    /// 占位渲染与无障碍都读不到真实值（缓存残留防线）。
    func redactedForAppLock() -> BearyWidgetSnapshot {
        var copy = self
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

enum BearyWidgetShared {
    static let appGroupIdentifier = "group.com.teddyhn.beary"
    static let snapshotFileName = "beary-widget-snapshot.json"
    // v4（2026-12-20 连写降次要）：新增 longestStreak。旧版快照
    // 读到即丢弃，升级后小组件先占位、App 首次写盘后恢复，不残留
    // 旧版含摘录／篇数的缓存渲染。
    static let snapshotVersion = 4
    /// 缩略图文件名前缀（清理时只删此前缀的 .jpg，不碰容器内其他文件）。
    static let thumbnailPrefix = "widget-thumb-"

    static func containerURL() -> URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier)
    }

    /// 小组件快照/缩略图可由 App 重写，不进设备备份（App Group 容器
    /// 默认进备份）。本文件不在主 App 的 FileManager extension 所在
    /// target 内，内联一份与主实现同口径的小实现；原子写后重设。
    static func excludeFromBackup(_ url: URL) {
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutable = url
        try? mutable.setResourceValues(values)
    }

    static func snapshotURL() -> URL? {
        containerURL()?.appendingPathComponent(snapshotFileName)
    }

    static func readSnapshot() -> BearyWidgetSnapshot? {
        guard let url = snapshotURL(),
              let data = try? Data(contentsOf: url),
              let snapshot = try? JSONDecoder().decode(BearyWidgetSnapshot.self, from: data),
              snapshot.version == snapshotVersion else { return nil }
        return snapshot
    }

    /// 原子写盘（.atomic 先写临时文件再改名，不让小组件读到半截文件）。
    @discardableResult
    static func writeSnapshot(_ snapshot: BearyWidgetSnapshot) -> Bool {
        guard let url = snapshotURL(),
              let data = try? JSONEncoder().encode(snapshot) else { return false }
        do {
            try data.writeAtomically(to: url)
            excludeFromBackup(url)
            return true
        } catch {
            return false
        }
    }

    /// 擦快照与全部缩略图（登出／切号先擦再写新态，旧账号内容不残留）。
    static func wipeSnapshotAndThumbnails() {
        if let url = snapshotURL() {
            try? FileManager.default.removeItem(at: url)
        }
        pruneThumbnails(keeping: [])
    }

    /// 缩略图文件 URL：只认 basename 且须带前缀，防快照被改后路径穿越。
    static func thumbnailURL(fileName: String) -> URL? {
        guard fileName.hasPrefix(thumbnailPrefix),
              !fileName.contains("/"), !fileName.contains(".."),
              fileName.hasSuffix(".jpg") else { return nil }
        return containerURL()?.appendingPathComponent(fileName)
    }

    /// 清理不在保留集里的旧缩略图（无图／摘录关／非 Plus／删篇改暗格后调用）。
    static func pruneThumbnails(keeping fileNames: Set<String>) {
        guard let dir = containerURL() else { return }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        for name in names where name.hasPrefix(thumbnailPrefix) && name.hasSuffix(".jpg") {
            if !fileNames.contains(name) {
                try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
            }
        }
    }
}
