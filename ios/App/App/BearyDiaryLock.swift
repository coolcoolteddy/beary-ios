import UIKit

// ===== 日记上锁（2026-12-11 Li 定）=====
// 与暗格不同：上锁的日记依旧留在时间线（标题／正文／图片／位置标签分区域盖
// 圆点遮罩＋时间行小锁，时间／菜单／操作行清晰），
// 点开、编辑、删除、看快照、引用都要先过 Face ID；置顶、收藏不露内容，不用验。
// 验证复用应用锁同款 LAContext（BearyAppLockSettings.evaluate，生物识别或
// 设备密码均可，取消／失败返回 false、无跳过）；首次点卡只揭示，再点才打开；揭示失效后重新验。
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
            let snapshotAllowed = BearySyncConflictSnapshotStore.allowsDiarySnapshot(stored, server)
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
        let credential: String?
        let ownerGeneration: UInt64
        let auth: Int
        let session: Int
        let clear: Int
        let purge: Int
        let background: Int
    }
    private static let revealLock = NSRecursiveLock()
    private static var backgroundGeneration = 0
    private static var revealedEntryIds: Set<RevealKey> = []
    // Identity only, never a grant. Every reveal of the same key has a new lifetime.
    private static var revealInstances: [RevealKey: UUID] = [:]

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

        // Receipt retention never authorizes a mutation or reveal. Only
        // ordinary comment retry metadata may use the owner/clear predicate
        // across background; all existing writers still use active.
        var retainsLocalCommentReceipt: Bool {
            let manager = SessionManager.shared
            let matches = accountId == SessionManager.localAccountId
                ? manager.isConfirmedLocalGuest : accountId > 0 && manager.currentUser?.id == accountId
            return matches && manager.currentSessionGeneration == session && manager.currentAuthEpoch == auth
                && manager.currentSessionToken().map({ BearyCrypto.sha256Hex($0) }) == credential
                && BearyEntrySync.shared.purgeGeneration(forAccountId: accountId) == purge
                && BearyCloudKitCheckpointStore.currentClearEpoch == cloud
                && BearyLocalClearDurableState.acceptsLocalMutation(clear)
                && BearyPeoplePublicationFence.shared.rowOwnerGeneration == ownerGeneration
        }

        var active: Bool {
            retainsLocalCommentReceipt && revealLock.withLock { backgroundGeneration == background }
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
        guard Thread.isMainThread, let id = entry.id, !id.isEmpty else { return nil }
        let manager = SessionManager.shared
        let ownerGeneration = BearyPeoplePublicationFence.shared.rowOwnerGeneration
        let auth = manager.currentAuthEpoch
        let session = manager.currentSessionGeneration
        // DraftStore is a single physical local bucket, NOT the current identity.
        // A logged-in account has a positive UID even though the bucket is -1.
        // Like MutationIdentity, keep offline local profiles usable and never
        // let a replacement cookie borrow the previous profile's authority.
        let account: Int
        if let uid = manager.currentUser?.id, uid > 0 {
            account = uid
        } else if manager.isConfirmedLocalGuest {
            account = SessionManager.localAccountId
        } else {
            return nil
        }
        let token = manager.currentSessionToken()
        guard token == nil || manager.handoffLocalOwner() == account,
              manager.currentSessionToken() == token,
              manager.currentAuthEpoch == auth, manager.currentSessionGeneration == session,
              BearyPeoplePublicationFence.shared.rowOwnerGeneration == ownerGeneration,
              BearyDraftStore.currentAccountId == SessionManager.localAccountId else { return nil }
        let credential = token.map { BearyCrypto.sha256Hex($0) }
        return revealLock.withLock {
            RevealKey(entryId: id, lockRevision: entry.faceLockedAt, accountId: account,
                credential: credential, ownerGeneration: ownerGeneration,
                auth: auth, session: session,
                clear: BearyCloudKitCheckpointStore.currentClearEpoch,
                purge: BearyEntrySync.shared.purgeGeneration(forAccountId: account),
                background: backgroundGeneration)
        }
    }

    // A controller can receive a new corpus. Old cells must never borrow
    // its identity. Only replace this object when accepting a new source.
    final class LockMenu {
        private let owner = BearyBookmarkStore.currentOwner()
        private let clear = BearyLocalClearDurableState.captureLocalMutation()
        private weak var pending: UnlockRequest?

        deinit { pending?.invalidate() }

        func leave() {
            pending?.invalidate()
            pending = nil
        }

        // Main-thread models can change while the disk queue is waiting.
        // No UI access from the worker, and no reads unless a menu is live.
        func revalidate(_ contains: (Entry) -> Bool) {
            if let pending, !contains(pending.original) { leave() }
        }

        func bound(to original: BearyBookmarkProjection.Owner) -> LockMenu {
            guard original == BearyBookmarkStore.currentOwner(),
                  owner != original || !BearyLocalClearDurableState.acceptsLocalMutation(clear)
            else { return self }
            leave()
            return LockMenu()
        }

        static func currentCard(_ cell: UITableViewCell, in table: UITableView, at path: IndexPath) -> Bool {
            cell.window != nil && !table.hasUncommittedUpdates &&
                table.indexPath(for: cell) == path && table.cellForRow(at: path) === cell
        }

        static func refreshAfterRejectedTap(in table: UITableView) {
            // Never replay the tap or use its now-stale index path.
            guard table.window != nil, !table.hasUncommittedUpdates else { return }
            table.reloadData()
        }

        func handler(for original: Entry, isCurrent: @escaping (Entry) -> Bool,
                     completion: @escaping (Entry?) -> Void) -> (Entry) -> Void {
            leave()
            let request = original.isFaceLocked ? UnlockRequest(original) : nil
            pending = request
            return { [weak self] entry in
                guard let self, self.owner == BearyBookmarkStore.currentOwner(),
                      BearyLocalClearDurableState.acceptsLocalMutation(self.clear),
                      BearyEntrySyncStore.sameDisplayedRow(entry, original), isCurrent(original)
                else { return }
                if original.isFaceLocked {
                    guard let request, self.pending === request, self.clear == request.owner.clear
                    else { completion(nil); return }
                    request.submit(isCurrent: isCurrent, completion: completion)
                } else {
                    // Locking may still seed a remote-only entry, exactly as before.
                    requestAccessToChange(entry: original) { [weak self] granted in
                        guard let self, granted, self.owner == BearyBookmarkStore.currentOwner(),
                              BearyLocalClearDurableState.acceptsLocalMutation(self.clear),
                              isCurrent(original) else { return }
                        completion(lock(entry: original))
                    }
                }
            }
        }
    }

    // Permanent unlock always requires its own explicit verification. An
    // existing reveal is a lifetime constraint only, never a substitute.
    private final class UnlockRequest {
        let original: Entry
        let owner: MutationIdentity
        private let source: BearyEntrySyncStore.RowSnapshot
        private let key: RevealKey
        private let instance: UUID?
        private var live = true
        private var submitted = false

        init?(_ entry: Entry) {
            guard Thread.isMainThread, entry.isFaceLocked, !entry.isPlaceholder,
                  let owner = MutationIdentity(), let key = revealKey(entry: entry),
                  owner.accountId == key.accountId, let source = BearyEntrySyncStore.RowSnapshot.capture()
            else { return nil }
            self.original = entry
            self.owner = owner
            self.key = key
            self.source = source
            instance = revealLock.withLock { revealInstances[key] }
        }

        func invalidate() {
            revealLock.withLock {
                guard live else { return }
                BearyPeoplePublicationFence.shared.retirePreparedRow()
                live = false
            }
        }

        private var active: Bool {
            owner.active && revealLock.withLock { live && revealInstances[key] == instance }
        }

        func submit(isCurrent: @escaping (Entry) -> Bool, completion: @escaping (Entry?) -> Void) {
            guard Thread.isMainThread, !submitted else { return }
            submitted = true
            guard active, source.current(), revealKey(entry: original) == key else { completion(nil); return }
            BearyAppLockSettings.evaluateOutcome(
                reason: NSLocalizedString("diary.lock.change_reason", comment: "")) { [self] outcome in
                guard active, isCurrent(original), revealKey(entry: original) == key else { return }
                if outcome == .failed { BearyAppLockSettings.showVerificationFailedToast() }
                guard outcome == .granted else { return }
                guard source.current() else { completion(nil); return }
                install(isCurrent: isCurrent, completion: completion)
            }
        }

        private func install(isCurrent: @escaping (Entry) -> Bool, completion: @escaping (Entry?) -> Void) {
            BearyEntrySync.shared.runDiaryDiskWriteResult(accountId: owner.accountId,
                work: { [self] () -> BearyEntrySyncStore.RowReceipt? in
                    BearyLocalClearDurableState.withLocalMutation(owner.clear) {
                        BearyEntrySyncStore.commitUnlock(accountId: owner.accountId, original: original,
                            source: source, authorized: { self.active })
                    } ?? nil
                }, completion: { [self] result in
                    DispatchQueue.main.async {
                        guard self.active, isCurrent(self.original),
                              revealKey(entry: self.original) == self.key else { return }
                        guard let receipt = result ?? nil, self.source.current(at: receipt.publication)
                        else { completion(nil); return }
                        finishLockChange(id: self.key.entryId, accountId: self.owner.accountId, owner: self.owner)
                        // Clearing the reveal consumes our old instance. Refreshes
                        // can re-enter UI code, so recheck before delivery.
                        guard self.owner.active, revealLock.withLock({ self.live && revealInstances[self.key] == nil }),
                              isCurrent(self.original), self.source.current(at: receipt.publication) else { return }
                        completion(receipt.entry)
                    }
                })
        }
    }

    // Main-thread capture. No biometric request, refresh or archive grant here.
    // A late callback may only ask about the exact original reveal.
    final class CommentAccess {
        let original: Entry
        let owner: MutationIdentity
        let source: BearyEntrySyncStore.RowSnapshot
        private let key: RevealKey?
        private let instance: UUID?
        private var live = true

        init?(_ entry: Entry) {
            guard Thread.isMainThread, !entry.isPlaceholder, let id = entry.id, !id.isEmpty,
                  let owner = MutationIdentity(), let source = BearyEntrySyncStore.RowSnapshot.capture()
            else { return nil }
            original = entry
            self.owner = owner
            self.source = source
            if entry.isFaceLocked {
                guard let captured = revealKey(entry: entry), captured.accountId == owner.accountId,
                      let serial = revealLock.withLock({ revealInstances[captured] }) else { return nil }
                key = captured
                instance = serial
            } else {
                key = nil
                instance = nil
            }
            guard current else { return nil }
        }

        func cancel() {
            revealLock.withLock { live = false }
        }

        var current: Bool {
            guard source.admitsCommentCallback({ owner.active }) else { return false }
            return revealLock.withLock {
                guard live else { return false }
                guard let key else { return !original.isFaceLocked }
                return revealedEntryIds.contains(key) && revealInstances[key] == instance
            }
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
              revealLock.withLock({ revealedEntryIds.contains(where: { $0.entryId == id }) }),
              let key = revealKey(entry: entry) else { return false }
        return revealLock.withLock { revealedEntryIds.contains(key) }
    }

    private static func markRevealed(key: RevealKey) {
        revealLock.withLock {
            BearyPeoplePublicationFence.shared.retirePreparedRow()
            revealedEntryIds.insert(key)
            revealInstances[key] = UUID()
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
                revealLock.withLock { revealInstances[key] }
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
                      let issued = revealLock.withLock({ revealInstances[key] }),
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
                return revealedEntryIds.contains(reveal) && revealInstances[reveal] == issuance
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
            revealInstances.removeAll()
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
        // Capture the gesture now: withTappedFoam is scoped to the synchronous tap.
        // A deep link may find a visible copy too, but has no second tap target.
        let revealOnly = sourceView != nil || tappedFoam != nil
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
        // Synthetic feedback is fire-and-forget: authentication starts in
        // this same turn. It cannot authorize, delay or reveal anything.
        (sourceView ?? tappedFoam)?.acknowledgeSealedTouch()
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
                // The first tap ends on the revealed card, including sealed media.
                // Only a fresh tap may take the already-revealed fast path above.
                guard !revealOnly else { return }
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

    /// 上锁前验锁。取消上锁由 UnlockRequest 独立验锁（应用锁开关同款：防别人在已解锁
    /// 的手机上改状态），通过调 completion(true)，取消／失败调 completion(false)。
    private static func requestAccessToChange(entry: Entry, completion: @escaping (Bool) -> Void) {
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

    /// 仅上锁：日文件就地改 faceLocked／faceLockedAt，并把 updatedAt bump 到
    /// 同一毫秒——CloudKit pushThenPull 只认 updatedAt 变大才推，锁态靠它出境。
    /// MCP 止血：上锁强制先落本地——篇只在服务端库、本地无副本时
    /// 先把显示版落成本地副本（localOrigin＋基线）再上锁，不再因
    /// 本地没有这篇而上锁失败；取消上锁不落副本（无副本即无锁）。
    /// 成功返回改后的 Entry，失败（无 id／落本地失败／写盘失败）
    /// 返回 nil，调用方不改界面、只 toast。
    private static func lock(entry: Entry) -> Entry? {
        guard !entry.isFaceLocked, let id = entry.id, !id.isEmpty,
              let createdAt = entry.createdAt,
              let dayKey = BearyBeijingDay.dayKey(ofMs: createdAt, tzName: entry.tzName) else { return nil }
        let accountId = currentAccountId
        guard BearyEntrySyncStore.seedLocalCopyIfAbsent(accountId: accountId, entry: entry)
        else { return nil }
        guard var dayEntries = BearyEntrySyncStore.loadDay(accountId: accountId, dayKey: dayKey),
              let index = dayEntries.firstIndex(where: { $0.id == id }) else { return nil }
        let now = Date.nowMs
        dayEntries[index].faceLocked = 1
        dayEntries[index].faceLockedAt = now
        dayEntries[index].updatedAt = now
        guard BearyEntrySyncStore.saveDay(accountId: accountId, dayKey: dayKey, entries: dayEntries) else { return nil }
        finishLockChange(id: id, accountId: accountId)
        return dayEntries[index]
    }

    private static func finishLockChange(id: String, accountId: Int, owner: MutationIdentity? = nil) {
        // 锁态变更即清揭示态：刚上锁的篇不得凭旧揭示继续露，取消上锁同理清账。
        revealLock.withLock {
            BearyPeoplePublicationFence.shared.retirePreparedRow()
            revealInstances = revealInstances.filter { $0.key.entryId != id || $0.key.accountId != accountId }
            revealedEntryIds = Set(revealedEntryIds.filter { $0.entryId != id || $0.accountId != accountId })
        }
        if pendingOpen?.key.entryId == id { cancelPendingOpen() }
        // 开关变更即时重算小组件快照：刚上锁的今天篇摘要不得残留在
        // 主屏／锁屏等下次回前台才撤。同步踢一轮让锁态尽快传播。
        BearyWidgetSnapshotWriter.refresh()
        // 隐私 a：锁态变更即重排本地通知——刚上锁的往年篇不得再触发
        // 那年今日通知（排程后状态变化靠此处撤除，投递前无法重验）。
        BearyLocalNotifications.shared.refreshAll(force: true)
        DispatchQueue.main.async {
            guard owner?.active != false else { return }
            BearyEntrySync.shared.kickForCurrentUser(force: true)
        }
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

    // MARK: - 固定三行墨粒占位（只区分有图或无图）

    /// 上锁未揭示判定（卡片各入口共用，免各写一份）。
    static func isLockedUnrevealed(entry: Entry) -> Bool {
        entry.isFaceLocked && !isRevealed(entry: entry)
    }

    // Model only the masked rows. Never lay out the actual attributed text
    // or consult original image dimensions for a locked height estimate.
    static func maskedHeight(for entry: Entry, contentWidth: CGFloat) -> CGFloat {
        let body = entry.hasSealedMediaSlot
            ? BearySealArtwork.mediaFrame(width: contentWidth).maxY : BearySealArtwork.textHeight
        return body + 64
    }
}

final class BearyDiaryLockBlurView: UIView {
    private let slot = BearySealSlot()
    private var lockedState: Bool?
    private var lockedEntryId: String?
    private var revision: Int?
    private var session: Int?
    private var auth: Int?
    private(set) var bindingGeneration = 0
    // The viewer may keep its binding across a repaint. A menu must
    // distinguish even two configurations with the same lock revision.
    private(set) var menuGeneration = 0
    private var pressedMenuGeneration: Int?

    // A reconfiguration can replace the callback between touchDown and
    // touchUpInside. Keep the physical press independent of that callback.
    func trackMenuPress(on button: UIButton) {
        button.addTarget(self, action: #selector(beginMenuPress), for: .touchDown)
        button.addTarget(self, action: #selector(cancelMenuPress), for: [.touchCancel, .touchUpOutside])
    }

    @objc private func beginMenuPress() { pressedMenuGeneration = menuGeneration }
    @objc private func cancelMenuPress() { pressedMenuGeneration = nil }

    func consumeMenuPress() -> Bool {
        defer { pressedMenuGeneration = nil }
        // VoiceOver can activate the current button without a touchDown.
        guard let pressedMenuGeneration else { return true }
        return pressedMenuGeneration == menuGeneration
    }

    private var dissolveCompletion: ((Bool) -> Void)?
    private var generation = 0
    private var committing = false
    private var reduced = false
    private weak var activePan: UIPanGestureRecognizer?
    var onMedia: (() -> Void)?
    private let mediaTarget = UIControl()

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        slot.translatesAutoresizingMaskIntoConstraints = false
        addSubview(slot)
        mediaTarget.isAccessibilityElement = false
        mediaTarget.addTarget(self, action: #selector(mediaTapped), for: .touchUpInside)
        addSubview(mediaTarget)
        NSLayoutConstraint.activate([
            slot.topAnchor.constraint(equalTo: topAnchor), slot.bottomAnchor.constraint(equalTo: bottomAnchor),
            slot.leadingAnchor.constraint(equalTo: leadingAnchor), slot.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(interrupt),
            name: UIApplication.didEnterBackgroundNotification, object: nil)
    }

    required init?(coder: NSCoder) { nil }

    func isSealed(_ entry: Entry) -> Bool {
        lockedState == true && lockedEntryId == entry.id && revision == entry.faceLockedAt
    }

    func matches(_ entry: Entry) -> Bool {
        isSealed(entry) && session == SessionManager.shared.currentSessionGeneration
            && auth == SessionManager.shared.currentAuthEpoch
    }

    fileprivate var enclosingTable: UITableView? {
        var parent = superview
        while let view = parent {
            if let table = view as? UITableView { return table }
            parent = view.superview
        }
        return nil
    }

    private func stopWatchingScroll() {
        activePan?.removeTarget(self, action: #selector(scrollStarted(_:)))
        activePan = nil
    }

    @objc private func scrollStarted(_ pan: UIPanGestureRecognizer) {
        if pan.state == .began {
            BearyDiaryLock.cancelPendingOpen(from: self)
            cancelDissolve()
        }
    }

    private var visible: Bool {
        guard let window, !window.isHidden, !isHidden, !bounds.isEmpty,
              convert(bounds, to: window).intersects(window.bounds) else { return false }
        var parent = superview
        while let view = parent {
            if view.isHidden || view.alpha < 0.01 { return false }
            if let table = view as? UITableView {
                return !table.isDragging && !table.isDecelerating && !table.isTracking
                    && convert(bounds, to: table).intersects(table.bounds)
            }
            parent = view.superview
        }
        return false
    }

    fileprivate func updateSealedMotion(allowed: Bool) {
        if allowed, lockedState == true, !committing, dissolveCompletion == nil,
           visible, visibleRow != nil, window?.windowScene?.activationState == .foregroundActive {
            slot.artwork.setBreathing(true)
        } else {
            slot.artwork.stopAmbient()
        }
    }

    fileprivate func acknowledgeSealedTouch() {
        guard lockedState == true, visible, visibleRow != nil else { return }
        slot.artwork.acknowledgeTouch(allowed: BearyMotion.allowsPersistentAnimation)
    }

    func playDissolve(completion: @escaping (Bool) -> Void) {
        guard lockedState == true, visible, dissolveCompletion == nil else { completion(false); return }
        activePan = enclosingTable?.panGestureRecognizer
        activePan?.addTarget(self, action: #selector(scrollStarted(_:)))
        dissolveCompletion = completion
        generation &+= 1
        let token = generation
        reduced = UIAccessibility.isReduceMotionEnabled
        slot.artwork.beginDissolve(reduced: reduced)
        DispatchQueue.main.asyncAfter(deadline: .now() + BearySealArtwork.lead) { [weak self] in
            guard let self else { completion(false); return }
            guard self.generation == token else { return }
            let callback = self.dissolveCompletion
            self.dissolveCompletion = nil
            self.slot.artwork.reset()
            self.stopWatchingScroll()
            let finished = self.visible && self.lockedState == true
            self.committing = finished
            callback?(finished)
        }
    }

    private func cancelDissolve() {
        stopWatchingScroll()
        generation &+= 1
        let callback = dissolveCompletion
        dissolveCompletion = nil
        slot.finish()
        callback?(false)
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
        committing = false
        cancelDissolve()
    }

    // #4533 commits all visible occurrences before reconfiguring their tables.
    // Only the tapped occurrence ran the lead and may animate the tail.
    func finishReveal() {
        BearyDiaryLock.unregisterFoamView(self, entryId: lockedEntryId)
        lockedState = false
        BearySealedMotion.shared.remove(self)
    }

    func bind(_ entry: Entry, sealedMedia: Bool = false, host: UIView? = nil, fading targets: [UIView] = []) {
        menuGeneration &+= 1
        let locked = BearyDiaryLock.isLockedUnrevealed(entry: entry)
        let entryId = entry.id
        let revision = entry.faceLockedAt
        let sameEntry = lockedEntryId != nil && lockedEntryId == entryId
        let session = entry.isFaceLocked ? SessionManager.shared.currentSessionGeneration : nil
        let auth = entry.isFaceLocked ? SessionManager.shared.currentAuthEpoch : nil
        let contextChanged = self.session != session || self.auth != auth
        self.session = session
        self.auth = auth
        if !sameEntry || self.revision != revision || lockedState != locked || contextChanged {
            bindingGeneration &+= 1
            BearyDiaryLock.cancelPendingOpen(from: self)
            committing = false
        }
        if !entry.isFaceLocked, isHidden, sameEntry, self.revision == revision, lockedState == false { return }
        let sameLock = !contextChanged && sameEntry && self.revision == revision && lockedState == true && locked
        if !sameLock || (locked && slot.artwork.hasMedia != sealedMedia) {
            cancelDissolve()
            BearyDiaryLock.unregisterFoamView(self, entryId: lockedEntryId)
        }
        lockedEntryId = entryId
        self.revision = revision
        lockedState = locked
        guard locked else {
            BearySealedMotion.shared.remove(self)
            let animate = committing && visible && BearyDiaryLock.isRevealed(entry: entry)
            committing = false
            onMedia = nil
            if animate, let host {
                activePan = enclosingTable?.panGestureRecognizer
                activePan?.addTarget(self, action: #selector(scrollStarted(_:)))
                slot.reveal(in: host, frame: convert(bounds, to: host), fading: targets,
                            reduced: reduced || UIAccessibility.isReduceMotionEnabled) { [weak self] in
                    self?.stopWatchingScroll()
                }
            }
            isHidden = true
            return
        }
        isHidden = false
        BearyDiaryLock.registerFoamView(self, entryId: entryId)
        let media = sealedMedia
        mediaTarget.isHidden = !media
        if !sameLock || slot.artwork.hasMedia != media { slot.seal(hasMedia: media) }
        if window != nil { BearySealedMotion.shared.add(self) }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        mediaTarget.frame = BearySealArtwork.mediaFrame(width: bounds.width)
    }

    @objc private func mediaTapped() {
        guard !BearyBatchSelectController.isAnyActive, slot.artwork.hasMedia else { return }
        onMedia?()
    }

    @objc private func interrupt() {
        committing = false
        cancelDissolve()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            BearySealedMotion.shared.remove(self)
            bindingGeneration &+= 1
            BearyDiaryLock.cancelPendingOpen(from: self)
            committing = false
            cancelDissolve()
        } else if lockedState == true {
            BearySealedMotion.shared.add(self)
        }
    }

    func resetForReuse() {
        BearySealedMotion.shared.remove(self)
        menuGeneration &+= 1
        BearyDiaryLock.cancelPendingOpen(from: self)
        committing = false
        bindingGeneration &+= 1
        cancelDissolve()
        slot.clear()
        BearyDiaryLock.unregisterFoamView(self, entryId: lockedEntryId)
        onMedia = nil
        lockedState = nil
        lockedEntryId = nil
        revision = nil
        session = nil
        auth = nil
        isHidden = true
    }
}

// One main-run-loop visibility sampler for the entire app, never one ticker
// per row. The GPU owns the 14-second breath. A real scroll stops it on the
// first callback; only after the table is still may the sampler resume it.
// Weak references contain views alone, never diary content or identities.
final class BearySealedMotion: NSObject {
    static let shared = BearySealedMotion()
    private let views = NSHashTable<BearyDiaryLockBlurView>.weakObjects()
    private final class ScrollStamp: NSObject { var time: CFTimeInterval = 0 }
    private let lastScroll = NSMapTable<UITableView, ScrollStamp>(keyOptions: .weakMemory, valueOptions: .strongMemory)
    private var inactive = false
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    private let settle: CFTimeInterval = 0.5

    private override init() {
        super.init()
        let notifications = NotificationCenter.default
        for name in BearyMotion.persistentAnimationGateNotifications
            + [UIApplication.didBecomeActiveNotification, UIApplication.willResignActiveNotification,
               UIApplication.didEnterBackgroundNotification] {
            observers.append(notifications.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                self?.gateChanged(note)
            })
        }
    }

    private var allowed: Bool {
        !inactive && UIApplication.shared.applicationState == .active && BearyMotion.allowsPersistentAnimation
    }

    func add(_ view: BearyDiaryLockBlurView) {
        views.add(view)
        update(view)
        schedule()
    }

    func remove(_ view: BearyDiaryLockBlurView) {
        views.remove(view)
        view.updateSealedMotion(allowed: false)
        if views.allObjects.isEmpty { stopTimer() }
    }

    func scrolled(_ table: UITableView) {
        guard timer != nil else { return }
        let now = CACurrentMediaTime()
        let stamp = lastScroll.object(forKey: table) ?? ScrollStamp()
        let previous = stamp.time
        stamp.time = now
        if previous == 0 { lastScroll.setObject(stamp, forKey: table) }
        // Do not walk cells at frame rate: pause once per scrolling interval.
        guard previous == 0 || now - previous >= settle else { return }
        for view in views.allObjects where view.enclosingTable === table {
            view.updateSealedMotion(allowed: false)
        }
    }

    private func update(_ view: BearyDiaryLockBlurView) {
        guard allowed, let table = view.enclosingTable,
              !table.isTracking, !table.isDragging, !table.isDecelerating,
              lastScroll.object(forKey: table).map({ CACurrentMediaTime() - $0.time >= settle }) ?? true
        else { view.updateSealedMotion(allowed: false); return }
        view.updateSealedMotion(allowed: true)
    }

    private func schedule() {
        guard allowed, timer == nil, !views.allObjects.isEmpty else { return }
        let tick = Timer(timeInterval: settle, repeats: true) { [weak self] _ in
            self?.sample()
        }
        tick.tolerance = 0.1
        timer = tick
        RunLoop.main.add(tick, forMode: .common)
    }

    private func sample() {
        let live = views.allObjects
        guard allowed, !live.isEmpty else { stopAll(); return }
        for view in live { update(view) }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func stopAll() {
        stopTimer()
        for view in views.allObjects { view.updateSealedMotion(allowed: false) }
    }

    private func gateChanged(_ notification: Notification) {
        // willResign can arrive before applicationState changes.
        if notification.name == UIApplication.willResignActiveNotification
            || notification.name == UIApplication.didEnterBackgroundNotification { inactive = true }
        if notification.name == UIApplication.didBecomeActiveNotification { inactive = false }
        if !allowed {
            stopAll()
        } else {
            sample()
            schedule()
        }
    }
}

extension Entry {
    var sealedViewerKeys: [String] {
        guard BearyDiaryLock.isRevealed(entry: self) else { return [] }
        return Array((images ?? []).filter {
            $0.nonBlank != nil && !BearyGIF.isInlineImageKey($0, content: content ?? "", title: title ?? "")
        }.prefix(9))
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
        let path = BearySealRows.anchor(in: table, paths: paths, preferred: preferred)
        preservingPosition(table, at: path) {
            table.reconfigureRows(at: paths)
        }
    }

    // Purge each cell synchronously. Coalesce only the subsequent height pass,
    // without retaining a cell, its data or a path across the run-loop boundary.
    private static let pendingRelocks = NSHashTable<UITableView>.weakObjects()

    static func scheduleRelockLayout(for cell: UITableViewCell) {
        var parent = cell.superview
        while let view = parent, !(view is UITableView) { parent = view.superview }
        guard let table = parent as? UITableView, table.window != nil,
              !pendingRelocks.contains(table) else { return }
        pendingRelocks.add(table)
        DispatchQueue.main.async { [weak table] in
            guard let table else { return }
            pendingRelocks.remove(table)
            guard table.window != nil, !isReconfiguring, !table.hasUncommittedUpdates,
                  let first = table.indexPathsForVisibleRows?.min() else { return }
            preservingPosition(table, at: first) {}
        }
    }

    // An asynchronously resolved quote can resize the revealed row a second time.
    static func remeasure(_ table: UITableView, cell: UITableViewCell) {
        guard !isReconfiguring, !table.hasUncommittedUpdates,
              let path = table.indexPath(for: cell) else { return }
        preservingPosition(table, at: path) {}
    }

    private static func preservingPosition(_ table: UITableView, at path: IndexPath?, changes: () -> Void) {
        let previous = isReconfiguring
        isReconfiguring = true
        defer { isReconfiguring = previous }
        BearySealRows.batch(in: table, at: path, changes: changes) { path, offset in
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
