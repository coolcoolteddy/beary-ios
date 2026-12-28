import UIKit

// ===== 本地收藏（书签，2026-12-10 Li 定）=====
// 收藏是书签，不是星标：点按给这篇日记加书签（收藏这篇日记），再点取消收藏。
// 星标只用于快照（星标快照长期保留），与收藏是两回事。
// 存储：纯本地 UserDefaults，按账号分桶（key beary.v2.bookmarks.<accountId>，
// 未登录游客用 -1 桶，与 BearyEntrySyncStore.accountDir(-1) 游客桶一致）；
// 值 [entryId: bookmarkedAt 毫秒]，收藏列表按收藏时间倒序排。
// 不走服务端；随 iCloud 与局域网同步（同步状态在 BearyBookmarkSyncStore，
// 见 BearySyncTransport.swift——测试 target 编 BearyEntrySync／BearyLANSync
// 但不编本文件，同步读写须走双 target 可见的符号）。
// 只留本机的日记不产生同步内容——其收藏不出本机；暗格的日记正常同步
// （收藏记录只含 entryId＋时间，不含日记内容）。
// 变更发 .bearyBookmarksChanged 通知，收藏列表据此重读。

enum BearyBookmarkStore {

    /// 当前账号 id（未登录游客为 -1，与本地同步桶一致）。
    static var accountId: Int {
        SessionManager.shared.currentUser?.id ?? -1
    }

    private static func key(accountId: Int) -> String {
        BearyBookmarkSyncStore.key(accountId: accountId)
    }

    /// 该账号的收藏表（entryId -> 收藏时间毫秒）。
    static func bookmarks(accountId: Int? = nil) -> [String: Int] {
        BearyBookmarkSyncStore.bookmarks(accountId: accountId ?? Self.accountId)
    }

    static func isBookmarked(entryId: String, accountId: Int? = nil) -> Bool {
        BearyBookmarkProjection.contains(entryId, in: bookmarks(accountId: accountId))
    }

    /// 切收藏态（已收藏则取消，未收藏则收藏），返回切后是否已收藏。
    /// 取消时在墓碑表记一条（取消时间毫秒）：对端若还留着旧的收藏，
    /// 墓碑的 LWW 能把它压下去；重新收藏时清墓碑。
    @discardableResult
    static func toggle(entryId: String, accountId: Int? = nil) -> Bool {
        guard !entryId.isEmpty else { return false }
        return BearyBookmarkSyncStore.toggle(entryId: entryId, accountId: accountId ?? Self.accountId)
    }

    static func currentOwner() -> BearyBookmarkProjection.Owner {
        BearyBookmarkProjection.Owner(
            accountId: accountId,
            sessionGeneration: SessionManager.shared.currentSessionGeneration,
            authEpoch: BearyAPI.shared.authEpoch) // local-first: allow read-only local auth epoch; no request
    }

    /// Read a fresh immutable table, with no second cached bookmark truth.
    static func currentProjection() -> BearyBookmarkProjection {
        let owner = currentOwner()
        return BearyBookmarkProjection(owner: owner, live: bookmarks(accountId: owner.accountId))
    }

    /// One UI observation adapter for all bookmark surfaces, including
    /// identity changes and delayed notifications from the sync queue.
    final class Observation {
        private var tokens: [NSObjectProtocol] = []

        init(includeCardChanges: Bool = false, onInvalidation: ((Notification.Name) -> Void)? = nil,
             _ onChange: @escaping (BearyBookmarkProjection) -> Void) {
            var names = [BearyBookmarkSyncStore.bookmarksChangedName, .bearyUserDidChange]
            if includeCardChanges {
                names += [BearyProfileAssetsStore.changedName, .bearyLocalEntriesDidChange, .bearyLocalDataDidClear, .bearyPeoplePrivacySourcesDidChange]
            }
            for name in names {
                tokens.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { note in
                    onInvalidation?(note.name)
                    onChange(BearyBookmarkStore.currentProjection())
                })
            }
        }

        deinit {
            for token in tokens { NotificationCenter.default.removeObserver(token) }
        }
    }

    /// Current numeric card projection is scoped to actually rendered rows.
    /// Its proof comes from live day files, not a prior backup or a stale
    /// card model. The app never reads or emits comment content here.
    struct CardPrivacyProof {
        let accountId: Int
        let archiveRevision: Int
        let trashSequence: Int
        let tombstoneRevision: Int
        let publication: Int

        static func current(accountId: Int) -> Self? {
            guard let publication = BearyPeoplePublicationFence.shared.current() else { return nil }
            return Self(accountId: accountId,
                archiveRevision: BearyEntrySyncStore.archiveRevision(accountId: accountId),
                trashSequence: BearyTrashSyncStore.currentWriteSequence(),
                tombstoneRevision: BearyTombstoneStore.currentPeopleExposureRevision(),
                publication: publication)
        }

        func isCurrent() -> Bool {
            BearyPeoplePublicationFence.shared.current() == publication
                && BearyEntrySyncStore.archiveRevision(accountId: accountId) == archiveRevision
                && BearyTrashSyncStore.currentWriteSequence() == trashSequence
                && BearyTombstoneStore.currentPeopleExposureRevision() == tombstoneRevision
                && BearyPeoplePublicationFence.shared.current() == publication
        }
    }

    // Pure row provenance: these fields bind numeric commentary to the
    // currently loaded corpus without sharing a diary's body or media.
    struct CardRowSource: Hashable {
        let id: String
        let createdAt: Int?
        let updatedAt: Int?
        let timeZone: String?
        let archived: Bool
        let locked: Bool
        let placeholder: Bool

        init?(_ entry: Entry) {
            guard let id = entry.id, !id.isEmpty, !entry.isSample else { return nil }
            self.id = id
            createdAt = entry.createdAt
            updatedAt = entry.updatedAt
            timeZone = entry.tzName
            archived = entry.isArchived
            locked = entry.isFaceLocked
            placeholder = entry.isPlaceholder
        }
    }

    struct CardCommentProjection {
        let owner: BearyBookmarkProjection.Owner
        let counts: [String: Int]
        let entryDays: [String: String]
        let dayFingerprints: [String: String]
        let privacy: CardPrivacyProof
        let assetSource: BearyProfileAssetsStore.CardCountSnapshot?

        // Populated only for exact live copies in an already verified batch.
        // An empty/failing projection and a display fallback are not evidence.
        let verifiedZeros: Set<CardRowSource>

        func sourcesCurrent() -> Bool {
            privacy.isCurrent() && (assetSource?.isCurrent() ?? counts.isEmpty) && privacy.isCurrent()
        }

        func count(for entry: Entry, renderedOwner: BearyBookmarkProjection.Owner?) -> Int {
            guard renderedOwner == owner, entry.isContentExposable,
                  let id = entry.id, let createdAt = entry.createdAt,
                  let day = BearyBeijingDay.dayKey(ofMs: createdAt, tzName: entry.tzName),
                  entryDays[id] == day, dayFingerprints[day] != nil else { return 0 }
            return counts[id] ?? 0
        }
    }

    /// Bounded, strict read of only the requested visible days. Reuse C4
    /// deletion/trash/publication authority; never scan the full archive
    /// or allow an unknown primary to authorize an old count.
    static func cardCommentProjection(entries: [Entry], owner: BearyBookmarkProjection.Owner,
                                      privacy: CardPrivacyProof) -> CardCommentProjection {
        func empty() -> CardCommentProjection {
            CardCommentProjection(owner: owner, counts: [:], entryDays: [:],
                dayFingerprints: [:], privacy: privacy, assetSource: nil, verifiedZeros: [])
        }
        let candidates = Set(entries.compactMap { $0.isContentExposable ? $0.id : nil })
        guard privacy.isCurrent(),
              let assetSource = BearyProfileAssetsStore.readOnlyCardCounts(
                accountId: owner.accountId, visibleEntryIDs: candidates),
              !assetSource.counts.isEmpty,
              let trash = BearyTrashSyncStore.strictPeopleTrashIds(accountId: owner.accountId,
                expectedSequence: privacy.trashSequence, expectedPublication: privacy.publication),
              let blocked = BearyTombstoneStore.strictPeopleBlockedIds(accountId: owner.accountId) else { return empty() }
        let counts = assetSource.counts
        let blockedIDs = trash.union(blocked)
        // Preserve the no-comments fast path: never open more day files for
        // geometry. Only an existing positive batch can prove its zero peers.
        guard counts.keys.contains(where: { !blockedIDs.contains($0) }) else { return empty() }
        let targetIDs = candidates.subtracting(blockedIDs)
        let days = Set(entries.compactMap { entry -> String? in
            guard let createdAt = entry.createdAt else { return nil }
            return BearyBeijingDay.dayKey(ofMs: createdAt, tzName: entry.tzName)
        })
        // Collect occurrences across every requested visible day before
        // authorizing any ID. Duplicate/protected copies on different
        // requested days cannot get through two independent day checks.
        var raw: [Entry] = []
        var fileDayByID: [String: String] = [:]
        var dayFingerprints: [String: String] = [:]
        for day in days {
            let fingerprint = BearyEntrySyncStore.dayFileFingerprint(accountId: owner.accountId, dayKey: day)
            guard let url = BearyEntrySyncStore.dayFileURL(accountId: owner.accountId, dayKey: day),
                  let data = try? Data(contentsOf: url),
                  !BearyStoreSchema.isNewerThanSupported(data),
                  let decoded = BearyStoreSchema.decodeArray(Entry.self, from: data, decoder: BearyJSON.decoder),
                  decoded.badRawItems.isEmpty,
                  fingerprint == BearyEntrySyncStore.dayFileFingerprint(accountId: owner.accountId, dayKey: day)
            else { return empty() }
            dayFingerprints[day] = fingerprint
            for entry in decoded.items {
                guard let id = entry.id, targetIDs.contains(id) else { continue }
                raw.append(entry)
                fileDayByID[id] = day
            }
        }
        guard privacy.isCurrent(), assetSource.isCurrent() else { return empty() }
        let authorized = BearyProfileAssetsSet.verifiedCardCommentIDs(requested: targetIDs, liveEntries: raw)
        var actualCounts: [String: Int] = [:]
        var entryDays: [String: String] = [:]
        var verifiedZeros = Set<CardRowSource>()
        for entry in raw {
            guard let id = entry.id, authorized.contains(id),
                  let createdAt = entry.createdAt,
                  let day = BearyBeijingDay.dayKey(ofMs: createdAt, tzName: entry.tzName),
                  fileDayByID[id] == day else { continue }
            if let count = counts[id] {
                actualCounts[id] = count
                entryDays[id] = day
            } else if let source = CardRowSource(entry) {
                verifiedZeros.insert(source)
            }
        }
        return CardCommentProjection(owner: owner, counts: actualCounts,
            entryDays: entryDays, dayFingerprints: dayFingerprints,
            privacy: privacy, assetSource: assetSource, verifiedZeros: verifiedZeros)
    }

    /// Local bookmark action shared by the menu and the detail marker.
    /// Keep the existing seed-before-bookmark rule and never flip a stale
    /// menu label into the opposite action.
    static func perform(_ bookmarked: Bool, entry: Entry, owner: BearyBookmarkProjection.Owner,
                        in viewController: UIViewController) {
        guard let entryId = entry.id, !entryId.isEmpty, owner == currentOwner() else { return }
        if bookmarked, !currentProjection().contains(entryId),
           !BearyEntrySyncStore.seedLocalCopyIfAbsent(accountId: owner.accountId, entry: entry) {
            BearyToast.show(in: viewController.view, message: NSLocalizedString("composer.save_failed_retry", comment: ""))
            return
        }
        guard owner == currentOwner() else { return }
        switch BearyBookmarkSyncStore.setBookmarked(
            entryId: entryId, accountId: owner.accountId, bookmarked: bookmarked,
            mayCommit: { owner == currentOwner() }) {
        case .changed(let state):
            BearyHaptics.selection()
            BearyToast.show(in: viewController.view, message: NSLocalizedString(state ? "timeline.foot.bookmarked" : "timeline.foot.unbookmarked", comment: ""))
        case .unchanged:
            break
        case .failed:
            BearyToast.show(in: viewController.view, message: NSLocalizedString("composer.save_failed_retry", comment: ""))
        }
    }

    /// 按收藏时间倒序的 entryId 列表（收藏列表用）。
    static func bookmarkedEntryIds(accountId: Int? = nil) -> [String] {
        BearyBookmarkProjection.orderedEntryIds(in: bookmarks(accountId: accountId))
    }

    /// 三处 ••• 菜单共用的收藏项：标题按当前态取「收藏」／「取消收藏」，
    /// 图标书签空心／实心；点按切 store、按结果 toast。
    /// 着色：已收藏实心＋bookmarkGold（2026-11-21 Li 定收藏选中金），
    /// 未收藏空心＋ink 不着色（iconTintColor 传 nil，随行字色）。
    static func menuAction(for entry: Entry, in viewController: UIViewController,
                           expectedOwner: BearyBookmarkProjection.Owner? = nil) -> BearyConfirmSheet.Action {
        let projection = currentProjection()
        guard let entryId = entry.id, !entryId.isEmpty,
              expectedOwner == nil || expectedOwner == projection.owner else {
            return BearyConfirmSheet.Action(title: NSLocalizedString("timeline.foot.bookmark", comment: ""), style: .default, isEnabled: false, iconName: "icon_bookmark")
        }
        let bookmarked = projection.contains(entryId)
        return BearyConfirmSheet.Action(
            title: NSLocalizedString(bookmarked ? "timeline.foot.unbookmark" : "timeline.foot.bookmark", comment: ""),
            style: .default,
            handler: { [weak viewController] in
                guard let viewController = viewController else { return }
                perform(!bookmarked, entry: entry, owner: projection.owner, in: viewController)
            },
            iconName: bookmarked ? "icon_bookmark_fill" : "icon_bookmark",
            iconTintColor: bookmarked ? BearyColors.bookmarkGold : nil
        )
    }
}
