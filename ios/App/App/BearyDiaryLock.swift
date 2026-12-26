import UIKit

// ===== 日记上锁（2026-12-11 Li 定）=====
// 与暗格不同：上锁的日记依旧留在时间线（标题／正文／图片／位置标签分区域盖
// 圆点遮罩＋时间行小锁，时间／菜单／操作行清晰），
// 点开、编辑、删除、看快照、引用都要先过 Face ID；置顶、收藏不露内容，不用验。
// 验证复用应用锁同款 LAContext（BearyAppLockSettings.evaluate，生物识别或
// 设备密码均可，取消／失败返回 false、无跳过）；每次点开都验，不做会话内免验。
// 锁态以本机日文件为准（BearyEntrySyncStore.loadDay 直读）：时间线／个人页／
// 搜索等各页手里的 Entry 副本在别处切锁后会过期，只信传入的 flag 会漏验。
// 锁标记 faceLocked／faceLockedAt 跟日记一起走同步：CloudKit 映射与
// BearyEntrySyncStore.saveDay 的保值口径照 archived 同款；LAN 走 Entry
// Codable 直编，无需另改；服务端没有这列，saveDay 保值防洗掉。

enum BearyDiaryLock {

    /// 账号桶：登录用户走用户 id，游客走本地桶 -1（SessionManager.localAccountId）。
    static var currentAccountId: Int {
        SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId
    }

    /// 本机是否已上锁：先查日文件（最新锁态），查不到再信传入的 flag。
    static func isLocked(entry: Entry) -> Bool {
        if let stored = isLockedInStore(entry: entry) { return stored }
        return entry.isFaceLocked
    }

    /// 日文件直读锁态：无 id／无 createdAt／读不到日文件／该日文件里没这篇时
    /// 返回 nil，调用方回退到传入的 flag（残差见 SUMMARY）。
    static func isLockedInStore(entry: Entry) -> Bool? {
        storedLockEntry(entry: entry)?.isFaceLocked
    }

    private static func storedLockEntry(entry: Entry) -> Entry? {
        guard let id = entry.id, !id.isEmpty,
              let createdAt = entry.createdAt,
              let dayKey = BearyBeijingDay.dayKey(ofMs: createdAt, tzName: entry.tzName) else { return nil }
        guard let dayEntries = BearyEntrySyncStore.loadDay(accountId: currentAccountId, dayKey: dayKey) else { return nil }
        return dayEntries.first(where: { $0.id == id })
    }

    /// 按 id 查本机锁态（引用卡占位用：宿主篇只带 quoteId，没有被引篇的 flag）。
    static func isEntryLocked(id: String) -> Bool {
        guard !id.isEmpty else { return false }
        guard let entries = BearyEntrySyncStore.loadEntries(accountId: currentAccountId, byIds: Set([id])) else { return false }
        return entries.first(where: { $0.id == id })?.isFaceLocked == true
    }

    /// 服务端回包叠加本地锁态、哈希媒体与本地已编辑版（MCP 止血）：
    /// MCP 篇只在服务端库、时间线直读，本地编辑置 localOrigin
    /// 不发 PUT——同 id 合并按版本指纹基线判定（见
    /// BearyEntrySyncStore.mergeDecision），本地改过显本地版、
    /// 服务端改过显服务端版、真双改新者胜且输家存冲突快照
    /// （指纹去重），不恒以服务端旧版盖本地编辑。裁决结果顺手
    /// 落盘收敛（补记／推进基线、刷新没改过的本地副本），写盘
    /// 走 runDiaryDiskWrite 与同步收尾同队互斥、落盘前复核盘上
    /// 指纹未变，防盖掉合并后新发生的本地编辑。不发 PUT、
    /// 不删服务器。服务端没有 face_locked 列，
    /// 列表回包的 faceLocked 恒为 nil——只信回包 flag 的卡片（时间线／
    /// 标签／个人页照片墙与模块／地图）刷新后遮罩就消失、内容裸奔
    /// （点开仍有 requestAccessIfLocked 兜底验锁，但标题正文已露）。
    /// 媒体同理（140 照片全加载失败止血）：服务端回包仍引用服务端
    /// 旧 key（副本可能已被历史迁移删掉），本机日文件里已是哈希版
    /// 时，读侧（时间线／九宫格等全部 fetchEntries 回包）须叠本地
    /// 哈希引用，否则照片加载失败。此处按 id 从本机日文件取回锁态
    /// 与媒体叠到回包副本上；只叠本人篇（authorId 缺失或等于当前
    /// 账号）；锁态只补 nil（显式 0/1 以回包为准，与 saveDay 保值
    /// 同口径），媒体口径见 overlayingLocalHashMedia。同步读盘，
    /// 调用方须在后台队列调（API 回包线程即可）。
    static func overlayLocalLockState(_ entries: [Entry]) -> [Entry] {
        let accountId = SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId
        let ids = Set(entries.compactMap { entry -> String? in
            guard let id = entry.id, !id.isEmpty else { return nil }
            return id
        })
        guard !ids.isEmpty,
              let local = BearyEntrySyncStore.loadEntries(accountId: accountId, byIds: ids)
                ?? BearyEntrySyncStore.loadReadableEntries(accountId: accountId, byIds: ids)
        else { return entries }
        var localById: [String: Entry] = [:]
        for entry in local {
            if let id = entry.id {
                localById[id] = entry
            }
        }
        return entries.map { entry in
            guard let id = entry.id, let stored = localById[id] else { return entry }
            if stored.isLocalOnlyEntry {
                let decision = BearyEntrySyncStore.mergeDecision(local: stored, server: entry)
                let merged = BearyEntrySyncStore.mergingLocalOnlyEntries(
                    into: [entry], existing: [stored]).first ?? entry
                resolveForkOnDisk(accountId: accountId, stored: stored, server: entry,
                                  decision: decision)
                var copy = BearyEntrySyncStore.overlayingLocalHashMedia(merged, local: stored)
                if copy.faceLocked == nil, stored.faceLocked != nil {
                    copy.faceLocked = stored.faceLocked
                    copy.faceLockedAt = stored.faceLockedAt
                }
                return copy
            }
            var copy = BearyEntrySyncStore.overlayingLocalHashMedia(entry, local: stored)
            if copy.faceLocked == nil, stored.faceLocked != nil {
                copy.faceLocked = stored.faceLocked
                copy.faceLockedAt = stored.faceLockedAt
            }
            // 暗格同款叠加：本地已进暗格且标记不旧于服务端版时，
            // 服务端旧版刷新不把暗格篇露回时间线。
            if stored.isArchived, !copy.isArchived,
               (stored.updatedAt ?? 0) >= (entry.updatedAt ?? 0) {
                copy.archived = stored.archived
                copy.archivedAt = stored.archivedAt
            }
            return copy
        }
    }

    /// EntryList 版叠加（entries 与 recentPublished 同叠）。
    static func overlayLocalLockState(_ list: EntryList) -> EntryList {
        var copy = list
        if let entries = list.entries {
            copy.entries = overlayLocalLockState(entries)
        }
        if let recent = list.recentPublished {
            copy.recentPublished = overlayLocalLockState(recent)
        }
        return copy
    }

    /// MCP 止血裁决落盘收敛：双改先存输家冲突快照（暗格／上锁／
    /// 只留本机不进快照的隐私白名单同同步冲突口径，快照存不下
    /// 就不推进基线、不替换盘上副本，下一轮合并再判，输家不真
    /// 丢）；其余情形把合并结果（补记／推进基线、刷新本地副本）
    /// 写回日文件。盘上副本指纹与裁决时不一致说明期间又有本地
    /// 编辑，放弃本次写回、以下一轮合并为准。
    private static func resolveForkOnDisk(accountId: Int, stored: Entry, server: Entry,
                                          decision: BearyEntrySyncStore.LocalServerMergeDecision) {
        // 只留本机篇整篇本地权威、服务端副本待删，不做基线收敛写盘。
        guard !stored.isDeviceOnly,
              let entryId = stored.id, !entryId.isEmpty,
              let createdAt = stored.createdAt,
              let dayKey = BearyBeijingDay.dayKey(ofMs: createdAt, tzName: stored.tzName)
        else { return }
        let serverFingerprint = BearyEntrySyncStore.contentFingerprint(server)
        let storedFingerprint = BearyEntrySyncStore.contentFingerprint(stored)
        // 已收敛（两版相同、或基线已推进到当前服务端版且本地胜）
        // 不重复写盘，免每轮列表刷新都记写盘代际打断同步收尾。
        if storedFingerprint == serverFingerprint { return }
        if decision == .local, stored.serverBaselineFingerprint == serverFingerprint { return }
        if decision == .conflictLocalWins || decision == .conflictServerWins {
            let loser = decision == .conflictLocalWins ? server : stored
            let snapshotAllowed = stored.isContentVisible && server.isContentVisible
                && !stored.isDeviceOnly && !server.isDeviceOnly
            guard snapshotAllowed,
                  BearySyncConflictSnapshotStore.saveConflictSnapshot(
                    accountId: accountId, entryId: entryId,
                    content: loser.content ?? "", title: loser.title)
            else { return }
        }
        let merged = BearyEntrySyncStore.mergingLocalOnlyEntries(
            into: [server], existing: [stored]).first ?? server
        BearyEntrySync.shared.runDiaryDiskWrite(accountId: accountId) {
            guard var dayEntries = BearyEntrySyncStore.loadDay(accountId: accountId, dayKey: dayKey),
                  let index = dayEntries.firstIndex(where: { $0.id == entryId }),
                  BearyEntrySyncStore.contentFingerprint(dayEntries[index]) == storedFingerprint
            else { return }
            var resolved = merged
            // 写回时保住盘上当前元标记（裁决后可能刚上锁／进暗格）。
            if dayEntries[index].isFaceLocked, !resolved.isFaceLocked {
                resolved.faceLocked = dayEntries[index].faceLocked
                resolved.faceLockedAt = dayEntries[index].faceLockedAt
            }
            if dayEntries[index].isArchived, !resolved.isArchived {
                resolved.archived = dayEntries[index].archived
                resolved.archivedAt = dayEntries[index].archivedAt
            }
            dayEntries[index] = resolved
            _ = BearyEntrySyncStore.saveDay(accountId: accountId, dayKey: dayKey, entries: dayEntries)
        }
    }

    // MARK: - 揭示态（2026-12-14 Li 定剧透泡沫）

    /// 已验锁揭示的篇 id（仅内存）：点上锁卡／图片过 Face ID 后泡沫逐行
    /// 消散、卡片原地露出，揭示期内再点进详情／灯箱不再重复验；退后台
    /// 即清（见 ensureRevealResetObserver），下次回前台重新糊上。编辑／
    /// 删除／快照不吃揭示态，仍每次验（requestAccessIfLocked 默认口径）。
    private struct RevealKey: Hashable {
        let entryId: String
        let lockRevision: Int?
        let accountId: Int
        let auth: Int
        let session: Int
        let clear: Int
        let purge: Int
        let background: Int
    }
    private static let revealLock = NSRecursiveLock()
    private static var backgroundGeneration = 0
    private static var revealedEntryIds: [RevealKey: UUID] = [:]

    // Capture before asking for vault access. Offline local profiles and
    // confirmed guests can mutate their shared local bucket without a token.
    struct MutationIdentity {
        let accountId: Int
        let clear: BearyLocalClearDurableState.LocalMutationTicket
        private let ownerGeneration: UInt64
        private let credential: String?
        private let session, auth, purge, cloud, background: Int

        init?() {
            guard Thread.isMainThread else { return nil }
            ensureRevealResetObserver()
            ownerGeneration = BearyPeoplePublicationFence.shared.rowOwnerGeneration
            let manager = SessionManager.shared
            session = manager.currentSessionGeneration
            auth = manager.currentAuthEpoch
            let id = manager.currentUser?.id ?? SessionManager.localAccountId
            // A replacement credential must not borrow the cached profile.
            // A tokenless local profile may still work offline.
            credential = manager.currentSessionToken().map { BearyCrypto.sha256Hex($0) }
            guard credential == nil || manager.handoffLocalOwner() == id else { return nil }
            accountId = id
            purge = BearyEntrySync.shared.purgeGeneration(forAccountId: id)
            cloud = BearyCloudKitCheckpointStore.currentClearEpoch
            background = revealLock.withLock { backgroundGeneration }
            guard let ticket = BearyLocalClearDurableState.captureLocalMutation() else { return nil }
            clear = ticket
            guard active else { return nil }
        }

        var active: Bool {
            let manager = SessionManager.shared
            let matches = accountId == SessionManager.localAccountId
                ? manager.isConfirmedLocalGuest : accountId > 0 && manager.currentUser?.id == accountId
            return matches && manager.currentSessionGeneration == session && manager.currentAuthEpoch == auth
                && manager.currentSessionToken().map({ BearyCrypto.sha256Hex($0) }) == credential
                && BearyEntrySync.shared.purgeGeneration(forAccountId: accountId) == purge
                && BearyCloudKitCheckpointStore.currentClearEpoch == cloud
                && BearyLocalClearDurableState.acceptsLocalMutation(clear)
                && revealLock.withLock { backgroundGeneration == background }
                && BearyPeoplePublicationFence.shared.rowOwnerGeneration == ownerGeneration
        }
    }

    final class MutationPage {
        let owner: MutationIdentity
        private let source: BearyEntrySyncStore.RowSnapshot
        var publication: Int { source.publication }
        private var live = true

        init?(grant: BearyDiaryVaultGate.Grant) {
            let owner = grant.owner
            guard Thread.isMainThread, grant.live, owner.active, let captured = BearyEntrySyncStore.RowSnapshot.capture()
            else { return nil }
            self.owner = owner
            source = captured
        }

        func invalidate() {
            revealLock.withLock {
                guard live else { return }
                BearyPeoplePublicationFence.shared.retirePreparedRow()
                live = false
            }
        }

        var active: Bool { owner.active && revealLock.withLock { live } }
        var snapshotCurrent: Bool { active && source.current() }

        // A vault grant authorizes this metadata transition only. A locked
        // diary stays locked, even if its content has never been revealed.
        func unarchive(_ original: Entry, completion: @escaping (Entry?) -> Void) {
            guard Thread.isMainThread, snapshotCurrent, original.isArchived else {
                completion(nil)
                return
            }
            BearyEntrySync.shared.runDiaryDiskWriteResult(accountId: owner.accountId,
                work: { [self] () -> BearyEntrySyncStore.RowReceipt? in
                    BearyLocalClearDurableState.withLocalMutation(owner.clear) {
                        BearyEntrySyncStore.commitUnarchive(accountId: owner.accountId, original: original,
                            source: source, authorized: { self.active })
                    } ?? nil
                }, completion: { [self] result in
                    DispatchQueue.main.async {
                        guard let receipt = result ?? nil, self.active,
                              self.source.current(at: receipt.publication) else { completion(nil); return }
                        completion(receipt.entry)
                    }
                })
        }
    }

    private static func revealKey(entry: Entry) -> RevealKey? {
        guard let id = entry.id, !id.isEmpty,
              let account = SessionManager.shared.currentUser?.id
                  ?? (SessionManager.shared.isConfirmedLocalGuest ? SessionManager.localAccountId : nil),
              BearyDraftStore.currentAccountId == account else { return nil }
        return revealLock.withLock {
            RevealKey(entryId: id, lockRevision: entry.faceLockedAt, accountId: account,
                auth: SessionManager.shared.currentAuthEpoch, session: SessionManager.shared.currentSessionGeneration,
                clear: BearyCloudKitCheckpointStore.currentClearEpoch,
                purge: BearyEntrySync.shared.purgeGeneration(forAccountId: account),
                background: backgroundGeneration)
        }
    }

    /// 揭示态清除通知：退后台清账后在屏 cell 据此重新糊上，
    /// 不等下次 configure（防回前台内容裸奔、VoiceOver 可读）。
    static let revealClearedNotification = Notification.Name("BearyDiaryLockRevealCleared")
    private static var accessInFlight: [RevealKey: [(Bool) -> Void]] = [:]
    private static var revealResetObserverInstalled = false

    static func isRevealed(entry: Entry) -> Bool {
        // Cell rendering is a hot path. Do not read guest Keychain/cookies
        // merely to reject a diary that has no possible reveal at all.
        guard let id = entry.id, !id.isEmpty,
              revealLock.withLock({ revealedEntryIds.contains(where: { $0.key.entryId == id }) }),
              let key = revealKey(entry: entry) else { return false }
        return revealLock.withLock { revealedEntryIds[key] != nil }
    }

    private static func markRevealed(key: RevealKey) {
        revealLock.withLock {
            BearyPeoplePublicationFence.shared.retirePreparedRow()
            revealedEntryIds[key] = UUID()
        }
    }

    // A tap precedes Face ID. A locked card can acquire a reveal during
    // that verification, but must never exchange an existing one for another.
    final class ResponseIntent {
        let entry: Entry
        let owner: MutationIdentity
        let source: BearyEntrySyncStore.RowSnapshot
        fileprivate let priorReveal: UUID?

        let vault: BearyDiaryVaultGate.DetailAccess?

        init?(entry: Entry, vault: BearyDiaryVaultGate.DetailAccess?) {
            guard Thread.isMainThread, let id = entry.id, !id.isEmpty, !entry.isPlaceholder,
                  !entry.isArchived || vault?.permits(entry) == true,
                  let owner = MutationIdentity(), let source = BearyEntrySyncStore.RowSnapshot.capture()
            else { return nil }
            self.owner = owner
            self.entry = entry
            self.source = source
            self.vault = entry.isArchived ? vault : nil
            priorReveal = entry.isFaceLocked && !entry.isArchived ? revealKey(entry: entry).flatMap { key in
                revealLock.withLock { revealedEntryIds[key] }
            } : nil
        }

        func matches(_ displayed: Entry) -> Bool {
            entry.id == displayed.id && BearyEntrySyncStore.sameDisplayedRow(entry, displayed)
        }
    }

    final class ResponsePage {
        private let intent: ResponseIntent
        private let reveal: RevealKey?
        private let issuance: UUID?
        private var live = true

        init?(_ intent: ResponseIntent) {
            guard Thread.isMainThread, intent.owner.active, intent.source.current() else { return nil }
            self.intent = intent
            if intent.entry.isFaceLocked && !intent.entry.isArchived {
                guard let key = revealKey(entry: intent.entry),
                      let issued = revealLock.withLock({ revealedEntryIds[key] }),
                      intent.priorReveal == nil || intent.priorReveal == issued else { return nil }
                reveal = key
                issuance = issued
            } else {
                reveal = nil
                issuance = nil
            }
        }

        func invalidate() {
            revealLock.withLock {
                guard live else { return }
                BearyPeoplePublicationFence.shared.retirePreparedRow()
                live = false
            }
        }

        var active: Bool {
            if let vault = intent.vault, !vault.permits(intent.entry) { return false }
            return intent.owner.active && revealLock.withLock {
                guard live else { return false }
                guard let reveal else { return true }
                return revealedEntryIds[reveal] == issuance
            }
        }

        func commit(mine: String?, completion: @escaping (Entry?) -> Void) {
            let owner = intent.owner
            guard Thread.isMainThread, active, intent.source.current() else { completion(nil); return }
            BearyEntrySync.shared.runDiaryDiskWriteResult(accountId: owner.accountId,
                work: { [self] () -> BearyEntrySyncStore.RowReceipt? in
                    BearyLocalClearDurableState.withLocalMutation(owner.clear) {
                        BearyEntrySyncStore.commitResponse(accountId: owner.accountId, original: self.intent.entry,
                            source: self.intent.source, mine: mine, authorized: { self.active })
                    } ?? nil
                }, completion: { [self] result in
                    DispatchQueue.main.async {
                        guard let receipt = result ?? nil, self.active,
                              self.intent.source.current(at: receipt.publication) else { completion(nil); return }
                        completion(receipt.entry)
                    }
                })
        }
    }

    private static func ensureRevealResetObserver() {
        guard !revealResetObserverInstalled else { return }
        revealResetObserverInstalled = true
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification,
                                               object: nil, queue: .main) { _ in
            let resume = pendingOpen?.resume
            pendingOpen?.resume = nil
            resume?()
        }
        for name in [UIApplication.didEnterBackgroundNotification, BearyAPI.authEpochDidChange, // local-first: allow Observe local invalidation only.
                     BearyLocalClearDurableState.didBeginNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                invalidateReveals()
            }
        }
    }

    private static func invalidateReveals() {
        let hadReveal = revealLock.withLock {
            BearyPeoplePublicationFence.shared.retirePreparedRow()
            backgroundGeneration &+= 1
            let hadReveal = !revealedEntryIds.isEmpty
            revealedEntryIds.removeAll()
            return hadReveal
        }
        cancelPendingOpen()
        if hadReveal { BearyBroadcast.post(name: revealClearedNotification, object: nil) }
    }

    /// 查看卡片由 openAfterVerification 在消散后提交。其他调用保留原有验锁语义。
    static func requestAccessIfLocked(entry: Entry, allowRevealed: Bool = false,
                                      verifiedLockState: Bool? = nil,
                                      revealOnSuccess: Bool = true,
                                      completion: @escaping (Bool) -> Void) {
        guard verifiedLockState ?? isLocked(entry: entry) else {
            completion(true)
            return
        }
        if allowRevealed, isRevealed(entry: entry) {
            completion(true)
            return
        }
        // Coalesce only the very same owner/session/entry and background
        // generation. A stale authorization must not reveal another account.
        guard let key = revealKey(entry: entry),
              let ticket = BearyLocalClearDurableState.captureLocalMutation(),
              !revealOnSuccess || pendingOpen?.key != key,
              revealOnSuccess || accessInFlight[key] == nil else { completion(false); return }
        ensureRevealResetObserver()
        let queued = revealLock.withLock { () -> Bool in
            if accessInFlight[key] != nil {
                accessInFlight[key]?.append { granted in
                    let valid = granted && BearyLocalClearDurableState.acceptsLocalMutation(ticket)
                    completion(valid)
                }
                return true
            }
            accessInFlight[key] = []
            return false
        }
        if queued { return }
        BearyAppLockSettings.evaluateOutcome(
            reason: NSLocalizedString("diary.lock.view_reason", comment: "")) { outcome in
            let granted = outcome == .granted && revealKey(entry: entry) == key
                && BearyLocalClearDurableState.acceptsLocalMutation(ticket)
            // 真失败轻提示、主动取消静默（批3 6B，与暗格同口径）。
            if outcome == .failed {
                BearyAppLockSettings.showVerificationFailedToast()
            }
            if granted && revealOnSuccess { markRevealed(key: key) }
            let pending = revealLock.withLock { accessInFlight.removeValue(forKey: key) ?? [] }
            completion(granted)
            pending.forEach { $0(granted && revealKey(entry: entry) == key) }
        }
    }

    // 认证、回到活跃态、消散共用一次用户意图。期间仍按锁态渲染。
    private final class OpenRequest {
        let key: RevealKey
        weak var source: BearyDiaryLockBlurView?
        var resume: (() -> Void)?

        init(key: RevealKey, source: BearyDiaryLockBlurView?) {
            self.key = key
            self.source = source
        }
    }
    private static var pendingOpen: OpenRequest?

    static func cancelPendingOpen(from source: BearyDiaryLockBlurView? = nil) {
        guard let request = pendingOpen, source == nil || request.source === source else { return }
        pendingOpen = nil
        request.resume = nil
        request.source?.abortReveal()
    }

    // Only the synchronous row tap supplies a preferred occurrence. A later
    // deep link must not inherit an earlier tap on a pinned copy.
    private static weak var tappedFoam: BearyDiaryLockBlurView?
    static func withTappedFoam(_ view: BearyDiaryLockBlurView?, perform: () -> Void) {
        let previous = tappedFoam
        tappedFoam = view
        defer { tappedFoam = previous }
        perform()
    }

    static func openAfterVerification(entry: Entry, sourceView: BearyDiaryLockBlurView? = nil,
                                      action: @escaping () -> Void) {
        guard let ticket = BearyLocalClearDurableState.captureLocalMutation() else { return }
        let stored = storedLockEntry(entry: entry)
        guard stored?.isArchived != true, BearyLocalClearDurableState.acceptsLocalMutation(ticket) else { return }
        guard stored?.isFaceLocked ?? entry.isFaceLocked else { action(); return }
        // Server results can omit local flags. A stale locked card, however,
        // cannot authorize a newer lock revision.
        if let stored, entry.isFaceLocked, stored.faceLockedAt != entry.faceLockedAt { return }
        let entry = stored ?? entry
        let hadLocalCopy = stored != nil
        if isRevealed(entry: entry) { action(); return }
        guard pendingOpen == nil, let key = revealKey(entry: entry),
              let chrome = SceneDelegate.chrome else { return }
        let page = chrome.currentPage
        let presenter = chrome.topmostViewController()
        let detail = chrome.splitDetailVC.map { ObjectIdentifier($0) }
        let composer = chrome.splitComposerVC.map { ObjectIdentifier($0) }
        let candidates = visibleFoams(for: entry)
        let visible = sourceView ?? tappedFoam ?? candidates.first
        if let visible, !candidates.contains(where: { $0 === visible }) { return }
        let needsSource = visible != nil
        let binding = visible?.bindingGeneration
        let request = OpenRequest(key: key, source: visible)
        pendingOpen = request
        let valid = { [weak chrome, weak presenter] in
            guard pendingOpen === request, let chrome, SceneDelegate.chrome === chrome,
                  chrome.currentPage == page,
                  chrome.splitDetailVC.map({ ObjectIdentifier($0) }) == detail,
                  chrome.splitComposerVC.map({ ObjectIdentifier($0) }) == composer,
                  let presenter, presenter === chrome.topmostViewController(),
                  !presenter.isBeingDismissed, !presenter.isMovingFromParent,
                  presenter.viewIfLoaded?.window != nil,
                  BearyLocalClearDurableState.acceptsLocalMutation(ticket),
                  revealKey(entry: entry) == key else { return false }
            let view = request.source
            return !needsSource || (view?.bindingGeneration == binding && view?.matches(entry) == true
                && view?.visibleRow != nil)
        }
        requestAccessIfLocked(entry: entry, verifiedLockState: true, revealOnSuccess: false) { [weak visible] granted in
            guard pendingOpen === request else { return }
            guard granted else { pendingOpen = nil; return }
            func whenActive(_ body: @escaping () -> Void) {
                guard pendingOpen === request else { return }
                if UIApplication.shared.applicationState == .active {
                    body()
                } else {
                    request.resume = body
                }
            }
            whenActive { [weak visible] in
                guard valid() else {
                    pendingOpen = nil
                    return
                }
                if let visible {
                    visible.playDissolve { [weak visible] finished in
                        guard pendingOpen === request else { return }
                        guard finished else { pendingOpen = nil; return }
                        whenActive { [weak visible] in commit(visible) }
                    }
                } else {
                    commit(nil)
                }
            }
            func commit(_ view: BearyDiaryLockBlurView?) {
                guard pendingOpen === request else { return }
                defer { if pendingOpen === request { pendingOpen = nil } }
                guard valid() else { return }
                let latest = storedLockEntry(entry: entry)
                if hadLocalCopy || latest != nil {
                    guard let latest, latest.isFaceLocked, latest.faceLockedAt == key.lockRevision,
                          !latest.isArchived else { return }
                }
                guard valid() else { return }
                let foams = visibleFoams(for: entry)
                guard foams.allSatisfy({ $0.visibleRow?.table.hasUncommittedUpdates == false }) else { return }
                markRevealed(key: key)
                commitReveal(foams, anchoredAt: view)
                guard pendingOpen === request, isRevealed(entry: entry),
                      BearyLocalClearDurableState.acceptsLocalMutation(ticket) else { return }
                action()
            }
        }
    }

    // MARK: - 泡沫消散注册表

    private static let foamViews = NSHashTable<BearyDiaryLockBlurView>.weakObjects()

    static func registerFoamView(_ view: BearyDiaryLockBlurView, entryId: String?) {
        guard let entryId, !entryId.isEmpty else { return }
        foamViews.add(view)
    }

    static func unregisterFoamView(_ view: BearyDiaryLockBlurView, entryId: String?) {
        foamViews.remove(view)
    }

    private static func visibleFoams(for entry: Entry) -> [BearyDiaryLockBlurView] {
        foamViews.allObjects.filter { $0.matches(entry) && $0.visibleRow != nil }
    }

    private static func commitReveal(_ foams: [BearyDiaryLockBlurView], anchoredAt source: BearyDiaryLockBlurView?) {
        let anchor = source?.visibleRow
        let rows = foams.compactMap { $0.visibleRow }
        foams.forEach { $0.finishReveal() }
        for (table, group) in Dictionary(grouping: rows, by: { $0.table }) {
            BearyLockRowUpdate.reconfigure(table, paths: group.map { $0.path },
                preferred: table === anchor?.table ? anchor?.path : nil)
        }
    }

    /// 改锁态前验锁：上锁与取消上锁都要验（应用锁开关同款：防别人在已解锁
    /// 的手机上改状态），通过调 completion(true)，取消／失败调 completion(false)。
    static func requestAccessToChange(entry: Entry, completion: @escaping (Bool) -> Void) {
        guard let key = revealKey(entry: entry),
              let ticket = BearyLocalClearDurableState.captureLocalMutation() else { completion(false); return }
        ensureRevealResetObserver()
        let initial = storedLockEntry(entry: entry)
        BearyAppLockSettings.evaluateOutcome(
            reason: NSLocalizedString("diary.lock.change_reason", comment: "")) { outcome in
            if outcome == .failed {
                BearyAppLockSettings.showVerificationFailedToast()
            }
            let latest = storedLockEntry(entry: entry)
            completion(outcome == .granted && revealKey(entry: entry) == key
                && BearyLocalClearDurableState.acceptsLocalMutation(ticket)
                && latest?.isFaceLocked == initial?.isFaceLocked && latest?.faceLockedAt == initial?.faceLockedAt)
        }
    }

    /// 写锁态：日文件就地改 faceLocked／faceLockedAt，并把 updatedAt bump 到
    /// 同一毫秒——CloudKit pushThenPull 只认 updatedAt 变大才推，锁态靠它出境。
    /// MCP 止血：上锁强制先落本地——篇只在服务端库、本地无副本时
    /// 先把显示版落成本地副本（localOrigin＋基线）再上锁，不再因
    /// 本地没有这篇而上锁失败；取消上锁不落副本（无副本即无锁）。
    /// 成功返回改后的 Entry，失败（无 id／落本地失败／写盘失败）
    /// 返回 nil，调用方不改界面、只 toast。
    static func setLocked(entry: Entry, locked: Bool) -> Entry? {
        guard let id = entry.id, !id.isEmpty,
              let createdAt = entry.createdAt,
              let dayKey = BearyBeijingDay.dayKey(ofMs: createdAt, tzName: entry.tzName) else { return nil }
        let accountId = currentAccountId
        if locked {
            guard BearyEntrySyncStore.seedLocalCopyIfAbsent(accountId: accountId, entry: entry)
            else { return nil }
        }
        guard var dayEntries = BearyEntrySyncStore.loadDay(accountId: accountId, dayKey: dayKey),
              let index = dayEntries.firstIndex(where: { $0.id == id }) else { return nil }
        let now = Date.nowMs
        dayEntries[index].faceLocked = locked ? 1 : 0
        dayEntries[index].faceLockedAt = locked ? now : nil
        dayEntries[index].updatedAt = now
        guard BearyEntrySyncStore.saveDay(accountId: accountId, dayKey: dayKey, entries: dayEntries) else { return nil }
        // 锁态变更即清揭示态：刚上锁的篇不得凭旧揭示继续露，取消上锁同理清账。
        revealLock.withLock {
            BearyPeoplePublicationFence.shared.retirePreparedRow()
            revealedEntryIds = revealedEntryIds.filter { $0.key.entryId != id || $0.key.accountId != accountId }
        }
        if pendingOpen?.key.entryId == id { cancelPendingOpen() }
        // 开关变更即时重算小组件快照：刚上锁的今天篇摘要不得残留在
        // 主屏／锁屏等下次回前台才撤。同步踢一轮让锁态尽快传播。
        BearyWidgetSnapshotWriter.refresh()
        // 隐私 a：锁态变更即重排本地通知——刚上锁的往年篇不得再触发
        // 那年今日通知（排程后状态变化靠此处撤除，投递前无法重验）。
        BearyLocalNotifications.shared.refreshAll(force: true)
        DispatchQueue.main.async {
            BearyEntrySync.shared.kickForCurrentUser(force: true)
        }
        return dayEntries[index]
    }

    /// 磁盘快照叠加当前隐私态：快照存的是旧副本，存下之后才上锁／进
    /// 暗格的篇，旧副本的 faceLocked／archived 仍是 nil／0，首帧直接
    /// 渲染就露内容。此处按 id 从本机日文件取当前标记叠回副本；只叠
    /// 「已上锁／已进暗格」这一侧（fail-closed：快照已标的绝不摘，
    /// 解锁／移出暗格等新鲜回包纠正）。同步读盘，调用方须在后台队列调。
    static func overlayLocalPrivacyState(_ entries: [Entry], accountId: Int) -> [Entry] {
        let ids = Set(entries.compactMap { entry -> String? in
            guard let id = entry.id, !id.isEmpty else { return nil }
            return id
        })
        guard !ids.isEmpty,
              let local = BearyEntrySyncStore.loadEntries(accountId: accountId, byIds: ids)
                ?? BearyEntrySyncStore.loadReadableEntries(accountId: accountId, byIds: ids)
        else { return entries }
        var localById: [String: Entry] = [:]
        for entry in local {
            if let id = entry.id { localById[id] = entry }
        }
        return entries.map { entry in
            guard let id = entry.id, let stored = localById[id] else { return entry }
            // 媒体同口径：快照副本还引用服务端旧 key、本机已是哈希版
            // 时叠哈希引用（140 照片全加载失败止血，读侧同款）。
            var copy = BearyEntrySyncStore.overlayingLocalHashMedia(entry, local: stored)
            if stored.isFaceLocked {
                copy.faceLocked = 1
                copy.faceLockedAt = stored.faceLockedAt
            }
            if stored.isArchived {
                copy.archived = 1
                copy.archivedAt = stored.archivedAt
            }
            return copy
        }
    }
    // Retry only the signed URLs. Replacing the entire card with a remote
    // response can discard local privacy fields and start another layout.
    static func refreshVideoURLs(for entry: Entry, completion: @escaping (Entry) -> Void) {
        guard let key = revealKey(entry: entry), !isLockedUnrevealed(entry: entry),
              BearySyncRouter.allowsBearyServerSync(accountId: key.accountId),
              let ticket = BearyLocalClearDurableState.captureLocalMutation() else { return }
        ensureRevealResetObserver()
        BearyAPI.shared.fetchEntry(id: key.entryId) { result in
            DispatchQueue.main.async {
                guard case .success(let fetched) = result, fetched.id == entry.id,
                      fetched.videoKey == entry.videoKey, !fetched.isArchived,
                      !fetched.isFaceLocked || fetched.faceLockedAt == entry.faceLockedAt,
                      let url = fetched.videoUrl, !url.isEmpty,
                      revealKey(entry: entry) == key, !isLockedUnrevealed(entry: entry),
                      BearyLocalClearDurableState.acceptsLocalMutation(ticket) else { return }
                var refreshed = entry
                refreshed.videoUrl = url
                refreshed.videoPosterUrl = fetched.videoPosterUrl
                completion(refreshed)
            }
        }
    }

    // MARK: - 泡泡遮罩规格（2026-12-17 Li 定：泡泡很密档、长度按内容分档）

    /// 上锁未揭示判定（卡片各入口共用，免各写一份）。
    static func isLockedUnrevealed(entry: Entry) -> Bool {
        entry.isFaceLocked && !isRevealed(entry: entry)
    }

    // Model only the masked rows. Never lay out the actual attributed text
    // or consult original image dimensions for a locked height estimate.
    static func maskedHeight(for entry: Entry) -> CGFloat {
        let font = BearyDynamicType.diaryBodyFont()
        let lines = bubbleBodyFractions(content: entry.content, seed: 1).count
        let title: CGFloat = (entry.title ?? "").trimmed.isEmpty ? 0 : BearyDynamicType.cardTitleFont().lineHeight + 12
        let strip: CGFloat = (entry.images ?? []).isEmpty ? 0 : 228
        return ceil(96 + title + CGFloat(lines) * (font.lineHeight + BearyDynamicType.bodyLineSpacing(for: font)) + strip)
    }
    /// 稳定种子：同篇恒同泡泡排布（FNV，不用每进程随机的 hashValue）。
    static func bubbleSeed(entryId: String?, salt: UInt64) -> UInt64 {
        var hash: UInt64 = 1469598103934665603 ^ salt
        for byte in (entryId ?? "").utf8 {
            hash = (hash ^ UInt64(byte)) &* 1099511628211
        }
        return hash | 1
    }

    /// 行长分档：字数只映射到档位比例，不贴真实排版防猜确切字数；
    /// ±一成种子抖动，同一篇固定。
    static func bubbleFraction(charCount: Int, seed: UInt64) -> CGFloat {
        guard charCount > 0 else { return 0 }
        let base: CGFloat = charCount <= 5 ? 0.3
            : charCount <= 10 ? 0.5
            : charCount <= 15 ? 0.7 : 0.95
        var state = seed | 1
        state = state &* 6364136223846793005 &+ 1442695040888963407
        let jitter = CGFloat((state >> 33) & 0xFFFF) / CGFloat(0xFFFF) * 0.2 - 0.1
        return min(1, max(0.18, base + jitter))
    }

    /// 正文泡泡行：每行约 20 字为满行基准，行数封顶 6（卡片折叠口径），
    /// 末行按余数字数分档收短。
    static func bubbleBodyFractions(content: String?, seed: UInt64) -> [CGFloat] {
        let count = (content ?? "").trimmed.count
        guard count > 0 else { return [] }
        let rows = min(6, max(1, Int(ceil(Double(count) / 20.0))))
        return (0..<rows).map { row in
            let remaining = count - row * 20
            let rowChars = row == rows - 1 ? min(20, max(1, remaining)) : 20
            return bubbleFraction(charCount: rowChars, seed: seed &+ UInt64(row &* 7919))
        }
    }

    /// 标题泡泡行：有标题一行，长度按标题字数分档。
    static func bubbleTitleFractions(title: String?, seed: UInt64) -> [CGFloat] {
        let count = (title ?? "").trimmed.count
        guard count > 0 else { return [] }
        return [bubbleFraction(charCount: count, seed: seed)]
    }

    /// 地址／天气／标签小片：单独短档，上限约三成宽，绝不一整排。
    static func bubbleMetaFraction(charCount: Int, seed: UInt64) -> CGFloat {
        guard charCount > 0 else { return 0 }
        return min(0.3, bubbleFraction(charCount: charCount, seed: seed))
    }

    /// 上锁占位空白行：只撑高度、不带任何原文（空格行）。
    static func blankLines(_ rows: Int) -> String {
        Array(repeating: " ", count: max(1, rows)).joined(separator: "\n")
    }

}

// MARK: - 泡泡遮罩（2026-12-17 Li 定：泡泡很密档，不要波浪）

/// 上锁卡片的泡泡遮罩：去掉深灰长条底与模糊盖法，泡泡直接落在
/// 页面底色上；上锁态根本不渲染原文原图（cell 侧标题正文不赋文本、
/// 原图不进视图、地址天气标签不赋文本），遮住靠不渲染、不靠密度。
/// 文字满行约 38 点，大小错落、透明度分层、词间留空、
/// 基线微抖；行长按内容字数分档（见 bubbleFraction），地址单独
/// Short text uses short rows. Media stays masked without decoding the original.
/// 2026-12-17 三方打磨：大小三角分布、透明度大小负相关、词簇预排
/// 等比落点、基线平滑起伏、图片区更疏更淡、呼吸去缩放。
/// 泡泡离屏画成 3 张静态图错相位微呼吸，只动 transform／opacity；
/// 平时一道柔光斜扫过（约 4 秒一轮，扫到处点叠亮微放大）；
/// 离屏／退后台／低电量／减动效冻结为静态泡泡。
final class BearyDiaryLockBlurView: UIView {

    /// 区域种类：决定圆点排法（文字成簇／图片散布／小片更小更灰）。
    enum RegionKind: Equatable {
        case text
        case image
        case meta
    }

    struct Region: Equatable {
        var rect: CGRect
        let kind: RegionKind
        /// 每行行长比例（0–1，长度分档结果）；空时按区域高估行数满行。
        var fractions: [CGFloat] = []
        /// 首行是否标题行（泡泡大一号）。
        var titleFirstRow: Bool = false
        /// 同篇稳定种子，泡泡排布恒定不闪变。
        var seed: UInt64 = 1
        /// 区域圆角（图片区传图片圆角，泡泡裁在圆角内不溢出）。
        var cornerRadius: CGFloat = 0
    }

    /// 单个遮罩区域：无底条无模糊，只有泡泡静态图层落页面底色；
    /// 外层承接消散 mask。
    private final class RegionView: UIView {
        /// 泡泡分 3 组静态图层，错相位微呼吸（见类注释）。
        let dotLayers: [CALayer] = (0..<3).map { _ in CALayer() }
        /// 柔光斜扫的高亮副本：与 dotLayers 共用同一批静态图
        /// （不另占内存），整组被一道斜向柔光带 mask 住平移扫过，
        /// 扫到处点叠亮；容器同步微放大，带内点看着胀一下。
        private let highlightContainer = CALayer()
        private let highlightLayers: [CALayer] = (0..<3).map { _ in CALayer() }
        private let sweepMask = CAGradientLayer()
        private var sweepSize: CGSize = .zero
        var kind: RegionKind = .text
        var fractions: [CGFloat] = []
        var titleFirstRow = false
        var seed: UInt64 = 1
        private var renderedKey: String?
        private var dark: Bool?
        private var drifting = false
        private var driftPhase: TimeInterval = 0
        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            backgroundColor = .clear
            // 泡泡（含呼吸漂移）严格裁在区域内，图片区再按圆角裁。
            clipsToBounds = true
            layer.cornerCurve = .continuous
            for layer in dotLayers {
                layer.frame = bounds
                layer.contentsGravity = .resize
                self.layer.addSublayer(layer)
            }
            highlightContainer.frame = bounds
            highlightContainer.opacity = 0.9
            for layer in highlightLayers {
                layer.frame = bounds
                layer.contentsGravity = .resize
                highlightContainer.addSublayer(layer)
            }
            // 柔光带：横向透明→白→透明的渐变，整体斜置；
            // 静止时停在区域外（负位），减动效下不留亮带。
            sweepMask.colors = [UIColor.clear.cgColor,
                                UIColor.white.withAlphaComponent(0.55).cgColor,
                                UIColor.clear.cgColor]
            sweepMask.locations = [0, 0.5, 1]
            sweepMask.startPoint = CGPoint(x: 0, y: 0.5)
            sweepMask.endPoint = CGPoint(x: 1, y: 0.5)
            sweepMask.transform = CATransform3DMakeRotation(-0.32, 0, 0, 1)
            sweepMask.position = CGPoint(x: -1000, y: 0)
            highlightContainer.mask = sweepMask
            self.layer.addSublayer(highlightContainer)
        }

        /// 微动：3 组圆点错相位呼吸（透明度 0.92↔1、微漂 ±0.5pt，
        /// 不缩放防重采样发脏），周期互质防机械同步；只动
        /// transform／opacity，静态图不重绘。停时摘动画回终值，
        /// 圆点原地静止不消失。
        func startDrift(phase: TimeInterval) {
            driftPhase = phase
            guard !drifting else { return }
            drifting = true
            let periods: [TimeInterval] = [5.5, 7.0, 8.5]
            let drifts: [(CGFloat, CGFloat)] = [(0.5, 0.3), (-0.4, 0.5), (0.3, -0.5)]
            for (index, layer) in dotLayers.enumerated() {
                let period = periods[index]
                let begin = CACurrentMediaTime() - phase - Double(index) * 1.37
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 0.92
                fade.toValue = 1
                fade.duration = period / 2
                fade.autoreverses = true
                fade.repeatCount = .infinity
                fade.beginTime = begin
                fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                layer.add(fade, forKey: "dotBreath")
                let move = CABasicAnimation(keyPath: "transform")
                move.fromValue = CATransform3DMakeTranslation(-drifts[index].0, -drifts[index].1, 0)
                move.toValue = CATransform3DMakeTranslation(
                    drifts[index].0, drifts[index].1, 0)
                move.duration = period / 2
                move.autoreverses = true
                move.repeatCount = .infinity
                move.beginTime = begin
                move.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                layer.add(move, forKey: "dotDrift")
            }
            startSweep(phase: phase)
        }

        /// 柔光斜扫：约 4 秒一轮，前约 1.7 秒光带自左斜扫到右，
        /// 其余时间停在区外歇着；高亮容器同步 1→1.02→1 微放大。
        /// 只动 mask 的 position 与容器 transform，不重绘静态图。
        private func startSweep(phase: TimeInterval) {
            let size = bounds.size
            guard size.width > 1, size.height > 1 else { return }
            sweepSize = size
            let band = max(90, size.width * 0.38)
            sweepMask.bounds = CGRect(x: 0, y: 0, width: band,
                                      height: size.height * 1.8)
            sweepMask.position = CGPoint(x: -band, y: size.height / 2)
            let begin = CACurrentMediaTime()
                - phase.truncatingRemainder(dividingBy: 4)
            let sweep = CAKeyframeAnimation(keyPath: "position.x")
            sweep.values = [-band, size.width + band, size.width + band]
            sweep.keyTimes = [0, 0.42, 1]
            sweep.duration = 4
            sweep.repeatCount = .infinity
            sweep.beginTime = begin
            sweep.timingFunctions = [CAMediaTimingFunction(name: .easeInEaseOut),
                                     CAMediaTimingFunction(name: .linear)]
            sweepMask.add(sweep, forKey: "sweep")
            let swell = CAKeyframeAnimation(keyPath: "transform.scale")
            swell.values = [1, 1.02, 1, 1]
            swell.keyTimes = [0, 0.21, 0.42, 1]
            swell.duration = 4
            swell.repeatCount = .infinity
            swell.beginTime = begin
            swell.timingFunctions = [CAMediaTimingFunction(name: .easeInEaseOut),
                                     CAMediaTimingFunction(name: .easeInEaseOut),
                                     CAMediaTimingFunction(name: .linear)]
            highlightContainer.add(swell, forKey: "sweepSwell")
        }

        func stopDrift() {
            guard drifting else { return }
            drifting = false
            for layer in dotLayers {
                layer.removeAnimation(forKey: "dotBreath")
                layer.removeAnimation(forKey: "dotDrift")
                layer.opacity = 1
                layer.transform = CATransform3DIdentity
            }
            sweepMask.removeAnimation(forKey: "sweep")
            sweepMask.position = CGPoint(x: -1000, y: bounds.height / 2)
            highlightContainer.removeAnimation(forKey: "sweepSwell")
            highlightContainer.transform = CATransform3DIdentity
        }

        required init?(coder: NSCoder) { return nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            for layer in dotLayers + highlightLayers { layer.frame = bounds }
            highlightContainer.frame = bounds
            renderDotsIfNeeded()
            // 尺寸变了光带行程要重算，微动中按原相位重启斜扫。
            if drifting, sweepSize != bounds.size {
                startSweep(phase: driftPhase)
            }
        }

        func applyAppearance(dark: Bool) {
            if self.dark != dark {
                self.dark = dark
                renderedKey = nil
                renderDotsIfNeeded()
            }
        }

        /// 圆点静态图：尺寸／种类／深浅／纵向位置任一变才重画，
        /// 滚动复用同尺寸直接命中缓存（见 dotImages 缓存）。
        private func renderDotsIfNeeded() {
            let size = bounds.size
            guard size.width > 1, size.height > 1 else { return }
            let fracKey = fractions.map { String(Int(($0 * 100).rounded())) }.joined(separator: ",")
            let key = "\(kind)-\(Int(size.width.rounded()))x\(Int(size.height.rounded()))-\(dark ?? false)-\(seed)-\(fracKey)-\(titleFirstRow)"
            guard key != renderedKey else { return }
            renderedKey = key
            let images = BearyDiaryLockBlurView.dotImages(
                kind: kind, size: size, dark: dark ?? false,
                seed: seed, fractions: fractions, titleFirstRow: titleFirstRow)
            for (index, layer) in dotLayers.enumerated() {
                layer.contents = images[index].cgImage
                layer.contentsScale = images[index].scale
                highlightLayers[index].contents = images[index].cgImage
                highlightLayers[index].contentsScale = images[index].scale
            }
            // 重画后若在微动，动画挂在图层上不受 contents 影响，无须重起。
            _ = driftPhase
        }
    }

    private var regionViews: [RegionView] = []
    private var regions: [Region] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        clipsToBounds = false
        // 微动守卫：退后台／低电量／减动效变化时统一重判启停。
        let center = NotificationCenter.default
        for name in [UIApplication.didBecomeActiveNotification,
                     UIApplication.willResignActiveNotification,
                     Notification.Name.NSProcessInfoPowerStateDidChange,
                     ProcessInfo.thermalStateDidChangeNotification,
                     UIAccessibility.reduceMotionStatusDidChangeNotification] {
            center.addObserver(self, selector: #selector(driftGuardChanged),
                               name: name, object: nil)
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func driftGuardChanged() {
        // 低电量通知的回调线程不保证主线程，refreshDrift 碰 UIKit，
        // 非主线程转投主线程（同积雪层 UserDefaults 闪退口径）。
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.driftGuardChanged() }
            return
        }
        refreshDrift()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            bindingGeneration &+= 1
            BearyDiaryLock.cancelPendingOpen(from: self)
        }
        // 离屏 cell 被移出层级 window 变 nil，微动随之停；
        // 滚回屏上 window 恢复再起。只在可见卡上跑。
        refreshDrift()
    }

    /// 微动启停总闸：上屏＋上锁可见＋非减动效＋非低电量
    /// ＋App 在前台，五条全过才跑；任一不过冻结回静态圆点。
    private func refreshDrift() {
        let shouldDrift = window != nil && !isHidden && lockedState == true
            && !UIAccessibility.isReduceMotionEnabled
            && !BearyPowerState.isConstrained
            && UIApplication.shared.applicationState == .active
        for (index, region) in regionViews.enumerated() {
            if shouldDrift && !region.isHidden {
                region.startDrift(phase: TimeInterval(index) * 2.7)
            } else {
                region.stopDrift()
            }
        }
    }

    required init?(coder: NSCoder) {
        return nil
    }

    // MARK: - 圆点静态图（离屏预渲染）

    private static var dotImageCache: [String: [UIImage]] = [:]
    /// 缓存淘汰序（旧→新）：超限只淘汰最旧，不整表清空防滚动重画风暴。
    private static var dotImageCacheOrder: [String] = []
    /// 字节预算（10 一般 10）：条数封顶外再按估算字节封顶
    /// 24MB（宽×高×4×3 组），大尺寸圆点图不再 60 条全驻留；
    /// 内存警告整表清。估算字节随条目记账。
    private static var dotImageCacheBytes: [String: Int] = [:]
    private static var dotImageCacheTotalBytes = 0
    private static var dotCacheMemoryObserverInstalled = false

    /// 确定性伪随机（LCG）：同尺寸同种子画同一张，复用不闪变；
    /// 不读真实文字，簇长／段尾全是假的。
    private struct DotRandom {
        var state: UInt64
        mutating func next() -> CGFloat {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return CGFloat((state >> 33) & 0xFFFFFF) / CGFloat(0xFFFFFF)
        }
        mutating func range(_ lo: CGFloat, _ hi: CGFloat) -> CGFloat {
            lo + next() * (hi - lo)
        }
        /// 三角分布：多数居中、少数大小（均匀分布大浓点像墨渍）。
        mutating func triangular(_ lo: CGFloat, _ hi: CGFloat, mode: CGFloat) -> CGFloat {
            let u = next()
            let fc = (mode - lo) / (hi - lo)
            if u < fc { return lo + sqrt(u * (hi - lo) * (mode - lo)) }
            return hi - sqrt((1 - u) * (hi - lo) * (hi - mode))
        }
    }

    /// 画 3 组圆点图（微动错相位用）：每颗随机分到一组。
    /// 文字：假行成簇（首行标题点大一号，其后正文行，末行随机
    /// 段尾）；小片：更小更灰；图片：抖动网格大彩点半透明散布，不加载原图、不描轮廓。
    static func dotImages(kind: RegionKind, size: CGSize,
                          dark: Bool, seed: UInt64,
                          fractions: [CGFloat] = [], titleFirstRow: Bool = false) -> [UIImage] {
        let fracKey = fractions.map { String(Int(($0 * 100).rounded())) }.joined(separator: ",")
        let cacheKey = "\(kind)-\(Int(size.width.rounded()))x\(Int(size.height.rounded()))-\(dark)-\(seed)-\(fracKey)-\(titleFirstRow)"
        if !dotCacheMemoryObserverInstalled {
            dotCacheMemoryObserverInstalled = true
            NotificationCenter.default.addObserver(
                forName: UIApplication.didReceiveMemoryWarningNotification,
                object: nil, queue: .main) { _ in
                dotImageCache = [:]
                dotImageCacheOrder = []
                dotImageCacheBytes = [:]
                dotImageCacheTotalBytes = 0
            }
        }
        if let cached = dotImageCache[cacheKey] {
            dotImageCacheOrder.removeAll { $0 == cacheKey }
            dotImageCacheOrder.append(cacheKey)
            return cached
        }
        var rng = DotRandom(state: seed | 1)
        // 先算全部圆点（中心／直径／颜色），再分组落图。
        var dots: [(center: CGPoint, diameter: CGFloat, color: UIColor)] = []
        // 暖墨／暖白走 BearyColors 锁屏美术 token，色值不变。
        let ink = BearyColors.lockMaskInk(dark: dark)
        switch kind {
        case .text, .meta:
            // 很密档：满行约 38 点，行长按 fractions 分档，短行等比减点；
            // 大小错落、透明度分层、词间留空、基线微抖。
            let meta = kind == .meta
            let rows: [CGFloat] = fractions.isEmpty
                ? Array(repeating: 0.95, count: max(1, Int(size.height / (meta ? 14 : 24))))
                : fractions
            let pitch = size.height / CGFloat(max(1, rows.count))
            for (row, fraction) in rows.enumerated() {
                let titleRow = titleFirstRow && row == 0
                let y = pitch * (CGFloat(row) + 0.5)
                // 右缘留白：满行比例可达 1，行宽按可用宽（左右各留 4）
                // 算，末点半径＋漂移不贴边被图幅裁掉（Li 截图右边截断）。
                let rowWidth = max(12, (size.width - 8) * min(1, max(0.08, fraction)))
                let count = max(3, Int((38 * fraction).rounded()))
                // 词簇预排：3–6 点一簇、簇间空 7–11，先算总宽再等比
                // 缩放落点，行尾不挤压堆叠（旧版逐点重掷取模定空位）。
                var clusters: [Int] = []
                var left = count
                while left > 0 {
                    let c = min(left, min(6, 3 + Int(rng.next() * 4)))
                    clusters.append(c)
                    left -= c
                }
                let gaps = (0..<max(0, clusters.count - 1)).map { _ in rng.range(7, 11) }
                let step0: CGFloat = 9
                let scale = rowWidth / (CGFloat(count) * step0 + gaps.reduce(0, +))
                let step = step0 * scale
                let phase = rng.range(0, 6.28)
                var x = 4 + step * 0.5
                var index = 0
                for (clusterIndex, clusterCount) in clusters.enumerated() {
                    for _ in 0..<clusterCount {
                        // 大小三角分布居中；透明度与大小负相关
                        // （大点淡、小点浓），墨量均匀不结块。
                        var diameter = titleRow ? rng.triangular(4.8, 6.6, mode: 5.6)
                            : meta ? rng.triangular(2.6, 3.8, mode: 3.2)
                            : rng.triangular(3.2, 5.6, mode: 4.4)
                        var alpha = (meta ? 0.46 - (diameter - 2.6) * 0.07
                                     : 0.60 - (diameter - 3.2) * 0.085)
                            + rng.range(-0.045, 0.045)
                        if dark { alpha *= 0.88 }
                        // 行尾三点渐收（径与透明度同收）。
                        let remain = count - index
                        if remain <= 3 {
                            let taper: CGFloat = [0.55, 0.72, 0.86][remain - 1]
                            diameter *= 0.75 + 0.25 * taper
                            alpha *= taper
                        }
                        alpha = min(0.75, max(0.08, alpha))
                        // 基线平滑起伏 ±0.7＋微噪，横向抖 ±0.8。
                        let cx = x + rng.range(-0.8, 0.8)
                        let cy = y + sin(phase + CGFloat(index) * 0.55) * 0.7
                            + rng.range(-0.45, 0.45)
                        dots.append((CGPoint(x: cx, y: cy),
                                     diameter, ink.withAlphaComponent(alpha)))
                        x += step
                        index += 1
                    }
                    if clusterIndex < gaps.count { x += gaps[clusterIndex] * scale }
                }
            }
        case .image:
            // 降饱和暖色板，半透明散布在页面底色上。
            let palette = BearyColors.lockMaskPalette
            // 与文字同尺寸同密度（2026-12-23 Li 定）：径同文字档
            // 3.2–5.6、横步距约文字步距 9、行距 12 错行散布；
            // 点心夹在区域内留半径＋漂移余量，圆角裁剪在 RegionView。
            let imagePitchX: CGFloat = 9
            let imagePitchY: CGFloat = 12
            var gy = imagePitchY / 2
            var imageRow = 0
            while gy < size.height - 3 {
                var gx = imagePitchX / 2 + (imageRow % 2 == 1 ? imagePitchX / 2 : 0)
                while gx < size.width - 3 {
                    let diameter = rng.triangular(3.2, 5.6, mode: 4.4)
                    let color = palette[Int(rng.next() * CGFloat(palette.count)) % palette.count]
                    let alpha = min(0.46, max(0.26,
                        0.44 - (diameter - 3.2) * 0.05 + rng.range(-0.04, 0.04)))
                    let inset = diameter / 2 + 1
                    dots.append((CGPoint(x: min(size.width - inset,
                                                max(inset, gx + rng.range(-2.2, 2.2))),
                                         y: min(size.height - inset,
                                                max(inset, gy + rng.range(-2.2, 2.2)))),
                                 diameter,
                                 color.withAlphaComponent(alpha)))
                    gx += imagePitchX
                }
                gy += imagePitchY
                imageRow += 1
            }
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = false
        var groups: [[(center: CGPoint, diameter: CGFloat, color: UIColor)]] = [[], [], []]
        for dot in dots {
            groups[Int(rng.next() * 3) % 3].append(dot)
        }
        let images = groups.enumerated().map { groupIndex, group in
            UIGraphicsImageRenderer(size: size, format: format).image { ctx in
                let cg = ctx.cgContext
                // 形状种子按组错开，三组不共用同一抖动序列。
                var shapeRng = DotRandom(state: seed &+ 97 &+ UInt64(groupIndex) &* 131)
                for dot in group {
                    // 边缘微不规则：宽高比抖动，无描边无高光。
                    let w = dot.diameter * shapeRng.range(0.92, 1.08)
                    let h = dot.diameter * shapeRng.range(0.92, 1.08)
                    cg.setFillColor(dot.color.cgColor)
                    cg.fillEllipse(in: CGRect(x: dot.center.x - w / 2,
                                              y: dot.center.y - h / 2,
                                              width: w, height: h))
                }
            }
        }
        dotImageCache[cacheKey] = images
        dotImageCacheOrder.append(cacheKey)
        let estimatedBytes = Int(size.width * size.height) * 4 * images.count
        dotImageCacheBytes[cacheKey] = estimatedBytes
        dotImageCacheTotalBytes += estimatedBytes
        while dotImageCacheOrder.count > 60
                || dotImageCacheTotalBytes > 24 * 1024 * 1024 {
            let evicted = dotImageCacheOrder.removeFirst()
            dotImageCache.removeValue(forKey: evicted)
            dotImageCacheTotalBytes -= dotImageCacheBytes.removeValue(forKey: evicted) ?? 0
            if dotImageCacheOrder.isEmpty { break }
        }
        return images
    }

    // MARK: - 区域布局

    /// cell 在 layoutSubviews 传区域（rect＋种类）：文字／图片／
    /// 位置标签。未变不重摆；区域子视图按需增减复用。
    func setRegions(_ newRegions: [Region]) {
        // 消散中不重摆区域（layout 触发会打断 mask 分带动画）。
        guard !dissolving else { return }
        // 区域先与遮罩 bounds 求交，调用方算宽了也不溢出遮罩外。
        let cleaned = newRegions.compactMap { region -> Region? in
            var clipped = region
            if bounds.width > 1, bounds.height > 1 {
                clipped.rect = region.rect.intersection(bounds)
            }
            return clipped.rect.width > 1 && clipped.rect.height > 1 ? clipped : nil
        }
        guard cleaned != regions else { return }
        regions = cleaned
        while regionViews.count < cleaned.count {
            let region = RegionView()
            region.applyAppearance(dark: traitCollection.userInterfaceStyle == .dark)
            addSubview(region)
            regionViews.append(region)
        }
        for (index, region) in regionViews.enumerated() {
            if index < cleaned.count {
                region.kind = cleaned[index].kind
                region.fractions = cleaned[index].fractions
                region.titleFirstRow = cleaned[index].titleFirstRow
                region.seed = cleaned[index].seed
                region.layer.cornerRadius = cleaned[index].cornerRadius
                region.frame = cleaned[index].rect
                region.isHidden = false
                region.setNeedsLayout()
            } else {
                region.isHidden = true
            }
        }
        refreshDrift()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        // 深浅切换／减透明度变化：圆点图与纱色不随 trait 自动跟随，手动刷。
        let dark = traitCollection.userInterfaceStyle == .dark
        for region in regionViews {
            region.applyAppearance(dark: dark)
        }
    }

    // MARK: - 加／去遮罩动效

    /// 上一帧锁态与篇 id：只有同一篇在屏上真切换锁态才动画；
    /// 首配、复用换篇、滚动进屏都直接定终值，不逐格播动画。
    private var lockedState: Bool?
    private var lockedEntryId: String?
    private var blurAnimator: UIViewPropertyAnimator?
    /// 动画代次：复用／反向切换／消散时递增，旧动画完成回调凭代次作废，
    /// 防把新篇的遮罩误藏或误推导航。
    private var blurGeneration = 0
    private var dissolving = false
    /// 仅自然结束返回 true。换篇和复用只撤销本轮意图。
    private var dissolveCompletion: ((Bool) -> Void)?
    private(set) var bindingGeneration = 0
    private var revision: Int?

    private func cancelDissolve() {
        let callback = dissolveCompletion
        dissolveCompletion = nil
        dissolving = false
        clearDissolveMask()
        callback?(false)
    }

    func matches(_ entry: Entry) -> Bool {
        lockedState == true && lockedEntryId == entry.id && revision == entry.faceLockedAt
    }

    var visibleRow: (table: UITableView, path: IndexPath)? {
        guard window != nil else { return nil }
        var ancestor: UIView? = self
        var cell: UITableViewCell?
        var row: (UITableView, IndexPath)?
        while let view = ancestor {
            guard !view.isHidden, view.alpha > 0.01 else { return nil }
            if let current = view as? UITableViewCell, cell == nil { cell = current }
            if let table = view as? UITableView, let cell, row == nil {
                guard let path = table.indexPath(for: cell),
                      table.indexPathsForVisibleRows?.contains(path) == true else { return nil }
                row = (table, path)
            }
            ancestor = view.superview
        }
        return row
    }

    func abortReveal() {
        guard dissolving else { return }
        blurGeneration &+= 1
        cancelDissolve()
        applyFinalLocked(true)
    }

    func finishReveal() {
        BearyDiaryLock.unregisterFoamView(self, entryId: lockedEntryId)
        blurGeneration &+= 1
        blurAnimator?.stopAnimation(true)
        blurAnimator = nil
        regions = []
        lockedState = false
        applyFinalLocked(false)
    }

    func setLocked(_ locked: Bool, entryId: String?, revision: Int?) {
        let sameEntry = lockedEntryId != nil && lockedEntryId == entryId
        if sameEntry, lockedState == locked, self.revision == revision { return }
        if !sameEntry || self.revision != revision || lockedState != locked {
            bindingGeneration &+= 1
            BearyDiaryLock.cancelPendingOpen(from: self)
        }
        self.revision = revision
        let changed = lockedState != nil && lockedState != locked
        if !sameEntry || !locked {
            regions = []
            BearyDiaryLock.unregisterFoamView(self, entryId: lockedEntryId)
        }
        lockedState = locked
        lockedEntryId = entryId
        if locked {
            BearyDiaryLock.registerFoamView(self, entryId: entryId)
        }
        blurGeneration += 1
        let generation = blurGeneration
        blurAnimator?.stopAnimation(true)
        blurAnimator = nil
        cancelDissolve()
        guard changed, sameEntry, window != nil,
              !UIAccessibility.isReduceMotionEnabled else {
            applyFinalLocked(locked)
            refreshDrift()
            return
        }
        isHidden = false
        alpha = locked ? 0 : 1
        let animator = UIViewPropertyAnimator(duration: BearyMotion.normal, curve: .easeOut) { [weak self] in
            self?.alpha = locked ? 1 : 0
        }
        animator.addCompletion { [weak self] position in
            guard let self, self.blurGeneration == generation, position == .end else { return }
            self.blurAnimator = nil
            self.applyFinalLocked(locked)
        }
        blurAnimator = animator
        animator.startAnimation()
        refreshDrift()
    }

    /// 保持占位直到提交。复用／换篇取消时不能执行成功动作。
    func playDissolve(completion: @escaping (Bool) -> Void) {
        let visibleRegions = regionViews.filter { !$0.isHidden }
        guard !dissolving else { completion(false); return }
        guard !visibleRegions.isEmpty, window != nil, !UIAccessibility.isReduceMotionEnabled else {
            completion(true)
            return
        }
        dissolveCompletion = completion
        dissolving = true
        // 微动不提前停：冻结会让圆点定格，消散照常分带淡掉，
        // 播完 applyFinalLocked 藏起时一并停。
        blurGeneration += 1
        let generation = blurGeneration
        blurAnimator?.stopAnimation(true)
        blurAnimator = nil
        isHidden = false
        alpha = 1
        let bandHeight: CGFloat = 24
        let totalDuration: TimeInterval = 0.75
        // 全卡统一时间轴：按区域在卡内的纵向位置算每带延迟，
        // 文字带先散、图片带后散，一行一行往下扫。
        let cardTop = visibleRegions.map { $0.frame.minY }.min() ?? 0
        let cardBottom = visibleRegions.map { $0.frame.maxY }.max() ?? 1
        let span = max(1, cardBottom - cardTop)
        var maxEnd: TimeInterval = 0
        CATransaction.begin()
        for region in visibleRegions {
            let mask = CALayer()
            mask.frame = region.bounds
            let bandCount = max(1, Int(ceil(region.bounds.height / bandHeight)))
            for band in 0..<bandCount {
                let bandLayer = CALayer()
                let y = CGFloat(band) * bandHeight
                bandLayer.frame = CGRect(x: 0, y: y, width: region.bounds.width,
                                         height: min(bandHeight, region.bounds.height - y))
                bandLayer.backgroundColor = UIColor.white.cgColor
                mask.addSublayer(bandLayer)
                let bandTopInCard = region.frame.minY + y - cardTop
                let delay = totalDuration * 0.62 * Double(bandTopInCard / span)
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 1
                fade.toValue = 0
                fade.duration = totalDuration * 0.38
                fade.beginTime = CACurrentMediaTime() + delay
                fade.fillMode = .both
                fade.isRemovedOnCompletion = false
                fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                bandLayer.add(fade, forKey: "dissolve")
                maxEnd = max(maxEnd, delay + fade.duration)
            }
            region.layer.mask = mask
        }
        CATransaction.commit()
        DispatchQueue.main.asyncAfter(deadline: .now() + maxEnd) { [weak self] in
            guard let self else { completion(false); return }
            guard self.blurGeneration == generation else { return }
            self.dissolving = false
            self.clearDissolveMask()
            let callback = self.dissolveCompletion
            self.dissolveCompletion = nil
            callback?(true)
        }
    }

    private func clearDissolveMask() {
        for region in regionViews {
            region.layer.mask = nil
        }
    }

    /// 复用复位：停动画、清 mask 与锁态记忆、注销注册表、遮罩藏起，
    /// 下一篇首配直接定终值、不串动画不串篇。
    func resetForReuse() {
        BearyDiaryLock.cancelPendingOpen(from: self)
        bindingGeneration &+= 1
        revision = nil
        for region in regionViews {
            region.stopDrift()
        }
        blurGeneration += 1
        blurAnimator?.stopAnimation(true)
        blurAnimator = nil
        cancelDissolve()
        BearyDiaryLock.unregisterFoamView(self, entryId: lockedEntryId)
        lockedState = nil
        lockedEntryId = nil
        regions = []
        UIView.performWithoutAnimation {
            alpha = 1
            isHidden = true
        }
    }

    private func applyFinalLocked(_ locked: Bool) {
        UIView.performWithoutAnimation {
            alpha = 1
            isHidden = !locked
        }
        refreshDrift()
    }
}

// The row can grow from a masked strip to a grid. Preserve its position in
// the viewport, not UIKit's estimated absolute offset. Never fight a gesture.
enum BearyLockRowUpdate {
    private(set) static var isReconfiguring = false

    static func reconfigure(_ table: UITableView, paths: [IndexPath], preferred: IndexPath? = nil) {
        guard !paths.isEmpty, paths.allSatisfy({
            $0.section < table.numberOfSections && $0.row < table.numberOfRows(inSection: $0.section)
        }) else { return }
        let visible = Set(table.indexPathsForVisibleRows ?? [])
        let changed = paths.filter { visible.contains($0) }
        let path = preferred.flatMap { changed.contains($0) ? $0 : nil } ?? changed.min() ?? visible.min()
        preservingPosition(table, at: path) {
            table.reconfigureRows(at: paths)
        }
    }

    // An asynchronously resolved quote can resize the revealed row a second time.
    static func remeasure(_ table: UITableView, cell: UITableViewCell) {
        guard !isReconfiguring, !table.hasUncommittedUpdates,
              let path = table.indexPath(for: cell) else { return }
        preservingPosition(table, at: path) {
            table.beginUpdates()
            table.endUpdates()
        }
    }

    private static func preservingPosition(_ table: UITableView, at path: IndexPath?, changes: () -> Void) {
        let cell = path.flatMap { table.cellForRow(at: $0) }
        let offset = cell.map { $0.frame.minY - table.contentOffset.y }
        UIView.performWithoutAnimation {
            let previous = isReconfiguring
            isReconfiguring = true
            defer { isReconfiguring = previous }
            changes()
            table.layoutIfNeeded()
            guard let path, let offset, path.section < table.numberOfSections,
                  path.row < table.numberOfRows(inSection: path.section),
                  !table.isTracking, !table.isDragging, !table.isDecelerating else { return }
            // These synchronous changes preserve row order. A growing pinned
            // copy can push the tapped occurrence outside the reusable cells.
            let rowTop = table.rectForRow(at: path).minY
            let target = BearyScrollAnchor.clampedOffsetY(in: table, rowTop: rowTop,
                viewportOffset: offset, contentInset: table.adjustedContentInset)
            if abs(target - table.contentOffset.y) > 0.5 {
                table.setContentOffset(CGPoint(x: table.contentOffset.x, y: target), animated: false)
            }
        }
    }
}
