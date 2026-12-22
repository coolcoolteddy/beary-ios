import Foundation

// 延迟批注（第一批功能 3/3，2026-12-22 Li 批准）：写满 7／30 天后
// 在那年今日旁提示给旧篇加一句换色批注。原篇与原快照不改，批注走
// 现有段下批注（长按选字）落 BearyProfileAssetsStore，随 profile-assets
// 腿 iCloud／LAN 同步（只留本机篇的批注不出本机，与现行口径一致）。
// 不推送、不催；设置里可关；Plus 不卡；游客可用（本地桶）。
// 本文件只碰 Foundation＋Entry，进 App 与 BearyCoreTests 双 target。

enum BearyDelayedAnnotation {

    struct Candidate: Equatable {
        var entryId: String
        /// 7 或 30。
        var milestoneDays: Int
        /// 写下至今的日历天数（按篇自身时区的日界）。
        var ageDays: Int
    }

    static let milestones = [7, 30]

    // MARK: 开关与去重（本机偏好；批注本体随同步腿走）

    private static let enabledKey = "beary_delayed_annotation_enabled"
    private static let dismissedKey = "beary_delayed_annotation_dismissed"

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) == nil
            || UserDefaults.standard.bool(forKey: enabledKey)
    }

    static func setEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: enabledKey)
    }

    /// 关掉记录按账号桶分开存（游客 -1），切账号不串。
    static func dismissedKeys(accountId: Int) -> Set<String> {
        Set(UserDefaults.standard.stringArray(
            forKey: "\(dismissedKey)_\(accountId)") ?? [])
    }

    static func dismiss(entryId: String, milestoneDays: Int, accountId: Int) {
        var keys = dismissedKeys(accountId: accountId)
        keys.insert(key(entryId: entryId, milestoneDays: milestoneDays))
        UserDefaults.standard.set(
            Array(keys).sorted(), forKey: "\(dismissedKey)_\(accountId)")
    }

    static func key(entryId: String, milestoneDays: Int) -> String {
        "\(entryId)|\(milestoneDays)"
    }

    // MARK: 到期判定（纯函数，测试直调）

    /// annotatedAtMsByEntryId：每篇已有段下批注的创建时间（毫秒）列表。
    /// 某档到期后已加过批注（批注时间 ≥ 写下＋该档天数）即该档完成，
    /// 不再重复提示；7 档完成不挡 30 档，30 档完成两档都不再提示。
    /// 暗格（归档）／上锁／示例／占位／无正文篇不提示、不露内容。
    /// 多篇到期只提示一篇：取写下最近的（最新到期先看），处理完下一篇自然顶上。
    static func candidate(
        entries: [Entry],
        now: Date,
        annotatedAtMsByEntryId: [String: [Int64]],
        dismissed: Set<String>
    ) -> Candidate? {
        var best: (candidate: Candidate, createdAtMs: Int64)?
        for entry in entries {
            guard entry.isContentExposable,
                  let entryId = entry.id, !entryId.isEmpty,
                  let createdAtMs = entry.createdAt, createdAtMs > 0,
                  let content = entry.content,
                  !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { continue }
            let calendar = entry.diaryCalendar
            let written = Date(timeIntervalSince1970: TimeInterval(createdAtMs) / 1000)
            let age = calendar.dateComponents(
                [.day],
                from: calendar.startOfDay(for: written),
                to: calendar.startOfDay(for: now)).day ?? 0
            guard age >= milestones[0] else { continue }
            // 当前档：满 30 取 30，否则 7。30 档未完成时不回退提示 7 档，
            // 两档去重只认各自完成态。
            let milestone = age >= milestones[1] ? milestones[1] : milestones[0]
            if dismissed.contains(key(entryId: entryId, milestoneDays: milestone)) {
                continue
            }
            // 到期时刻与年龄同口径：写下日（篇时区日界）＋档天数，
            // 不用 createdAt＋24h×档，避免跨午夜／夏令时差一天。
            let dueDate = calendar.date(
                byAdding: .day, value: milestone,
                to: calendar.startOfDay(for: written)) ?? written
            let dueMs = Int64(dueDate.timeIntervalSince1970 * 1000)
            let annotated = (annotatedAtMsByEntryId[entryId] ?? [])
                .contains { $0 >= dueMs }
            if annotated { continue }
            let candidate = Candidate(
                entryId: entryId, milestoneDays: milestone, ageDays: age)
            if best == nil || Int64(createdAtMs) > best!.createdAtMs {
                best = (candidate, Int64(createdAtMs))
            }
        }
        return best?.candidate
    }
}
