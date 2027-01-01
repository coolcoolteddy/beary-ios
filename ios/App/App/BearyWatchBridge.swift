import Foundation
import UIKit
import WatchConnectivity

/// 手表桥（只在 App target 编）：WatchConnectivity 双向通路。
/// 下发：过滤后快照 applicationContext（暗格／上锁／示例／占位／只留本机整篇剔除，
/// App 锁挂上发遮蔽快照）；上行：手表听写 transferUserInfo 落草稿箱，
/// 落盘后在下一份快照带回执 id，手表才显示已保存；撤销删草稿带墓碑 id。
/// 手表不直连 CloudKit、不持有账号，过滤权威只在手机。
final class BearyWatchBridge: NSObject, WCSessionDelegate {
    static let shared = BearyWatchBridge()
    private let queue = DispatchQueue(label: "com.beary.watch-bridge", qos: .utility)
    private var lastAckDraftId: String?
    private var lastDeletedDraftId: String?
    private struct DraftSession: Equatable {
        let owner: BearyWatchSnapshotOwner
        let purgeGeneration: Int
        let clearEpoch: Int
        let token: String

        /// All these revision getters are synchronized; do not call main.sync
        /// while a draft-store write lock is held.
        var isCurrent: Bool {
            SessionManager.shared.currentSessionGeneration == owner.sessionGeneration
                && SessionManager.shared.currentAuthEpoch == owner.authEpoch
                && BearyEntrySync.shared.purgeGeneration(forAccountId: owner.accountId) == purgeGeneration
                && BearyCloudKitCheckpointStore.currentClearEpoch == clearEpoch
        }
    }
    private struct SavedWatchDraft {
        let proof: BearyDraftStore.WatchDraftProof
        let undoToken: String
    }
    private struct WatchSaveAttempt {
        let expected: BearyDraftStore.WatchDraftProof
        let contentDigest: String
        var mayCreate: Bool
    }
    // Bridge queue owns all session receipts and replay/undo proofs.
    private var draftSession: DraftSession?
    private var draftReceipts: [BearyWatchDraftReceipt] = []
    private var savedDrafts: [String: SavedWatchDraft] = [:]
    private var saveAttempts: [String: WatchSaveAttempt] = [:]
    private var observing = false
    private var pendingRefresh: DispatchWorkItem?
    private let pendingLock = NSLock()

    // Local, explicit consent is bound to the currently paired Watch and the
    // resolved local owner. No default, migration or existing context grants it.
    private static let summaryConsentKey = "beary.watch.summaryConsent.v1"
    private static let summaryConsentLock = NSLock()
    static let summaryConsentChanged = Notification.Name("beary.watch.summaryConsent.changed")

    private struct SummaryConsent: Equatable {
        let owner: Int
        let pairing: String

        static func current() -> SummaryConsent? {
            guard WCSession.isSupported(), WCSession.default.activationState == .activated,
                  WCSession.default.isPaired, let directory = WCSession.default.watchDirectoryURL,
                  let owner = BearyWatchBridge.currentWatchOwner() else { return nil }
            return SummaryConsent(owner: owner.accountId, pairing: directory.absoluteString)
        }

        var isEnabled: Bool {
            guard let stored = UserDefaults.standard.dictionary(forKey: BearyWatchBridge.summaryConsentKey),
                  let savedOwner = stored["owner"] as? Int, let savedPairing = stored["pairing"] as? String else { return false }
            return savedOwner == owner && savedPairing == pairing
        }
    }

    static var supportsSummarySetting: Bool { WCSession.isSupported() }
    static var summarySharingEnabled: Bool { SummaryConsent.current()?.isEnabled == true }

    // Only the user-facing switch calls this. Never write true at launch,
    // activation, reconnect or when processing a Watch request.
    @discardableResult
    func setSummarySharingEnabled(_ enabled: Bool) -> Bool {
        if enabled {
            guard let consent = SummaryConsent.current() else { return false }
            Self.summaryConsentLock.lock()
            UserDefaults.standard.set(["owner": consent.owner, "pairing": consent.pairing],
                                      forKey: Self.summaryConsentKey)
            Self.summaryConsentLock.unlock()
            refresh(immediate: true)
        } else {
            Self.summaryConsentLock.lock()
            UserDefaults.standard.removeObject(forKey: Self.summaryConsentKey)
            Self.summaryConsentLock.unlock()
            withdrawAndRefresh()
        }
        return true
    }

    private func notifySummarySettingChanged() {
        DispatchQueue.main.async {
            BearyBroadcast.post(name: Self.summaryConsentChanged, object: nil)
        }
    }

    // Read-only provenance. None of these internal account or revision IDs
    // enter the Watch DTO or the application context.
    private struct SnapshotSource: Equatable {
        let owner: BearyWatchSnapshotOwner
        let archiveRevision: Int
        let trashSequence: Int
        let tombstoneRevision: Int
        let publication: Int
    }

    private static func currentWatchOwner() -> BearyWatchSnapshotOwner? {
        let read = {
            let session = SessionManager.shared
            let userId = session.currentUser?.id
            return BearyWatchSnapshotOwner.resolve(userId: userId,
                isConfirmedLocalGuest: userId == nil && session.isConfirmedLocalGuest,
                localAccountId: SessionManager.localAccountId,
                sessionGeneration: session.currentSessionGeneration, authEpoch: session.currentAuthEpoch)
        }
        return Thread.isMainThread ? read() : DispatchQueue.main.sync(execute: read)
    }

    /// Token rotates on owner/session/auth/clear changes, even for same-ID
    /// relogin. No account ID, text, or local proof leaves the iPhone here.
    private func refreshDraftSession() {
        let owner = Self.currentWatchOwner()
        if let previous = draftSession, previous.owner == owner, previous.isCurrent { return }
        draftSession = owner.map {
            DraftSession(owner: $0, purgeGeneration: BearyEntrySync.shared.purgeGeneration(forAccountId: $0.accountId),
                         clearEpoch: BearyCloudKitCheckpointStore.currentClearEpoch, token: UUID().uuidString)
        }
        draftReceipts = []
        savedDrafts = [:]
        saveAttempts = [:]
        lastAckDraftId = nil
        lastDeletedDraftId = nil
    }

    private func attachingDraftSession(to snapshot: BearyWatchSnapshot) -> BearyWatchSnapshot {
        refreshDraftSession()
        var result = snapshot
        result.draftProtocolVersion = BearyWatchShared.draftProtocolVersion
        result.draftSessionToken = draftSession?.token
        result.draftReceipts = Array(draftReceipts.suffix(32))
        result.lastAckDraftId = lastAckDraftId
        result.lastDeletedDraftId = lastDeletedDraftId
        return result
    }

    private static func currentSnapshotSource() -> SnapshotSource? {
        guard let publication = BearyPeoplePublicationFence.shared.current() else { return nil }
        guard let owner = currentWatchOwner() else { return nil }
        let source = SnapshotSource(owner: owner,
            archiveRevision: BearyEntrySyncStore.archiveRevision(accountId: owner.accountId),
            trashSequence: BearyTrashSyncStore.currentWriteSequence(),
            tombstoneRevision: BearyTombstoneStore.currentPeopleExposureRevision(),
            publication: publication)
        guard currentWatchOwner() == owner,
              BearyPeoplePublicationFence.shared.current() == publication else { return nil }
        return source
    }

    private static func eligibleEntries(source: SnapshotSource) -> [Entry]? {
        let accountId = source.owner.accountId
        // Keep the original complete-archive gate. Read unnormalized primary
        // rows instead of the display cache or a recovered backup.
        guard let marker = BearyEntrySyncStore.loadStrictLocalCompletionMarker(accountId: accountId),
              let primary = BearyEntrySyncStore.strictPeopleProjectionEntries(accountId: accountId, expectedPublication: source.publication),
              primary.allSatisfy({ $0.id?.isEmpty == false }),
              Set(primary.compactMap(\.id)).count == marker.entryCount,
              let trash = BearyTrashSyncStore.strictPeopleTrashIds(accountId: accountId,
                    expectedSequence: source.trashSequence, expectedPublication: source.publication),
              let tombstones = BearyTombstoneStore.strictPeopleBlockedIds(accountId: accountId),
              currentSnapshotSource() == source else { return nil }
        return Entry.watchSummaryEntries(in: primary, blockedIds: trash.union(tombstones))
    }

    func start() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
        if !observing {
            observing = true
            // 同步状态、本地活盘变迁（发布／删除／上锁／进暗格，同步关
            // 也发）、回前台（跨日／切号后日期与篇数对齐）都刷新；
            // App 锁变化由 BearyAppLock 直调 refresh(immediate:) 遮蔽。
            for name in [Notification.Name.bearySyncStateDidChange,
                         .bearyLocalEntriesDidChange,
                         .bearyUserDidChange, .bearyLocalDataDidClear,
                         .bearyPeoplePrivacySourcesDidChange,
                         BearyBeijingDay.weekStartChanged,
                         BearyAppLanguage.didChangeNotification,
                         UIApplication.didBecomeActiveNotification] {
                NotificationCenter.default.addObserver(
                    forName: name, object: nil, queue: nil) { [weak self] note in
                    if note.name == .bearyUserDidChange || note.name == .bearyLocalDataDidClear {
                        self?.withdrawAndRefresh()
                    } else {
                        let privacyInvalidated = note.name == .bearyPeoplePrivacySourcesDidChange
                            && BearyPeoplePublicationFence.shared.current() == nil
                        self?.refresh(immediate: privacyInvalidated)
                    }
                }
            }
        }
        refresh()
    }

    /// 合并刷新：全量同步／批量操作逐日 bumpRevision 时只在尾巴刷
    /// 一次，不逐次重建快照刷爆 WatchConnectivity。immediate 用于
    /// App 锁挂上／解锁／进后台，遮蔽不等去抖。
    func refresh(immediate: Bool = false) {
        guard WCSession.isSupported() else { return }
        pendingLock.lock()
        pendingRefresh?.cancel()
        if immediate {
            pendingRefresh = nil
            pendingLock.unlock()
            performRefresh()
            return
        }
        let work = DispatchWorkItem { [weak self] in self?.performRefresh() }
        pendingRefresh = work
        pendingLock.unlock()
        queue.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    /// Replace a previous account's display before rebuilding its successor.
    /// The existing v2 envelope leaves the two draft receipts intact.
    private func withdrawAndRefresh() {
        queue.async { [weak self] in
            guard let self else { return }
            var cleared = self.attachingDraftSession(to: self.buildSnapshot(visible: [], privacy: .redacted))
            cleared.summarySharingEnabled = false
            if let data = try? JSONEncoder().encode(cleared) {
                try? WCSession.default.updateApplicationContext([BearyWatchShared.snapshotKey: data])
            }
            self.refresh(immediate: true)
        }
    }

    private func performRefresh() {
        queue.async { [weak self] in
            guard let self else { return }
            let consent = SummaryConsent.current()
            let sharingEnabled = consent?.isEnabled == true
            let privacy = sharingEnabled ? Self.currentPrivacy() : .redacted
            let source = privacy == .redacted ? nil : Self.currentSnapshotSource()
            let snapshot: BearyWatchSnapshot
            if privacy != .redacted, let source, let visible = Self.eligibleEntries(source: source) {
                snapshot = self.buildSnapshot(visible: visible, privacy: privacy)
            } else {
                snapshot = self.buildSnapshot(visible: [], privacy: .redacted)
            }
            // A failed or stale source replaces the old context with a
            // redacted snapshot. Receipts are independent of content.
            let sameConsent = sharingEnabled && consent == SummaryConsent.current() && consent?.isEnabled == true
            let sendPrivacy = sameConsent ? Self.currentPrivacy() : .redacted
            let current = !snapshot.redacted && source != nil && Self.currentSnapshotSource() == source
            var final = self.attachingDraftSession(to: snapshot.applyingPrivacy(current ? sendPrivacy : .redacted))
            final.summarySharingEnabled = sameConsent
            guard var data = try? JSONEncoder().encode(final) else { return }
            // Encoding may outlive an account switch or privacy write; always
            // revalidate at the last possible point before replacing context.
            if !final.redacted {
                let latestConsent = sharingEnabled && consent == SummaryConsent.current() && consent?.isEnabled == true
                let latestPrivacy = latestConsent ? Self.currentPrivacy() : .redacted
                let latestSource = latestConsent ? Self.currentSnapshotSource() : nil
                let checkedPrivacy = latestSource == source ? latestPrivacy : .redacted
                if final.appLockPrivacy != checkedPrivacy {
                    final = final.applyingPrivacy(checkedPrivacy)
                    guard let checked = try? JSONEncoder().encode(final) else { return }
                    data = checked
                }
            }
            if self.draftSession?.isCurrent == false {
                final = self.attachingDraftSession(to: final.applyingPrivacy(.redacted))
                guard let checked = try? JSONEncoder().encode(final) else { return }
                data = checked
            }
            // Consent may have changed during a long source read or encoding.
            // Do not publish the old payload; keep draft protocol/receipts.
            let latestConsent = SummaryConsent.current()
            // Serialize final consent read/context publication against the local
            // switch write. No main.sync or archive read under this lock.
            Self.summaryConsentLock.lock()
            defer { Self.summaryConsentLock.unlock() }
            if !sharingEnabled || consent != latestConsent || consent?.isEnabled != true {
                final = final.applyingPrivacy(.redacted)
                final.summarySharingEnabled = false
                guard let checked = try? JSONEncoder().encode(final) else { return }
                data = checked
            }
            try? WCSession.default.updateApplicationContext([BearyWatchShared.snapshotKey: data])
        }
    }

    private func buildSnapshot(visible: [Entry], privacy: BearyWatchSnapshotPrivacy) -> BearyWatchSnapshot {
        let now = Date()
        let nowMs = Int(now.timeIntervalSince1970 * 1000)
        // 当前宽限截止随快照下发，手表无需等手机下次唤醒即可到点遮蔽。
        if privacy == .redacted {
            return BearyWatchSnapshot(
                version: BearyWatchShared.snapshotVersion, updatedAtMs: nowMs,
                redacted: true, appLockPrivacy: privacy, wroteToday: false, weekCount: 0, items: [],
                historySummary: nil, historyDayLabel: nil,
                lastAckDraftId: lastAckDraftId, lastDeletedDraftId: lastDeletedDraftId)
        }
        // createdAt is the diary's only authoritative date. Legacy delivery
        // timestamps are not a fallback, and missing dates cannot become 1970.
        let sorted = visible.compactMap { entry -> (entry: Entry, ms: Int)? in
            guard let ms = entry.createdAt else { return nil }
            return (entry, ms)
        }.sorted { $0.ms > $1.ms }
        let viewerCalendar = BearyBeijingDay.deviceCalendar
        let todayKey = BearyBeijingDay.dayKey(for: now, calendar: viewerCalendar)
        let weekKeys = BearyBeijingDay.weekDayKeys(containing: now, calendar: viewerCalendar,
            firstWeekday: BearyBeijingDay.localeFirstWeekday)

        // Same native templates as the iPhone, but fresh formatters owned by
        // this background snapshot (not its main-thread formatter cache).
        let locale = BearyLocalizedDate.locale
        let monthDay = BearyBeijingDay.localizedFormatter(locale: locale, template: "MMMMd", zhFormat: "M月d日")
        let yearMonthDay = BearyBeijingDay.localizedFormatter(locale: locale, template: "yyyyMMMMd", zhFormat: "yyyy年M月d日")
        let time = BearyBeijingDay.localizedFormatter(locale: locale, template: "jmm", zhFormat: "HH:mm")
        func labels(for entry: Entry, ms: Int) -> (String, String) {
            let date = Date(millisecondsSince1970: ms)
            let calendar = entry.diaryCalendar
            let formatter = calendar.component(.year, from: date) == calendar.component(.year, from: now)
                ? monthDay : yearMonthDay
            formatter.timeZone = entry.diaryTimeZone
            time.timeZone = entry.diaryTimeZone
            return (formatter.string(from: date), time.string(from: date))
        }
        let items = sorted.prefix(BearyWatchShared.maxItems).map { item in
            let label = labels(for: item.entry, ms: item.ms)
            return BearyWatchItem(id: item.entry.id ?? UUID().uuidString,
                dayLabel: label.0, timeLabel: label.1, summary: Self.summary(of: item.entry))
        }
        // Share the phone's anniversary rules (including leap-day fallback),
        // and keep Watch's existing stricter visible-only input.
        let history = BearyProfilePersonalLogic.thisDayInHistory(entries: visible, today: now,
            calendar: viewerCalendar)?.entries.first
        let historyLabel = history.flatMap { entry in
            entry.createdAt.map { labels(for: entry, ms: $0).0 }
        }
        return BearyWatchSnapshot(
            version: BearyWatchShared.snapshotVersion, updatedAtMs: nowMs,
            redacted: false, appLockPrivacy: privacy,
            wroteToday: sorted.contains { item in
                guard let day = BearyBeijingDay.dayKey(ofMs: item.ms, tzName: item.entry.tzName) else { return false }
                return day == todayKey
            },
            weekCount: Entry.watchWeekCount(in: visible, dayKeys: weekKeys),
            items: Array(items),
            historySummary: history.map { Self.summary(of: $0) },
            historyDayLabel: historyLabel,
            lastAckDraftId: lastAckDraftId, lastDeletedDraftId: lastDeletedDraftId)
    }

    private static func currentPrivacy() -> BearyWatchSnapshotPrivacy {
        // App 锁状态属于主线程；读取在同一个主线程回合内完成，
        // 不从桥接队列直接读 lockOverlay / 后台时刻。
        let read = {
            let manager = BearyAppLockManager.shared
            return BearyWatchSnapshotPrivacy.current(
                locked: manager.isLocked,
                redactAfterMs: manager.widgetRedactAfterMs,
                nowMs: Int(Date().timeIntervalSince1970 * 1000))
        }
        return Thread.isMainThread ? read() : DispatchQueue.main.sync(execute: read)
    }

    private static func summary(of entry: Entry) -> String {
        let raw = (entry.title?.isEmpty == false ? entry.title : entry.content) ?? ""
        let flat = raw
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespaces)
        return String(flat.prefix(BearyWatchShared.maxSummaryCharacters))
    }

    // MARK: - WCSessionDelegate

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        refresh()
        notifySummarySettingChanged()
    }

    func sessionWatchStateDidChange(_ session: WCSession) {
        withdrawAndRefresh()
        notifySummarySettingChanged()
    }

    func sessionDidBecomeInactive(_ session: WCSession) {}

    func sessionDidDeactivate(_ session: WCSession) {
        WCSession.default.activate()
        notifySummarySettingChanged()
    }

    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        queue.async { [weak self] in
            guard let self else { return }
            self.refreshDraftSession()
            defer { self.refresh() }
            // A legacy peer only provides an ID; it cannot establish which
            // current owner authorized the transfer. Do not write/delete or
            // issue a success ACK. Modern Watch keeps its unsent text.
            let save = userInfo[BearyWatchShared.draftOperationKey] as? [String: String]
            let undo = userInfo[BearyWatchShared.deleteDraftOperationKey] as? [String: String]
            guard (save == nil) != (undo == nil), let request = save ?? undo,
                  let scope = self.draftSession, scope.isCurrent,
                  request["sessionToken"] == scope.token,
                  let id = request["id"], UUID(uuidString: id) != nil,
                  let operation = request["operationId"], UUID(uuidString: operation) != nil else { return }
            // Re-send an accepted operation's real receipt at the newest
            // end of the rolling context. A missed/evicted ACK is not a
            // reason to repeat an already confirmed write or delete.
            if let index = self.draftReceipts.firstIndex(where: { $0.operationId == operation }) {
                let previous = self.draftReceipts[index]
                guard previous.draftId == id else { return }
                if let save {
                    guard operation == id, let body = save["content"],
                          let attempt = self.saveAttempts[id],
                          BearyCrypto.sha256Hex(Data(body.utf8)) == attempt.contentDigest else { return }
                } else {
                    guard operation != id, let saved = self.savedDrafts[id],
                          undo?["undoToken"] == saved.undoToken else { return }
                }
                self.draftReceipts.remove(at: index)
                if previous.outcome != .rejected {
                    self.draftReceipts.append(previous)
                    return
                }
                // A rejected attempt can retry the exact frozen operation,
                // using the proof/creation permission established below.
            }
            let accountId = scope.owner.accountId
            var receipt = BearyWatchDraftReceipt(operationId: operation, draftId: id,
                                                outcome: .rejected, undoToken: nil)
            if let save, operation == id, let content = save["content"], !content.trimmed.isEmpty {
                let previous = self.saveAttempts[id]
                let draft = BearyDraft(draftId: id, content: content, images: [], clientReq: id,
                    updatedAt: previous?.expected.updatedAt ?? Date().timeIntervalSince1970, weather: nil,
                    recipientId: nil, recipientName: nil, recipientAvatar: nil,
                    quoteId: nil, quoteAuthorName: nil, quoteAuthorAvatar: nil,
                    quoteCreatedAt: nil, quoteContent: nil, quoteImages: [],
                    quoteIsPublic: nil, quoteDeleted: false)
                if let fingerprint = draft.publicationFingerprint {
                    let expected = BearyDraftStore.WatchDraftProof(fingerprint: fingerprint, updatedAt: draft.updatedAt)
                    let contentDigest = BearyCrypto.sha256Hex(Data(content.utf8))
                    var attempt = previous ?? WatchSaveAttempt(expected: expected, contentDigest: contentDigest, mayCreate: true)
                    if attempt.expected == expected, attempt.contentDigest == contentDigest {
                        // Reserve the in-session attempt before storage. If
                        // the outcome is unknown, only disk verification can
                        // repair its receipt; no new primary may be created.
                        let mayCreate = attempt.mayCreate
                        attempt.mayCreate = false
                        self.saveAttempts[id] = attempt
                        switch BearyDraftStore.saveWatchDraft(draft, forAccount: accountId,
                            expected: expected, mayCreate: mayCreate, isCurrent: { scope.isCurrent }) {
                        case .confirmed(let proof):
                            let token = self.savedDrafts[id]?.undoToken ?? UUID().uuidString
                            self.savedDrafts[id] = SavedWatchDraft(proof: proof, undoToken: token)
                            receipt = BearyWatchDraftReceipt(operationId: operation, draftId: id, outcome: .saved, undoToken: token)
                            self.lastAckDraftId = id
                        case .notStarted:
                            attempt.mayCreate = mayCreate
                            self.saveAttempts[id] = attempt
                        case .uncertain: break
                        }
                    }
                }
            } else if let undo, operation != id, let saved = self.savedDrafts[id],
                      undo["undoToken"] == saved.undoToken,
                      BearyDraftStore.deleteWatchDraft(id: id, forAccount: accountId,
                        matching: saved.proof, isCurrent: { scope.isCurrent }) {
                receipt = BearyWatchDraftReceipt(operationId: operation, draftId: id, outcome: .deleted, undoToken: nil)
                self.lastDeletedDraftId = id
                if self.lastAckDraftId == id { self.lastAckDraftId = nil }
            }
            guard scope.isCurrent, self.draftSession == scope else {
                self.refreshDraftSession()
                return
            }
            self.draftReceipts.append(receipt)
        }
    }
}
