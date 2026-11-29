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
/// - 快照带 dayKey：小组件按快照的日期标头；App 一天没开、快照过期时仍照实
///   显示快照那天的那篇（带那天日期），不编造“今天”的内容。
struct BearyWidgetSnapshot: Codable, Equatable {
    /// 快照结构版本（以后改字段即 +1，旧快照读到版本不对即丢弃）。
    var version: Int
    /// 快照写盘时刻（毫秒）。
    var updatedAtMs: Int
    /// 快照对应的本地日（YYYY-MM-DD，设备日历）。
    var dayKey: String
    /// 是否已登录（游客态无内容可写）。
    var isLoggedIn: Bool
    /// App 侧求好的 Plus 门结果（见文件头）。
    var isPlus: Bool
    /// 今天那篇（createdAt 最新一篇；没有为 nil）。
    var today: BearyWidgetEntry?
    /// 那年今日（同月同日往年最近一年首篇；没有为 nil）。
    var history: BearyWidgetHistoryEntry?
}

/// 小组件用日记行（只带渲染要的字段，不带全文附件与图片原 key——
/// 小组件不显示图片，只显示正文开头）。
struct BearyWidgetEntry: Codable, Equatable {
    var id: String
    /// 正文开头纯文本（[mood:]/[gif:] 记号已剥掉、空白已折叠；只有图片时为空串，
    /// 小组件按 hasImages 显示“只有图片”）。
    var excerpt: String
    var hasImages: Bool
}

/// 那年今日行。
struct BearyWidgetHistoryEntry: Codable, Equatable {
    var year: Int
    var entryId: String
    var excerpt: String
    var hasImages: Bool
}

enum BearyWidgetShared {
    static let appGroupIdentifier = "group.com.teddyhn.beary"
    static let snapshotFileName = "beary-widget-snapshot.json"
    static let snapshotVersion = 1

    static func containerURL() -> URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier)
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
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}
