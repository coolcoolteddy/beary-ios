import SwiftUI
import WatchConnectivity

/// Beary 手表版第一片（预览 v2 定版）：时间线／记一句／回顾。
/// 数据只走 WatchConnectivity（第28项定版：不做 iCloud 直连，
/// 过滤权威只在手机，避免双写与密钥范围扩散）：手机下发过滤后快照，手表听写回传草稿，
/// 手机落草稿箱后回执才显示已保存。暗格与上锁不在手表上。
@main
struct BearyWatchApp: App {
    @StateObject private var store = BearyWatchStore()
    @Environment(\.scenePhase) private var scenePhase
    var body: some Scene {
        WindowGroup {
            TabView {
                BearyWatchTimelineView()
                BearyWatchReviewView()
            }
            // 全仓等宽数字：根上挂一层，盖无 .font 的 Text／输入框。
            .monospacedDigit()
            .tabViewStyle(.verticalPage)
            .environmentObject(store)
            .onAppear { store.activate() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { store.refreshPrivacyProjection() }
            }
        }
    }
}

final class BearyWatchStore: NSObject, ObservableObject, WCSessionDelegate {
    @Published private var snapshot: BearyWatchSnapshot?
    private var privacyTimer: Timer?
    var visibleSnapshot: BearyWatchSnapshot? { snapshot?.visible(at: Date()) }
    @Published var pendingDraftId: String?
    @Published var savedDraftId: String?

    func activate() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        session.activate()
        apply(session.receivedApplicationContext)
    }

    func sendDraft(id: String, content: String) {
        pendingDraftId = id
        savedDraftId = nil
        WCSession.default.transferUserInfo([BearyWatchShared.draftKey: ["id": id, "content": content]])
    }

    func undoSavedDraft() {
        guard let id = savedDraftId ?? pendingDraftId else { return }
        WCSession.default.transferUserInfo([BearyWatchShared.deleteDraftKey: id])
        savedDraftId = nil
        pendingDraftId = nil
    }

    /// 只在主线程调。定时器保证前台到点刷新，场景回活时再次校验；
    /// 一旦过期即释放原快照，不保留内存里的旧内容。
    func refreshPrivacyProjection() {
        privacyTimer?.invalidate()
        privacyTimer = nil
        guard let current = snapshot else { return }
        guard let visible = current.visible(at: Date()) else {
            snapshot = nil
            return
        }
        guard let deadline = visible.appLockPrivacy?.deadline else { return }
        let timer = Timer(fire: deadline, interval: 0, repeats: false) { [weak self] _ in
            self?.refreshPrivacyProjection()
        }
        privacyTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func apply(_ context: [String: Any]) {
        let decoded = (context[BearyWatchShared.snapshotKey] as? Data)
            .flatMap { try? JSONDecoder().decode(BearyWatchSnapshot.self, from: $0) }
        DispatchQueue.main.async {
            // v1 没有可验证的隐私截止契约，不恢复其内容；
            // 已知旧回执格式仍可确认草稿，未知版本连回执也不用。
            self.snapshot = decoded?.visible(at: Date())
            self.refreshPrivacyProjection()
            guard let decoded, decoded.version == 1 || decoded.version == BearyWatchShared.snapshotVersion else { return }
            if let ack = decoded.lastAckDraftId, ack == self.pendingDraftId {
                self.savedDraftId = ack
                self.pendingDraftId = nil
            }
            if let deleted = decoded.lastDeletedDraftId, deleted == self.savedDraftId {
                self.savedDraftId = nil
            }
        }
    }

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        apply(session.receivedApplicationContext)
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        apply(applicationContext)
    }
}

struct BearyWatchTimelineView: View {
    @EnvironmentObject private var store: BearyWatchStore
    var body: some View {
        NavigationStack {
            List {
                NavigationLink {
                    BearyWatchRecordView()
                } label: {
                    Label("watch.record", systemImage: "mic.fill")
                        .font(Font.headline.monospacedDigit())
                }
                .listRowBackground(Color.orange)
                if let snapshot = store.visibleSnapshot {
                    if snapshot.items.isEmpty {
                        Text(snapshot.wroteToday ? "watch.today_done" : "watch.today_empty")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(snapshot.items) { item in
                        VStack(alignment: .leading) {
                            Text(item.summary).font(Font.body.monospacedDigit())
                            Text("\(item.dayLabel) \(item.timeLabel)")
                                .font(Font.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                } else {
                    Text("watch.waiting_phone").foregroundStyle(.secondary)
                }
            }
            .navigationTitle("watch.timeline")
        }
    }
}

struct BearyWatchRecordView: View {
    @EnvironmentObject private var store: BearyWatchStore
    @State private var text = ""
    @State private var draftId = UUID().uuidString
    var body: some View {
        ScrollView {
            VStack(alignment: .leading) {
                TextField("watch.record_hint", text: $text, axis: .vertical)
                // 系统听写无失败回调（第26项）：常显一行退路，
                // 条件句不误报失败，已输入文字不丢、照常可保存。
                Text("watch.dictation_fallback")
                    .font(Font.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                if store.savedDraftId == draftId {
                    Label("watch.saved", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Button("watch.undo", role: .destructive) { store.undoSavedDraft() }
                } else if store.pendingDraftId == draftId {
                    Label("watch.pending", systemImage: "clock")
                        .foregroundStyle(.secondary)
                } else {
                    Button("watch.save") {
                        let content = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !content.isEmpty else { return }
                        store.sendDraft(id: draftId, content: content)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding()
        }
        .navigationTitle("watch.record")
    }
}

struct BearyWatchReviewView: View {
    @EnvironmentObject private var store: BearyWatchStore
    var body: some View {
        NavigationStack {
            List {
                if let snapshot = store.visibleSnapshot {
                    if let summary = snapshot.historySummary {
                        VStack(alignment: .leading) {
                            Text("watch.history").font(Font.caption.monospacedDigit()).foregroundStyle(.secondary)
                            Text(summary).font(Font.body.monospacedDigit())
                            if let day = snapshot.historyDayLabel {
                                Text(day).font(Font.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                    }
                    LabeledContent("watch.week_count", value: "\(snapshot.weekCount)")
                } else {
                    Text("watch.waiting_phone").foregroundStyle(.secondary)
                }
                Text("watch.privacy_note")
                    .font(Font.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .navigationTitle("watch.review")
        }
    }
}
