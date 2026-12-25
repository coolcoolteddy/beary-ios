import Foundation

/// Local projection authority only; never encoded into a Watch snapshot.
/// An unresolved identity is not the same as a confirmed local guest.
struct BearyWatchSnapshotOwner: Equatable {
    let accountId: Int
    let sessionGeneration: Int
    let authEpoch: Int

    static func resolve(userId: Int?, isConfirmedLocalGuest: Bool, localAccountId: Int,
                        sessionGeneration: Int, authEpoch: Int) -> Self? {
        if let userId, userId > 0 {
            return Self(accountId: userId, sessionGeneration: sessionGeneration, authEpoch: authEpoch)
        }
        guard userId == nil, isConfirmedLocalGuest else { return nil }
        return Self(accountId: localAccountId, sessionGeneration: sessionGeneration, authEpoch: authEpoch)
    }
}

/// 手机已知的 App 锁遮蔽策略（v2）。无计划截止并不代表知道手机未来的锁态。
enum BearyWatchSnapshotPrivacy: Codable, Equatable {
    case noScheduledRedaction
    case redactAtMs(Int)
    case redacted

    static func current(locked: Bool, redactAfterMs: Int?, nowMs: Int) -> Self {
        if locked { return .redacted }
        guard let redactAfterMs else { return .noScheduledRedaction }
        return redactAfterMs <= nowMs ? .redacted : .redactAtMs(redactAfterMs)
    }

    var deadline: Date? {
        if case let .redactAtMs(ms) = self {
            return Date(timeIntervalSince1970: Double(ms) / 1000)
        }
        return nil
    }
}

/// 手表快照 DTO（手机与手表双 target 编译，只传这一份纯数据）。
/// 隐私口径：暗格／上锁／示例／占位／只留本机在手机端构建快照时整篇剔除，
/// DTO 里没有它们的任何字段；App 锁挂上时手机发遮蔽快照，手表清缓存。
struct BearyWatchSnapshot: Codable, Equatable {
    var version: Int
    var updatedAtMs: Int
    var redacted: Bool
    /// v1 无此字段，无法区分锁关闭与旧的宽限快照；手表对此不展示内容。
    var appLockPrivacy: BearyWatchSnapshotPrivacy? = nil
    var wroteToday: Bool
    var weekCount: Int
    var items: [BearyWatchItem]
    var historySummary: String?
    var historyDayLabel: String?
    /// 手机已落草稿箱的回执 id；手表凭它把「待同步」翻成「已保存」。
    var lastAckDraftId: String?
    /// 手机已删除的草稿 id（撤销墓碑），手表据此清已保存态。
    var lastDeletedDraftId: String?

    /// 时间线与回顾共用，不允许缺失/旧契约、已遮蔽或过期快照露出任何内容。
    func visible(at date: Date) -> BearyWatchSnapshot? {
        guard version == BearyWatchShared.snapshotVersion, !redacted,
              let appLockPrivacy else { return nil }
        switch appLockPrivacy {
        case .noScheduledRedaction: return self
        case .redactAtMs(let ms):
            return date.timeIntervalSince1970 * 1000 < Double(ms) ? self : nil
        case .redacted: return nil
        }
    }

    /// 手机生成后若锁态变化，发送前仍可剥离全部展示字段，回执独立保留。
    func applyingPrivacy(_ privacy: BearyWatchSnapshotPrivacy) -> BearyWatchSnapshot {
        var copy = self
        copy.appLockPrivacy = privacy
        if redacted || privacy == .redacted {
            copy.redacted = true
            copy.wroteToday = false
            copy.weekCount = 0
            copy.items = []
            copy.historySummary = nil
            copy.historyDayLabel = nil
        }
        return copy
    }
}

struct BearyWatchItem: Codable, Equatable, Identifiable {
    var id: String
    var dayLabel: String
    var timeLabel: String
    var summary: String
}

enum BearyWatchShared {
    static let snapshotVersion = 2
    static let snapshotKey = "bearyWatchSnapshot"
    static let draftKey = "bearyWatchDraft"
    static let deleteDraftKey = "bearyWatchDeleteDraft"
    /// applicationContext 覆盖式且容量小：条数与摘要长度在手机端硬限。
    static let maxItems = 20
    static let maxSummaryCharacters = 30
}
