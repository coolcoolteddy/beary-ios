import BackgroundTasks
import Foundation
import UIKit

// 发布后单条补拉与本机主档核验。

extension BearyEntrySync {

    /// 该日是否有发布后补拉待办（落盘前不把这篇当作不存在）。
    /// 账号绑定：切号后旧账号的集合不再生效，新账号由 kick 时重推。
    func hasPendingRefetch(dayKey: String) -> Bool {
        guard pendingRefetchAccountId == SessionManager.shared.currentUser?.id else { return false }
        return pendingRefetchDayKeys.contains(dayKey)
    }

    /// 退出/401 清理某账号快照时调：先令该账号排队写盘失效，再删文件
    /// （调用方 SessionManager.purgeLocalSnapshots，须在删文件前调）。
    func bumpPurgeGeneration(forAccountId accountId: Int) {
        purgeGenerationLock.lock()
        BearyPeoplePublicationFence.shared.retirePreparedRow()
        purgeGenerationByAccount[accountId, default: 0] += 1
        purgeGenerationLock.unlock()
        queue.async { [weak self] in self?.retireInvalidManualFallback() }
    }

    /// 当前清理代次（投递/回调守卫读；任意线程可调，锁保护）。
    func purgeGeneration(forAccountId accountId: Int) -> Int {
        purgeGenerationLock.lock()
        defer { purgeGenerationLock.unlock() }
        return purgeGenerationByAccount[accountId, default: 0]
    }

    /// Captured by the initiating publish/kick before queue hops. The caller and
    /// the physical device bucket have independent purge counters.
    struct RefetchOwner {
        let accountId: Int
        let session = SessionManager.shared.currentSessionGeneration
        let auth = SessionManager.shared.currentAuthEpoch
        let owner = BearyPeoplePublicationFence.shared.rowOwnerGeneration
        let mutation = BearyLocalClearDurableState.captureLocalMutation()
        let clear = BearyCloudKitCheckpointStore.currentClearEpoch
        let bucket = BearyEntrySync.shared.purgeGeneration(forAccountId: BearyEntrySyncStore.localBucketAccountId)
        let purge: Int
        let admitted: Bool
        private let davLocal: Bool
        private let davRevision = SessionManager.shared.mcpSessionRevision
        let lan = BearySyncRouter.lanEpoch
        let cloud = BearySyncRouter.iCloudEpoch

        init(accountId: Int, davLocal: Bool = false) {
            self.accountId = accountId
            self.davLocal = davLocal
            purge = BearyEntrySync.shared.purgeGeneration(forAccountId: accountId)
            admitted = (davLocal ? Self.confirmedDAVLocal(accountId, revision: davRevision) : BearySyncRouter.matchesRefetchOwner(accountId: accountId, epoch: auth))
                && !BearyLocalClearDurableState.hasUnresolved
        }

        private static func confirmedDAVLocal(_ account: Int, revision: UUID) -> Bool {
            let session = SessionManager.shared
            return account == SessionManager.localAccountId && session.isConfirmedLocalGuest &&
                session.confirmsCleanupOwner(account, revision: revision, scope: .transport)
        }
        func current() -> Bool {
            let manager = SessionManager.shared
            return admitted && (davLocal ? Self.confirmedDAVLocal(accountId, revision: davRevision) : BearySyncRouter.matchesRefetchOwner(accountId: accountId, epoch: auth))
                && manager.currentAuthEpoch == auth && manager.currentSessionGeneration == session
                && BearyPeoplePublicationFence.shared.rowOwnerGeneration == owner
                && BearyLocalClearDurableState.acceptsLocalMutation(mutation)
                && !BearyLocalClearDurableState.hasUnresolved
                && BearyCloudKitCheckpointStore.currentClearEpoch == clear
                && BearyEntrySync.shared.purgeGeneration(forAccountId: accountId) == purge
                && BearyEntrySync.shared.purgeGeneration(forAccountId: BearyEntrySyncStore.localBucketAccountId) == bucket
                && BearySyncRouter.lanEpoch == lan && BearySyncRouter.iCloudEpoch == cloud
        }

        func commit(_ source: BearyEntrySyncStore.RowSnapshot, road: RefetchRoad? = nil,
                    install: () -> Bool) -> Bool {
            BearyLocalClearDurableState.withLocalMutation(mutation) {
                BearyPeoplePublicationFence.shared.installRefetch(source: source, authorized: {
                    current() && (road?.current() ?? true)
                }) {
                    BearySyncRouter.withRefetchEpochs(lan: lan, cloud: cloud) {
                        guard let road else { return install() }
                        if let lifetime = road.transport?.lifecycle {
                            return lifetime.tryPerformIfActive { road.withSameConnection(install) } ?? false
                        }
                        return road.withSameConnection(install)
                    }
                }
            } ?? false
        }
    }

    func enqueuePendingRefetch(entryId: String, owner: RefetchOwner) {
        let now = Date.nowMs
        guard let day = BearyBeijingDay.dayKey(ofMs: now, tzName: TimeZone.current.identifier) else { return }
        queue.async { [weak self] in
            guard let self, owner.current(), let source = BearyEntrySyncStore.RowSnapshot.capture(),
                  let file = BearyEntrySyncStore.pendingFile(accountId: owner.accountId, creating: true),
                  file.enqueue(id: entryId, day: day, now: now, commit: { owner.commit(source, install: $0) }) != nil
            else {
                BearyLog.debug(tag: "BearyEntrySync", "pending refetch enqueue not verified")
                return
            }
            self.publishPendingRefetch(owner: owner)
        }
    }

    func publishPendingRefetch(owner: RefetchOwner) {
        let accountId = owner.accountId
        guard owner.current(), let items = BearyEntrySyncStore.pendingFile(accountId: accountId)?.items else { return }
        let dayKeys = Set(items.map { $0.dayKey })
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            guard owner.current() else { return }
            let oldKeys = self.pendingRefetchAccountId == accountId ? self.pendingRefetchDayKeys : []
            self.pendingRefetchAccountId = accountId
            self.pendingRefetchDayKeys = dayKeys
            for dayKey in oldKeys.symmetricDifference(dayKeys) {
                let resolved = !dayKeys.contains(dayKey)
                BearyBroadcast.post(name: .bearyPendingRefetchDidChange, object: nil, userInfo: ["dayKey": dayKey, "resolved": resolved])
            }
        }
    }

    // This receipt only resolves a local post-publish GET. A legacy pending row
    // contains no upload revision. Never overwrite a primary from this callback.
    func drainPendingRefetch(owner: RefetchOwner, force: Bool) {
        let accountId = owner.accountId
        guard refetchAttempts[accountId] == nil, owner.current(),
              let file = BearyEntrySyncStore.pendingFile(accountId: accountId) else { return }
        let batch = file.items.filter { force || $0.attempts < BearyEntrySyncStore.publishRefetchMaxAttempts }
        guard !batch.isEmpty, let source = BearyEntrySyncStore.RowSnapshot.capture(),
              let directory = BearyEntrySyncStore.accountDir(accountId: accountId),
              let rows = BearyEntrySyncStore.refetchOriginals(in: directory, ids: Set(batch.map(\.entryId))),
              let blocked = BearyTombstoneStore.strictPeopleBlockedIds(accountId: accountId),
              let trash = BearyTrashSyncStore.strictPeopleTrashIds(accountId: accountId,
                  expectedSequence: source.trash, expectedPublication: source.publication),
              source.current() else { return }
        let grouped = Dictionary(grouping: rows, by: { $0.id ?? "" })
        let work = batch.compactMap { item -> RefetchWork? in
            guard !blocked.contains(item.entryId), !trash.contains(item.entryId),
                  let originals = grouped[item.entryId], originals.count == 1,
                  let original = originals.first, !original.isPlaceholder, original.updatedAt != nil,
                  original.createdAt != nil else { return nil }
            return RefetchWork(item: item, original: original)
        }
        fetchNext(work[...], file: file, owner: owner, source: source, sequence: diaryWriteSequence)
    }

    private struct RefetchWork {
        let item: BearyEntrySyncStore.PendingPublishRefetch
        let original: Entry
    }

    private func fetchNext(_ work: ArraySlice<RefetchWork>, file: BearyEntrySyncStore.PendingFile,
                           owner: RefetchOwner, source: BearyEntrySyncStore.RowSnapshot, sequence: Int) {
        guard owner.current(), source.current(), sequence == diaryWriteSequence else { return }
        for index in work.indices {
            let first = work[index]
            let road: RefetchRoad = refetchRoad(id: first.item.entryId, accountId: owner.accountId)
            guard RefetchRoad.permitsPending(first.original, kind: road.transport?.transportKind ?? .local),
                  road.current() else { continue }
            guard owner.current() else { return }
            startRefetch(first, rest: work[work.index(after: index)...], road: road, file: file,
                         owner: owner, source: source, sequence: sequence)
            return
        }
    }

    private func startRefetch(_ first: RefetchWork, rest: ArraySlice<RefetchWork>, road: RefetchRoad,
                              file: BearyEntrySyncStore.PendingFile, owner: RefetchOwner,
                              source: BearyEntrySyncStore.RowSnapshot, sequence: Int) {
        let accountId = owner.accountId
        guard let attempt = refetchAttempts.begin(accountId: accountId, file: file, item: first.item,
            original: first.original, kind: road.transport?.transportKind ?? .local,
            current: { [weak self] in
                guard let self else { return false }
                return owner.current() && source.current() && self.diaryWriteSequence == sequence && road.current()
            }, primary: {
                BearyEntrySyncStore.readCommittedEntry(accountId: accountId, candidate: first.original)
            }, commit: { owner.commit(source, road: road, install: $0) },
            advance: { [weak self] next in
                guard let self else { return }
                if next.items.count < file.items.count { self.publishPendingRefetch(owner: owner) }
                self.fetchNext(rest, file: next, owner: owner, source: source, sequence: sequence)
            }) else { return }
        queue.asyncAfter(deadline: .now() + Self.legTimeoutSeconds) { [weak self] in
            self?.refetchAttempts.timeout(accountId: accountId, attempt: attempt)
        }
        fetchEntryOnRoad(id: first.item.entryId, accountId: accountId, road: road) { [weak self] result in
            self?.queue.async { [weak self] in
                self?.refetchAttempts.finish(accountId: accountId, attempt: attempt, result: result)
            }
        }
    }

    // Confined to the sync queue. Only the winning callback owns the captured
    // batch. Late callbacks and timers retain just their token, never the file.
    final class RefetchAttempts {
        private var active: [Int: (id: UUID, complete: (Result<Entry, APIError>) -> Void)] = [:]

        subscript(_ accountId: Int) -> UUID? { active[accountId]?.id }
        func removeAll() { active.removeAll() }

        func begin(accountId: Int, file: BearyEntrySyncStore.PendingFile,
                   item: BearyEntrySyncStore.PendingPublishRefetch, original: Entry,
                   kind: BearySyncTransportKind, current: @escaping () -> Bool,
                   primary: @escaping () -> Entry?, commit: @escaping (() -> Bool) -> Bool,
                   advance: @escaping (BearyEntrySyncStore.PendingFile) -> Void) -> UUID? {
            guard active[accountId] == nil else { return nil }
            let attempt = UUID()
            active[accountId] = (attempt, { result in
                guard current(), let next = file.settle(item, original: original, primary: primary(),
                    result: result, kind: kind, commit: commit) else { return }
                advance(next)
            })
            return attempt
        }

        func timeout(accountId: Int, attempt: UUID) {
            finish(accountId: accountId, attempt: attempt, result: .failure(.network(URLError(.timedOut))))
        }

        func finish(accountId: Int, attempt: UUID, result: Result<Entry, APIError>) {
            guard let slot = active[accountId], slot.id == attempt else { return }
            active.removeValue(forKey: accountId)
            slot.complete(result)
        }
    }
}
