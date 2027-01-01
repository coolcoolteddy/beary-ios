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
                if phase == .active {
                    store.refreshPrivacyProjection()
                    store.refreshDraftPersistence()
                }
            }
        }
    }
}

/// A single small Watch-local text record. No account, server, iCloud or
/// backup export. Never treat a protected/unreadable file as an empty draft.
private enum BearyWatchDraftPersistence {
    enum LoadResult { case loaded(BearyWatchDraftEditorState), missing, unavailable }

    private static func directory(create: Bool) throws -> URL {
        let base = try FileManager.default.url(for: .applicationSupportDirectory,
            in: .userDomainMask, appropriateFor: nil, create: create)
        var directory = base.appendingPathComponent("WatchDraftEditor", isDirectory: true)
        if create {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try directory.setResourceValues(values)
        }
        return directory
    }

    static func load() -> LoadResult {
        do {
            let url = try directory(create: false).appendingPathComponent("draft.json")
            let data = try Data(contentsOf: url) // local-first: allow Watch Application Support 本机草稿文件
            return .loaded(try JSONDecoder().decode(BearyWatchDraftEditorState.self, from: data))
        } catch let error as NSError where error.domain == NSCocoaErrorDomain
            && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
            return .missing
        } catch { return .unavailable }
    }

    static func save(_ editor: BearyWatchDraftEditorState) -> Bool {
        do {
            let url = try directory(create: true).appendingPathComponent("draft.json")
            let bytes = try JSONEncoder().encode(editor)
            try bytes.write(to: url, options: [.atomic, .completeFileProtection])
            // Durable readback, not a successful encode, authorizes transfer.
            let written = try Data(contentsOf: url) // local-first: allow 本机原子写回执校验
            return written == bytes
        } catch { return false }
    }
}

final class BearyWatchStore: NSObject, ObservableObject, WCSessionDelegate {
    @Published private var snapshot: BearyWatchSnapshot?
    private var privacyTimer: Timer?
    var visibleSnapshot: BearyWatchSnapshot? { snapshot?.visible(at: Date()) }
    @Published private(set) var summarySharingEnabled: Bool?
    @Published private(set) var draftSessionToken: String?
    @Published private(set) var legacyDraftPeer = false
    @Published private(set) var editor = BearyWatchDraftEditorState()
    @Published private(set) var draftReadBlocked = false
    @Published private(set) var draftWriteFailed = false
    private var loadedDraft = false
    private var deadlineWork: DispatchWorkItem?
    private static let receiptTimeout: TimeInterval = 30
    var submission: BearyWatchDraftSubmission? { editor.submission }
    var unresolvedSubmission: BearyWatchDraftSubmission? {
        guard let submission, submission.requiresResolution else { return nil }
        return submission
    }
    var canRetryUnconfirmed: Bool {
        guard canSendDraft, let current = unresolvedSubmission, !current.sessionInvalidated,
              current.sessionToken == draftSessionToken else { return false }
        return current.status == .saveFailed || (current.status == .deleteFailed && current.undoToken != nil)
    }
    var canSendDraft: Bool {
        loadedDraft && !draftReadBlocked && draftSessionToken != nil
            && WCSession.isSupported() && WCSession.default.activationState == .activated
    }

    func status(recordId: String, text: String) -> BearyWatchDraftSubmission.Status? {
        guard let submission, !submission.sessionInvalidated,
              submission.matches(recordId: recordId, text: text) else { return nil }
        return submission.status
    }

    @discardableResult
    private func persist(_ next: BearyWatchDraftEditorState, preserveExistingOnFailure: Bool = false) -> Bool {
        guard loadedDraft, !draftReadBlocked else { return false }
        // Keep the latest text edit even when disk is temporarily unavailable;
        // abandoning a frozen operation instead retains the previous record
        // unless the abandonment itself really became durable.
        let written = BearyWatchDraftPersistence.save(next)
        if written || !preserveExistingOnFailure { editor = next }
        draftWriteFailed = !written
        return written
    }

    func refreshDraftPersistence() {
        let wasReadBlocked = draftReadBlocked
        if !loadedDraft || draftReadBlocked {
            switch BearyWatchDraftPersistence.load() {
            case .loaded(let saved):
                editor = saved; loadedDraft = true; draftReadBlocked = false
            case .missing:
                loadedDraft = true; draftReadBlocked = false
            case .unavailable:
                draftReadBlocked = true
                return
            }
        }
        if draftWriteFailed { _ = persist(editor) }
        if let current = submission, let token = draftSessionToken,
           current.sessionToken != token, !current.sessionInvalidated {
            var next = editor
            next.submission?.sessionChanged()
            _ = persist(next)
        }
        scheduleReceiptDeadline()
        if wasReadBlocked, WCSession.isSupported() {
            apply(WCSession.default.receivedApplicationContext)
        }
    }

    func beginRecord() {
        refreshDraftPersistence()
        // A new navigation after a confirmed save may begin a fresh line.
        // Unconfirmed text, or text edited after an earlier save, stays put.
        if let current = submission, current.status == .saved, !current.sessionInvalidated,
           current.matches(recordId: editor.recordId, text: editor.text.trimmingCharacters(in: .whitespacesAndNewlines)) {
            _ = persist(BearyWatchDraftEditorState(), preserveExistingOnFailure: true)
        }
    }

    func changeText(_ text: String) {
        guard editor.text != text else { return }
        var next = editor
        next.text = text
        _ = persist(next)
    }

    func activate() {
        refreshDraftPersistence()
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        session.activate()
        apply(session.receivedApplicationContext)
    }

    /// A confirmed save/delete can be followed by an explicitly saved
    /// revision. An unresolved operation still owns the single slot even
    /// if the user has typed a different line.
    func sendDraft(recordId: String, content: String) {
        guard !content.isEmpty, canSendDraft, let token = draftSessionToken,
              unresolvedSubmission == nil, recordId == editor.recordId,
              content == editor.text.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        if let old = submission, old.status == .saved, !old.sessionInvalidated,
           old.matches(recordId: recordId, text: content) { return }
        let id = UUID().uuidString
        let current = BearyWatchDraftSubmission(recordId: recordId, draftId: id, text: content,
            sessionToken: token, operationId: id, status: .pending, undoToken: nil)
        enqueueSave(current)
    }

    private func enqueueSave(_ current: BearyWatchDraftSubmission) {
        enqueue(current, key: BearyWatchShared.draftOperationKey, request: [
            "id": current.draftId, "content": current.text,
            "operationId": current.operationId, "sessionToken": current.sessionToken])
    }

    func undoSavedDraft(recordId: String, text: String) {
        guard canSendDraft, var current = submission,
              current.matches(recordId: recordId, text: text), !current.sessionInvalidated,
              current.status == .saved, current.sessionToken == draftSessionToken else { return }
        current.operationId = UUID().uuidString
        current.status = .deleting
        enqueueUndo(current)
    }

    private func enqueueUndo(_ current: BearyWatchDraftSubmission) {
        guard let undoToken = current.undoToken else { return }
        enqueue(current, key: BearyWatchShared.deleteDraftOperationKey, request: [
            "id": current.draftId, "operationId": current.operationId,
            "sessionToken": current.sessionToken, "undoToken": undoToken])
    }

    /// Explicit retry reuses the original frozen operation and text; it
    /// never reads the mutable text field, and never addresses a new owner.
    func retryUnconfirmedOperation() {
        guard canRetryUnconfirmed, var current = unresolvedSubmission else { return }
        switch current.status {
        case .saveFailed:
            current.status = .pending
            enqueueSave(current)
        case .deleteFailed:
            current.status = .deleting
            enqueueUndo(current)
        default: break
        }
    }

    /// A user-confirmed choice to stop waiting. Do not erase the current
    /// editing text; failed persistence also keeps the old frozen operation.
    /// A queued transfer can be cancelled, but an already delivered one may
    /// have been processed on the phone.
    func abandonUnconfirmedOperation(id: String) {
        guard let current = unresolvedSubmission, current.operationId == id else { return }
        var next = editor
        next.submission = nil
        guard persist(next, preserveExistingOnFailure: true) else { return }
        deadlineWork?.cancel()
        deadlineWork = nil
        if WCSession.isSupported() {
            for transfer in WCSession.default.outstandingUserInfoTransfers {
                let info = transfer.userInfo
                let body = (info[BearyWatchShared.draftOperationKey] ?? info[BearyWatchShared.deleteDraftOperationKey]) as? [String: String]
                if body?["operationId"] == current.operationId && body?["sessionToken"] == current.sessionToken {
                    transfer.cancel()
                }
            }
        }
    }

    private func enqueue(_ submission: BearyWatchDraftSubmission, key: String, request: [String: String]) {
        // Also enforce at the actual durable slot boundary, not only UI.
        guard editor.permitsEnqueue(submission) else { return }
        var frozen = submission
        frozen.deadline = Date().addingTimeInterval(Self.receiptTimeout)
        var next = editor
        next.submission = frozen
        guard persist(next) else {
            markUnconfirmed(operationId: frozen.operationId)
            return
        }
        let session = WCSession.default
        // WatchConnectivity may still be waiting for the phone. Do not
        // duplicate an already queued transfer; its exact operation is frozen.
        let outstanding = session.outstandingUserInfoTransfers.contains { transfer in
            let body = transfer.userInfo[key] as? [String: String]
            return body?["operationId"] == frozen.operationId && body?["sessionToken"] == frozen.sessionToken
        }
        if !outstanding { session.transferUserInfo([key: request]) }
        scheduleReceiptDeadline()
    }

    private func markUnconfirmed(operationId: String) {
        guard submission?.operationId == operationId else { return }
        var next = editor
        next.submission?.markUnconfirmed()
        _ = persist(next)
    }

    private func scheduleReceiptDeadline() {
        deadlineWork?.cancel()
        deadlineWork = nil
        guard let current = submission, let deadline = current.deadline,
              current.status == .pending || current.status == .deleting else { return }
        let delay = deadline.timeIntervalSinceNow
        // A backwards wall-clock adjustment must not keep an old request
        // pending beyond the normal timeout on the next foreground/startup.
        guard delay > 0, delay <= Self.receiptTimeout else {
            markUnconfirmed(operationId: current.operationId)
            return
        }
        let work = DispatchWorkItem { [weak self] in
            self?.markUnconfirmed(operationId: current.operationId)
        }
        deadlineWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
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
            // Legacy contexts may carry content but never explicit consent.
            self.summarySharingEnabled = decoded?.version == BearyWatchShared.snapshotVersion
                ? decoded?.summarySharingEnabled : nil
            self.snapshot = decoded?.visible(at: Date())
            self.refreshPrivacyProjection()
            // Legacy id-only receipts cannot identify a submitted revision
            // or a current phone owner. Keep the text, never mark it saved.
            self.legacyDraftPeer = decoded != nil && decoded?.draftProtocolVersion == nil
            let token = decoded?.version == BearyWatchShared.snapshotVersion
                && decoded?.draftProtocolVersion == BearyWatchShared.draftProtocolVersion ? decoded?.draftSessionToken : nil
            if self.draftSessionToken != token {
                self.draftSessionToken = token
                if let current = self.submission, current.sessionToken != token {
                    var next = self.editor
                    next.submission?.sessionChanged()
                    _ = self.persist(next)
                }
            }
            guard let token, let operationId = self.submission?.operationId,
                  let receipt = decoded?.draftReceipts?.first(where: { $0.operationId == operationId }) else { return }
            var next = self.editor
            next.submission?.apply(receipt, sessionToken: token)
            if next != self.editor { _ = self.persist(next) }
            self.scheduleReceiptDeadline()
        }
    }

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        apply(session.receivedApplicationContext)
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        apply(applicationContext)
    }

    func session(_ session: WCSession, didFinish userInfoTransfer: WCSessionUserInfoTransfer, error: Error?) {
        guard error != nil else { return }
        let info = userInfoTransfer.userInfo
        let request = (info[BearyWatchShared.draftOperationKey] ?? info[BearyWatchShared.deleteDraftOperationKey]) as? [String: String]
        guard let operationId = request?["operationId"], let token = request?["sessionToken"] else { return }
        DispatchQueue.main.async {
            guard let current = self.submission, current.operationId == operationId,
                  current.sessionToken == token else { return }
            self.markUnconfirmed(operationId: current.operationId)
        }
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
                } else if store.summarySharingEnabled == false {
                    Text("watch.summary_disabled").foregroundStyle(.secondary)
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
    @State private var opened = false
    @State private var confirmAbandon = false
    @State private var abandonOperationId: String?
    private var recordId: String { store.editor.recordId }
    private var content: String { store.editor.text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var status: BearyWatchDraftSubmission.Status? { store.status(recordId: recordId, text: content) }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading) {
                TextField("watch.record_hint", text: Binding(
                    get: { store.editor.text }, set: { store.changeText($0) }), axis: .vertical)
                    .disabled(store.draftReadBlocked)
                if store.draftReadBlocked || store.draftWriteFailed {
                    Text("watch.draft_storage_unavailable").foregroundStyle(.secondary)
                }
                // 系统听写无失败回调（第26项）：常显一行退路，
                // 条件句不误报失败，已输入文字不丢、照常可保存。
                Text("watch.dictation_fallback")
                    .font(Font.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                if let unresolved = store.unresolvedSubmission {
                    if !unresolved.matches(recordId: recordId, text: content) {
                        Text("watch.previous_draft_unconfirmed").foregroundStyle(.secondary)
                    } else if unresolved.status == .pending || unresolved.status == .deleting {
                        Label("watch.pending", systemImage: "clock").foregroundStyle(.secondary)
                    } else {
                        Text("watch.draft_unconfirmed").foregroundStyle(.secondary)
                    }
                    if store.canRetryUnconfirmed {
                        Button("watch.retry_previous_draft") { store.retryUnconfirmedOperation() }
                            .buttonStyle(.borderedProminent)
                            .tint(.orange)
                    }
                    Button("watch.stop_waiting_draft", role: .destructive) {
                        abandonOperationId = unresolved.operationId
                        confirmAbandon = true
                    }
                } else if status == .saved {
                    Label("watch.saved", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Button("watch.undo", role: .destructive) {
                        store.undoSavedDraft(recordId: recordId, text: content)
                    }
                    .disabled(!store.canSendDraft || store.submission?.undoToken == nil)
                } else {
                    if !store.canSendDraft {
                        if store.legacyDraftPeer {
                            Text("watch.update_phone_for_draft").foregroundStyle(.secondary)
                        } else {
                            Text("watch.waiting_phone").foregroundStyle(.secondary)
                        }
                    }
                    Button("watch.save") {
                        store.sendDraft(recordId: recordId, content: content)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .disabled(content.isEmpty || !store.canSendDraft)
                }
            }
            .padding()
        }
        .navigationTitle("watch.record")
        .confirmationDialog("watch.stop_waiting_title", isPresented: $confirmAbandon, titleVisibility: .visible) {
            Button("watch.stop_waiting_draft", role: .destructive) {
                if let id = abandonOperationId { store.abandonUnconfirmedOperation(id: id) }
                abandonOperationId = nil
            }
            Button("watch.cancel", role: .cancel) { abandonOperationId = nil }
        } message: {
            Text("watch.stop_waiting_message")
        }
        .onAppear {
            guard !opened else { return }
            opened = true
            store.beginRecord()
        }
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
                } else if store.summarySharingEnabled == false {
                    Text("watch.summary_disabled").foregroundStyle(.secondary)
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
