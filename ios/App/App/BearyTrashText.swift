import UIKit

// O-2 拆分：网页文案口径（TrashText）（自 BearyTrashViewController.swift 纯搬移，零行为变化）

// MARK: - 网页文案口径（fmtDayTime / fmtDelLabel / trash-meta）

enum TrashText {

    static func lineSpaced(text: String, font: UIFont, lineHeightMultiple: CGFloat, color: UIColor) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineHeightMultiple = lineHeightMultiple
        // P3-3：富文本段落样式会覆盖 label 的 lineBreakMode，此处同步按字符断行（字号行高不动）。
        style.lineBreakMode = .byCharWrapping
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: style,
        ]
        return NSAttributedString(string: text, attributes: attributes)
    }

    /// [24] 小项 6：日记创建日期一律“/”绝对日期（2026-11-30 Li 定，广场外一律绝对；
    /// 同年 M/d、跨年 yyyy/M/d，按篇时区；见 BearyLocalizedDate.slashDateString）。
    /// 2026-11-25：日记创建日期走 diaryTimeString；2026-11-30 改走 slashDateString 绝对日期；
    /// 删除日期（deletedLabel）仍走 G8 北京口径，不动。
    /// 日记时区（2026-11-21 v20 §二）：“写于”是日记时间，按原篇时区显示。
    static func createdLabel(ms: Int, timeZone: TimeZone? = nil) -> String {
        let date = Date(millisecondsSince1970: ms)
        return BearyLocalizedDate.slashDateString(from: date, timeZone: timeZone)
    }

    /// 网页 fmtDelLabel：今天 → 今天 H:mm；昨天 → 昨天；否则 M月d日。
    /// [24] 小项 6：今天态小时亦不补零，与上条同口径。
    /// G8：今天/昨天判定与显示均走北京日历/时区，不用设备时区。
    /// 2026-11-21 日期完全本地化：今天／昨天词与日期跟 App 语言（见 BearyLocalizedDate），
    /// 时区沿用既有 GMT+8；中文输出与改前一致。
    static func deletedLabel(ms: Int) -> String {
        let date = Date(millisecondsSince1970: ms)
        let calendar = BearyBeijingDay.calendar
        if calendar.isDateInToday(date) {
            return BearyLocalizedDate.todayWord(timeZone: BearyLocalizedDate.gmt8) + " " + BearyLocalizedDate.timeString(from: date, timeZone: BearyLocalizedDate.gmt8)
        }
        if calendar.isDateInYesterday(date) {
            return BearyLocalizedDate.yesterdayWord(timeZone: BearyLocalizedDate.gmt8)
        }
        // 跨年显示年份（规范 §12）：同年「M月d日」，跨年「yyyy年M月d日」。
        let year = calendar.component(.year, from: date)
        let currentYear = calendar.component(.year, from: Date())
        return year == currentYear
            ? BearyLocalizedDate.monthDayString(from: date, timeZone: BearyLocalizedDate.gmt8)
            : BearyLocalizedDate.yearMonthDayString(from: date, timeZone: BearyLocalizedDate.gmt8)
    }

    /// 网页 trash-meta：写于 … · 删除于 … · 还剩 N 天。
    /// W8：任一字段缺失时该段值显示“—”，不得用 1970 年日期或 0 天填充。
    static func metaLine(trashValue: TrashItem) -> String {
        let createdPart: String
        if let createdAt = trashValue.createdAt, createdAt > 0 {
            createdPart = String(format: NSLocalizedString("trash.meta.created", comment: ""), createdLabel(ms: createdAt, timeZone: trashValue.diaryTimeZone))
        } else {
            createdPart = String(format: NSLocalizedString("trash.meta.created", comment: ""), "—")
        }
        let deletedPart: String
        if let deletedAt = trashValue.deletedAt, deletedAt > 0 {
            deletedPart = String(format: NSLocalizedString("trash.meta.deleted", comment: ""), deletedLabel(ms: deletedAt))
        } else {
            deletedPart = String(format: NSLocalizedString("trash.meta.deleted", comment: ""), "—")
        }
        // 扫荡 B：倒计时按 deletedAt 现算，不直接沿用服务端快照。
        // 本地桶的 daysLeft 是上次同步时的快照：离线多日后再进回收站，
        // 快照会把已过去的天数继续算在内（越放越大）。现算公式与服务端
        // GET /beary/api/trash 的 days_left 同款（ceil，不足一天算一天）；
        // 两者都有时取较小值——倒计时只会减少，既纠正陈旧快照，又不因
        // 设备时钟偏慢而多算；只有快照时沿用快照，两者皆无时显“—”。
        let user = SessionManager.shared.currentUser
        let retentionDays = BearyPlusGate.trashPresentationRetentionDays(
            item: trashValue, retentionDays: BearyPlusGate.trashRetentionDays(user: user),
            isLocalBucket: user == nil, hasExpiredPlus: BearyPlusGate.hasExpiredPlus(user: user))
        let computedDaysLeft: Int? = {
            guard let deletedAt = trashValue.deletedAt, deletedAt > 0 else { return nil }
            let nowMs = Date().timeIntervalSince1970 * 1000.0
            // D24：未来删除时间按现在计，还剩天数不超完整保留期；
            // 先粘性钳制，起点至多滑容差一天不无限滑。
            let clampedDeletedAt = BearyClockClamp.clampMs(
                Int64(deletedAt), kind: "trash", id: trashValue.id,
                field: "deletedAt")
            let startMs = Double(BearyClockClamp.retentionStartMs(
                deletedAtMs: clampedDeletedAt, nowMs: Int64(nowMs)))
            let remainingDays = ceil((startMs + Double(retentionDays) * 24 * 3600 * 1000 - nowMs) / (24 * 3600 * 1000))
            return max(0, Int(remainingDays))
        }()
        let daysPart: String
        if let storedSnapshot = trashValue.daysLeft, let computed = computedDaysLeft {
            // A free snapshot must not override the current 90-day deadline,
            // including an unresolved entitlement or a locally protected item.
            let stored = retentionDays > BearyPlusGate.freeTrashRetentionDays ? computed : storedSnapshot
            daysPart = NSString.localizedStringWithFormat(NSLocalizedString("trash.days_left", comment: "") as NSString, max(0, min(stored, computed))) as String
        } else if let daysLeft = computedDaysLeft ?? trashValue.daysLeft.map({ max(0, $0) }) {
            daysPart = NSString.localizedStringWithFormat(NSLocalizedString("trash.days_left", comment: "") as NSString, daysLeft) as String
        } else {
            daysPart = NSLocalizedString("trash.days_left_unknown", comment: "")
        }
        return createdPart + " · " + deletedPart + " · " + daysPart
    }
}
