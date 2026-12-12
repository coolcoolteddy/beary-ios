import SwiftUI
import WidgetKit

/// beary 主屏幕小组件（WidgetKit，静态配置，无配置页）。
///
/// 内容只读共享快照（BearyWidgetShared.readSnapshot），不调网络、不读 App 沙盒：
/// 今天那篇开头 → 没写显示那年今日 → 都没有显示空态；非 Plus 显示锁态，
/// 未登录显示登录态空态。点按走 beary:// 深链（详情／编辑器／Plus 页）。
/// 样式跟 App 同一套 token（BearyColors；图标走手绘包，不自绘）。
/// 深色模式靠 BearyColors 的动态色自然跟随。

@main
struct BearyWidgetBundle: WidgetBundle {
    var body: some Widget {
        BearyWidget()
    }
}

struct BearyWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "BearyWidget", provider: BearyWidgetProvider()) { entry in
            BearyWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("Beary")
        .description(Text(NSLocalizedString("widget.gallery.description", comment: "")))
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct BearyWidgetTimelineEntry: TimelineEntry {
    var date: Date
    var snapshot: BearyWidgetSnapshot?
}

struct BearyWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> BearyWidgetTimelineEntry {
        // 占位态会出现在小组件画廊与加载占位里，不放真实摘要（隐私）。
        BearyWidgetTimelineEntry(date: Date(), snapshot: nil)
    }

    func getSnapshot(in context: Context, completion: @escaping (BearyWidgetTimelineEntry) -> Void) {
        // 画廊预览（isPreview）同样不露真实摘要；真机快照才读共享快照。
        let snapshot = context.isPreview ? nil : BearyWidgetShared.readSnapshot()
        completion(BearyWidgetTimelineEntry(date: Date(), snapshot: snapshot))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<BearyWidgetTimelineEntry>) -> Void) {
        let entry = BearyWidgetTimelineEntry(date: Date(), snapshot: BearyWidgetShared.readSnapshot())
        // 下次刷新：明天 0 点（设备时区）；App 写新快照时会调 reloadAllTimelines 主动刷。
        let nextMidnight = Calendar.current.nextDate(
            after: Date(),
            matching: DateComponents(hour: 0, minute: 0),
            matchingPolicy: .nextTime
        ) ?? Date(timeIntervalSinceNow: 60 * 60)
        completion(Timeline(entries: [entry], policy: .after(nextMidnight)))
    }
}

// MARK: - 入口视图

struct BearyWidgetEntryView: View {
    var entry: BearyWidgetTimelineEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            switch widgetState {
            case .guest:
                guestView
            case .locked:
                lockedView
            case .today(let row):
                todayView(row: row)
            case .history(let row, let year):
                historyView(row: row, year: year)
            case .empty:
                emptyView
            }
        }
        .bearyWidgetBackground()
    }

    /// 渲染态：快照缺失按游客态空态（App 还没写过快照，不编造内容）。
    private enum WidgetState {
        case guest
        case locked
        case today(BearyWidgetEntry)
        case history(BearyWidgetHistoryEntry, Int)
        case empty
    }

    private var widgetState: WidgetState {
        guard let snapshot = entry.snapshot else { return .guest }
        guard snapshot.isLoggedIn else { return .guest }
        guard snapshot.isPlus else { return .locked }
        if let today = snapshot.today { return .today(today) }
        if let history = snapshot.history { return .history(history, history.year) }
        return .empty
    }

    private var dayLabel: String {
        guard let snapshot = entry.snapshot else { return "" }
        return Self.displayDateLabel(dayKey: snapshot.dayKey)
    }

    // MARK: - 各态

    private var guestView: some View {
        centeredStateView(
            icon: AnyView(Image("icon_diary").resizable().scaledToFit().foregroundColor(Color(BearyColors.gray))),
            title: NSLocalizedString("widget.guest.title", comment: ""),
            titleColor: Color(BearyColors.gray),
            subtitle: nil
        )
        .widgetURL(URL(string: "beary://timeline"))
    }

    private var lockedView: some View {
        centeredStateView(
            icon: AnyView(Image("crown").resizable().scaledToFit()),
            title: NSLocalizedString("widget.locked.title", comment: ""),
            titleColor: Color(BearyColors.ink),
            subtitle: NSLocalizedString("widget.locked.action", comment: "")
        )
        .widgetURL(URL(string: "beary://plus"))
    }

    private var emptyView: some View {
        centeredStateView(
            icon: AnyView(Image("icon_edit").resizable().scaledToFit().foregroundColor(Color(BearyColors.gray))),
            title: NSLocalizedString("widget.empty.title", comment: ""),
            titleColor: Color(BearyColors.ink),
            subtitle: NSLocalizedString("widget.empty.hint", comment: "")
        )
        .widgetURL(URL(string: "beary://editor"))
    }

    private func todayView(row: BearyWidgetEntry) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image("icon_diary")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 14, height: 14)
                    .foregroundColor(Color(BearyColors.gray))
                    .accessibilityHidden(true)
                Text(dayLabel)
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundColor(Color(BearyColors.gray))
            }
            Text(excerptText(row: row))
                .font(.subheadline)
                .foregroundColor(Color(BearyColors.ink))
                .lineLimit(family == .systemMedium ? 4 : 5)
            if family == .systemMedium, let history = entry.snapshot?.history {
                Divider()
                historyRow(history: history)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding()
        .widgetURL(URL(string: "beary://d/\(row.id)"))
    }

    private func historyView(row: BearyWidgetHistoryEntry, year: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image("icon_past_present")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 14, height: 14)
                    .foregroundColor(Color(BearyColors.gray))
                    .accessibilityHidden(true)
                Text("\(NSLocalizedString("widget.history.title", comment: "")) · \(year)")
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundColor(Color(BearyColors.gray))
            }
            Text(excerptText(entryId: row.entryId, excerpt: row.excerpt, hasImages: row.hasImages))
                .font(.subheadline)
                .foregroundColor(Color(BearyColors.ink))
                .lineLimit(family == .systemMedium ? 4 : 5)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding()
        .widgetURL(URL(string: "beary://d/\(row.entryId)"))
    }

    @ViewBuilder
    private func historyRow(history: BearyWidgetHistoryEntry) -> some View {
        // 非交互组件只有一个 widgetURL（今天那篇），子视图再挂会被忽略，
        // 那年今日行点按就进了今天篇。iOS 17 中号组件支持 Link，
        // 那年今日行用 Link 进它自己那篇；iOS 16 回落整组件点按。
        if #available(iOS 17.0, *), let url = URL(string: "beary://d/\(history.entryId)") {
            Link(destination: url) { historyRowContent(history: history) }
        } else {
            historyRowContent(history: history)
        }
    }

    private func historyRowContent(history: BearyWidgetHistoryEntry) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image("icon_past_present")
                .resizable()
                .scaledToFit()
                .frame(width: 14, height: 14)
                .foregroundColor(Color(BearyColors.gray))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(NSLocalizedString("widget.history.title", comment: "")) · \(history.year)")
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundColor(Color(BearyColors.gray))
                Text(excerptText(entryId: history.entryId, excerpt: history.excerpt, hasImages: history.hasImages))
                    .font(.footnote)
                    .foregroundColor(Color(BearyColors.ink))
                    .lineLimit(1)
            }
        }
    }

    // MARK: - 小件

    private func centeredStateView(icon: AnyView, title: String, titleColor: Color, subtitle: String?) -> some View {
        VStack(spacing: 8) {
            // 审查批2-38：装饰图标关读屏，只读标题／副题。
            icon.frame(width: 40, height: 40).accessibilityHidden(true)
            Text(title)
                .font(.subheadline)
                .fontWeight(.semibold)
                .foregroundColor(titleColor)
                .multilineTextAlignment(.center)
                .lineLimit(2)
            if let subtitle = subtitle {
                Text(subtitle)
                    .font(.footnote)
                    .foregroundColor(Color(BearyColors.gray))
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }

    private func excerptText(row: BearyWidgetEntry) -> String {
        excerptText(entryId: row.id, excerpt: row.excerpt, hasImages: row.hasImages)
    }

    private func excerptText(entryId: String, excerpt: String, hasImages: Bool) -> String {
        if !excerpt.isEmpty { return excerpt }
        if hasImages { return NSLocalizedString("widget.entry.photos_only", comment: "") }
        // 审查批2-38：空正文给有意空态文案，不留大片空白。
        return NSLocalizedString("widget.entry.empty_text", comment: "")
    }

    /// 快照 dayKey（YYYY-MM-DD）→ 本地化日期行（如“11月29日 星期六”）。
    private static func displayDateLabel(dayKey: String) -> String {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.dateFormat = "yyyy-MM-dd"
        let date = parser.date(from: dayKey) ?? Date()
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("MMMMdEEEE")
        return formatter.string(from: date)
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
