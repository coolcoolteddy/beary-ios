import Foundation

/// 手表快照 DTO（手机与手表双 target 编译，只传这一份纯数据）。
/// 隐私口径：暗格／上锁／示例／占位在手机端构建快照时整篇剔除，
/// DTO 里没有它们的任何字段；App 锁挂上时手机发遮蔽快照，手表清缓存。
struct BearyWatchSnapshot: Codable, Equatable {
    var version: Int
    var updatedAtMs: Int
    var redacted: Bool
    var wroteToday: Bool
    var weekCount: Int
    var items: [BearyWatchItem]
    var historySummary: String?
    var historyDayLabel: String?
    /// 手机已落草稿箱的回执 id；手表凭它把「待同步」翻成「已保存」。
    var lastAckDraftId: String?
    /// 手机已删除的草稿 id（撤销墓碑），手表据此清已保存态。
    var lastDeletedDraftId: String?
}

struct BearyWatchItem: Codable, Equatable, Identifiable {
    var id: String
    var dayLabel: String
    var timeLabel: String
    var summary: String
}

enum BearyWatchShared {
    static let snapshotVersion = 1
    static let snapshotKey = "bearyWatchSnapshot"
    static let draftKey = "bearyWatchDraft"
    static let deleteDraftKey = "bearyWatchDeleteDraft"
    /// applicationContext 覆盖式且容量小：条数与摘要长度在手机端硬限。
    static let maxItems = 20
    static let maxSummaryCharacters = 30
}
