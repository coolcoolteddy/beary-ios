import Foundation
import SQLite3
import Darwin

/// 本人日记设备 FTS 索引（第十二轮 02：搜索「我的」组走设备索引）。
///
/// 架构变更（上线顺序铁律：先 App 侧 FTS 落地，再改服务端；本支只做 App 侧）：
/// - 索引只覆盖本人的本地已同步日记（标题＋标签＋正文，评论不进索引），源头是既有本地归档
///   `BearyEntrySyncStore.loadAllEntries`（按日落盘的 JSON，不新造同步机制）；
///   他人日记不在本地归档里，进不了索引——私密正文不出设备。
/// - 服务端仍回「我的」组时，调用方（SearchVC）按 entry id 去重合并，两边
///   同一篇只留一行；公开组与用户组继续走服务端，一字不动。
/// - 本地归档三态（离线搜索完整性门控）：完整时正常搜；部分归档
///   （标记在且账号相符、但全量读盘失败且至少一日可读）只对可读日
///   建／查索引，坏日排除在索引外、不参与计数，调用方在断网只渲本
///   地组时亮「仅搜索已下载的部分日记」；无标记／账号不符时同样只
///   搜可读日（2026-12-14：搜索已无服务端兜底，标记作硬门会恒空）；
///   无可读日时返回空并清旧索引防幽灵命中。
/// - 实现用系统 SQLite FTS5（`import SQLite3`，无需新依赖）；中文按 trigram
///   分词（建 3 字子串索引，子串可搜；2 字及以下查询没有 trigram 可匹配，
///   走 LIKE 兜底查 title/tags/body），与服务端 LIKE“整串子串匹配”的口径对齐。
/// - 索引文件按账号分放 Application Support：
///   `beary_mine_search_<accountId>.sqlite3`；归档修订号
///   （BearyEntrySyncStore.archiveRevision，活盘日内容每变一次 +1）
///   不变时不读全量、不算指纹，只查 FTS + 按 id 取命中；变了才读全量、
///   算指纹（FNV-1a，覆盖 id／created_at／标题／标签／正文）重建。
/// - 同步调用，调用方须在后台队列调（搜索回包线程即可）；内部串行队列
///   串起全部 SQLite 访问。无法证明查询结果时返回 unavailable，而非空页。
final class BearyMineSearchIndex {
    static let shared = BearyMineSearchIndex()

    // The local FTS population, its current-hit proof and archive fallbacks
    // share this exact visibility policy. Keep the stricter placeholder/ID
    // census and tag-search gates at their existing independent boundaries.
    private static func isSearchEligible(_ entry: Entry) -> Bool {
        entry.isContentVisible && !entry.isSample
    }

    private let queue = DispatchQueue(label: "beary.mineSearchIndex", qos: .userInitiated)
    private let pageSize = 20
    /// 分词方案版本（mine_meta.schema_version）："1" = unicode61（旧版，未记
    /// 版本时按 nil 处理），"2" = trigram，"3" = trigram＋转录进正文列，
    /// "4" = 同 "3" 但强制删表重建一次（2026-12-16 搜索恒空：单桶后索引
    /// 文件切到 -1 桶，存量索引可能与活盘对不上却凭修订号相等跳过重建，
    /// 查空表恒无结果；升版清指纹/修订号/篇数，下次搜索全量重建自愈），
    /// "5" = trigram＋标签列（2026-12-20 D8：标签进索引，评论不进；
    /// 旧表无 tags 列，升版删表重建一次回填存量标签）。
    /// "6" 使用同样的 trigram 分词，但原子发布行和元数据，旧索引重建。
    /// 指纹不覆盖分词器，方案变了旧索引必须删表重建（见 openIfNeeded）。
    private let currentSchemaVersion = "6"

    private var db: OpaquePointer?
    private var openAccountId: Int?
    private var connectionGeneration = 0
    private var openInode: DatabaseInode?
    private var requiresCleanSidecars = false

    private struct DatabaseInode: Equatable {
        let device: Int64
        let inode: UInt64
    }

    private enum DatabasePathState: Equatable {
        case missing, regular(DatabaseInode), invalid

        static func read(_ url: URL) -> Self {
            var st = stat()
            if url.path.withCString({ Darwin.lstat($0, &st) }) != 0 {
                return errno == ENOENT ? .missing : .invalid
            }
            guard st.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else { return .invalid }
            return .regular(DatabaseInode(device: Int64(st.st_dev), inode: UInt64(st.st_ino)))
        }
    }

    // A cursor is an optimization for one exact query session, never an
    // authority for the index's publication. It retains identities only.
    private let maxCursorRows = 8_192
    private let maxProofRows = 20_000
    private struct FileIdentity: Equatable {
        let device: Int64
        let inode: UInt64
        let size: Int64
        let modifiedSeconds: Int64
        let modifiedNanos: Int64
        let changedSeconds: Int64
        let changedNanos: Int64

        static func read(_ url: URL) -> Self? {
            var st = stat()
            guard url.path.withCString({ Darwin.lstat($0, &st) }) == 0,
                  st.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), st.st_size > 0 else { return nil }
            return Self(device: Int64(st.st_dev), inode: UInt64(st.st_ino), size: Int64(st.st_size),
                        modifiedSeconds: Int64(st.st_mtimespec.tv_sec), modifiedNanos: Int64(st.st_mtimespec.tv_nsec),
                        changedSeconds: Int64(st.st_ctimespec.tv_sec), changedNanos: Int64(st.st_ctimespec.tv_nsec))
        }
    }

    private struct CursorKey: Equatable {
        let query: String
        let accountId: Int
        let sessionGeneration: Int
        let authEpoch: Int
        let searchGeneration: Int
        let revision: Int
        let publication: Int
        let trashSequence: Int
        let tombstoneRevision: Int
        let connectionGeneration: Int
        let connectionChanges: Int32
        let dataVersion: Int64
        let database: FileIdentity
        let indexFingerprint: String
        let indexedCount: Int
    }

    private struct PrimaryFile: Equatable {
        let name: String
        let identity: FileIdentity
    }

    private struct PrimaryProof {
        let files: [PrimaryFile]
        let eligibleIDs: Set<String>
    }

    private struct CursorReceipt {
        let key: CursorKey
        let nextOffset: Int
        let rawOffset: Int
        let rawIDs: Set<String>
        let seenIDs: Set<String>
        let primaryProof: PrimaryProof?
    }

    private var cursorReceipt: CursorReceipt?

    /// A page is unavailable rather than empty when the local query/source
    /// cannot be verified. The stamp is checked again at UI delivery without
    /// touching archive files on the main thread.
    struct PageSourceStamp: Equatable {
        let accountId: Int
        let revision: Int
        let publication: Int
        let trashSequence: Int
        let tombstoneRevision: Int
        let markerComplete: Bool

        func isCurrentForPresentation() -> Bool {
            BearyPeoplePublicationFence.shared.current() == publication
                && BearyTrashSyncStore.currentWriteSequence() == trashSequence
                && BearyTombstoneStore.currentPeopleExposureRevision() == tombstoneRevision
        }

        func isCurrentOnIndexQueue() -> Bool {
            isCurrentForPresentation()
                && BearyEntrySyncStore.archiveRevision(accountId: accountId) == revision
                && BearyEntrySyncStore.isArchiveComplete(accountId: accountId) == markerComplete
                && isCurrentForPresentation()
        }

        static func capture(accountId: Int) -> Self? {
            guard let publication = BearyPeoplePublicationFence.shared.current() else { return nil }
            let stamp = Self(accountId: accountId,
                             revision: BearyEntrySyncStore.archiveRevision(accountId: accountId),
                             publication: publication, trashSequence: BearyTrashSyncStore.currentWriteSequence(),
                             tombstoneRevision: BearyTombstoneStore.currentPeopleExposureRevision(),
                             markerComplete: BearyEntrySyncStore.isArchiveComplete(accountId: accountId))
            return stamp.isCurrentOnIndexQueue() ? stamp : nil
        }
    }

    struct SearchPage {
        enum Outcome: Equatable { case available, awaitingIndex, unavailable }
        let outcome: Outcome
        let entries: [Entry]
        let partialArchive: Bool
        let source: PageSourceStamp?

        static var unavailable: Self {
            Self(outcome: .unavailable, entries: [], partialArchive: false, source: nil)
        }

        static func awaitingIndex(source: PageSourceStamp) -> Self {
            Self(outcome: .awaitingIndex, entries: [], partialArchive: false, source: source)
        }

        static func available(_ entries: [Entry], partialArchive: Bool, source: PageSourceStamp) -> Self {
            Self(outcome: .available, entries: entries, partialArchive: partialArchive, source: source)
        }

        var isAvailableForPresentation: Bool {
            outcome == .available && source?.isCurrentForPresentation() == true
        }
    }

    /// 搜索轮次（可取消，2026-12-21 搜索卡死）：新一轮 beginSearch /
    /// 敲键 cancelSearches 都 +1。旧轮在串行队列里排到时先查轮次，
    /// 过期直接返回，不再把零命中直扫、全量指纹等重活排队跑完；
    /// 重活中途（指纹/直扫/增量写库）也查轮次，过期即停。
    /// 锁保护：敲键在主线程 bump，查轮次在索引队列。
    private let indexGeneration = BearySearchIndexGeneration()
    /// 零命中自愈已完整做过的（账号，归档修订号）：同一修订号只
    /// 全量直扫一次，之后零命中直接回空。只在索引队列内读写。
    private var zeroHitHealQuery: String?
    private var zeroHitHealSource: PageSourceStamp?
    /// 修订号变后的后台追平是否已排期（只在索引队列内读写，防重复排）。
    private var catchUpScheduled = false
    private struct CatchUpTicket {
        let accountId: Int
        let sessionGeneration: Int
        let authEpoch: Int
        let generation: Int
        let completion: ((Bool, PageSourceStamp?) -> Void)?
    }
    private var pendingCatchUp: CatchUpTicket?
    // Only retry a suspect index for the same account; never advance its
    // persisted revision or destroy the old index after an unavailable read.
    private var retryRebuildAccountId: Int?

    /// 开新一轮搜索并作废旧轮，返回本轮轮次号（调用方传给 searchMine）。
    func beginSearch() -> Int {
        let generation = indexGeneration.advance()
        queue.async { [weak self] in
            guard let self, self.isGenerationCurrent(generation) else { return }
            if self.cursorReceipt?.key.searchGeneration != generation { self.cursorReceipt = nil }
        }
        return generation
    }

    /// Global cancellation is reserved for index-wide destructive maintenance
    /// (purge), not an old view's lifecycle callback.
    private func cancelSearches() {
        _ = indexGeneration.advance()
    }

    @discardableResult
    func compareAndCancel(expectedGeneration: Int) -> Bool {
        let cancelled = indexGeneration.compareAndCancel(expectedGeneration: expectedGeneration)
        if cancelled {
            queue.async { [weak self] in
                guard let self, self.cursorReceipt?.key.searchGeneration == expectedGeneration else { return }
                self.cursorReceipt = nil
            }
        }
        return cancelled
    }

    /// 当前轮次号（翻页沿用本轮，不另开轮次、不作废自己）。
    func currentSearchGeneration() -> Int {
        indexGeneration.current()
    }

    private func isGenerationCurrent(_ generation: Int) -> Bool {
        generation == indexGeneration.current()
    }

    private init() {}

    deinit {
        if let db = db {
            sqlite3_close(db)
        }
    }

    /// 搜本人日记（标题＋标签＋正文＋转写，评论不搜）：标题命中排前，
    /// 其余按 created_at DESC、id DESC 返回。
    /// 同步调用，调用方须在后台队列调。未登录搜游客/本地桶（-1），
    /// FTS 不可用时返回 unavailable。
    /// 三态：完整归档正常搜；部分归档（标记在且账号相符、但全量读盘失败
    /// 且至少一日可读）只搜可读日，partialArchive 置 true；无标记／账号
    /// 不符同样只搜可读日记部分态，无可读日不证明空结果。
    /// offset：跳过前面多少条有效命中再取一页（pageSize 条）——离线翻页用；
    /// 缺省 0 即首批。过期过滤放截取之前，offset 只计有效命中。
    /// - Returns: entries＝命中；partialArchive＝本次结果是否只来自部分归档
    ///   （调用方只在断网只渲本地组时据此亮横幅；在线合并服务端结果时不亮）。
    /// generation：本轮轮次号（beginSearch 取得）；不传则新开一轮
    /// 并作废旧轮。轮次已过期时直接回 unavailable，不排队跑重活。
    func searchMine(query: String, accountId: Int, sessionGeneration: Int, authEpoch: Int,
                    offset: Int = 0, generation: Int? = nil,
                    onCatchUp: ((Bool, PageSourceStamp?) -> Void)? = nil) -> SearchPage {
        let generation = generation ?? beginSearch()
        return queue.sync {
            guard isGenerationCurrent(generation),
                  ownerIsCurrent(accountId: accountId, sessionGeneration: sessionGeneration, authEpoch: authEpoch),
                  let source = PageSourceStamp.capture(accountId: accountId) else {
                if cursorReceipt?.key.searchGeneration == generation { cursorReceipt = nil }
                return .unavailable
            }
            let result = searchMineLocked(query: query, accountId: accountId, sessionGeneration: sessionGeneration,
                                          authEpoch: authEpoch, offset: max(0, offset), generation: generation, source: source,
                                          onCatchUp: onCatchUp)
            let physicalCurrent = query.trimmed.isEmpty || BearyTagPath.searchQuery(query) != nil
                || validateOpenConnection(accountId: accountId)
            guard result.outcome != .unavailable, source.isCurrentOnIndexQueue(), physicalCurrent,
                  isGenerationCurrent(generation),
                  ownerIsCurrent(accountId: accountId, sessionGeneration: sessionGeneration, authEpoch: authEpoch) else {
                if cursorReceipt?.key.searchGeneration == generation { cursorReceipt = nil }
                // The failure may have quarantined a still-retained handle.
                // Never inspect its metadata (including a blank-query failure).
                if physicalCurrent, !query.trimmed.isEmpty, BearyTagPath.searchQuery(query) == nil,
                   isGenerationCurrent(generation), source.isCurrentOnIndexQueue(),
                   ownerIsCurrent(accountId: accountId, sessionGeneration: sessionGeneration, authEpoch: authEpoch),
                   connectionMatchesPath(accountId: accountId), storedRevision() == source.revision {
                    retryRebuildAccountId = accountId
                }
                return .unavailable
            }
            return result
        }
    }

    private func ownerIsCurrent(accountId: Int, sessionGeneration: Int, authEpoch: Int) -> Bool {
        accountId == (SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId)
            && sessionGeneration == SessionManager.shared.currentSessionGeneration
            && authEpoch == BearyAPI.shared.authEpoch // local-first: allow read-only local auth epoch; no request
    }

    /// 「修复数据」第二步：无条件重建本人日记索引（设置页存储与数据组）。
    /// 与搜索路径的区别：不看修订号/指纹快查，清掉已存指纹后按当前
    /// 本地归档快照全量重建（完整归档优先，部分归档只索引可读日，
    /// 暗格/上锁篇同搜索口径不进索引）。归档读不出（无可读日）
    /// 时不清空旧索引、不记修订号，返回 false——下次搜索仍会重试
    /// 重建，不把「没建」误报成「已重建」。同步调用，调用方须在
    /// 后台队列调；内部串行队列与搜索共用，不与搜索并发写库。
    func rebuildIndexForRepair(accountId: Int, sessionGeneration: Int, authEpoch: Int,
                               shouldContinue: @escaping () -> Bool) -> Bool {
        queue.sync {
            guard shouldContinue(),
                  ownerIsCurrent(accountId: accountId, sessionGeneration: sessionGeneration, authEpoch: authEpoch),
                  let source = PageSourceStamp.capture(accountId: accountId) else { return false }
            func current() -> Bool {
                shouldContinue() && source.isCurrentForPresentation()
                    && ownerIsCurrent(accountId: accountId, sessionGeneration: sessionGeneration,
                                      authEpoch: authEpoch)
            }
            guard current() else { return false }
            cursorReceipt = nil
            guard openIfNeeded(accountId: accountId, source: source, sessionGeneration: sessionGeneration, authEpoch: authEpoch),
                  current() else { return false }
            let revision = source.revision
            // 标记缺失也重建（2026-12-14 搜索恒空）：本地优先后整批同步
            // 不再写标记，标记一旦没了旧口径连修复都救不回来。无标记只
            // 索引可读日并记部分态，不写标记、不把半截盘认完整。
            let loaded: [Entry]?
            let partial: Bool
            if BearyEntrySyncStore.isArchiveComplete(accountId: accountId),
               let entries = BearyEntrySyncStore.loadAllEntries(accountId: accountId) {
                loaded = entries
                partial = false
            } else if let entries = BearyEntrySyncStore.loadReadableEntries(accountId: accountId, requireCompletionMarker: false) {
                loaded = entries
                partial = true
            } else {
                loaded = nil
                partial = false
            }
            guard let loaded = loaded, current(),
                  BearyEntrySyncStore.archiveRevision(accountId: accountId) == revision else { return false }
            let visible = loaded.filter(Self.isSearchEligible)
            // Preserve the atomic writer, maintenance admission and source stamp.
            guard rebuildIfNeeded(entries: visible, revision: revision, partialArchive: partial,
                                  forceRebuild: true, isCancelled: { !current() }) else { return false }
            // Metadata must come from the same verified physical connection.
            guard validateOpenConnection(accountId: accountId), source.isCurrentOnIndexQueue(),
                  current(), storedRevision() == revision, storedPartialArchive() == partial else { return false }
            if retryRebuildAccountId == accountId { retryRebuildAccountId = nil }
            // A partial index can serve search, but is not a whole-storage receipt.
            return !partial && current() && source.isCurrentOnIndexQueue()
                && validateOpenConnection(accountId: accountId)

        }
    }

    // Reading this key proves the same in-process index and unchanged known
    // storage stamps. It does not repair the existing index publication
    // protocol or allow a stale/partial/unknown index to authorize reuse.
    private func cursorKey(query: String, accountId: Int, sessionGeneration: Int,
                           authEpoch: Int, generation: Int, revision: Int) -> CursorKey? {
        guard revision > 0, isGenerationCurrent(generation),
              ownerIsCurrent(accountId: accountId, sessionGeneration: sessionGeneration, authEpoch: authEpoch),
              openAccountId == accountId, let db,
              let publication = BearyPeoplePublicationFence.shared.current(),
              BearyEntrySyncStore.archiveRevision(accountId: accountId) == revision,
              storedRevision() == revision, storedPartialArchive() == false,
              storedSchemaVersion() == currentSchemaVersion,
              let fingerprint = storedFingerprint(), let count = storedIndexedCount(), count >= 0,
              let url = dbURL(accountId: accountId), let database = FileIdentity.read(url) else { return nil }
        let trashSequence = BearyTrashSyncStore.currentWriteSequence()
        let tombstoneRevision = BearyTombstoneStore.currentPeopleExposureRevision()
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA data_version", -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        let dataVersion = sqlite3_column_int64(stmt, 0)
        guard sqlite3_step(stmt) == SQLITE_DONE,
              BearyPeoplePublicationFence.shared.current() == publication,
              BearyTrashSyncStore.currentWriteSequence() == trashSequence,
              BearyTombstoneStore.currentPeopleExposureRevision() == tombstoneRevision else { return nil }
        return CursorKey(query: query, accountId: accountId, sessionGeneration: sessionGeneration,
                         authEpoch: authEpoch, searchGeneration: generation, revision: revision,
                         publication: publication, trashSequence: trashSequence, tombstoneRevision: tombstoneRevision,
                         connectionGeneration: connectionGeneration, connectionChanges: sqlite3_total_changes(db),
                         dataVersion: dataVersion, database: database, indexFingerprint: fingerprint, indexedCount: count)
    }

    // This stat-only check detects ordinary primary replacements, deletion
    // or corruption writes even if the persistent revision failed to advance.
    // No missing/unreadable metadata qualifies for a fast cursor.
    private func primaryFiles(accountId: Int) -> [PrimaryFile]? {
        guard let dir = BearyEntrySyncStore.accountDir(accountId: accountId),
              let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path),
              names.count <= maxProofRows else { return nil }
        func isDayFile(_ name: String) -> Bool {
            guard name.hasSuffix(".json") else { return false }
            let key = String(name.dropLast(5))
            guard key.count == 10 else { return false }
            let chars = Array(key)
            return chars[4] == "-" && chars[7] == "-"
                && key.prefix(4).allSatisfy({ $0.isNumber })
                && key.dropFirst(5).prefix(2).allSatisfy({ $0.isNumber })
                && key.suffix(2).allSatisfy({ $0.isNumber })
        }
        guard let marker = BearyEntrySyncStore.completionMarkerURL(accountId: accountId),
              let revision = BearyEntrySyncStore.revisionMarkerURL(accountId: accountId) else { return nil }
        var files: [PrimaryFile] = []
        let selected = names.filter(isDayFile).sorted()
            + [marker.lastPathComponent, revision.lastPathComponent]
        for name in selected {
            guard let identity = FileIdentity.read(dir.appendingPathComponent(name)) else { return nil }
            files.append(PrimaryFile(name: name, identity: identity))
        }
        return files
    }

    /// Strict primary proof is paid only when the user actually requests the
    /// next page. Do not cache Entry/text, backup or ambiguous duplicate rows.
    private func provePrimaryForCursor(_ receipt: CursorReceipt) -> PrimaryProof? {
        let key = receipt.key
        guard let files = primaryFiles(accountId: key.accountId),
              let markerURL = BearyEntrySyncStore.completionMarkerURL(accountId: key.accountId),
              let markerData = FileManager.default.contents(atPath: markerURL.path),
              let marker = BearyEntrySyncStore.strictLocalCompletionMarker(from: markerData),
              marker.entryCount <= maxProofRows,
              let rows = BearyEntrySyncStore.strictPeopleProjectionEntries(accountId: key.accountId,
                    expectedPublication: key.publication), rows.count == marker.entryCount,
              let trash = BearyTrashSyncStore.strictPeopleTrashIds(accountId: key.accountId,
                    expectedSequence: key.trashSequence, expectedPublication: key.publication),
              let tombstones = BearyTombstoneStore.strictPeopleBlockedIds(accountId: key.accountId) else { return nil }
        var allIDs = Set<String>()
        var eligibleIDs = Set<String>()
        let blocked = trash.union(tombstones)
        for row in rows {
            guard let id = row.id, !id.isEmpty, allIDs.insert(id).inserted, !row.isPlaceholder else { return nil }
            if Self.isSearchEligible(row) {
                guard !blocked.contains(id) else { return nil }
                eligibleIDs.insert(id)
            }
        }
        // The current FTS table must contain exactly the proved live visible
        // IDs once each. This still is not an atomic text-index receipt (#19):
        // we use the same SQLite predicate/rank and decline the optimization
        // for mismatched membership or failed SQLite reads.
        guard eligibleIDs.count == key.indexedCount,
              let db, let indexedIDs = strictIndexedIDs(db: db, count: key.indexedCount),
              indexedIDs == eligibleIDs,
              receipt.rawIDs.intersection(eligibleIDs) == receipt.seenIDs,
              primaryFiles(accountId: key.accountId) == files,
              cursorKey(query: key.query, accountId: key.accountId, sessionGeneration: key.sessionGeneration,
                        authEpoch: key.authEpoch, generation: key.searchGeneration, revision: key.revision) == key
        else { return nil }
        return PrimaryProof(files: files, eligibleIDs: eligibleIDs)
    }

    private func strictIndexedIDs(db: OpaquePointer, count: Int, limitProof: Bool = true,
                                  isCancelled: () -> Bool = { false },
                                  recordRowID: ((String, Int64) -> Void)? = nil) -> Set<String>? {
        guard !limitProof || count <= maxProofRows else { return nil }
        let sql = recordRowID == nil ? "SELECT entry_id FROM mine_fts" : "SELECT entry_id, rowid FROM mine_fts"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        var ids = Set<String>()
        var step = sqlite3_step(stmt)
        while step == SQLITE_ROW {
            if ids.count % 16 == 0, isCancelled() { return nil }
            guard let text = sqlite3_column_text(stmt, 0) else { return nil }
            let id = String(cString: text)
            guard !id.isEmpty, ids.insert(id).inserted, ids.count <= count else { return nil }
            if let recordRowID {
                guard sqlite3_column_type(stmt, 1) == SQLITE_INTEGER else { return nil }
                recordRowID(id, sqlite3_column_int64(stmt, 1))
            }
            step = sqlite3_step(stmt)
        }
        return step == SQLITE_DONE && ids.count == count && !isCancelled() ? ids : nil
    }

    private func searchMineLocked(query: String, accountId: Int, sessionGeneration: Int, authEpoch: Int,
                                  offset: Int, generation: Int, source: PageSourceStamp, allowCursor: Bool = true, allowZeroHeal: Bool = true,
                                  onCatchUp: ((Bool, PageSourceStamp?) -> Void)? = nil) -> SearchPage {
        // 排队期间已被新一轮/敲键作废：直接回空，不读盘、不查库，
        // 把串行队列让给最新一轮（调用方另有序号守卫丢弃本回包）。
        guard isGenerationCurrent(generation) else { return .unavailable }
        // 游客搜本地桶（与合集/记忆读 -1 桶同口径）；退出登录后
        // currentUser 为 nil 同样落 -1，不会串到上一账号的索引文件。
        // Do not recapture a replacement account after work was queued.
        guard ownerIsCurrent(accountId: accountId, sessionGeneration: sessionGeneration, authEpoch: authEpoch)
        else { return .unavailable }
        // 纯标点查询没有 FTS token（ftsPhraseQuery 为 nil），不直接判空：
        // 下面改走 LIKE 子串兜底，正文里真有该标点串时照样搜得到。
        let phrase = ftsPhraseQuery(query)
        guard !query.trimmed.isEmpty else { return .available([], partialArchive: false, source: source) }
        if let tag = BearyTagPath.searchQuery(query) {
            // Explicit # filters use the admitted live archive, not an FTS
            // substring that could confuse Books with Bookstore. No second index.
            cursorReceipt = nil
            let proof = BearyEntrySyncStore.RowSnapshot(publication: source.publication,
                trash: source.trashSequence, tombstones: source.tombstoneRevision)
            guard source.isCurrentOnIndexQueue(),
                  let local = BearyTagStats.strictProjection(accountId: accountId, proof: proof)
            else { return .unavailable }
            var seen = Set<String>()
            var matches: [Entry] = []
            for (index, entry) in local.entries.enumerated() {
                if index % 16 == 0, !isGenerationCurrent(generation) { return .unavailable }
                guard entry.isContentExposable, let id = entry.id, !id.isEmpty,
                      (entry.tags ?? []).contains(where: { BearyTagPath.matchesBranch($0, query: tag) }),
                      seen.insert(id).inserted else { continue }
                matches.append(entry)
            }
            matches.sort {
                if ($0.createdAt ?? 0) != ($1.createdAt ?? 0) { return ($0.createdAt ?? 0) > ($1.createdAt ?? 0) }
                return ($0.id ?? "") > ($1.id ?? "")
            }
            let page = Array(matches.dropFirst(offset).prefix(pageSize))
            guard source.isCurrentOnIndexQueue(), isGenerationCurrent(generation),
                  ownerIsCurrent(accountId: accountId, sessionGeneration: sessionGeneration, authEpoch: authEpoch),
                  !page.isEmpty || local.complete else { return .unavailable }
            return .available(page, partialArchive: !local.complete, source: source)
        }
        guard openIfNeeded(accountId: accountId, source: source, sessionGeneration: sessionGeneration, authEpoch: authEpoch) else { return .unavailable }
        // 修订号快查：修订号与上次见到的不一致时才读全量、算指纹重建，
        // 否则跳过全量读盘与全量指纹，只查 FTS + 按 id 取命中。
        // 标记不再作硬门（2026-12-14 搜索恒空）：搜索已无服务端兜底，
        // 本地优先后整批同步不再写标记，标记缺失/账号不符时旧口径恒
        // 返回空且无恢复路径。无标记改读本账号目录可读日建部分索引
        // （partialArchive=true 亮横幅），不写标记、不认完整。
        // 注意 isArchiveComplete 只认标记：标记在但全量读盘失败（任一日
        // 不可恢复／总数对不上）同样是部分态，判定在下面读盘处做。
        let markerComplete = source.markerComplete
        let revision = source.revision
        guard source.isCurrentOnIndexQueue() else { return .unavailable }
        var loadedEntries: [Entry]? = nil
        // 本次结果是否只来自部分归档：读盘时定；修订号未变时读上次建索引
        // 时存下的值（与索引内容一致——索引即按该快照所建）；重建失败时
        // 沿用存下的旧值（索引仍是旧快照），下次搜索重试读盘重建。
        var partialArchive = storedPartialArchive() ?? false
        // 指纹缺失＝索引表已被删空重建（如分词方案升级）却还没回填：
        // 修订号相等也不能跳过，否则查空表恒无结果（142 搜索罢工）。
        // 标记刚丢（上次索引是完整态、本次标记不完整）修订号可能没变，
        // 也须重读降级为部分态，否则横幅与索引口径对不上。
        let markerJustLost = !markerComplete && storedPartialArchive() != true && storedFingerprint() != nil
        let markerJustRecovered = markerComplete && storedPartialArchive() == true
        // 索引行数与建索引时记下的篇数对不上（表被删空/半截写入/文件被
        // 换过）时修订号相等也不能跳过，否则查空表恒无结果。
        let revisionChanged = storedRevision() != revision
        let repairRequested = retryRebuildAccountId == accountId
        let indexUsable = !repairRequested && storedSchemaVersion() == currentSchemaVersion
            && storedFingerprint() != nil && storedRevision() != nil
            && storedPartialArchive() != nil && !indexedCountMismatch()
        if revisionChanged || !indexUsable || markerJustLost || markerJustRecovered {
            if revisionChanged && indexUsable && !markerJustLost && !markerJustRecovered {
                // 同步期间修订号频变（2026-12-21 搜索卡死）：旧索引还
                // 可用时先查旧索引出结果，不在本轮全量读盘+全量指纹；
                // 追平排到后台（见 scheduleCatchUp），打字新轮会作废
                // 追平、停手后排的那轮跑完即追平。刚删/上锁/进暗格的
                // 篇仍由下面取回时的可见性过滤挡住，不露摘要。
                scheduleCatchUp(accountId: accountId, sessionGeneration: sessionGeneration,
                                authEpoch: authEpoch, generation: generation, completion: onCatchUp)
                // A stale index cannot authorize a current page or end.
                return onCatchUp == nil ? .unavailable : .awaitingIndex(source: source)
            } else if markerComplete, let entries = BearyEntrySyncStore.loadAllEntries(accountId: accountId) {
                // 暗格篇不进索引（2026-12-09 暗格）：先滤再建索引，指纹随之变，
                // 放进暗格即触发重建；结果循环里再滤一道，防陈旧索引漏暗格篇。
                // 上锁篇同样不进索引（2026-12-11 日记上锁）：搜索摘要不得露锁住的内容。
                let visibleEntries = entries.filter(Self.isSearchEligible)
                guard rebuildIfNeeded(entries: visibleEntries, revision: revision, partialArchive: false,
                                      forceRebuild: repairRequested,
                                      isCancelled: { !self.isGenerationCurrent(generation) || !source.isCurrentForPresentation() || !self.ownerIsCurrent(accountId: accountId, sessionGeneration: sessionGeneration, authEpoch: authEpoch) }) else { return .unavailable }
                if repairRequested { retryRebuildAccountId = nil }
                partialArchive = false
                loadedEntries = visibleEntries
            } else if let partialEntries = BearyEntrySyncStore.loadReadableEntries(accountId: accountId, requireCompletionMarker: false) {
                // 部分归档：全量读盘失败，但标记账号相符且至少一日可读——
                // 只对可读日建索引（坏日排除在索引外、不参与计数），不复用
                // loadAllEntries「总数对不上即整体 nil」的口径；归档损坏
                // （无可读日）时 loadReadableEntries 返回 nil，仍走空结果
                // fail-closed。
                // 暗格篇不进索引（2026-12-09 暗格）：先滤再建索引（与完整态同口径）。
                // 上锁篇同样不进索引（2026-12-11 日记上锁）。
                let visiblePartialEntries = partialEntries.filter(Self.isSearchEligible)
                guard rebuildIfNeeded(entries: visiblePartialEntries, revision: revision, partialArchive: true,
                                      forceRebuild: repairRequested,
                                      isCancelled: { !self.isGenerationCurrent(generation) || !source.isCurrentForPresentation() || !self.ownerIsCurrent(accountId: accountId, sessionGeneration: sessionGeneration, authEpoch: authEpoch) }) else { return .unavailable }
                if repairRequested { retryRebuildAccountId = nil }
                partialArchive = true
                loadedEntries = visiblePartialEntries
            } else {
                // 无可读日：清掉旧索引防幽灵命中（归档已空/全坏时旧行
                // 不得再露摘要），记部分态与当前修订号，下次修订号变了
                // 再重读。真空归档（标记在、总数 0）走上面 loadAll 空
                // 数组路径，不进这里。
                // 无可读源不是已确认的空库；旧索引不用于本次返回。
                // 不写空索引或修订号，保留原子发布的旧索引供下次重建。
                return .unavailable
            }
        }
        // 只搜已索引列（title/tags/body）；entry_id 与 created_at 为 UNINDEXED
        // 存量列，不进倒排、只用于取 id 与排序。评论从不入索引、不搜。
        // 2 字及以下查询没有 trigram 可匹配（trigram 只建 3 字子串），走 LIKE
        // 兜底查 title/tags/body；其余走 FTS 短语匹配（MATCH 覆盖三列）。
        // 标题命中加权（2026-12-20 D8）：标题含查询串的排在仅标签/正文
        // 命中的前面，同档内仍按日期新到旧；过期过滤、页大小不变。
        let trimmed = query.trimmed
            .replacingOccurrences(of: "\0", with: "")
        let shortQuery = trimmed.unicodeScalars.count < 3 || phrase == nil
        let key = allowCursor && markerComplete && !partialArchive && indexUsable && !revisionChanged && !markerJustLost && !markerJustRecovered
            ? cursorKey(query: query, accountId: accountId, sessionGeneration: sessionGeneration,
                        authEpoch: authEpoch, generation: generation, revision: revision) : nil
        var prior: CursorReceipt?
        var proof: PrimaryProof?
        if offset > 0, let key, let receipt = cursorReceipt, receipt.key == key,
           receipt.nextOffset == offset, receipt.seenIDs.count == offset,
           let currentProof = receipt.primaryProof ?? provePrimaryForCursor(receipt),
           primaryFiles(accountId: accountId) == currentProof.files {
            prior = receipt
            proof = currentProof
        }
        cursorReceipt = nil
        // 建索引后才过期的篇：入库时还是存活态，查询时按当前时间再挡一道。
        // 过滤放截取之前：按页取（LIMIT 20 OFFSET k），每页先滤掉过期篇，
        // 凑够 20 条有效结果或取不到行为止——首批 20 条全过期也不丢后面的有效匹配。
        let sql = shortQuery
            ? "SELECT entry_id FROM mine_fts WHERE title LIKE ? ESCAPE '\\' OR tags LIKE ? ESCAPE '\\' OR body LIKE ? ESCAPE '\\' ORDER BY (title LIKE ? ESCAPE '\\') DESC, created_at DESC, entry_id DESC LIMIT ? OFFSET ?"
            : "SELECT entry_id FROM mine_fts WHERE mine_fts MATCH ? ORDER BY (title LIKE ? ESCAPE '\\') DESC, created_at DESC, entry_id DESC LIMIT ? OFFSET ?"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt = stmt else { return .unavailable }
        var finalized = false
        defer { if !finalized { sqlite3_finalize(stmt) } }
        func restartWithoutCursor(allowZeroHeal: Bool = true) -> SearchPage {
            sqlite3_finalize(stmt)
            finalized = true
            cursorReceipt = nil
            guard source.isCurrentOnIndexQueue() else { return .unavailable }
            return searchMineLocked(query: query, accountId: accountId, sessionGeneration: sessionGeneration,
                                    authEpoch: authEpoch, offset: offset, generation: generation, source: source, allowCursor: false, allowZeroHeal: allowZeroHeal, onCatchUp: onCatchUp)
        }
        // 参数位：短查询 pattern×4（title/tags/body 命中＋标题加权）＋LIMIT，
        // FTS phrase＋pattern（标题加权）＋LIMIT；OFFSET 恒在末位。
        let pattern = "%" + escapeLike(trimmed) + "%"
        if shortQuery {
            for index in 1...4 {
                guard bindText(stmt, Int32(index), pattern) else { return .unavailable }
            }
            guard sqlite3_bind_int(stmt, 5, Int32(pageSize)) == SQLITE_OK else { return .unavailable }
        } else if let phrase = phrase {
            guard bindText(stmt, 1, phrase), bindText(stmt, 2, pattern),
                  sqlite3_bind_int(stmt, 3, Int32(pageSize)) == SQLITE_OK else { return .unavailable }
        } else { return .unavailable }
        // 短查询 OFFSET 在第 6 位、FTS 查询在第 4 位；其余绑定在循环外一次绑好，
        // sqlite3_reset 不清绑定，循环内只需重绑 offset。
        let offsetParam = shortQuery ? 6 : 4
        var results: [Entry] = []
        // 搜索去重（issue 7）：FTS5 表对 entry_id 无唯一约束，索引行重复时
        // 同一篇会多次命中；结果集按 id 去重（首个为准），重复命中不占
        // offset 名额、不进结果，翻页 offset 只计有效去重命中。
        var seenIds = prior?.seenIDs ?? []
        var skipped = prior == nil ? 0 : offset
        var ftsOffset = prior?.rawOffset ?? 0
        var rawIDs = prior?.rawIDs ?? []
        var resumable = key != nil
        // Rebuilt source snapshot already resides in memory. Index once
        // rather than filter the whole corpus for every SQLite batch.
        let loadedById = loadedEntries.map { loaded in
            Dictionary(loaded.compactMap { entry in entry.id.map { ($0, entry) } },
                       uniquingKeysWith: { _, latest in latest })
        }
        while results.count < pageSize {
            // 翻页取回中途被作废即停，不再逐页读盘。
            guard isGenerationCurrent(generation) else { return .unavailable }
            // 先 reset 再 bind：step 到 DONE 后未 reset 就 bind 会得
            // SQLITE_MISUSE、offset 绑不上，下一轮重查同一页——命中
            // 不足一页时死循环堵死串行队列，搜索恒无结果（2026-12-21）。
            let reset = sqlite3_reset(stmt)
            let bound = sqlite3_bind_int64(stmt, Int32(offsetParam), Int64(ftsOffset))
            if reset != SQLITE_OK || bound != SQLITE_OK {
                if prior != nil { return restartWithoutCursor() }
                return .unavailable
            }
            var rawPage: [String?] = []
            var step = sqlite3_step(stmt)
            while step == SQLITE_ROW {
                rawPage.append(sqlite3_column_text(stmt, 0).map { String(cString: $0) })
                step = sqlite3_step(stmt)
            }
            if step != SQLITE_DONE || rawPage.contains(where: { $0 == nil || $0?.isEmpty == true }) {
                if prior != nil { return restartWithoutCursor() }
                return .unavailable
            }
            let pageIds = rawPage.compactMap { $0 }
            guard !pageIds.isEmpty else { break }
            // 命中取回：刚重建过时手头已有全量快照，直接按 id 挑；否则只读
            // 命中 id 所在的日文件（最新日优先、找齐即停），不读全量。
            let pageEntries: [Entry]
            if let loaded = loadedById {
                pageEntries = Set(pageIds).compactMap { loaded[$0] }
            } else {
                // 命中取回：部分态走容错取回（坏日跳过不判 nil），与建索引的
                // 可读日快照同口径；完整态仍走严格取回（任一日坏即整体空）。
                let loaded = partialArchive
                    ? BearyEntrySyncStore.loadReadableEntries(accountId: accountId, byIds: Set(pageIds))
                    : BearyEntrySyncStore.loadEntries(accountId: accountId, byIds: Set(pageIds))
                guard let loaded = loaded else {
                    if prior != nil { return restartWithoutCursor() }
                    return .unavailable
                }
                pageEntries = loaded
            }
            var pageById: [String: Entry] = [:]
            pageById.reserveCapacity(pageEntries.count)
            for entry in pageEntries {
                if let id = entry.id {
                    pageById[id] = entry
                }
            }
            // The indexed rows were built from these IDs. If the current
            // strict read cannot find one, the result set is not proven.
            guard Set(pageIds).isSubset(of: Set(pageById.keys)) else {
                if prior != nil { return restartWithoutCursor() }
                return .unavailable
            }
            // 建索引后才过期的篇：入库时还是存活态，查询时按当前时间再挡一道。
            // 过滤放截取之前：每页先取命中 id、按 id 取回正文再滤掉过期篇，
            // 凑够 20 条有效结果或取不到行为止——首批 20 条全过期也不丢
            // 后面的有效匹配。
            for rawID in rawPage {
                // Only consume a row when the loop visits it. The last
                // SQLite batch may contain unused hits after the page fills.
                ftsOffset += 1
                guard let id = rawID else { continue }
                if resumable && ftsOffset <= maxCursorRows { rawIDs.insert(id) }
                else { resumable = false }
                let entry = pageById[id]
                let eligible = entry.map(Self.isSearchEligible) ?? false
                if let proof, proof.eligibleIDs.contains(id) != eligible {
                    // Never infer a vanished/locked ID or an empty page from
                    // a prior cursor when the current read disagrees.
                    return restartWithoutCursor()
                }
                guard eligible, let entry else { continue }
                // Deduplicate the skipped prefix too, before counting offset.
                guard seenIds.insert(id).inserted else { continue }
                if skipped < offset {
                    skipped += 1
                    continue
                }
                results.append(entry)
                if results.count >= pageSize { break }
            }
        }
        if let proof, let key {
            guard primaryFiles(accountId: accountId) == proof.files,
                  cursorKey(query: query, accountId: accountId, sessionGeneration: sessionGeneration,
                    authEpoch: authEpoch, generation: generation, revision: revision) == key
            else { return restartWithoutCursor() }
        }
        if resumable, let key, results.count == pageSize, seenIds.count == offset + results.count,
           ftsOffset <= maxCursorRows,
           cursorKey(query: query, accountId: accountId, sessionGeneration: sessionGeneration,
                     authEpoch: authEpoch, generation: generation, revision: revision) == key {
            cursorReceipt = CursorReceipt(key: key, nextOffset: offset + results.count,
                                          rawOffset: ftsOffset, rawIDs: rawIDs, seenIDs: seenIds, primaryProof: proof)
        }
        // 零命中自愈（2026-12-16 搜索恒空）：索引与活盘对不上时 FTS/LIKE
        // 会恒空且修订号相等不再重建。首批零命中时直扫活盘可见篇做子串
        // 匹配——扫到命中说明索引已过期，当场按活盘快照重建并返回直扫
        // 结果；扫不到才是真无结果。只在零命中时付一次读盘代价。
        // 同一修订号只自愈直扫一次（2026-12-21 搜索卡死）：扫完确认
        // 真无结果（或已重建）后，后续零命中直接回空，不再每轮
        // 全量读盘+逐篇子串直扫；修订号变了才重新允许直扫一次。
        if results.isEmpty && offset == 0
            && !(zeroHitHealQuery == trimmed && zeroHitHealSource == source) {
            guard allowZeroHeal, isGenerationCurrent(generation) else { return .unavailable }
            var scanVisible: [Entry]? = loadedEntries
            var scanPartial = partialArchive
            if scanVisible == nil {
                if markerComplete, let all = BearyEntrySyncStore.loadAllEntries(accountId: accountId) {
                    scanVisible = all.filter(Self.isSearchEligible)
                    scanPartial = false
                } else if let readable = BearyEntrySyncStore.loadReadableEntries(accountId: accountId, requireCompletionMarker: false) {
                    scanVisible = readable.filter(Self.isSearchEligible)
                    scanPartial = true
                }
            }
            if let visible = scanVisible {
                // 直扫口径与索引一致：标题/标签/正文（含转写）命中，评论不搜；
                // Only decide whether to rebuild. The index owns ordering and pagination.
                var found = false
                for (index, entry) in visible.enumerated() {
                    if index % 16 == 0, !isGenerationCurrent(generation) {
                        return .unavailable
                    }
                    if (entry.title ?? "").localizedCaseInsensitiveContains(trimmed)
                        || (entry.tags ?? []).contains(where: { $0.localizedCaseInsensitiveContains(trimmed) })
                        || BearySearchBody.matches(trimmed, content: entry.content ?? "",
                                                   transcript: transcriptText(for: entry)) {
                        found = true
                        break
                    }
                }
                guard isGenerationCurrent(generation) else { return .unavailable }
                if !found {
                    guard !scanPartial, source.isCurrentOnIndexQueue() else { return .unavailable }
                    // A zero result only proves this exact query and source.
                    zeroHitHealQuery = trimmed
                    zeroHitHealSource = source
                } else {
                    // 指纹可能与活盘一致但表内容已脱节（同篇数 stale）：
                    // 同事务强制真重建，不提前删掉上一代指纹。
                    guard rebuildIfNeeded(entries: visible, revision: revision, partialArchive: scanPartial,
                                          forceRebuild: true, isCancelled: { !self.isGenerationCurrent(generation) || !source.isCurrentForPresentation() || !self.ownerIsCurrent(accountId: accountId, sessionGeneration: sessionGeneration, authEpoch: authEpoch) }) else { return .unavailable }
                    // Re-query the newly committed index, using its exact
                    // ordering and pagination instead of a different direct-scan prefix.
                    return restartWithoutCursor(allowZeroHeal: false)
                }
            } else { return .unavailable }
        }
        guard !results.isEmpty || !partialArchive else { return .unavailable }
        return .available(results, partialArchive: partialArchive, source: source)
    }

    // MARK: - 索引维护

    /// 修订号变后的后台追平：延迟一小段再跑，打字期间新轮搜索会
    /// bump 轮次、本轮追平排到时查到过期直接作废（新轮搜索会再排）；
    /// 停手后排的那轮把索引增量追平到最新修订号。追平中途同样查
    /// 轮次，过期即回滚停手，不堵住最新一轮搜索。读盘失败不清空
    /// 旧索引、不记修订号，下次搜索再排。
    /// 须在索引队列内调用（catchUpScheduled 只在队列内读写）。
    private func scheduleCatchUp(accountId: Int, sessionGeneration: Int, authEpoch: Int, generation: Int,
                                 completion: ((Bool, PageSourceStamp?) -> Void)?) {
        // During a burst, keep one scheduled rebuild but replace its
        // request with the newest query generation, not a cancelled one.
        pendingCatchUp = CatchUpTicket(accountId: accountId, sessionGeneration: sessionGeneration,
                                       authEpoch: authEpoch, generation: generation, completion: completion)
        guard !catchUpScheduled else { return }
        catchUpScheduled = true
        queue.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self = self else { return }
            self.catchUpScheduled = false
            guard let pending = self.pendingCatchUp else { return }
            self.pendingCatchUp = nil
            let (accountId, sessionGeneration, authEpoch, generation) =
                (pending.accountId, pending.sessionGeneration, pending.authEpoch, pending.generation)
            var successfulSource: PageSourceStamp?
            defer {
                if let completion = pending.completion {
                    let receipt = successfulSource
                    DispatchQueue.main.async { completion(receipt != nil, receipt) }
                }
            }
            guard self.isGenerationCurrent(generation),
                  self.ownerIsCurrent(accountId: accountId, sessionGeneration: sessionGeneration, authEpoch: authEpoch)
            else { return }
            guard let source = PageSourceStamp.capture(accountId: accountId),
                  self.openIfNeeded(accountId: accountId, source: source, sessionGeneration: sessionGeneration, authEpoch: authEpoch) else { return }
            let revision = source.revision
            if self.storedRevision() == revision, self.retryRebuildAccountId != accountId {
                if self.storedSchemaVersion() == self.currentSchemaVersion,
                   !self.indexedCountMismatch(), self.storedPartialArchive() != nil,
                   self.storedFingerprint() != nil, source.isCurrentOnIndexQueue(),
                   self.validateOpenConnection(accountId: accountId) {
                    successfulSource = source
                }
                return
            }
            let loaded: [Entry]?
            let partial: Bool
            if source.markerComplete,
               let entries = BearyEntrySyncStore.loadAllEntries(accountId: accountId) {
                loaded = entries
                partial = false
            } else if let entries = BearyEntrySyncStore.loadReadableEntries(accountId: accountId, requireCompletionMarker: false) {
                loaded = entries
                partial = true
            } else {
                loaded = nil
                partial = false
            }
            guard let loaded = loaded, source.isCurrentOnIndexQueue() else { return }
            let visible = loaded.filter(Self.isSearchEligible)
            let rebuilt = self.rebuildIfNeeded(entries: visible, revision: revision, partialArchive: partial,
                                                forceRebuild: self.retryRebuildAccountId == accountId, isCancelled: {
                !self.isGenerationCurrent(generation)
                    || !source.isCurrentForPresentation()
                    || !self.ownerIsCurrent(accountId: accountId, sessionGeneration: sessionGeneration, authEpoch: authEpoch)
            })
            if rebuilt, self.validateOpenConnection(accountId: accountId), source.isCurrentOnIndexQueue(), self.isGenerationCurrent(generation),
               self.ownerIsCurrent(accountId: accountId, sessionGeneration: sessionGeneration, authEpoch: authEpoch) {
                if self.retryRebuildAccountId == accountId { self.retryRebuildAccountId = nil }
                successfulSource = source
            }
        }
    }

    /// 注销清索引（本地化批4支14）：关掉正开着的该账号库（不关
    /// 直接删文件，SQLite 句柄还握着已删 inode、在途搜索会把正文
    /// 命中继续递出），再删库文件与 WAL/SHM/journal 边车。走内部
    /// 串行队列同步执行，与搜索互斥；清完才返回，注销标记清除前
    /// 索引已不在盘上。
    @discardableResult
    func purge(accountId: Int) -> Bool {
        // 作废在途/排队轮次。所有逻辑账号现在共用同一物理索引桶。
        cancelSearches()
        return queue.sync {
            cursorReceipt = nil
            connectionGeneration &+= 1
            zeroHitHealQuery = nil
            zeroHitHealSource = nil
            pendingCatchUp = nil
            if retryRebuildAccountId == accountId { retryRebuildAccountId = nil }
            // The handle may have lost its logical owner during quarantine,
            // but still exists. Do not remove its sidecars underneath it.
            if db != nil {
                if let existingOwner = openAccountId, !connectionMatchesPath(accountId: existingOwner) {
                    requiresCleanSidecars = true
                }
                guard closeConnection() else { return false }
            }
            guard let url = physicalDBURL(accountId: accountId) else { return false }
            var fullyRetired = true
            for suffix in ["", "-wal", "-shm", "-journal"] {
                let fileURL = URL(fileURLWithPath: url.path + suffix)
                switch DatabasePathState.read(fileURL) {
                case .missing: continue
                case .regular:
                    do { try FileManager.default.removeItem(at: fileURL) }
                    catch { fullyRetired = false }
                case .invalid:
                    fullyRetired = false
                }
                if DatabasePathState.read(fileURL) != .missing { fullyRetired = false }
            }
            if fullyRetired { requiresCleanSidecars = false }
            return fullyRetired
        }
    }

    /// FTS 索引含标题正文全文、可由本地归档重建，不进设备备份。
    /// db 与 sidecar（-wal/-shm/-journal，事务中才出现）都设；
    /// 打开后与重建提交后各补一次，启动 sweep 再兜存量。
    private func excludeIndexFromBackup(accountId: Int) {
        guard let url = dbURL(accountId: accountId) else { return }
        for suffix in ["", "-wal", "-shm", "-journal"] {
            FileManager.excludeFromBackup(URL(fileURLWithPath: url.path + suffix))
        }
    }

    private func dbURL(accountId: Int) -> URL? {
        BearyPaths.appSupport?
            .appendingPathComponent("beary_mine_search_-1.sqlite3")
    }

    // Resolve only the parent: the database itself must never be a symlink.
    private func physicalDBURL(accountId: Int) -> URL? {
        guard let url = dbURL(accountId: accountId) else { return nil }
        return url.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(url.lastPathComponent)
    }

    private func sidecarsAreSafe(_ url: URL, requireMissing: Bool) -> Bool {
        for suffix in ["-wal", "-shm", "-journal"] {
            switch DatabasePathState.read(URL(fileURLWithPath: url.path + suffix)) {
            case .missing: continue
            case .regular where !requireMissing: continue
            default: return false
            }
        }
        return true
    }

    private func sqliteHandleMatchesPath(_ handle: OpaquePointer, url: URL, inode: DatabaseInode) -> Bool {
        guard DatabasePathState.read(url) == .regular(inode) else { return false }
        var moved: Int32 = 1
        guard sqlite3_file_control(handle, "main", SQLITE_FCNTL_HAS_MOVED, &moved) == SQLITE_OK,
              moved == 0 else { return false }
        return DatabasePathState.read(url) == .regular(inode)
    }

    private func connectionMatchesPath(accountId: Int) -> Bool {
        guard openAccountId == accountId, let db, let openInode,
              let url = physicalDBURL(accountId: accountId) else { return false }
        return sqliteHandleMatchesPath(db, url: url, inode: openInode)
            && sidecarsAreSafe(url, requireMissing: false)
    }

    @discardableResult
    private func closeConnection() -> Bool {
        cursorReceipt = nil
        connectionGeneration &+= 1
        zeroHitHealQuery = nil
        zeroHitHealSource = nil
        openAccountId = nil
        openInode = nil
        if let db {
            // Closing a moved WAL connection can itself touch sidecar names.
            // Quarantine the handle (no statements, no owner) until no
            // ambiguous sidecar exists; do not delete anything to unblock it.
            if requiresCleanSidecars {
                guard let url = physicalDBURL(accountId: SessionManager.localAccountId),
                      sidecarsAreSafe(url, requireMissing: true) else { return false }
            }
            guard sqlite3_close(db) == SQLITE_OK else { return false }
            self.db = nil
        }
        return true
    }

    private func validateOpenConnection(accountId: Int) -> Bool {
        guard db != nil, openAccountId == accountId else { return false }
        guard connectionMatchesPath(accountId: accountId) else {
            requiresCleanSidecars = true
            closeConnection()
            return false
        }
        return true
    }

    private func openIfNeeded(accountId: Int, source: PageSourceStamp, sessionGeneration: Int, authEpoch: Int) -> Bool {
        func sourceIsCurrent() -> Bool {
            source.accountId == accountId && source.isCurrentOnIndexQueue()
                && ownerIsCurrent(accountId: accountId, sessionGeneration: sessionGeneration, authEpoch: authEpoch)
        }
        guard sourceIsCurrent(), let url = physicalDBURL(accountId: accountId) else { return false }
        if let existingOwner = openAccountId, db != nil {
            if connectionMatchesPath(accountId: existingOwner) {
                if existingOwner == accountId { return true }
            } else {
                // A moved database may have sidecars belonging to the old file.
                // Never attach detached journals to a replacement, or delete them.
                requiresCleanSidecars = true
            }
        }
        guard closeConnection(), sourceIsCurrent() else { return false }
        let before = DatabasePathState.read(url)
        // This guard covers movement observed in this process and never
        // creates over a missing base with sidecars. A regular legacy cold
        // database still uses SQLite's existing hot journal recovery.
        // Cross-launch orphan attribution needs shared writer authority.
        guard before != .invalid,
              sidecarsAreSafe(url, requireMissing: requiresCleanSidecars || before == .missing) else { return false }
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOFOLLOW
        guard sqlite3_open_v2(url.path, &handle, flags, nil) == SQLITE_OK, let handle = handle else {
            if let handle { sqlite3_close(handle) }
            return false
        }
        db = handle
        guard case .regular(let inode) = DatabasePathState.read(url),
              (before == .missing || before == .regular(inode)),
              sqliteHandleMatchesPath(handle, url: url, inode: inode),
              sourceIsCurrent() else {
            requiresCleanSidecars = true
            closeConnection()
            return false
        }
        openInode = inode
        openAccountId = accountId
        // Revalidate derived rows and metadata against the actual source,
        // even when a replacement file advertises the old revision.
        if requiresCleanSidecars { retryRebuildAccountId = accountId }
        let schema = """
            CREATE VIRTUAL TABLE IF NOT EXISTS mine_fts \
            USING fts5(entry_id UNINDEXED, title, tags, body, created_at UNINDEXED, tokenize='trigram');
            CREATE TABLE IF NOT EXISTS mine_meta(key TEXT PRIMARY KEY, value TEXT);
            CREATE TABLE IF NOT EXISTS mine_entry_fp(entry_id TEXT PRIMARY KEY, fp TEXT);
            """
        guard sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK,
              validateOpenConnection(accountId: accountId),
              sourceIsCurrent() else {
            closeConnection()
            return false
        }
        requiresCleanSidecars = false
        // 索引可由本地归档重建，不进备份（10 轻微 13）：库文件与
        // WAL/SHM 边车一并排除，免备份里存一份正文索引。
        for suffix in ["", "-wal", "-shm"] {
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var fileURL = URL(fileURLWithPath: url.path + suffix)
            try? fileURL.setResourceValues(values)
        }
        // Schema changes are deferred until a real source batch can be
        // published with its rows and metadata in one transaction. Never
        // destroy a preceding index simply because an old schema was opened.
        excludeIndexFromBackup(accountId: accountId)
        return true
    }

    /// 指纹覆盖 id／created_at／标题／标签／正文／转录：任一改动都触发重建；指纹不变不重建。
    /// 转录取 Entry.transcriptText，缺失时读语音库 sidecar 兜底
    /// （发布 adopt 后 Entry 镜像可能还没写回，sidecar 先有）。
    private struct IndexedRow {
        let id: String
        let title: String
        let tags: String
        let content: String
        let transcript: String
        let createdAt: Int64

        var body: String { transcript.isEmpty ? content : content + "\n" + transcript }

        var fingerprint: String {
            var hash: UInt64 = 0xcbf29ce484222325
            func mix(_ byte: UInt8) {
                hash ^= UInt64(byte)
                hash &*= 0x100000001b3
            }
            // The v6 fingerprint has unambiguous field framing. A literal
            // delimiter in a title/body/tag cannot move data between fields.
            for field in [id, String(createdAt), title, tags, content, transcript] {
                var length = UInt64(field.utf8.count).littleEndian
                withUnsafeBytes(of: &length) { bytes in
                    for byte in bytes { mix(byte) }
                }
                for byte in field.utf8 { mix(byte) }
            }
            return String(format: "%016llx", hash)
        }
    }

    private func indexedRow(for entry: Entry, id: String) -> IndexedRow {
        IndexedRow(id: id, title: entry.title ?? "", tags: searchableTags(for: entry),
                   content: entry.content ?? "", transcript: transcriptText(for: entry),
                   createdAt: Int64(entry.createdAt ?? 0))
    }

    /// 整表指纹 = 逐篇指纹按序 FNV-1a 合成（见 rebuildIfNeeded）。
    private func combinedFingerprint(_ entryFingerprints: [String]) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for fp in entryFingerprints {
            for scalar in fp.unicodeScalars {
                hash ^= UInt64(scalar.value)
                hash &*= 0x100000001b3
            }
            hash ^= 0x1E
            hash &*= 0x100000001b3
        }
        return String(format: "%016llx", hash)
    }

    private func storedFingerprint() -> String? {
        let sql = "SELECT value FROM mine_meta WHERE key = 'fingerprint'"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt = stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW, let text = sqlite3_column_text(stmt, 0) else { return nil }
        return String(cString: text)
    }



    private func storedSchemaVersion() -> String? {
        let sql = "SELECT value FROM mine_meta WHERE key = 'schema_version'"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt = stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW, let text = sqlite3_column_text(stmt, 0) else { return nil }
        return String(cString: text)
    }



    private func storedRevision() -> Int? {
        let sql = "SELECT value FROM mine_meta WHERE key = 'revision'"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt = stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW, let text = sqlite3_column_text(stmt, 0) else { return nil }
        return Int(String(cString: text))
    }



    /// 上次建索引的快照是否只来自部分归档（mine_meta.partial_archive，
    /// "1"/"0"）：与修订号同批存取，修订号未变时读它即知索引内容是完整
    /// 还是部分快照；老版本建的索引无此键，按 false（完整）处理——老版本
    /// 只从完整归档建索引，口径一致。
    private func storedPartialArchive() -> Bool? {
        let sql = "SELECT value FROM mine_meta WHERE key = 'partial_archive'"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt = stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW, let text = sqlite3_column_text(stmt, 0) else { return nil }
        switch String(cString: text) {
        case "1": return true
        case "0": return false
        default: return nil
        }
    }



    /// 建索引时记下的入索引篇数（mine_meta.indexed_count）：与实际行数
    /// 对不上说明索引表与快照脱节（删空/半截/换文件），须重建。
    private func storedIndexedCount() -> Int? {
        let sql = "SELECT value FROM mine_meta WHERE key = 'indexed_count'"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt = stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW, let text = sqlite3_column_text(stmt, 0) else { return nil }
        return Int(String(cString: text))
    }



    private func indexedCountMismatch() -> Bool {
        guard let stored = storedIndexedCount() else {
            // 有指纹却没篇数记录（旧版索引）：无法证明表与快照一致，重建一次补记。
            return storedFingerprint() != nil
        }
        let sql = "SELECT COUNT(*) FROM mine_fts"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt = stmt else { return true }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return true }
        return Int(sqlite3_column_int64(stmt, 0)) != stored
    }

    /// Metadata is part of the same SQLite transaction as indexed rows.
    private func storeMetadata(key: String, value: String) -> Bool {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO mine_meta(key, value) VALUES (?, ?)", -1, &stmt, nil) == SQLITE_OK,
              let stmt else { return false }
        defer { sqlite3_finalize(stmt) }
        return bindText(stmt, 1, key) && bindText(stmt, 2, value) && sqlite3_step(stmt) == SQLITE_DONE
    }

    private func bindText(_ stmt: OpaquePointer, _ index: Int32, _ value: String) -> Bool {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        guard let length = Int32(exactly: value.utf8.count) else { return false }
        return value.withCString { sqlite3_bind_text(stmt, index, $0, length, transient) } == SQLITE_OK
    }

    private func storedEntryFingerprints(isCancelled: () -> Bool = { false }) -> [String: String]? {
        var result: [String: String] = [:]
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT entry_id, fp FROM mine_entry_fp", -1, &stmt, nil) == SQLITE_OK,
              let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        var step = sqlite3_step(stmt)
        while step == SQLITE_ROW {
            if result.count % 16 == 0, isCancelled() { return nil }
            guard let id = sqlite3_column_text(stmt, 0), let fp = sqlite3_column_text(stmt, 1),
                  result[String(cString: id)] == nil else { return nil }
            result[String(cString: id)] = String(cString: fp)
            step = sqlite3_step(stmt)
        }
        return step == SQLITE_DONE && !isCancelled() ? result : nil
    }

    /// One frozen row supplies both per-entry fingerprint and inserted text.
    /// The index's own SQLite publication is atomic; this does not claim a
    /// shared transaction with the primary archive or transcript sidecar.
    private func rebuildIfNeeded(entries: [Entry], revision: Int, partialArchive: Bool,
                                 forceRebuild: Bool = false,
                                 isCancelled: @escaping () -> Bool = { false }) -> Bool {
        cursorReceipt = nil
        let interval = BearyPerf.begin(BearyPerf.Name.searchIndexRebuild)
        defer { BearyPerf.end(interval) }
        var newFingerprints: [String: String] = [:]
        var rows: [String: IndexedRow] = [:]
        var orderedIds: [String] = []
        for (index, entry) in entries.enumerated() {
            if index % 16 == 0, isCancelled() { return false }
            guard let id = entry.id else { continue }
            let row = indexedRow(for: entry, id: id)
            if newFingerprints[id] == nil { orderedIds.append(id) }
            newFingerprints[id] = row.fingerprint
            rows[id] = row
        }
        let fingerprint = combinedFingerprint(orderedIds.compactMap { newFingerprints[$0] })
        guard !isCancelled(), let accountId = openAccountId,
              connectionMatchesPath(accountId: accountId),
              BearyEntrySyncStore.archiveRevision(accountId: accountId) == revision,
              sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK else { return false }
        var committed = false
        defer { if !committed { sqlite3_exec(db, "ROLLBACK", nil, nil, nil) } }
        let stored = storedEntryFingerprints(isCancelled: isCancelled)
        guard !isCancelled() else { return false }
        let schemaVersion = storedSchemaVersion()
        guard let handle = db else { return false }
        // Existing IDs must agree with the fingerprint table before any
        // incremental update. A mismatched table can only be rebuilt whole.
        // Select changed IDs once, in the same order as the previous
        // deletion loop. For a single edit retain the old scan; for a batch,
        // reuse the existing identity scan to avoid repeated UNINDEXED scans.
        var changedIDs: [String] = []
        if !forceRebuild, schemaVersion == currentSchemaVersion, let stored {
            for (index, item) in stored.enumerated() {
                if index % 16 == 0, isCancelled() { return false }
                if newFingerprints[item.key] != item.value { changedIDs.append(item.key) }
            }
        }
        let useRowIDs = changedIDs.count > 1
        let changedSet: Set<String> = useRowIDs ? Set(changedIDs) : []
        var changedRowIDs: [String: Int64] = [:]
        let existingIDs: Set<String>? = stored.flatMap { previous in
            if useRowIDs {
                return strictIndexedIDs(db: handle, count: previous.count, limitProof: false, isCancelled: isCancelled,
                                        recordRowID: { id, rowID in
                    if changedSet.contains(id) { changedRowIDs[id] = rowID }
                })
            }
            return strictIndexedIDs(db: handle, count: previous.count, limitProof: false, isCancelled: isCancelled)
        }
        guard !isCancelled() else { return false }

        // v5 already had the same FTS columns and tokenizer; earlier
        // schemas require DDL in this transaction, not at open time.
        if schemaVersion != "5" && schemaVersion != currentSchemaVersion {
            guard sqlite3_exec(db, "DROP TABLE IF EXISTS mine_fts", nil, nil, nil) == SQLITE_OK,
                  sqlite3_exec(db, "CREATE VIRTUAL TABLE mine_fts USING fts5(entry_id UNINDEXED, title, tags, body, created_at UNINDEXED, tokenize='trigram')", nil, nil, nil) == SQLITE_OK else { return false }
        }
        let fullRebuild = forceRebuild || stored == nil || storedFingerprint() == nil
            || storedIndexedCount() != stored?.count || indexedCountMismatch()
            || existingIDs != stored.map({ Set($0.keys) })
            || schemaVersion != currentSchemaVersion
        if fullRebuild {
            guard sqlite3_exec(db, "DELETE FROM mine_fts", nil, nil, nil) == SQLITE_OK,
                  sqlite3_exec(db, "DELETE FROM mine_entry_fp", nil, nil, nil) == SQLITE_OK else { return false }
        } else if stored != nil {
            let deleteSQL = useRowIDs ? "DELETE FROM mine_fts WHERE rowid = ? AND entry_id = ?"
                : "DELETE FROM mine_fts WHERE entry_id = ?"
            var deletion: OpaquePointer?
            guard sqlite3_prepare_v2(db, deleteSQL, -1, &deletion, nil) == SQLITE_OK,
                  let deletion else { return false }
            defer { sqlite3_finalize(deletion) }
            var deletionFP: OpaquePointer?
            guard sqlite3_prepare_v2(db, "DELETE FROM mine_entry_fp WHERE entry_id = ?", -1, &deletionFP, nil) == SQLITE_OK,
                  let deletionFP else { return false }
            defer { sqlite3_finalize(deletionFP) }
            for (index, id) in changedIDs.enumerated() {
                if index % 16 == 0, isCancelled() { return false }
                guard sqlite3_reset(deletion) == SQLITE_OK, sqlite3_clear_bindings(deletion) == SQLITE_OK else { return false }
                if useRowIDs {
                    guard let rowID = changedRowIDs[id],
                          sqlite3_bind_int64(deletion, 1, rowID) == SQLITE_OK,
                          bindText(deletion, 2, id) else { return false }
                } else {
                    guard bindText(deletion, 1, id) else { return false }
                }
                guard sqlite3_step(deletion) == SQLITE_DONE, sqlite3_changes(handle) == 1,
                      sqlite3_reset(deletionFP) == SQLITE_OK, sqlite3_clear_bindings(deletionFP) == SQLITE_OK,
                      bindText(deletionFP, 1, id), sqlite3_step(deletionFP) == SQLITE_DONE else { return false }
            }
        }
        var insertion: OpaquePointer?
        guard sqlite3_prepare_v2(db, "INSERT INTO mine_fts(entry_id, title, tags, body, created_at) VALUES (?, ?, ?, ?, ?)", -1, &insertion, nil) == SQLITE_OK,
              let insertion else { return false }
        defer { sqlite3_finalize(insertion) }
        var fingerprintStmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO mine_entry_fp(entry_id, fp) VALUES (?, ?)", -1, &fingerprintStmt, nil) == SQLITE_OK,
              let fingerprintStmt else { return false }
        defer { sqlite3_finalize(fingerprintStmt) }
        for (index, item) in newFingerprints.enumerated() where fullRebuild || stored?[item.key] != item.value {
            if index % 16 == 0, isCancelled() { return false }
            guard let row = rows[item.key],
                  sqlite3_reset(insertion) == SQLITE_OK, sqlite3_clear_bindings(insertion) == SQLITE_OK,
                  bindText(insertion, 1, row.id), bindText(insertion, 2, row.title),
                  bindText(insertion, 3, row.tags), bindText(insertion, 4, row.body),
                  sqlite3_bind_int64(insertion, 5, row.createdAt) == SQLITE_OK,
                  sqlite3_step(insertion) == SQLITE_DONE,
                  sqlite3_reset(fingerprintStmt) == SQLITE_OK, sqlite3_clear_bindings(fingerprintStmt) == SQLITE_OK,
                  bindText(fingerprintStmt, 1, row.id), bindText(fingerprintStmt, 2, item.value),
                  sqlite3_step(fingerprintStmt) == SQLITE_DONE else { return false }
        }
        // Validate both indexed fingerprints and FTS IDs, not merely row count.
        guard storedEntryFingerprints(isCancelled: isCancelled) == newFingerprints,
              strictIndexedIDs(db: handle, count: newFingerprints.count, limitProof: false, isCancelled: isCancelled) == Set(newFingerprints.keys),
              storeMetadata(key: "schema_version", value: currentSchemaVersion),
              storeMetadata(key: "fingerprint", value: fingerprint),
              storeMetadata(key: "indexed_count", value: String(newFingerprints.count)),
              storeMetadata(key: "revision", value: String(revision)),
              storeMetadata(key: "partial_archive", value: partialArchive ? "1" : "0"),
              // SQLITE_DONE can also mean an ignored write (for example a
              // trigger). Require exact metadata readback before publication.
              storedSchemaVersion() == currentSchemaVersion,
              storedFingerprint() == fingerprint,
              storedIndexedCount() == newFingerprints.count,
              storedRevision() == revision,
              storedPartialArchive() == partialArchive,
              !isCancelled(),
              connectionMatchesPath(accountId: accountId),
              BearyEntrySyncStore.archiveRevision(accountId: accountId) == revision,
              sqlite3_exec(db, "COMMIT", nil, nil, nil) == SQLITE_OK else { return false }
        committed = true
        guard connectionMatchesPath(accountId: accountId) else { return false }
        excludeIndexFromBackup(accountId: accountId)
        return true
    }

    /// 转录文本（独立字段进搜索）：Entry 镜像优先，缺失读 sidecar。
    private func transcriptText(for entry: Entry) -> String {
        if let text = entry.transcriptText, !text.isEmpty { return text }
        guard let id = entry.id, let accountId = openAccountId else { return "" }
        return BearyTranscriptStore.text(forKey: id, accountId: accountId) ?? ""
    }

    /// 索引标签列 = 标签名换行拼接（换行隔开防跨标签拼串误命中；
    /// 指纹同走此串，改标签即触发重建）。评论不进索引。
    private func searchableTags(for entry: Entry) -> String {
        (entry.tags ?? []).filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// LIKE 兜底转义：\、%、_ 按 ESCAPE '\' 转义，防通配符误匹配。
    private func escapeLike(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }

    /// 用户输入转 FTS5 短语查询：双引号加倍转义后整体包进双引号；无任何
    /// 字母／数字字符（只剩标点符号）时返回 nil（FTS5 短语无 token 会报
    /// 语法错），调用方只用服务端结果。
    private func ftsPhraseQuery(_ query: String) -> String? {
        let trimmed = query.trimmed
            .replacingOccurrences(of: "\0", with: "")
        guard !trimmed.isEmpty else { return nil }
        guard trimmed.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) else { return nil }
        return "\"" + trimmed.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
