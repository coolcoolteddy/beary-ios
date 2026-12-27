import AppIntents
import SwiftUI
import WidgetKit

/// beary 主屏幕小组件「回顾」三尺寸（WidgetKit，静态配置，无配置页）。
///
/// 内容只读共享快照（BearyWidgetShared.readSnapshot），不调网络、不读 App 沙盒：
/// - 小号免费：写作热力近 35 天手绘点（等级深浅、今天橙圈）＋本周篇数主位、连写次要
///   ＋本周篇数／今天写没写；
/// - 中号 Plus：记忆回访卡（日期／标题／摘录两行／右侧 72 缩略图）
///   ＋最近四周节奏 28 迷你点；
/// - 大号 Plus：标题「回顾」＋统计小块（本周／本月／今年篇数）＋连续灰字次要行
///   ＋那年今日（缺席回落记忆回访）＋写作热力＋最近四周。
/// 非 Plus 中／大号是骨架轮廓（灰块点阵示意）＋开通 Plus 入口，
/// 绝不模糊真实卡片——快照源头已剥离付费字段，这里也没有真实内容可露。
/// 摘录开关关时快照只有日期，中／大号显日期＋轻文案。
/// 条目日期与快照 dayKey 不符（次日预生成、久未开 App）按降级渲染：
/// 小号热力窗口滚动（新日未知灰点、无橙圈、标截至口径），中／大号骨架，
/// 跨时区回退或日键无效时三尺寸只显示占位，点按回时间线。
/// 样式跟 App 同一套 token（BearyColors）；深色靠动态色自然跟随。
/// 点按走 beary:// 深链（详情／时间线／Plus 页）。


/// App 内强制语言同步到小组件（05 主要 5）：主 App 把语言档写进
/// App Group，这里按同一档换 Bundle.main 的类，与主 App 同一机制。
/// 跟随系统也走与 App 相同的首选语言规则，不交给 Bundle 二次选择。
enum BearyWidgetLanguage {
    private static var installed = false
    static var selection: BearyLanguageResolver.Selection {
        BearyLanguageResolver.selection(defaults: UserDefaults(suiteName: BearyLanguageResolver.appGroupID))
    }
    static func installIfNeeded() {
        guard !installed else { return }
        installed = true
        object_setClass(Bundle.main, BearyWidgetLanguageBundle.self)
    }
}

final class BearyWidgetLanguageBundle: Bundle {
    override func localizedString(forKey key: String, value: String?, table tableName: String?) -> String {
        BearyLanguageResolver.mainCatalogs.localizedString(
            forKey: key, value: value, table: tableName, selection: BearyWidgetLanguage.selection)
    }
}

@main
struct BearyWidgetBundle: WidgetBundle {
    init() { BearyWidgetLanguage.installIfNeeded() }
    var body: some Widget {
        BearyWidget()
        BearyCaptureWidget()
        if #available(iOS 18.0, *) {
            BearyQuickWriteControl()
            BearyCaptureVoiceControl()
            BearyCapturePhotoControl()
        }
    }
}

/// 控制中心「写一笔」（iOS 18 起）：点按跑 BearyWriteDiaryIntent
/// 打开 App 进编辑器；图标用系统 square.and.pencil（控制中心只认
/// SF Symbol 模板，不自画）。也可被用户放到锁屏与操作按钮上。
@available(iOS 18.0, *)
struct BearyQuickWriteControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "BearyQuickWriteControl") {
            ControlWidgetButton(action: BearyWriteDiaryIntent()) {
                Label(NSLocalizedString("local_notifications.action.write", comment: ""),
                      systemImage: "square.and.pencil")
            }
        }
        .displayName(LocalizedStringResource("local_notifications.action.write"))
        .description(LocalizedStringResource("quick_write.intent.description"))
    }
}

struct BearyWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "BearyWidget", provider: BearyWidgetProvider()) { entry in
            BearyWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("Beary")
        .description(Text(NSLocalizedString("widget.gallery.description", comment: "")))
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

struct BearyWidgetTimelineEntry: TimelineEntry {
    let date: Date
    let snapshot: BearyWidgetSnapshot?
    let isPreview: Bool

    init(date: Date, snapshot: BearyWidgetSnapshot?, isPreview: Bool = false) {
        self.date = date
        self.isPreview = isPreview
        self.snapshot = !isPreview && snapshot?.isAppLockRedacted(at: date) == false ? snapshot : nil
    }

    var presentation: BearyWidgetShared.Presentation {
        guard !isPreview else { return .unavailable }
        return BearyWidgetShared.live.presentation(for: snapshot, at: date)
    }
}

struct BearyWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> BearyWidgetTimelineEntry {
        // 占位态会出现在小组件画廊与加载占位里，不放真实内容（隐私）。
        BearyWidgetTimelineEntry(date: Date(), snapshot: nil, isPreview: true)
    }

    func getSnapshot(in context: Context, completion: @escaping (BearyWidgetTimelineEntry) -> Void) {
        // 画廊预览（isPreview）同样不露真实内容；真机快照才读共享快照。
        let snapshot = context.isPreview ? nil : BearyWidgetShared.live.readSnapshot()
        completion(BearyWidgetTimelineEntry(date: Date(), snapshot: snapshot, isPreview: context.isPreview))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<BearyWidgetTimelineEntry>) -> Void) {
        if context.isPreview {
            completion(Timeline(entries: [placeholder(in: context)], policy: .never))
            return
        }
        let snapshot = BearyWidgetShared.live.readSnapshot()
        let calendar = Calendar.current
        let now = Date()
        let todayStart = calendar.startOfDay(for: now)
        // 预生成今日＋次日两条：次日条目日期落在明天，视图按日期不符降级渲染
        // （热力滚动、中／大号骨架），午夜翻日不露昨日回访摘录。
        // policy 在次日午夜（明天结束）后重新取时间线；App 写新快照时
        // reloadAllTimelines 主动刷，不等 policy。
        let tomorrowStart = calendar.date(byAdding: .day, value: 1, to: todayStart) ?? now
        let dayAfterTomorrowStart = calendar.date(byAdding: .day, value: 2, to: todayStart)
            ?? Date(timeIntervalSinceNow: 60 * 60)
        var entries = [
            BearyWidgetTimelineEntry(date: now, snapshot: snapshot),
            BearyWidgetTimelineEntry(date: tomorrowStart, snapshot: snapshot),
        ]
        // 隐私 b：遮蔽时刻在未来（后台免验期内）时预生成到点占位
        // 条目，不带篇数／时间／图。已渲染缓存的切换由系统调度。
        if let snapshot = snapshot, let redactAfterMs = snapshot.appLockRedactAfterMs {
            let redactDate = Date(timeIntervalSince1970: TimeInterval(redactAfterMs) / 1000)
            if redactDate > now && redactDate != tomorrowStart {
                entries.append(BearyWidgetTimelineEntry(
                    date: redactDate, snapshot: nil))
                entries.sort { $0.date < $1.date }
            }
        }
        completion(Timeline(entries: entries, policy: .after(dayAfterTomorrowStart)))
    }
}

// MARK: - 入口视图

struct BearyWidgetEntryView: View {
    var entry: BearyWidgetTimelineEntry
    @Environment(\.widgetFamily) private var family
    /// 专注模式「隐藏敏感内容」时系统置 .privacy：摘录视觉上由
    /// privacySensitive 遮蔽，无障碍标签同步不读标题／摘录。
    @Environment(\.redactionReasons) private var redactionReasons

    /// 只有同一本地日返回 0。快照来自未来（如跨时区回退）或日键无效时，
    /// 没有可向前滚动的窗口，三尺寸都不展示快照内容。
    private static func forwardDays(from dayKey: String, to date: Date, timeZone: TimeZone = .current) -> Int? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parser = dayKeyFormatter(timeZone: timeZone)
        if parser.string(from: date) == dayKey { return 0 }
        guard let snapshotDate = parser.date(from: dayKey),
              parser.string(from: snapshotDate) == dayKey else { return nil }
        let snapshotDay = calendar.startOfDay(for: snapshotDate)
        let entryDay = calendar.startOfDay(for: date)
        guard let days = calendar.dateComponents([.day], from: snapshotDay, to: entryDay).day,
              days > 0 else { return nil }
        return days
    }

    var body: some View {
        Group {
            let state = entry.presentation
            let visible = state == .current && entry.snapshot?.isAppLockRedacted(at: entry.date) == false
            if state == .locked {
                appLockedView
            } else if !entry.isPreview && !visible {
                placeholderView(locked: false)
                    .accessibilityLabel(NSLocalizedString("widget.empty.hint", comment: ""))
            } else {
                let days = entry.snapshot.flatMap { Self.forwardDays(from: $0.dayKey, to: entry.date) }
                switch family {
                case .systemMedium:
                    reviewView(large: false, staleDays: days)
                case .systemLarge:
                    reviewView(large: true, staleDays: days)
                default:
                    smallView(staleDays: days)
                }
            }
        }
        // 全仓等宽数字：根上再挂一层，盖无 .font 的 Text。
        .monospacedDigit()
        .bearyWidgetBackground()
    }

    private var appLockedView: some View {
        placeholderView(locked: true)
            .accessibilityLabel(NSLocalizedString("app_lock.locked", comment: ""))
    }

    private func placeholderView(locked: Bool) -> some View {
        // 大号与内容/骨架同档（padding 18/headline），其余 14/subheadline，
        // 锁定切换时标题不跳位。
        let large = family == .systemLarge
        let label = NSLocalizedString(locked ? "app_lock.locked" : "widget.empty.hint", comment: "")
        return VStack(alignment: .leading, spacing: 8) {
            Text("Beary")
                .font((large ? Font.headline : Font.subheadline).monospacedDigit())
                .fontWeight(.bold)
                .foregroundColor(Color(BearyColors.ink))
            Spacer(minLength: 0)
            Text(label)
                .font(Font.caption.monospacedDigit())
                .fontWeight(.semibold)
                .foregroundColor(Color(BearyColors.gray))
            if locked {
                Text(NSLocalizedString("app_lock.unlock", comment: ""))
                    .font(Font.caption.monospacedDigit())
                    .fontWeight(.semibold)
                    .foregroundColor(Color(BearyColors.deepOrangeText))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(large ? 18 : 14)
        .widgetURL(URL(string: "beary://timeline"))
        .accessibilityElement(children: .ignore)
    }

    // MARK: 小号（免费）

    private func smallView(staleDays: Int?) -> some View {
        let snapshot = staleDays == nil ? nil : entry.snapshot
        let roll = staleDays ?? 0
        let heatmap = rolledHeatmap(snapshot?.heatmap ?? "", staleDays: roll)
        let title = NSLocalizedString("widget.heatmap.title", comment: "")
        let week = snapshot.map { String(format: NSLocalizedString("widget.week.format", comment: ""), $0.weekCount) }
        let footer = snapshot.map { smallFooter(snapshot: $0, staleDays: roll) }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(Font.subheadline.monospacedDigit())
                    .fontWeight(.bold)
                    .foregroundColor(Color(BearyColors.ink))
                Spacer()
                if let week = week {
                    Text(week)
                        .font(Font.caption.monospacedDigit())
                        .fontWeight(.semibold)
                        .foregroundColor(Color(BearyColors.deepOrangeText))
                }
            }
            HeatDots(levels: heatmap, columns: 7, dotSize: 9, spacing: 6,
                     todayRing: staleDays == 0)
            Spacer(minLength: 0)
            if let footer = footer {
                Text(footer)
                    .font(Font.caption.monospacedDigit())
                    .foregroundColor(Color(BearyColors.gray))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(14)
        .widgetURL(URL(string: "beary://timeline"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([title, week, footer].compactMap { $0 }.joined(separator: ", "))
    }

    /// 连写算不出时保留快照值，小号页脚标截至日期。大号只展示同日快照。
    private func streakLine(snapshot: BearyWidgetSnapshot, staleDays: Int = 0) -> String {
        let streak = snapshot.displayStreak(staleDays: staleDays) ?? snapshot.currentStreak
        if streak > 0 {
            return String(format: NSLocalizedString("widget.streak.format", comment: ""), streak)
        }
        return NSString.localizedStringWithFormat(NSLocalizedString("widget.longest_streak.format", comment: "") as NSString, snapshot.longestStreak) as String
    }

    private func smallFooter(snapshot: BearyWidgetSnapshot, staleDays: Int) -> String {
        let line = streakLine(snapshot: snapshot, staleDays: staleDays)
        if staleDays > 0 || snapshot.displayStreak(staleDays: staleDays) == nil {
            // 降级：连写／本周是快照那天的口径，标截至日期，不冒充今天。
            let asOf = String(format: NSLocalizedString("widget.as_of.format", comment: ""),
                              Self.displayDateLabel(dayKey: snapshot.dayKey))
            return "\(line) · \(asOf)"
        }
        let today = NSLocalizedString(snapshot.wroteToday ? "widget.today.written" : "widget.today.not_written", comment: "")
        return "\(line) · \(today)"
    }

    /// 热力串按过期天数滚动：丢最旧、尾部补未知灰点（'0'），窗口恒 35。
    private func rolledHeatmap(_ heatmap: String, staleDays: Int) -> String {
        var chars = Array(heatmap)
        if chars.count < 35 {
            chars = Array(repeating: "0", count: 35 - chars.count) + chars
        }
        if staleDays > 0 {
            let roll = min(staleDays, 35)
            chars = Array(chars.dropFirst(roll)) + Array(repeating: "0", count: roll)
        }
        return String(chars.suffix(35))
    }

    // MARK: 中号／大号（Plus）

    @ViewBuilder
    private func reviewView(large: Bool, staleDays: Int?) -> some View {
        if let snapshot = entry.snapshot, snapshot.isPlus, staleDays == 0 {
            if large {
                largeContent(snapshot: snapshot)
            } else {
                mediumContent(snapshot: snapshot)
            }
        } else {
            // 画廊和日期有效的免费快照保留开通入口。回退、坏日键或过期 Plus 只进时间线。
            let offerPlus = entry.snapshot == nil || (staleDays != nil && entry.snapshot?.isPlus == false)
            skeletonView(title: NSLocalizedString(large ? "widget.review.title" : "widget.memory.title", comment: ""),
                         hint: NSLocalizedString(offerPlus ? "widget.locked.action" : "widget.excerpt.hidden.hint", comment: ""),
                         url: URL(string: offerPlus ? "beary://plus" : "beary://timeline"), large: large)
        }
    }

    private func mediumContent(snapshot: BearyWidgetSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(NSLocalizedString("widget.memory.title", comment: ""))
                .font(Font.subheadline.monospacedDigit())
                .fontWeight(.bold)
                .foregroundColor(Color(BearyColors.ink))
            if let memory = snapshot.memory {
                memoryCard(dayKey: memory.dayKey, title: memory.title, excerpt: memory.excerpt,
                           hasImages: memory.hasImages, thumbnailFileName: memory.thumbnailFileName,
                           showExcerpts: snapshot.showExcerpts)
            } else {
                emptyMemoryView
            }
            Spacer(minLength: 0)
            rhythmRow(levels: snapshot.rhythm)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(14)
        .widgetURL(entryURL(id: snapshot.memory?.entryId))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(memoryAccessibilityLabel(snapshot: snapshot))
    }

    private var emptyMemoryView: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(NSLocalizedString("widget.memory.empty.title", comment: ""))
                .font(Font.subheadline.monospacedDigit())
                .fontWeight(.semibold)
                .foregroundColor(Color(BearyColors.ink))
            Text(NSLocalizedString("widget.memory.empty.hint", comment: ""))
                .font(Font.caption.monospacedDigit())
                .foregroundColor(Color(BearyColors.gray))
        }
    }

    private func memoryAccessibilityLabel(snapshot: BearyWidgetSnapshot) -> String {
        let title = NSLocalizedString("widget.memory.title", comment: "")
        guard let memory = snapshot.memory else {
            return "\(title), \(NSLocalizedString("widget.memory.empty.title", comment: ""))"
        }
        let date = Self.displayDateLabel(dayKey: memory.dayKey)
        guard snapshot.showExcerpts, !redactionReasons.contains(.privacy) else {
            return "\(title), \(date), \(NSLocalizedString("widget.excerpt.hidden.hint", comment: ""))"
        }
        let body = [memory.title, memory.excerpt].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
        return body.isEmpty ? "\(title), \(date)" : "\(title), \(date), \(body)"
    }

    // MARK: 大号（Plus 回顾）

    private func largeContent(snapshot: BearyWidgetSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(NSLocalizedString("widget.review.title", comment: ""))
                .font(Font.headline.monospacedDigit())
                .fontWeight(.bold)
                .foregroundColor(Color(BearyColors.ink))
            HStack(spacing: 10) {
                statBlock(value: snapshot.weekCount, label: NSLocalizedString("widget.stats.week", comment: ""))
                statBlock(value: snapshot.monthCount, label: NSLocalizedString("widget.stats.month", comment: ""))
                statBlock(value: snapshot.yearCount, label: NSLocalizedString("widget.stats.year", comment: ""))
            }
            Text(streakLine(snapshot: snapshot))
                .font(Font.caption.monospacedDigit())
                .foregroundColor(Color(BearyColors.gray))
            largeHistorySection(snapshot: snapshot)
            VStack(alignment: .leading, spacing: 8) {
                Text(NSLocalizedString("widget.heatmap.title", comment: ""))
                    .font(Font.subheadline.monospacedDigit())
                    .fontWeight(.bold)
                    .foregroundColor(Color(BearyColors.ink))
                HeatDots(levels: rolledHeatmap(snapshot.heatmap, staleDays: 0), columns: 18,
                         dotSize: 11, spacing: 6, todayRing: true)
            }
            Spacer(minLength: 0)
            rhythmRow(levels: snapshot.rhythm)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(18)
        .widgetURL(entryURL(id: snapshot.history?.entryId ?? snapshot.memory?.entryId))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(largeAccessibilityLabel(snapshot: snapshot))
    }

    /// 那年今日段：有那年今日显它，缺席回落记忆回访，都没有显空态轻文案。
    @ViewBuilder
    private func largeHistorySection(snapshot: BearyWidgetSnapshot) -> some View {
        if let history = snapshot.history {
            VStack(alignment: .leading, spacing: 6) {
                Text(NSLocalizedString("widget.history.title", comment: ""))
                    .font(Font.subheadline.monospacedDigit())
                    .fontWeight(.bold)
                    .foregroundColor(Color(BearyColors.ink))
                historyCard(history: history, snapshot: snapshot)
            }
        } else if let memory = snapshot.memory {
            VStack(alignment: .leading, spacing: 6) {
                Text(NSLocalizedString("widget.memory.title", comment: ""))
                    .font(Font.subheadline.monospacedDigit())
                    .fontWeight(.bold)
                    .foregroundColor(Color(BearyColors.ink))
                memoryCard(dayKey: memory.dayKey, title: memory.title, excerpt: memory.excerpt,
                           hasImages: memory.hasImages, thumbnailFileName: memory.thumbnailFileName,
                           showExcerpts: snapshot.showExcerpts)
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text(NSLocalizedString("widget.history.title", comment: ""))
                    .font(Font.subheadline.monospacedDigit())
                    .fontWeight(.bold)
                    .foregroundColor(Color(BearyColors.ink))
                Text(NSLocalizedString("widget.history.empty", comment: ""))
                    .font(Font.subheadline.monospacedDigit())
                    .fontWeight(.semibold)
                    .foregroundColor(Color(BearyColors.ink))
                Text(NSLocalizedString("widget.memory.empty.hint", comment: ""))
                    .font(Font.caption.monospacedDigit())
                    .foregroundColor(Color(BearyColors.gray))
            }
        }
    }

    private func historyCard(history: BearyWidgetHistoryEntry, snapshot: BearyWidgetSnapshot) -> some View {
        let snapshotYear = Int(snapshot.dayKey.prefix(4)) ?? history.year
        let yearsAgo = snapshotYear - history.year
        let when = yearsAgo <= 1
            ? NSLocalizedString("widget.history.last_year", comment: "")
            : NSString.localizedStringWithFormat(NSLocalizedString("widget.history.years_ago.format", comment: "") as NSString, yearsAgo) as String
        return HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(when)
                    .font(Font.caption.monospacedDigit())
                    .foregroundColor(Color(BearyColors.gray))
                if snapshot.showExcerpts {
                    if let title = history.title, !title.isEmpty {
                        Text(title)
                            .font(Font.subheadline.monospacedDigit())
                            .fontWeight(.bold)
                            .foregroundColor(Color(BearyColors.ink))
                            .lineLimit(1)
                            .privacySensitive()
                        Text(excerptText(excerpt: history.excerpt, hasImages: history.hasImages))
                            .font(Font.footnote.monospacedDigit())
                            .foregroundColor(Color(BearyColors.gray))
                            .lineLimit(2)
                            .privacySensitive()
                    } else {
                        // 无标题摘录升档，与记忆卡同款。
                        Text(excerptText(excerpt: history.excerpt, hasImages: history.hasImages))
                            .font(Font.subheadline.monospacedDigit())
                            .fontWeight(.semibold)
                            .foregroundColor(Color(BearyColors.ink))
                            .lineLimit(3)
                            .privacySensitive()
                    }
                } else {
                    // 摘录关两行式，与记忆卡同款。
                    Text(NSLocalizedString("widget.excerpt.hidden.memory", comment: ""))
                        .font(Font.subheadline.monospacedDigit())
                        .fontWeight(.semibold)
                        .foregroundColor(Color(BearyColors.ink))
                        .lineLimit(2)
                    Text(NSLocalizedString("widget.excerpt.hidden.hint", comment: ""))
                        .font(Font.caption.monospacedDigit())
                        .foregroundColor(Color(BearyColors.gray))
                }
            }
            Spacer(minLength: 0)
            if snapshot.showExcerpts, let thumbnail = thumbnailImage(fileName: history.thumbnailFileName) {
                thumbnailView(thumbnail)
            }
        }
    }

    private func largeAccessibilityLabel(snapshot: BearyWidgetSnapshot) -> String {
        let stats = [
            "\(NSLocalizedString("widget.stats.week", comment: "")) \(snapshot.weekCount)",
            "\(NSLocalizedString("widget.stats.month", comment: "")) \(snapshot.monthCount)",
            "\(NSLocalizedString("widget.stats.year", comment: "")) \(snapshot.yearCount)",
            streakLine(snapshot: snapshot),
        ].joined(separator: ", ")
        return "\(NSLocalizedString("widget.review.title", comment: "")), \(stats)"
    }

    private func statBlock(value: Int, label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(value)")
                .font(Font.title.monospacedDigit())
                .fontWeight(.bold)
                .foregroundColor(Color(BearyColors.ink))
            Text(label)
                .font(Font.caption.monospacedDigit())
                .foregroundColor(Color(BearyColors.gray))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color(BearyColors.surface2))
        .cornerRadius(BearyCorners.single)
    }

    // MARK: - 共用卡片与节奏

    /// 记忆回访卡：日期／标题／摘录两行，右侧 72 缩略图；
    /// 摘录关时只有日期＋轻文案（快照里本就没有标题摘录）。
    private func memoryCard(dayKey: String, title: String?, excerpt: String?,
                            hasImages: Bool, thumbnailFileName: String?, showExcerpts: Bool) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(Self.displayDateLabel(dayKey: dayKey))
                    .font(Font.caption.monospacedDigit())
                    .foregroundColor(Color(BearyColors.gray))
                if showExcerpts {
                    if let title = title, !title.isEmpty {
                        Text(title)
                            .font(Font.subheadline.monospacedDigit())
                            .fontWeight(.bold)
                            .foregroundColor(Color(BearyColors.ink))
                            .lineLimit(1)
                            .privacySensitive()
                        Text(excerptText(excerpt: excerpt, hasImages: hasImages))
                            .font(Font.footnote.monospacedDigit())
                            .foregroundColor(Color(BearyColors.gray))
                            .lineLimit(2)
                            .privacySensitive()
                    } else {
                        Text(excerptText(excerpt: excerpt, hasImages: hasImages))
                            .font(Font.subheadline.monospacedDigit())
                            .fontWeight(.semibold)
                            .foregroundColor(Color(BearyColors.ink))
                            .lineLimit(3)
                            .privacySensitive()
                    }
                } else {
                    Text(NSLocalizedString("widget.excerpt.hidden.memory", comment: ""))
                        .font(Font.subheadline.monospacedDigit())
                        .fontWeight(.semibold)
                        .foregroundColor(Color(BearyColors.ink))
                        .lineLimit(2)
                    Text(NSLocalizedString("widget.excerpt.hidden.hint", comment: ""))
                        .font(Font.caption.monospacedDigit())
                        .foregroundColor(Color(BearyColors.gray))
                }
            }
            Spacer(minLength: 0)
            if showExcerpts, let thumbnail = thumbnailImage(fileName: thumbnailFileName) {
                thumbnailView(thumbnail)
            }
        }
    }

    private func thumbnailView(_ image: UIImage) -> some View {
        Image(uiImage: image)
            .resizable()
            .scaledToFill()
            .frame(width: 72, height: 72)
            .cornerRadius(BearyCorners.single)
            .clipped()
            .privacySensitive()
            .accessibilityHidden(true)
    }

    private func thumbnailImage(fileName: String?) -> UIImage? {
        let files = BearyWidgetShared.live
        guard let fileName, let url = files.thumbnailURL(fileName: fileName),
              let bytes = FileManager.default.contents(atPath: url.path), files.isCurrent(entry.snapshot) else { return nil }
        return UIImage(data: bytes)
    }

    private func excerptText(excerpt: String?, hasImages: Bool) -> String {
        if let excerpt = excerpt, !excerpt.isEmpty { return excerpt }
        if hasImages { return NSLocalizedString("widget.entry.photos_only", comment: "") }
        return NSLocalizedString("widget.entry.empty_text", comment: "")
    }

    /// 最近四周节奏：28 迷你点按周分组（4 组×7），写过的日子橙点。
    private func rhythmRow(levels: String) -> some View {
        let chars = Array(levels)
        let padded = chars.count >= 28 ? Array(chars.suffix(28))
            : Array(repeating: Character("0"), count: 28 - chars.count) + chars
        return HStack(spacing: 10) {
            Text(NSLocalizedString("widget.rhythm.title", comment: ""))
                .font(Font.caption.monospacedDigit())
                .foregroundColor(Color(BearyColors.gray))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            ForEach(0..<4, id: \.self) { week in
                HStack(spacing: 3) {
                    ForEach(0..<7, id: \.self) { day in
                        Circle()
                            .fill(dotColor(level: padded[week * 7 + day]))
                            .frame(width: 5, height: 5)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityHidden(true)
    }

    private func dotColor(level: Character) -> Color {
        switch level {
        case "1": return Color(BearyColors.orange).opacity(0.35)
        case "2": return Color(BearyColors.orange).opacity(0.65)
        case "3": return Color(BearyColors.orange)
        default: return Color(BearyColors.surface2)
        }
    }

    private func entryURL(id: String?) -> URL? {
        if let id = id, !id.isEmpty {
            return URL(string: "beary://d/\(id)")
        }
        return URL(string: "beary://timeline")
    }

    // MARK: - 骨架（非 Plus／过期／画廊预览）

    /// 骨架轮廓：灰块＋点阵示意＋一句入口文案。画的是形状示意，
    /// 不是真实卡片模糊——快照里没有付费字段，无障碍也只读标题与入口。
    private func skeletonView(title: String, hint: String, url: URL?, large: Bool) -> some View {
        VStack(alignment: .leading, spacing: large ? 12 : 8) {
            HStack {
                Text(title)
                    .font((large ? Font.headline : Font.subheadline).monospacedDigit())
                    .fontWeight(.bold)
                    .foregroundColor(Color(BearyColors.ink))
                Spacer()
                Image("crown")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 18, height: 18)
                    .accessibilityHidden(true)
            }
            if large {
                HStack(spacing: 10) {
                    ForEach(0..<3, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: BearyCorners.single)
                            .fill(Color(BearyColors.surface2))
                            .frame(height: 72)
                    }
                }
            }
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 8) {
                    skeletonBar(width: 96)
                    skeletonBar(width: 150)
                    skeletonBar(width: 120)
                }
                Spacer(minLength: 0)
                RoundedRectangle(cornerRadius: BearyCorners.single)
                    .fill(Color(BearyColors.surface2))
                    .frame(width: 72, height: 72)
            }
            if large {
                HeatDots(levels: String(repeating: "0", count: 35), columns: 18,
                         dotSize: 11, spacing: 6, todayRing: false)
            }
            Spacer(minLength: 0)
            Text(hint)
                .font(Font.caption.monospacedDigit())
                .fontWeight(.semibold)
                .foregroundColor(Color(BearyColors.deepOrangeText))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(large ? 18 : 14)
        .widgetURL(url)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(hint)")
    }

    private func skeletonBar(width: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 6)
            .fill(Color(BearyColors.surface2))
            .frame(width: width, height: 12)
    }

    // MARK: - 日期

    private static func dayKeyFormatter(timeZone: TimeZone) -> DateFormatter {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = timeZone
        parser.dateFormat = "yyyy-MM-dd"
        return parser
    }

    /// dayKey（YYYY-MM-DD）→ 本地化日期行（如“2025年12月14日”）。
    private static func displayDateLabel(dayKey: String) -> String {
        guard let date = dayKeyFormatter(timeZone: .current).date(from: dayKey) else { return dayKey }
        let formatter = DateFormatter()
        formatter.locale = BearyWidgetLanguage.selection.locale
        formatter.setLocalizedDateFormatFromTemplate("yMMMMd")
        return formatter.string(from: date)
    }
}

// MARK: - 手绘热力点

/// 手绘墨点阵：等级定深浅，点径与纵向位置带确定性微抖（同串同形，不随机跳）。
/// 末点为今天，todayRing 时套橙圈。纯装饰，无障碍由容器标签承担。
private struct HeatDots: View {
    var levels: String
    var columns: Int
    var dotSize: CGFloat
    var spacing: CGFloat
    var todayRing: Bool

    var body: some View {
        let chars = Array(levels)
        let rows = (chars.count + columns - 1) / columns
        VStack(alignment: .leading, spacing: spacing) {
            ForEach(0..<rows, id: \.self) { row in
                HStack(spacing: spacing) {
                    ForEach(0..<columns, id: \.self) { column in
                        cell(chars: chars, index: row * columns + column)
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func cell(chars: [Character], index: Int) -> some View {
        if index < chars.count {
            dot(level: chars[index], index: index, isToday: index == chars.count - 1)
        } else {
            Color.clear.frame(width: dotSize, height: dotSize)
        }
    }

    private func dot(level: Character, index: Int, isToday: Bool) -> some View {
        // 确定性微抖：正弦哈希取点径 0.82...1.0、纵偏 ±1，营造手绘感。
        let hash = abs(sin(Double(index) * 12.9898) * 43758.5453)
        let fraction = hash - floor(hash)
        let size = dotSize * (0.82 + 0.18 * CGFloat(fraction))
        let yOffset = CGFloat(fraction - 0.5) * 2
        return ZStack {
            Circle()
                .fill(color(level: level))
                .frame(width: size, height: size)
                .offset(y: yOffset)
            if isToday && todayRing {
                Circle()
                    .stroke(Color(BearyColors.orange), lineWidth: 1.5)
                    .frame(width: dotSize + 3, height: dotSize + 3)
            }
        }
        .frame(width: dotSize, height: dotSize)
    }

    private func color(level: Character) -> Color {
        switch level {
        case "1": return Color(BearyColors.orange).opacity(0.35)
        case "2": return Color(BearyColors.orange).opacity(0.65)
        case "3": return Color(BearyColors.orange)
        default: return Color(BearyColors.surface2)
        }
    }
}

// MARK: - 小组件底色（iOS 17 用 containerBackground，16 用 background）

private extension View {
    func bearyWidgetBackground() -> some View {
        Group {
            if #available(iOS 17.0, *) {
                containerBackground(Color(BearyColors.bg), for: .widget)
            } else {
                background(Color(BearyColors.bg))
            }
        }
    }
}

// MARK: - 捕捉小组件（2026-12-22 第一批 1/3）

/// 桌面小／中号＋锁屏三档：文字／语音／照片点按直达编辑器
/// 对应态。免费、游客可用（不读 Plus
/// 门）；App 锁遮蔽时只显锁定占位，不露内容。图标为官方手绘原图（icon_edit／icon_mic／
/// icon_camera，与 App 内同义同形）。
struct BearyCaptureWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "BearyCaptureWidget",
                            provider: BearyWidgetProvider()) { entry in
            BearyCaptureWidgetView(entry: entry)
        }
        .configurationDisplayName(
            LocalizedStringResource("capture.widget.name"))
        .description(Text(NSLocalizedString(
            "capture.widget.description", comment: "")))
        .supportedFamilies([.systemSmall, .systemMedium,
                            .accessoryCircular, .accessoryRectangular,
                            .accessoryInline])
    }
}

struct BearyCaptureWidgetView: View {
    var entry: BearyWidgetTimelineEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            switch family {
            case .accessoryCircular:
                circularView
            case .accessoryRectangular:
                rectangularView
            case .accessoryInline:
                inlineView
            case .systemMedium:
                systemView(medium: true)
            default:
                systemView(medium: false)
            }
        }
        .monospacedDigit()
        .bearyWidgetBackground()
    }

    // MARK: 桌面

    private func systemView(medium: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(NSLocalizedString("capture.widget.name", comment: ""))
                    .font(Font.subheadline.monospacedDigit())
                    .fontWeight(.bold)
                    .foregroundColor(Color(BearyColors.ink))
                Spacer()
            }
            Spacer(minLength: 0)
            HStack(spacing: 10) {
                captureLink(mode: "text", icon: "icon_edit",
                            titleKey: "capture.mode.text")
                captureLink(mode: "voice", icon: "icon_mic",
                            titleKey: "capture.mode.voice")
                captureLink(mode: "photo", icon: "icon_camera",
                            titleKey: "capture.mode.photo")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(14)
    }

    private func captureLink(mode: String, icon: String,
                             titleKey: String) -> some View {
        Link(destination: URL(string: "beary://capture/\(mode)")!) {
            VStack(spacing: 6) {
                Image(icon)
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 26, height: 26)
                    .foregroundColor(Color(BearyColors.ink))
                Text(NSLocalizedString(titleKey, comment: ""))
                    .font(Font.caption.monospacedDigit())
                    .fontWeight(.semibold)
                    .foregroundColor(Color(BearyColors.ink))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(Color(BearyColors.surface1))
            .clipShape(RoundedRectangle(cornerRadius: BearyCorners.single))
        }
        .accessibilityLabel(NSLocalizedString(titleKey, comment: ""))
    }

    // MARK: 锁屏

    private var circularView: some View {
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: 1) {
                Image("icon_edit")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 22, height: 22)
            }
        }
        .widgetURL(URL(string: "beary://capture/text"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(circularAccessibilityLabel)
    }

    private var circularAccessibilityLabel: String {
        NSLocalizedString("capture.widget.name", comment: "")
    }

    private var rectangularView: some View {
        // 锁屏 accessory 不支持多 Link 分发：整块一个落点直达
        // 编辑器键盘态，图标行只作示意。
        HStack(spacing: 14) {
            accessoryIcon("icon_edit")
            accessoryIcon("icon_mic")
            accessoryIcon("icon_camera")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .widgetURL(URL(string: "beary://capture/text"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(circularAccessibilityLabel)
    }

    private func accessoryIcon(_ icon: String, size: CGFloat = 26) -> some View {
        Image(icon)
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    private var inlineView: some View {
        Text(entry.presentation.inlineCaptureText)
            .widgetURL(URL(string: "beary://capture/text"))
    }
}

/// 控制中心／锁屏／操作按钮捕捉控件（iOS 18 起，系统只认
/// SF Symbol 模板）：语音与照片打开 App 直达编辑器对应态。
@available(iOS 18.0, *)
struct BearyCaptureVoiceControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "BearyCaptureVoiceControl") {
            ControlWidgetButton(action: BearyCaptureVoiceIntent()) {
                Label(NSLocalizedString("capture.intent.voice.title", comment: ""),
                      systemImage: "mic")
            }
        }
        .displayName(LocalizedStringResource("capture.intent.voice.title"))
        .description(LocalizedStringResource("capture.intent.voice.description"))
    }
}

@available(iOS 18.0, *)
struct BearyCapturePhotoControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "BearyCapturePhotoControl") {
            ControlWidgetButton(action: BearyCapturePhotoIntent()) {
                Label(NSLocalizedString("capture.intent.photo.title", comment: ""),
                      systemImage: "camera")
            }
        }
        .displayName(LocalizedStringResource("capture.intent.photo.title"))
        .description(LocalizedStringResource("capture.intent.photo.description"))
    }
}
