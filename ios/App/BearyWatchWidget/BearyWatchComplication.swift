import SwiftUI
import WidgetKit

/// 表盘组件第一种（第27项）：只做圆形 complication。
/// 不读日记数据、不建 App Group、不直连 iCloud（第28项）：
/// 静态麦克风入口，点按打开手表 App 记一句；内容数据仍只走
/// WatchConnectivity 到手表 App 本体。
@main
struct BearyWatchWidgetBundle: WidgetBundle {
    var body: some Widget {
        BearyWatchComplication()
    }
}

struct BearyWatchComplicationEntry: TimelineEntry {
    let date: Date
}

struct BearyWatchComplicationProvider: TimelineProvider {
    func placeholder(in context: Context) -> BearyWatchComplicationEntry {
        BearyWatchComplicationEntry(date: Date())
    }

    func getSnapshot(in context: Context, completion: @escaping (BearyWatchComplicationEntry) -> Void) {
        completion(BearyWatchComplicationEntry(date: Date()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<BearyWatchComplicationEntry>) -> Void) {
        // 静态入口无数据刷新需求：一条 entry、永不主动过期。
        completion(Timeline(entries: [BearyWatchComplicationEntry(date: Date())], policy: .never))
    }
}

struct BearyWatchComplication: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "BearyWatchComplication", provider: BearyWatchComplicationProvider()) { _ in
            Image(systemName: "mic.fill")
                .font(.title3)
                .foregroundStyle(.orange)
                .containerBackground(.fill.tertiary, for: .widget)
                .accessibilityLabel(Text("watch.complication.record"))
        }
        .configurationDisplayName("watch.complication.record")
        .description("watch.complication.description")
        .supportedFamilies([.accessoryCircular])
    }
}
