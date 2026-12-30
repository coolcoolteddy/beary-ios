import CoreSpotlight
import Foundation
import UniformTypeIdentifiers

/// 系统搜索（Spotlight）索引（2026-12-20 专家分诊 D11，Li 定）：
/// opt-in、默认关；只进标题与日期，正文/图片/标签/地点一律不进；
/// 暗格（archived）、上锁（faceLocked）、只留本机（deviceOnly）
/// 永不进；localOrigin 本地新篇可进（谓词
/// `Entry.isSpotlightIndexable`，单测覆盖）；
/// 关掉开关即删全部索引。
///
/// 隐私撤回与普通重建分离：权限、账号、活盘及删除来源变化先撤旧域，
/// 仅重建防抖。系统索引请求不能取消；按真实回执串行，旧请求晚到时
/// 不允许新写越过撤回。系统完成前的短暂可见窗口无法由 App 保证归零。
enum BearySpotlightIndex {
    private static let domainIdentifier = "com.teddyhn.beary.diary"
    private static let indexedRevisionKey = "beary_spotlight_indexed_revision"
    private static let queue = DispatchQueue(label: "beary.spotlightIndex", qos: .utility)
    private static let proofQueue = DispatchQueue(label: "beary.spotlightIndex.proof", qos: .utility)
    private static let stateLock = NSLock()
    private static var installed = false
    // Cross-queue invalidation is synchronous even while a previous proof
    // or system request is in flight. Only this generation uses stateLock.
    private static var requestedGeneration = 0

    // All below is coordinator-queue-owned. The initial domain is unknown
    // (including a previous process killed during indexing) until deletion.
    private static var generation = 0
    private static var mayContainItems = true
    private static var needsWithdrawal = true
    private static var mutationInFlight = false
    private static var proofInFlight = false
    private static var rebuildDue = false
    private static var pendingRebuild: DispatchWorkItem?
    private static var pendingRetry: DispatchWorkItem?
    private static var withdrawalFailures = 0
    // The actual OS invocation is admitted on main with current account
    // state; cap each submission rather than encoding an entire archive there.
    private static let maxSubmissionItems = 128

    private struct Owner: Equatable {
        let accountId: Int
        let authEpoch: Int
        let sessionGeneration: Int
    }

    private struct Source: Equatable {
        let owner: Owner
        let archiveRevision: Int
        let trashSequence: Int
        let tombstoneRevision: Int
        let publication: Int
        let clearEpoch: Int
        let purgeGeneration: Int
    }

    private static func currentGeneration() -> Int {
        stateLock.lock()
        defer { stateLock.unlock() }
        return requestedGeneration
    }

    /// Registered once per process, rather than once per scene. Before and
    /// after primary/trash publications use the existing shared fence event.
    static func install() {
        stateLock.lock()
        guard !installed else { stateLock.unlock(); return }
        installed = true
        stateLock.unlock()
        for name in [Notification.Name.bearyLocalEntriesDidChange,
                     .bearyUserDidChange, .bearyLocalDataDidClear,
                     .bearyPeoplePrivacySourcesDidChange] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { _ in
                invalidateAndRefresh()
            }
        }
    }

    /// Opt-in unchanged. The old domain is withdrawn even if its previous
    /// revision marker is absent; a killed index request may have written it.
    static func setEnabled(_ enabled: Bool) {
        invalidateAndRefresh(setting: enabled)
    }

    static func refreshIfNeeded() {
        // Foreground is an explicit recovery boundary, including prior
        // deletion errors and source changes made while suspended.
        invalidateAndRefresh()
    }

    /// Spotlight 点按落点：userActivity 带 searchable item id，
    /// 转既有 beary://d/<id> 深链链路（App 锁/待办深链口径不变）。
    static func deepLinkURL(from activity: NSUserActivity) -> URL? {
        guard activity.activityType == CSSearchableItemActionType,
              let id = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
              !id.isEmpty, !id.contains("/") else { return nil }
        var components = URLComponents()
        components.scheme = "beary"
        components.host = "d"
        components.path = "/" + id
        return components.url
    }

    // MARK: - 内部

    private static func invalidateAndRefresh(setting: Bool? = nil) {
        stateLock.lock()
        // Opt-in and generation advance use the same admission lock as
        // system mutation submission. This is not an I/O or callback wait.
        if let setting { BearySpotlightIndexing.setEnabled(setting) }
        requestedGeneration &+= 1
        let requested = requestedGeneration
        stateLock.unlock()
        queue.async {
            guard currentGeneration() == requested else { return }
            generation = requested
            pendingRebuild?.cancel()
            pendingRetry?.cancel()
            pendingRetry = nil
            withdrawalFailures = 0
            rebuildDue = false
            if mayContainItems { needsWithdrawal = true }
            if BearySpotlightIndexing.isEnabled {
                let work = DispatchWorkItem {
                    guard generation == requested, currentGeneration() == requested else { return }
                    rebuildDue = true
                    drive()
                }
                pendingRebuild = work
                // Only rebuilding is debounced. Withdrawal starts below.
                queue.asyncAfter(deadline: .now() + 0.8, execute: work)
            } else {
                pendingRebuild = nil
            }
            drive()
        }
    }

    private static func readOwner() -> Owner? {
        let read = { () -> Owner? in
            let session = SessionManager.shared
            let accountId: Int
            if let id = session.currentUser?.id {
                // This is a local check of the existing confirmed credential;
                // do not start /me or infer an owner from old profile content.
                guard session.hasCurrentConfirmedMeCredential(accountId: id,
                    epoch: session.currentAuthEpoch) else { return nil }
                accountId = id
            } else {
                guard session.isConfirmedLocalGuest else { return nil }
                accountId = SessionManager.localAccountId
            }
            return Owner(accountId: accountId, authEpoch: session.currentAuthEpoch,
                         sessionGeneration: session.currentSessionGeneration)
        }
        return Thread.isMainThread ? read() : DispatchQueue.main.sync(execute: read)
    }

    private static func currentSource() -> Source? {
        guard !BearySettingsViewController.hasUnresolvedLocalClear,
              let publication = BearyPeoplePublicationFence.shared.current(),
              let owner = readOwner() else { return nil }
        let source = Source(owner: owner,
            archiveRevision: BearyEntrySyncStore.archiveRevision(accountId: owner.accountId),
            trashSequence: BearyTrashSyncStore.currentWriteSequence(),
            tombstoneRevision: BearyTombstoneStore.currentPeopleExposureRevision(),
            publication: publication,
            clearEpoch: BearyCloudKitCheckpointStore.currentClearEpoch,
            purgeGeneration: BearyEntrySync.shared.purgeGeneration(forAccountId: owner.accountId))
        guard readOwner() == owner,
              !BearySettingsViewController.hasUnresolvedLocalClear,
              BearyPeoplePublicationFence.shared.current() == publication else { return nil }
        return source
    }

    private static func makeProof(requested: Int) -> (Source, [CSSearchableItem])? {
        guard currentGeneration() == requested, BearySpotlightIndexing.isEnabled,
              let source = currentSource(),
              let rows = BearyEntrySyncStore.strictPeopleProjectionEntries(
                accountId: source.owner.accountId, expectedPublication: source.publication),
              rows.allSatisfy({ $0.id?.isEmpty == false }),
              Set(rows.compactMap(\.id)).count == rows.count,
              let trash = BearyTrashSyncStore.strictPeopleTrashIds(accountId: source.owner.accountId,
                expectedSequence: source.trashSequence, expectedPublication: source.publication),
              let tombstones = BearyTombstoneStore.strictPeopleBlockedIds(accountId: source.owner.accountId),
              currentSource() == source, currentGeneration() == requested else { return nil }
        let blocked = trash.union(tombstones)
        let items = rows.filter { entry in
            entry.isSpotlightIndexable && belongsToOwner(entry, owner: source.owner)
                && entry.id.map { !blocked.contains($0) } == true
        }.compactMap(makeItem)
        guard currentSource() == source, currentGeneration() == requested else { return nil }
        return (source, items)
    }

    /// The shared physical bucket may contain legacy rows from previous
    /// accounts. An explicit foreign author or isMine=false always denies;
    /// an unidentified row is not enough to publish its title outside Beary.
    private static func belongsToOwner(_ entry: Entry, owner: Owner) -> Bool {
        guard entry.isMine != false, let author = entry.authorId else { return false }
        return author == owner.accountId
    }

    /// One OS mutation in flight. A slow source read is on proofQueue, so
    /// it never blocks submitting withdrawal. A stale system write must
    /// return its real completion before another index can be submitted.
    private static func drive() {
        let requested = generation
        guard currentGeneration() == requested, !mutationInFlight else { return }
        if needsWithdrawal {
            guard pendingRetry == nil, withdrawalFailures < 3 else { return }
            withdraw()
            return
        }
        guard rebuildDue, !proofInFlight, BearySpotlightIndexing.isEnabled else { return }
        rebuildDue = false
        proofInFlight = true
        proofQueue.async {
            let proof = makeProof(requested: requested)
            queue.async {
                proofInFlight = false
                guard generation == requested, currentGeneration() == requested,
                      !needsWithdrawal, !mutationInFlight,
                      BearySpotlightIndexing.isEnabled else { drive(); return }
                // Unknown or ambiguous primary evidence is not a positive
                // publication proof. The clean domain remains clean.
                guard let (source, items) = proof else { return }
                guard currentSource() == source, currentGeneration() == requested else {
                    invalidateAndRefresh()
                    return
                }
                guard !items.isEmpty else { return }
                publish(items, source: source, requested: requested)
            }
        }
    }

    private static func withdraw() {
        mutationInFlight = true
        // Keep an uncertainty marker across a kill/failure, including
        // installs where an older process left no revision marker.
        UserDefaults.standard.set("withdrawal-pending", forKey: indexedRevisionKey)
        CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: [domainIdentifier]) { error in
            queue.async {
                mutationInFlight = false
                if error == nil {
                    mayContainItems = false
                    needsWithdrawal = false
                    withdrawalFailures = 0
                    UserDefaults.standard.removeObject(forKey: indexedRevisionKey)
                    drive()
                } else {
                    mayContainItems = true
                    needsWithdrawal = true
                    withdrawalFailures += 1
                    // No unbounded retry loop. A following foreground or
                    // invalidation also retries after a failed OS deletion.
                    if withdrawalFailures < 3 {
                        let requested = generation
                        let work = DispatchWorkItem {
                            guard generation == requested, currentGeneration() == requested else { return }
                            pendingRetry = nil
                            drive()
                        }
                        pendingRetry = work
                        queue.asyncAfter(deadline: .now() + 1, execute: work)
                    }
                }
            }
        }
    }

    /// Main is the actual SessionManager writer lane. Confirm the live
    /// credential and owner here, before the short shared admission locks;
    /// no main.sync or archive reads occur while holding those locks.
    private static func submitIfCurrent(source: Source, requested: Int, _ submission: () -> Void) -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
        guard readOwner() == source.owner else { return false }
        stateLock.lock()
        defer { stateLock.unlock() }
        let session = SessionManager.shared
        guard requestedGeneration == requested, BearySpotlightIndexing.isEnabled,
              !BearySettingsViewController.hasUnresolvedLocalClear,
              session.currentAuthEpoch == source.owner.authEpoch,
              session.currentSessionGeneration == source.owner.sessionGeneration,
              (session.currentUser?.id ?? SessionManager.localAccountId) == source.owner.accountId,
              BearyEntrySync.shared.purgeGeneration(forAccountId: source.owner.accountId) == source.purgeGeneration else { return false }
        // Tombstone writers may hold their lock during persistence: try only
        // (no main wait). A primary/trash writer acquires the publication
        // fence before writing. Both actual claims cover only the bounded
        // synchronous OS request submission; callbacks enqueue and return.
        var submitted = false
        let admitted = BearyTombstoneStore.performIfPeopleExposureCurrent(source.tombstoneRevision) {
            submitted = BearyPeoplePublicationFence.shared.performIfCurrent(source.publication) {
                submission()
            }
        }
        return admitted && submitted
    }

    private static func publish(_ items: [CSSearchableItem], source: Source, requested: Int, offset: Int = 0) {
        guard currentGeneration() == requested, BearySpotlightIndexing.isEnabled,
              currentSource() == source, currentGeneration() == requested,
              BearySpotlightIndexing.isEnabled else { invalidateAndRefresh(); return }
        let end = min(items.count, offset + maxSubmissionItems)
        let batch = Array(items[offset..<end])
        let index = CSSearchableIndex.default()
        UserDefaults.standard.set("publication-pending", forKey: indexedRevisionKey)
        // Reserve the queue-owned mutation before handing it to main. Any
        // invalidation meanwhile waits for the admission/real callback, then
        // withdraws whatever a prior chunk actually installed.
        mutationInFlight = true
        mayContainItems = true
        DispatchQueue.main.async {
            let admitted = submitIfCurrent(source: source, requested: requested) {
                index.indexSearchableItems(batch) { error in
                    queue.async {
                        mutationInFlight = false
                        let current = generation == requested && currentGeneration() == requested
                            && BearySpotlightIndexing.isEnabled && currentSource() == source
                            && currentGeneration() == requested && BearySpotlightIndexing.isEnabled
                        if error == nil && current {
                            if end < items.count {
                                publish(items, source: source, requested: requested, offset: end)
                            } else {
                                UserDefaults.standard.set("\(source.owner.accountId):\(source.archiveRevision)", forKey: indexedRevisionKey)
                            }
                            return
                        }
                        // No late chunk survives a revoked scope. OS deletion
                        // follows callback even if the request failed partially.
                        needsWithdrawal = true
                        if current { rebuildDue = false }
                        if currentGeneration() == generation { drive() }
                    }
                }
            }
            if !admitted {
                queue.async {
                    mutationInFlight = false
                    needsWithdrawal = true
                    if currentGeneration() == requested { invalidateAndRefresh() }
                    else { drive() }
                }
            }
        }
    }

    /// 只写标题与日期：标题缺失时以日期为标题；contentDescription
    /// 只放日期串。正文、标签、地点、图片永不进 attribute set。
    private static func makeItem(_ entry: Entry) -> CSSearchableItem? {
        guard let id = entry.id, !id.isEmpty else { return nil }
        let date = entry.createdAt.map {
            Date(timeIntervalSince1970: TimeInterval($0) / 1000)
        }
        let dateText = date.map { dateString($0, timeZone: entry.diaryTimeZone) }
        let title = entry.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let attributes = CSSearchableItemAttributeSet(contentType: .text)
        attributes.title = (title?.isEmpty == false) ? title : dateText
        attributes.contentDescription = dateText
        attributes.contentCreationDate = date
        attributes.keywords = dateText.map { [$0] }
        let item = CSSearchableItem(
            uniqueIdentifier: id,
            domainIdentifier: domainIdentifier,
            attributeSet: attributes)
        item.expirationDate = .distantFuture
        return item
    }

    private static func dateString(_ date: Date, timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = .current
        formatter.dateStyle = .long
        formatter.timeStyle = .none
        formatter.timeZone = timeZone
        return formatter.string(from: date)
    }

}
