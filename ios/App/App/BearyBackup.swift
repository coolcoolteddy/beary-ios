import Foundation

// 真备份包（D25，可恢复闭环核心）：媒体原样字节＋全部集合
// （评论／快照／日记本／收藏）＋草稿／回收站／模板／设置／
// 头像＋
// 校验清单，打成一个 .zip 分享；导入侧认清单先逐文件校验
// SHA-256，校验不过整包拒绝，校验过按原 id 合并恢复。
// Ordinary backups exclude vault, locked and device-only entries even after authentication.
// JSON／Markdown 自此是分享格式，不承担恢复职责，入口与
// 文件内都明示不含什么。

enum BearyBackup {

    // v1 DTOs live in the shared, model-only backup package so the exact
    // streaming export and legacy Codable decoder are independently testable.
    typealias MediaRef = BearyBackupPackage.MediaRef
    typealias AttachmentRef = BearyBackupPackage.AttachmentRef
    typealias VoiceRef = BearyBackupPackage.VoiceRef
    typealias DraftFileRef = BearyBackupPackage.DraftFileRef
    typealias TranscriptSidecarRef = BearyBackupPackage.TranscriptSidecarRef
    typealias AttachmentTombstone = BearyBackupPackage.AttachmentTombstone
    typealias SettingEntry = BearyBackupPackage.SettingEntry
    typealias Payload = BearyBackupPackage.Payload

    struct ExportReport {
        var zipURL: URL
        var counts: BearyBackupPackage.Counts
        /// 取不到字节的媒体／附件／草稿文件数。调用方分享前
        /// 必须明说并确认，不静默丢。
        var missingMedia: Int
        var conflictCount: Int = 0
        var conflictsCurrent: () -> Bool = { true }
        var diaryReceiptHashes = Set<String>()
        var hasDiaryMarkers = false
    }

    enum ExportError: Error {
        case incomplete
        case conflictsUnavailable
        case empty
        /// 存储空间不足（预检或写 zip 后复检确认）：与通用构建
        /// 失败分开，界面明说清空间，不让用户盲目重试（R2 P1-16）。
        case diskFull
        case buildFailed
    }

    /// 解析并校验过的恢复包：清单＋数据＋解压文件表。
    /// tempDirectory 由调用方在恢复／取消后清理。
    struct RestorePackage {
        var manifest: BearyBackupPackage.Manifest
        var payload: Payload
        var filesOnDisk: [String: URL]
        var tempDirectory: URL?
        var conflictCount: Int { payload.conflictSnapshots?.count ?? 0 }
        // Only this in-memory confirmation can request copies. No field in
        // an imported package can opt into recovery or choose a destination ID.
        fileprivate var copyIDs: [String: String] = [:]
        var recoverAsCopies: Set<String> {
            get { Set(copyIDs.keys) }
            set { copyIDs = Dictionary(uniqueKeysWithValues: newValue.map { ($0, UUID().uuidString.lowercased()) }) }
        }

        func recoverableDiaries(accountId: Int) -> [Entry] {
            guard let record = BearyDiaryBackupMarkers.snapshot(owner: accountId),
                  let local = BearyTombstoneStore.strictBackupVoiceTombstones(accountId: accountId) else { return [] }
            let imported = record.inbound
            func blocked(_ id: String) -> Bool {
                local[id] == .purge || (!imported.isEmpty && imported.contains(BearyBackupPackage.diaryDigest(id)))
            }
            let ids = payload.diaries.compactMap(\.id) + payload.trash.map(\.id)
            let counts = Dictionary(grouping: ids, by: BearyOrdinaryExportScope.stem)
            let candidates = Set(ids.filter { blocked($0) && counts[BearyOrdinaryExportScope.stem($0)]?.count == 1 })
            guard !candidates.isEmpty,
                  let publication = BearyPeoplePublicationFence.shared.current(),
                  let live = BearyEntrySyncStore.strictPeopleProjectionEntries(accountId: accountId, expectedPublication: publication),
                  let trash = BearyTrashSyncStore.rawPurgeItems(accountId: accountId),
                  BearyPeoplePublicationFence.shared.current() == publication else { return [] }
            let present = Set(live.compactMap(\.id)).union(trash.map(\.id))
            let archived: [Entry] = payload.trash.compactMap { item in
                guard item.isContentVisible, !item.isDeviceOnly, !item.isSample,
                      let row = item.entrySnapshot, row.id == item.id else { return nil }
                return row
            }
            return (payload.diaries + archived).filter { entry in
                guard let id = entry.id, candidates.contains(id), !present.contains(id),
                      BearyDiaryAttachmentStore.isValidSyncId(id), entry.isMine != false,
                      BearyDiaryBookStore.ordinaryExportAllows(entry) else { return false }
                return true
            }
        }

        // Translate the selected sources once, before space estimation,
        // uniqueness checks, media preparation and normal restore receipts.
        // Retries keep the exact same fresh IDs, never revive the original.
        fileprivate func recovering(_ account: Int, retry: DiaryRetry?) -> RestorePackage? {
            guard !copyIDs.isEmpty else { return self }
            let wanted = retry.map { attempt in copyIDs.filter { attempt.failedIDs.contains($0.value) } } ?? copyIDs
            guard !wanted.isEmpty else { return self }
            let eligible = Set(recoverableDiaries(accountId: account).compactMap(\.id))
            guard Set(wanted.keys).isSubset(of: eligible) else { return nil }
            var result = self
            var p = payload
            func replace(_ id: String) -> String { wanted[id] ?? id }
            for item in p.trash where wanted[item.id] != nil {
                guard let row = item.entrySnapshot else { return nil }
                p.diaries.append(row)
            }
            p.trash.removeAll { wanted[$0.id] != nil }
            for index in p.diaries.indices {
                var row = p.diaries[index]
                if let id = row.id, let destination = wanted[id] {
                    row.id = destination
                    row.authorId = account
                    row.isMine = true
                    row.localOrigin = true
                    row.serverBaselineFingerprint = nil
                }
                if let quoted = row.quoteId, let destination = wanted[quoted] {
                    row.quoteId = destination
                    row.quote = nil
                }
                p.diaries[index] = row
            }
            func copiedAttachment(_ original: BearyBackupPackage.AttachmentRef) -> BearyBackupPackage.AttachmentRef {
                guard let destination = wanted[original.entryId] else { return original }
                var ref = original
                if original.item.id.hasPrefix(BearyDiaryAttachmentStore.shelfPrefix) ||
                    original.item.storedName.hasPrefix("stlib1.") || original.path.hasPrefix("sticker-library/") {
                    guard original.permitsLibraryRestore(account: account, enabled: DiaryStamp.enabled),
                          let hash = original.item.contentHash else { return original }
                    ref.item.id = BearyDiaryAttachmentStore.shelfID(destination, account, hash)
                }
                ref.entryId = destination
                return ref
            }
            p.attachments = p.attachments.map(copiedAttachment)
            if var library = p.stickerLibrary, var refs = library.refs {
                refs = refs.map(copiedAttachment)
                library.refs = refs
                p.stickerLibrary = library
            }
            for i in p.voice.indices { p.voice[i].entryId = replace(payload.voice[i].entryId) }
            if var sidecars = p.transcriptSidecars {
                let drafts = Set(p.drafts.compactMap { $0.voice?.voiceId })
                for i in sidecars.indices {
                    let id = sidecars[i].key
                    if !drafts.contains(id) { sidecars[i].key = replace(id) }
                }
                p.transcriptSidecars = sidecars
            }
            if var songs = p.songs {
                for i in songs.indices { let id = songs[i].entryId; songs[i].entryId = replace(id) }
                p.songs = songs
            }
            p.conflictSnapshots = p.conflictSnapshots?.map {
                BearyBackupPackage.ConflictText(entryId: replace($0.entryId), title: $0.title, content: $0.content, createdAt: $0.createdAt)
            }
            var c = p.collections
            var comments: [String: String] = [:]
            for i in c.comments.indices {
                let original = c.comments[i]
                guard let destination = wanted[original.entryId], !original.uuid.isEmpty else { continue }
                c.comments[i].entryId = destination
                let uuid = comments[original.uuid] ?? UUID().uuidString.lowercased()
                comments[original.uuid] = uuid
                c.comments[i].uuid = uuid
            }
            for i in c.snapshots.indices { c.snapshots[i].entryId = replace(payload.collections.snapshots[i].entryId) }
            for i in c.bookAssignments.indices { c.bookAssignments[i].entryId = replace(payload.collections.bookAssignments[i].entryId) }
            for i in c.bookmarks.indices { c.bookmarks[i].entryId = replace(payload.collections.bookmarks[i].entryId) }
            p.collections = c
            result.payload = p
            return result
        }
    }

    struct DiaryRetry {
        // In-memory only. A retry is scoped to the original import and never
        // grants permission to replace a diary changed in the meantime.
        fileprivate var failedIDs = Set<String>()
        fileprivate var original: [String: Entry] = [:]
        var count: Int { failedIDs.count }
    }

    struct RestoreReport {
        var spaceIssue: BearyBackupPackage.RestoreSpaceIssue?
        var retry = DiaryRetry()
        var protectedDiaries = 0
        var skippedRetiredDiaries = 0
        var acceptedDiaryMarkers = 0
        var ignoredDiaryMarkers = 0
        var skippedRelatedRecords = 0
        var diaries: Int = 0
        var diariesSkippedNewer: Int = 0
        var keptCrossDay = 0
        var keptUnverified = 0
        var interrupted = false
        var collections: Int = 0
        var restoredConflictCount: Int = 0
        var skippedConflictCount: Int = 0
        var existingConflictCount: Int = 0
        var drafts: Int = 0
        var trash: Int = 0
        var templates: Int = 0
        var settings: Int = 0
        /// 恢复合并实际应用的活歌曲数（墓碑应用不计）。
        var songs: Int = 0
        var mediaFiles: Int = 0
        var attachments: Int = 0
        /// 包内记的缺失＋恢复时落盘失败的媒体数，明说不静默。
        var missingMedia: Int = 0
        var deferredAttachmentDeletes = 0
        var incompleteStickerLibrary = false
        var failed: Int = 0
        var collectionLimitIssue: BearyExportCollections.CollectionLimitIssue? = nil
        /// 恢复中途账号已切、后续段未再写入（已写入部分是幂等
        /// 合并、计数如实，界面须明说已取消不冒充完整恢复）。
        var cancelled: Bool = false
    }

    // MARK: - 导出

    /// Device authentication is required before starting.
    /// 完成时在主线程回调。普通备份只读取本机已验证字节。
    /// 缺失媒体计入 missingMedia 并写进清单，不向远端请求，
    /// 不静默当完整。用户可先自行同步，再重新备份。
    static func exportAll(
        accountId: Int, scope: BearyOrdinaryExportScope, includeConflicts: Bool = false,
        completion: @escaping (Result<ExportReport, Error>) -> Void
    ) {
        DispatchQueue.global(qos: .userInitiated).async {
            Builder(accountId: accountId, scope: scope, includeConflicts: includeConflicts).run { result in
                DispatchQueue.main.async { completion(result) }
            }
        }
    }

    #if DEBUG
    static func syntheticArchive(scope: BearyOrdinaryExportScope, entries: [Entry],
                                 directory: URL, photo: URL) throws -> Data {
        try Builder.syntheticArchive(scope: scope, entries: entries, directory: directory, photo: photo)
    }
    #endif

    private final class Builder {
        let scope: BearyOrdinaryExportScope
        let accountId: Int
        let stagingDir: URL
        let includeConflicts: Bool
        private var conflictReadFailed = false
        private var conflictProof: BearySyncConflictSnapshotStore.BackupConflictProjection?
        var payload = Payload()
        var missingMedia = 0
        /// 包内文件：相对路径 → 源文件（媒体／附件／语音／草稿文件）。
        var stagedFiles: [(name: String, source: URL)] = []
        var counter = 0

        init(accountId: Int, scope: BearyOrdinaryExportScope, includeConflicts: Bool = false) {
            self.scope = scope
            self.accountId = accountId
            self.includeConflicts = includeConflicts
            stagingDir = FileManager.default.temporaryDirectory.appendingPathComponent(
                "beary-backup-" + UUID().uuidString, isDirectory: true)
        }

        func run(completion: @escaping (Result<ExportReport, Error>) -> Void) {
            // 备份打包量测：收集+补媒体+打包整腿，每条完成路径
            // （含失败早退）都先收区间再回调。
            let interval = BearyPerf.begin(BearyPerf.Name.backupExport)
            do {
                try FileManager.default.createDirectory(
                    at: stagingDir, withIntermediateDirectories: false,
                    attributes: [.posixPermissions: 0o700])
            } catch {
                BearyPerf.end(interval)
                completion(.failure(ExportError.buildFailed))
                return
            }
            guard collectRecords() else {
                cleanup()
                BearyPerf.end(interval)
                completion(.failure(conflictReadFailed ? ExportError.conflictsUnavailable : ExportError.incomplete))
                return
            }
            guard !payload.diaries.isEmpty || !payload.drafts.isEmpty
                    || !payload.trash.isEmpty || !payload.templates.isEmpty
                    || !payload.collections.isEmpty || payload.templateBackupTombstones?.isEmpty == false
                    || payload.diaryBackupRetiredHashes?.isEmpty == false else {
                cleanup()
                BearyPerf.end(interval)
                completion(.failure(ExportError.empty))
                return
            }
            // 本机已暂存文件必进 zip（STORED 原样字节）：先检查空间。
            // Check the mandatory manifest and metadata entries before walking the files.
            guard BearyBackupPackage.classicStoredZipCanFitEntries(stagedFiles.count + 2) else {
                cleanup()
                BearyPerf.end(interval)
                completion(.failure(ExportError.buildFailed))
                return
            }
            var stagedBytes: Int64 = 0
            for file in stagedFiles {
                guard let size = FileManager.default.fileSize(at: file.source),
                      size >= 0, size <= Int64(UInt32.max) - stagedBytes else {
                    cleanup()
                    BearyPerf.end(interval)
                    completion(.failure(ExportError.buildFailed))
                    return
                }
                stagedBytes += size
            }
            guard hasDiskSpace(forBytes: stagedBytes) else {
                cleanup()
                BearyPerf.end(interval)
                completion(.failure(ExportError.diskFull))
                return
            }
            // Builder.run already executes on the export background queue;
            // local verified staging is complete. No remote media fetch leg.
            let result = finish()
            BearyPerf.end(interval)
            completion(result)
        }

        /// 磁盘预检（专家07 G-07-03）：zip 是 STORED 不压缩，
        /// 新增占用约等于包内文件总字节＋每条目头开销；可用空间
        /// 明显不够时提前失败，不做到一半写爆。查不到可用空间
        /// 时放行（fail-open），写 zip 失败删半成品仍是主防线。
        private func hasDiskSpace(forBytes required: Int64) -> Bool {
            guard required > 0,
                  let available = try? FileManager.default.temporaryDirectory
                    .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                    .volumeAvailableCapacityForImportantUsage
            else { return true }
            return available >= required
        }

        private func cleanup() {
            BearyBackupPackage.cleanupExportStagingDirectory(at: stagingDir)
        }

        private func nextPath(prefix: String) -> String {
            counter += 1
            return prefix + "/" + String(format: "%04d", counter)
        }

        /// 同步收集全部记录与本机文件引用（后台队列）。
        private func collectRecords() -> Bool {
            guard scope.accountId == accountId, let projection = scope.projection(includeTrash: true),
                  scope.current(), let base = BearyPaths.appSupport,
                  let inventory = BearyDraftStore.physicalExportInventory(in: base, accountId: accountId),
                  scope.current(), let drafts = BearyDraftStore.activeBackupDrafts(forAccount: accountId, inventory: inventory),
                  let templates = BearyDiaryTemplateStore.completeExportState(accountId: accountId),
                  let tombstones = BearyDiaryAttachmentStore.completeExportTombstones(),
                  let assets = BearyProfileAssetsStore.completeExportSet(accountId: accountId)
            else { return false }
            let entries = projection.entries
            let trash = projection.trash
            let includedIds = Set(entries.compactMap(\.id) + trash.map(\.id))
            guard scope.current(), var collections = BearyExportCollections.collectExport(
                accountId: accountId, entryIds: includedIds, includeAllBooks: true, requireComplete: true)
            else { return false }
            payload.diaries = entries
            payload.trash = trash
            // A peer tombstone alone can never create an exportable marker.
            guard let marks = BearyTombstoneStore.backupPurgeStamps(accountId),
                  let receipts = BearyDiaryBackupMarkers.snapshot(owner: accountId), scope.current() else { return false }
            let retired = marks.compactMap { id, stamp -> String? in
                guard !projection.presentIDs.contains(id) else { return nil }
                let digest = BearyBackupPackage.diaryDigest(id)
                guard let proof = receipts.local[digest],
                      proof == BearyBackupPackage.diaryDigest(stamp) else { return nil }
                return digest
            }
            payload.diaryBackupRetiredHashes = retired.isEmpty ? nil : retired.sorted()
            if includeConflicts {
                // The ordinary projection has already checked complete
                // primary/trash ownership and privacy. It includes no deleted
                // parent in entries; do not use its broader reserved set.
                let parents = Set(entries.compactMap(\.id))
                guard let proof = BearySyncConflictSnapshotStore.completeBackupConflicts(
                    accountId: accountId, parents: parents, current: scope.current) else {
                    conflictReadFailed = scope.current()
                    return false
                }
                payload.conflictSnapshots = proof.texts
                conflictProof = proof
            }

            // 集合全量收集后滤掉暗格篇的记录；日记本全量
            // （含空本与封面字节），指派只留非暗格篇的。
            // Ownership was excluded before collection (and before reading
            // comment image bytes); retain only live exported comment images.
            let liveCommentHashes = Set(
                collections.comments.filter { !$0.deleted }.compactMap { $0.imageHash })
            collections.commentImageData = collections.commentImageData
                .filter { liveCommentHashes.contains($0.key) }
            collections.entryFiles = []
            payload.collections = collections
            missingMedia += BearyExportCollections.missingMediaCount(collections)

            publishedVoiceIDs = Set(drafts.compactMap { $0.voice?.voiceId })
            guard projectDrafts(drafts, reserved: projection.reserved, includedIds: includedIds,
                                inventory: inventory) else { return false }
            collectDraftFiles()
            guard scope.current(), inventory.isCurrent() else { return false }
            payload.templates = templates.templates.filter { !$0.id.hasPrefix("preset-") }
            guard let markers = BearyBackupPackage.mergedTemplateBackupTombstones(
                templates.tombstones.filter { !$0.id.hasPrefix("preset-") }, templates.backupRestoreTombstones ?? []) else { return false }
            payload.templateBackupTombstones = markers.isEmpty ? nil : markers
            payload.attachmentTombstones = tombstones
                .filter { includedIds.contains($0.entryId) }
                .map {
                    AttachmentTombstone(
                        entryId: $0.entryId,
                        item: BearyDiaryAttachment(
                            id: $0.attachmentId, fileName: $0.fileName,
                            storedName: $0.storedName, size: Int($0.size),
                            mimeType: $0.mimeType,
                            contentHash: $0.contentHash.isEmpty ? nil : $0.contentHash,
                            updatedAt: $0.updatedAt))
                }
            let avatar = assets.avatar
            payload.avatar = avatar.isEmpty ? nil : avatar
            payload.settings = BearySettingsSync.backupSnapshot()
                .map { SettingEntry(key: $0.key, value: $0.value,
                                    updatedAtMs: $0.updatedAtMs) }
            // 歌曲 sidecar 随已含篇（含回收站篇）与已含草稿进包，
            // 暗格／示例篇已不在 entries／trash 里，歌曲随正文
            // 同口径排除；authority 损坏整包失败不静默漏段。
            let songEntryIds = Set(entries.compactMap { $0.id })
                .union(trash.map { $0.id })
            guard let songRecords = BearyPublishedSongStore
                .backupRecords(entryIDs: songEntryIds) else { return false }
            payload.songs = songRecords.isEmpty ? nil : songRecords
            let draftSongRecords = BearyDraftSongStore.backupRecords(
                draftIDs: Set(payload.drafts.map { $0.draftId }))
            payload.draftSongs = draftSongRecords.isEmpty ? nil : draftSongRecords

            guard scope.current() else { return false }
            collectMediaKeys(entries: entries, trash: trash)
            guard collectAttachments(entries: entries, trash: trash) else { return false }
            guard scope.current() else { return false }
            collectVoice(entries: entries, trash: trash)
            guard scope.current() else { return false }
            collectTranscriptSidecars(entries: entries, trash: trash)
            return true
        }

        private var publishedVoiceIDs = Set<String>()
        private var physicalInventory: BearyDraftStore.PhysicalExportInventory?
        private var draftLease: BearyDraftMediaLeaseRegistry.Lease?
        private var draftProofs: [String: BearyEditorPreparedFile] = [:]

        private func projectDrafts(_ drafts: [BearyDraft], reserved published: Set<String>, includedIds: Set<String>,
                                   inventory: BearyDraftStore.PhysicalExportInventory) -> Bool {
            guard scope.current(), inventory.isCurrent() else { return false }
            physicalInventory = inventory
            let reserved = published.union(inventory.reserved)
            let stem = BearyOrdinaryExportScope.stem
            func identities(_ draft: BearyDraft) -> Set<String> {
                var keys = [draft.draftId, draft.clientReq]
                if let voice = draft.voice { keys.append(voice.voiceId) }
                return Set(keys.map(stem))
            }
            func files(_ draft: BearyDraft) -> Set<String> {
                var names = [draft.video?.localFile, draft.video?.posterFile]
                for image in draft.images {
                    names += [image.localFile, image.liveVideoFile, image.originalFile]
                }
                let attachments = (draft.attachments ?? []).map { "attachment/" + $0.storedName.lowercased() }
                return Set(names.compactMap { name -> String? in
                    guard let name else { return nil }
                    return BearyDraftStore.PhysicalExportInventory.family(name)
                }).union(attachments)
            }
            // Draft and published voice sidecars share a filename namespace.
            guard drafts.allSatisfy({ draft in
                guard let voice = draft.voice else { return true }
                return !reserved.contains(stem(voice.voiceId))
            }) else { return false }
            let owners = Dictionary(grouping: drafts.flatMap { identities($0) }, by: { $0 })
            let paths = Dictionary(grouping: drafts.flatMap { files($0) }, by: { $0 })
            payload.drafts = drafts.compactMap { draft in
                guard draft.updatedAt.isFinite, draft.updatedAt > 0,
                      draft.draftId.nonBlank != nil, draft.clientReq.nonBlank != nil,
                      !draft.deviceOnly, !draft.sourcePublished, draft.committedReceipt == nil,
                      identities(draft).allSatisfy({ !reserved.contains($0) && owners[$0]?.count == 1 }),
                      files(draft).allSatisfy({ paths[$0]?.count == 1 && !inventory.excludedFiles.contains($0) }) else { return nil }
                var clean = draft.quoteReferenceOnly
                if !includedIds.contains(clean.quoteId ?? "") { clean.quoteId = nil }
                return clean
            }
            guard scope.current() else { return false }
            let names = payload.drafts.flatMap { draft in
                draft.images.flatMap { [$0.localFile, $0.liveVideoFile, $0.originalFile] }
                    + [draft.video?.localFile, draft.video?.posterFile]
            }
            draftLease = BearyDraftImageStore.mediaLeases.acquire(Set(names.compactMap { $0 }))
            return draftSnapshotCurrent()
        }

        static func mediaKeys(entries: [Entry], trash: [TrashItem], payload: Payload) -> [String] {
            var keys: [String] = []
            var seen = Set<String>()
            func add(_ key: String?) {
                guard let key = key, !key.isEmpty, seen.insert(key).inserted else { return }
                keys.append(key)
            }
            func addEntry(_ entry: Entry) {
                for key in entry.images ?? [] { add(key) }
                for (still, live) in entry.liveVideos ?? [:] {
                    add(still); add(live)
                }
                add(entry.videoKey)
                add(entry.videoPosterKey)
                add(entry.voiceKey)
                for key in entry.quote?.images ?? [] { add(key) }
            }
            for entry in entries { addEntry(entry) }
            for item in trash {
                for key in item.imageKeys ?? [] { add(key) }
                if let snapshot = item.entrySnapshot, !snapshot.isArchived {
                    addEntry(snapshot)
                }
            }
            for draft in payload.drafts {
                for image in draft.images {
                    add(image.serverKey)
                    add(image.liveVideoKey)
                }
                add(draft.video?.serverKey)
                add(draft.video?.posterKey)
            }
            add(payload.avatar?.hash)
            return keys
        }

        private func collectMediaKeys(entries: [Entry], trash: [TrashItem],
                                      lookup: (String) -> [URL] = {
                                          BearyCloudKitSync.localMediaCandidates(forKey: $0, createDirectories: false)
                                      }) {
            for key in Self.mediaKeys(entries: entries, trash: trash, payload: payload) {
                guard scope.current(), BearyOrdinaryExportScope.canonical(key) else {
                    missingMedia += 1
                    continue
                }
                let candidates = lookup(key)
                if let local = candidates.lazy.compactMap({ url in
                    BearyOrdinaryExportScope.verifiedCopy(url, hash: key, directory: self.stagingDir)
                }).first {
                    let path = nextPath(prefix: "media")
                    payload.media.append(MediaRef(key: key, path: path))
                    stagedFiles.append((name: path, source: local))
                } else {
                    // A hash is an integrity identifier, not permission to
                    // reveal that identifier to an old server or trigger sync.
                    missingMedia += 1
                }
            }
        }

        /// 附件字节：活篇＋回收站篇（恢复回收站后附件还在，
        /// 取不到计 missingMedia 明说，与活篇同口径）。
        private func collectAttachments(
            entries: [Entry], trash: [TrashItem],
            lookup: (String, Int) -> [BearyDiaryAttachment]? = {
                BearyDiaryAttachmentStore.completeExportAttachments(entryId: $0, accountId: $1)
            },
            shelfLookup: (String, Int) -> [BearyDiaryAttachment]? = { id, account in
                DiaryStamp.enabled ? BearyDiaryAttachmentStore.shelfItems(id, account) : []
            },
            resolve: (BearyDiaryAttachment, String, Int) -> URL? = {
                BearyDiaryAttachmentStore.entryFileURL(for: $0, entryId: $1, accountId: $2)
            }
        ) -> Bool {
            var entryIds: [String] = []
            var seenIds = Set<String>()
            for entry in entries {
                if let id = entry.id, !id.isEmpty, seenIds.insert(id).inserted {
                    entryIds.append(id)
                }
            }
            for item in trash where seenIds.insert(item.id).inserted {
                entryIds.append(item.id)
            }
            let libraryOwners = Set((entries + trash.compactMap { $0.entrySnapshot }).compactMap { row in
                row.authorId == accountId && row.isMine != false && BearyDiaryBookStore.ordinaryExportAllows(row)
                    ? row.id : nil
            })
            for entryId in entryIds {
                guard scope.current(), let items = lookup(entryId, accountId) else { return false }
                guard scope.current(), let members = (libraryOwners.contains(entryId) ? shelfLookup(entryId, accountId) : []) else { return false }
                for item in members {
                    guard scope.current() else { return false }
                    guard let hash = item.contentHash, BearyOrdinaryExportScope.canonical(hash),
                          let url = BearyDiaryAttachmentStore.shelfURL(item, entry: entryId, account: accountId),
                          let frozen = BearyOrdinaryExportScope.verifiedCopy(url, hash: hash, directory: stagingDir),
                          scope.current() else {
                        missingMedia += 1
                        continue
                    }
                    let path = nextPath(prefix: "sticker-library")
                    if payload.stickerLibrary == nil { payload.stickerLibrary = .init() }
                    payload.stickerLibrary?.refs?.append(AttachmentRef(entryId: entryId, item: item, path: path))
                    stagedFiles.append((name: path, source: frozen))
                }
                for item in items {
                    guard let hash = item.contentHash, BearyOrdinaryExportScope.canonical(hash),
                          let url = resolve(item, entryId, accountId),
                          let frozen = BearyOrdinaryExportScope.verifiedCopy(url, hash: hash, directory: stagingDir),
                          scope.current() else {
                        missingMedia += 1
                        continue
                    }
                    let path = nextPath(prefix: "attachments")
                    payload.attachments.append(
                        AttachmentRef(entryId: entryId, item: item, path: path))
                    stagedFiles.append((name: path, source: frozen))
                }
            }
            return true
        }

        /// 语音文件：活篇＋回收站篇。篇上有 voiceKey 却取不到
        /// 本机文件计 missingMedia 明说，不静默当无录音。
        private func collectVoice(entries: [Entry], trash: [TrashItem]) {
            var voiceOwners: [(entryId: String, voiceKey: String?)] = []
            var seenIds = Set<String>()
            for entry in entries {
                if let id = entry.id, !id.isEmpty, seenIds.insert(id).inserted {
                    voiceOwners.append((id, entry.voiceKey))
                }
            }
            for item in trash where seenIds.insert(item.id).inserted {
                voiceOwners.append((item.id, item.entrySnapshot?.voiceKey))
            }
            for owner in voiceOwners {
                let entryId = owner.entryId
                guard let source = BearyVoiceStore.audioURL(
                        forEntryId: entryId, accountId: accountId) else {
                    if let voiceKey = owner.voiceKey, !voiceKey.isEmpty {
                        // A previously restored hash-only recording is fully
                        // represented by the media section; do not report it
                        // missing just because playback has not materialized
                        // a mutable entry-ID file yet.
                        let present = payload.media.contains { $0.key == voiceKey }
                            && BearyCloudKitSync.isContentHash(voiceKey)
                            && (BearyCloudKitSync.localMediaFileURL(forKey: voiceKey).map {
                                BearyCloudKitSync.verifyMediaFile(at: $0, expectedHash: voiceKey)
                            } == true)
                        if !present { missingMedia += 1 }
                    }
                    continue
                }
                guard let hash = owner.voiceKey, scope.current(),
                      let frozen = BearyOrdinaryExportScope.verifiedCopy(source, hash: hash, directory: stagingDir)
                else { missingMedia += 1; continue }
                let path = nextPath(prefix: "voice")
                payload.voice.append(VoiceRef(
                    entryId: entryId,
                    fileExtension: source.pathExtension.lowercased(),
                    path: path))
                stagedFiles.append((name: path, source: frozen))
            }
        }

        // Revalidate the physical namespace as well as the session. prepare
        // calls this before opening a file and before each chunk it reads.
        private func draftReadCurrent() -> Bool {
            scope.current() && physicalInventory?.isCurrent() == true
        }

        private func collectDraftFiles(resolveLocal: (String, String, Int) -> URL? = { kind, name, owner in
            if kind == "draft-voice" {
                return BearyVoiceStore.readOnlyDirectory(forAccount: owner)?.appendingPathComponent(name)
            }
            return BearyDraftImageStore.fileURL(for: name, accountId: owner, createDirectory: false)
        }, resolveAttachment: (BearyDiaryAttachment, Int) -> URL? = {
            BearyDiaryAttachmentStore.draftFileURL(for: $0, accountId: $1)
        }) {
            var seen = Set<String>()
            for draft in payload.drafts {
                func add(kind: String, name: String?, hash: String?, local: Bool = false, source: @autoclosure () -> URL?) {
                    guard let name, !name.isEmpty, seen.insert(kind + "/" + name).inserted else { return }
                    let path = nextPath(prefix: "draft-files")
                    let resolvedURL: URL
                    let stamp: BearyEditorPreparedFile.Stamp
                    if let expected = hash {
                        // A digest authenticates the bytes, not continued permission to read them.
                        guard draftReadCurrent(), BearyOrdinaryExportScope.canonical(expected),
                              let resolved = source(), let observed = BearyEditorPreparedFile.stamp(resolved)
                        else { missingMedia += 1; return }
                        resolvedURL = resolved
                        stamp = observed
                    } else {
                        // Only uniquely admitted local media can establish a new digest.
                        guard local, draftReadCurrent(), let url = resolveLocal(kind, name, accountId),
                              url.lastPathComponent == name,
                              let parent = try? url.deletingLastPathComponent().resourceValues(forKeys: [.isSymbolicLinkKey]),
                              parent.isSymbolicLink == false,
                              let observed = BearyEditorPreparedFile.stamp(url),
                              case .present(_, _, _, let size, let sec, let ns, let changed, let nanos) = observed,
                              size > 0, Double(sec) + Double(ns) / 1e9 <= draft.updatedAt,
                              Double(changed) + Double(nanos) / 1e9 <= draft.updatedAt,
                              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                              (attrs[.referenceCount] as? NSNumber)?.intValue == 1
                        else { missingMedia += 1; return }
                        stamp = observed
                        resolvedURL = url
                    }
                    guard draftReadCurrent(), let proof = BearyEditorPreparedFile.prepare(source: resolvedURL,
                              target: stagingDir.appendingPathComponent(UUID().uuidString),
                              allowReplacement: false, isCurrent: draftReadCurrent),
                          draftReadCurrent(), proof.sourceStamp == stamp, proof.isUnchanged(),
                          let frozen = proof.temporary else { missingMedia += 1; return }
                    if let expected = hash {
                        guard proof.hash == expected else { missingMedia += 1; return }
                    }
                    draftProofs[path] = proof
                    payload.draftFiles.append(DraftFileRef(kind: kind, name: name, path: path))
                    stagedFiles.append((name: path, source: frozen))
                }
                func valid(_ name: String?, extensions: [String]) -> Bool {
                    guard let name, let dot = name.lastIndex(of: "."),
                          extensions.contains(String(name[name.index(after: dot)...])) else { return false }
                    return UUID(uuidString: String(name[..<dot])) != nil
                }
                for image in draft.images {
                    add(kind: "draft-image", name: image.localFile, hash: image.serverKey,
                        local: valid(image.localFile, extensions: ["jpg"]), source: image.localFile.flatMap {
                            BearyDraftImageStore.fileURL(for: $0, accountId: accountId)
                        })
                    add(kind: "draft-image", name: image.liveVideoFile, hash: image.liveVideoKey,
                        local: valid(image.localFile, extensions: ["jpg"]) &&
                            image.liveVideoFile == image.localFile.map { BearyDraftImageStore.videoFileName(for: $0) },
                        source: image.liveVideoFile.flatMap {
                            BearyDraftImageStore.fileURL(for: $0, accountId: accountId)
                        })
                    add(kind: "draft-image", name: image.originalFile, hash: nil,
                        local: valid(image.localFile, extensions: ["jpg"]) &&
                            image.originalFile == image.localFile.map { BearyDraftImageStore.originalFileName(for: $0) },
                        source: image.originalFile.flatMap {
                            BearyDraftImageStore.fileURL(for: $0, accountId: accountId)
                        })
                }
                add(kind: "draft-image", name: draft.video?.localFile, hash: draft.video?.serverKey, local: valid(draft.video?.localFile, extensions: ["mov", "mp4"]),
                    source: draft.video?.localFile.flatMap {
                        BearyDraftImageStore.fileURL(for: $0, accountId: accountId)
                    })
                add(kind: "draft-image", name: draft.video?.posterFile, hash: draft.video?.posterKey,
                    local: valid(draft.video?.localFile, extensions: ["mov", "mp4"]) &&
                        draft.video?.posterFile == draft.video?.localFile.map { ($0 as NSString).deletingPathExtension + "_poster.jpg" },
                    source: draft.video?.posterFile.flatMap {
                        BearyDraftImageStore.fileURL(for: $0, accountId: accountId)
                    })
                for item in draft.attachments ?? [] {
                    add(kind: "draft-attachment", name: item.storedName, hash: item.contentHash,
                        source: resolveAttachment(item, accountId))
                }
                if let voice = draft.voice {
                    guard UUID(uuidString: voice.voiceId) != nil,
                          BearyVoiceStore.supportedExtensions.contains(voice.fileExtension)
                    else { missingMedia += 1; continue }
                    add(kind: "draft-voice",
                        name: voice.voiceId + "." + voice.fileExtension, hash: voice.transcriptSourceHash,
                        local: true,
                        source: BearyVoiceStore.fileURL(
                            forVoiceId: voice.voiceId,
                            fileExtension: voice.fileExtension,
                            accountId: accountId))
                }
            }
        }

        /// 转录 sidecar：只收包内篇／回收站篇／草稿引用的 key，
        /// 不扫整个语音库（孤儿与暗格／示例的 sidecar 不顺手
        /// 带出；entries／trash 已滤暗格与示例）。文件不存在
        /// 不计数——镜像播种可重建 done 记录，缺 sidecar 不是
        /// 媒体缺失。
        private func collectTranscriptSidecars(entries: [Entry], trash: [TrashItem]) {
            var refs: [TranscriptSidecarRef] = []
            func collect(_ key: String, hash: String?, text: String?, revision: TimeInterval) {
                guard let hash, BearyOrdinaryExportScope.canonical(hash),
                      let text, !text.isEmpty, scope.current(),
                      let snapshot = BearyTranscriptStore.snapshot(forKey: key, accountId: accountId),
                      snapshot.receipt.fingerprint != nil, snapshot.record.state == .done,
                      snapshot.record.sourceHash == hash, snapshot.record.transcriptText == text,
                      snapshot.record.updatedAt.isFinite, snapshot.record.updatedAt > 0,
                      revision.isFinite, snapshot.record.updatedAt <= revision,
                      BearyTranscriptStore.receiptIsCurrent(snapshot.receipt, accountId: accountId),
                      scope.current() else { return }
                // Only project text already authorized by this exact row.
                var record = BearyTranscriptRecord()
                record.transcriptText = text
                record.state = .done
                record.sourceHash = hash
                record.updatedAt = snapshot.record.updatedAt
                let source = stagingDir.appendingPathComponent(UUID().uuidString)
                do { try JSONEncoder().encode(record).write(to: source, options: .atomic) }
                catch { missingMedia += 1; return }
                let path = nextPath(prefix: "transcript")
                refs.append(TranscriptSidecarRef(key: key, path: path))
                stagedFiles.append((name: path, source: source))
            }
            for row in entries + trash.compactMap(\.entrySnapshot) {
                if let id = row.id, let revision = row.updatedAt {
                    collect(id, hash: row.voiceKey, text: row.transcriptText, revision: Double(revision) / 1000)
                }
            }
            for draft in payload.drafts {
                if let voice = draft.voice {
                    collect(voice.voiceId, hash: voice.transcriptSourceHash, text: voice.transcriptText,
                            revision: draft.updatedAt)
                }
            }
            payload.transcriptSidecars = refs.isEmpty ? nil : refs
        }

        private func draftSnapshotCurrent() -> Bool {
            guard scope.current() else { return false }
            if !publishedVoiceIDs.isEmpty {
                guard let live = BearyEntrySyncStore.strictBackupVoiceOwners(
                    accountId: accountId, matching: publishedVoiceIDs), live.isEmpty else { return false }
            }
            return physicalInventory?.isCurrent() == true
                && draftProofs.values.allSatisfy { $0.isUnchanged() } && scope.current()
        }

        private func finish() -> Result<ExportReport, Error> {
            // 媒体引用按 key 排序，包内容稳定可比对。
            guard draftSnapshotCurrent() else { cleanup(); return .failure(ExportError.buildFailed) }
            guard !includeConflicts || conflictProof?.isCurrent() == true else {
                cleanup(); return .failure(ExportError.conflictsUnavailable)
            }
            payload.media.sort { $0.key < $1.key }
            // Stage the v1 metadata as bounded records, not a single Data that
            // would remain resident throughout media hashing and ZIP writing.
            let metadataURL = stagingDir.appendingPathComponent("metadata-" + UUID().uuidString + ".json")
            let metadata: BearyBackupPackage.VerifiedMetadata
            do {
                metadata = try BearyBackupPackage.writeMetadataFile(payload, to: metadataURL)
            } catch {
                cleanup()
                let failure = error as NSError
                if (failure.domain == NSCocoaErrorDomain && failure.code == NSFileWriteOutOfSpaceError)
                    || (failure.domain == NSPOSIXErrorDomain && failure.code == Int(POSIXErrorCode.ENOSPC.rawValue)) {
                    return .failure(ExportError.diskFull)
                }
                return .failure(ExportError.buildFailed)
            }
            let counts = BearyBackupPackage.Counts(
                diaries: payload.diaries.count,
                mediaFiles: payload.media.count,
                comments: payload.collections.comments.filter { !$0.deleted }.count,
                snapshots: payload.collections.snapshots.reduce(0) { $0 + $1.snapshots.count },
                books: payload.collections.books.count,
                bookmarks: payload.collections.bookmarks.filter { $0.deleted == 0 }.count,
                drafts: payload.drafts.count,
                trash: payload.trash.count,
                templates: payload.templates.count,
                settings: payload.settings.count,
                attachments: payload.attachments.count,
                songs: (payload.songs ?? []).filter { $0.song != nil }.count
                    + (payload.draftSongs ?? []).count)
            // Finish is terminal; no other stage needs the in-memory records
            // after metadata and counts have been captured.
            let exportVersion = payload.writeVersion()
            let conflictCount = payload.conflictSnapshots?.count ?? 0
            let diaryReceiptHashes = Set((payload.diaries.compactMap(\.id) + payload.trash.map(\.id)).map(BearyBackupPackage.diaryDigest))
            payload = Payload()
            var records: [BearyBackupPackage.FileRecord] = [metadata.record]
            for staged in stagedFiles {
                guard let measured = BearyBackupPackage.sha256(fileURL: staged.source),
                      draftProofs[staged.name].map({ $0.hash == measured.hex }) ?? true else {
                    cleanup()
                    return .failure(ExportError.buildFailed)
                }
                records.append(BearyBackupPackage.FileRecord(
                    path: staged.name, bytes: measured.bytes, sha256: measured.hex))
            }
            records.sort { $0.path < $1.path }
            let manifest = BearyBackupPackage.Manifest(
                format: BearyBackupPackage.formatName,
                formatVersion: exportVersion,
                exportedAt: ISO8601DateFormatter().string(from: Date()),
                encryption: "none",
                excludes: ["vault", "locked", "device_only"],
                missingMedia: missingMedia,
                counts: counts,
                files: records)
            guard let manifestJSON = BearyBackupPackage.encodeManifest(manifest) else {
                cleanup()
                return .failure(ExportError.buildFailed)
            }
            var zipFiles: [(name: String, source: BearyBackupPackage.ZipSource)] = [
                (name: BearyBackupPackage.manifestFileName, source: .data(manifestJSON)),
                (name: BearyBackupPackage.dataFileName, source: .verifiedMetadata(metadata)),
            ]
            for staged in stagedFiles {
                zipFiles.append((name: staged.name, source: .file(staged.source)))
            }
            // 生产/消费共用原生 STORED 恢复容量契约：含精确头开销、
            // 经典 ZIP 条目/偏移/元数据边界。超限不生成不可恢复的包。
            guard let capacity = BearyBackupPackage.nativeCapacity(
                manifest: manifest, manifestBytes: manifestJSON.count) else {
                cleanup()
                return .failure(ExportError.buildFailed)
            }
            let requiredBytes = capacity.archiveBytes
            guard hasDiskSpace(forBytes: requiredBytes) else {
                cleanup()
                return .failure(ExportError.diskFull)
            }
            let zipURL = Self.zipFileURL()
            guard BearyBackupPackage.writeZip(files: zipFiles, to: zipURL) else {
                cleanup()
                // 写到一半失败：复检空间，确是写爆了按 diskFull 报，
                // 其余（源文件消失／超 zip 边界）仍通用失败。
                return .failure(hasDiskSpace(forBytes: requiredBytes)
                    ? ExportError.buildFailed : ExportError.diskFull)
            }
            guard draftSnapshotCurrent() else {
                try? FileManager.default.removeItem(at: zipURL)
                cleanup()
                return .failure(ExportError.buildFailed)
            }
            guard !includeConflicts || conflictProof?.isCurrent() == true else {
                try? FileManager.default.removeItem(at: zipURL)
                cleanup(); return .failure(ExportError.conflictsUnavailable)
            }
            cleanup()
            return .success(ExportReport(
                zipURL: zipURL, counts: counts, missingMedia: missingMedia, conflictCount: conflictCount,
                conflictsCurrent: conflictProof?.currentCheck() ?? { true }, diaryReceiptHashes: diaryReceiptHashes,
                hasDiaryMarkers: exportVersion == BearyBackupPackage.markedVersion))
        }

        #if DEBUG
        static func syntheticArchive(scope: BearyOrdinaryExportScope, entries: [Entry],
                                     directory: URL, photo: URL) throws -> Data {
            let builder = Builder(accountId: scope.accountId, scope: scope)
            try FileManager.default.createDirectory(at: builder.stagingDir, withIntermediateDirectories: false)
            defer { builder.cleanup() }
            builder.payload.diaries = entries
            builder.collectMediaKeys(entries: entries, trash: [], lookup: { _ in [photo] })
            precondition(builder.payload.media.count == 1)
            // Exercise the actual collector with absent canonical image and
            // video hashes; the supplied lookup has no bytes. Both must be
            // counted immediately and no remote/staged references created.
            let offlineProbe = Builder(accountId: scope.accountId, scope: scope)
            var missing = Entry()
            missing.images = [String(repeating: "a", count: 64)]
            missing.videoKey = String(repeating: "b", count: 64)
            offlineProbe.collectMediaKeys(entries: [missing], trash: [], lookup: { _ in [] })
            precondition(offlineProbe.missingMedia == 2
                         && offlineProbe.payload.media.isEmpty
                         && offlineProbe.stagedFiles.isEmpty)
            let bytes = Data("ordinary-attachment".utf8)
            let hash = BearyCrypto.sha256Hex(bytes)
            let bad = Data("hidden-swapped-bytes".utf8)
            let draftURL = directory.appendingPathComponent("draft-good")
            try bytes.write(to: draftURL)
            let goodURL = directory.appendingPathComponent("attachment")
            let badURL = directory.appendingPathComponent("corrupt")
            try bytes.write(to: goodURL)
            try bad.write(to: badURL)
            func item(_ name: String, _ digest: String?) -> BearyDiaryAttachment {
                BearyDiaryAttachment(id: name, fileName: name, storedName: name, size: bytes.count,
                                     mimeType: nil, contentHash: digest)
            }
            let items = [item("ordinary-a", hash), item("ordinary-b", hash),
                         item("hidden-swap", hash), item("hidden-legacy", nil)]
            let collected = builder.collectAttachments(entries: entries, trash: [], lookup: { id, _ in
                precondition(id == "visible")
                return items
            }, shelfLookup: { id, _ in
                precondition(id == "visible")
                return []
            }, resolve: { record, _, _ in
                record.id == "hidden-swap" ? badURL : goodURL
            })
            precondition(collected && builder.payload.attachments.count == 2)
            var draft = BearyDraft(draftId: "draft", content: "ordinary", images: [], clientReq: "req",
                                   updatedAt: 123, weather: nil, recipientId: nil, recipientName: nil,
                                   recipientAvatar: nil, quoteId: nil, quoteAuthorName: nil, quoteAuthorAvatar: nil,
                                   quoteCreatedAt: nil, quoteContent: nil, quoteImages: [],
                                   quoteIsPublic: nil, quoteDeleted: false)
            draft.attachments = [item("draft-good", hash), item("draft-corrupt", hash), item("draft-legacy", nil)]
            let stem = UUID().uuidString
            let video = UUID().uuidString
            let voice = UUID().uuidString
            let names = [stem + ".jpg", stem + ".mov", stem + ".orig", video + ".mp4",
                         video + "_poster.jpg", voice + ".m4a"]
            func local(_ kind: String, _ name: String, _ owner: Int) -> URL? {
                precondition(owner == scope.accountId && names.contains(name))
                return directory.appendingPathComponent(name)
            }
            let samples = names.map { Data(("ordinary-local-" + $0).utf8) }
            for (name, data) in zip(names, samples) {
                try data.write(to: directory.appendingPathComponent(name))
            }
            draft.images = [BearyDraftImageItem(localFile: names[0], serverKey: nil, state: .pending,
                                                 liveVideoFile: names[1], originalFile: names[2])]
            draft.video = BearyDraftVideoItem(localFile: names[3], posterFile: names[4])
            draft.voice = BearyDraftVoiceItem(voiceId: voice, duration: 1)
            draft.updatedAt = Date().timeIntervalSince1970
            var other = draft
            other.draftId = "other"
            other.clientReq = "other-req"
            other.deviceOnly = true
            other.voice = nil
            other.attachments = nil
            other.video = nil
            let history = directory.appendingPathComponent("beary_draft_v3_77.json")
            let checkpoint = directory.appendingPathComponent("beary_edit_checkpoint_77_protected.json")
            func scan() -> BearyDraftStore.PhysicalExportInventory? {
                BearyDraftStore.physicalExportInventory(in: directory, accountId: scope.accountId)
            }
            // Retired sources deny shared bytes, but never contribute rows.
            do {
                let marker = directory.appendingPathComponent(BearyDraftStore.retirementName)
                let global = directory.appendingPathComponent("beary_draft_v3.json")
                let slot = directory.appendingPathComponent("beary_draft_v2.json")
                try JSONEncoder().encode([other]).write(to: global)
                let oldImages = [BearyDraftImageItem(localFile: "retired-only.jpg", serverKey: nil, state: .pending)]
                let slotImages = try JSONSerialization.jsonObject(with: JSONEncoder().encode(oldImages))
                let slotBytes = try JSONSerialization.data(withJSONObject: [
                    "content": "old", "images": slotImages, "clientReq": "retired2", "updatedAt": 200
                ])
                try slotBytes.write(to: slot)
                precondition(scan() == nil)
                try BearyDraftStore.retirementBytes.write(to: marker)
                let retired = scan()!
                precondition(retired.excludedFiles.contains("retired-only"))
                let unknown = directory.appendingPathComponent("beary_draft_v99.json")
                try bad.write(to: unknown)
                precondition(scan() == nil)
                precondition(BearyDraftStore.strictPhysicalReferences(in: directory, drafts: [],
                    forLogicalAccountId: scope.accountId) == nil)
                let untouched = try Data(contentsOf: unknown) // local-first: allow synthetic fixture only
                precondition(untouched == bad)
                try FileManager.default.removeItem(at: unknown)
                let probe = Builder(accountId: scope.accountId, scope: scope)
                var fresh = draft
                fresh.images = []
                fresh.video = nil
                fresh.voice = nil
                fresh.attachments = nil
                precondition(probe.projectDrafts([draft], reserved: [], includedIds: [], inventory: retired))
                precondition(probe.payload.drafts.isEmpty)
                let clean = Builder(accountId: scope.accountId, scope: scope)
                precondition(clean.projectDrafts([fresh], reserved: [], includedIds: [], inventory: retired))
                precondition(clean.payload.drafts.map(\.draftId) == [fresh.draftId])
                try bad.write(to: slot, options: .atomic)
                precondition(!retired.isCurrent() && scan() == nil)
                for url in [marker, global, slot] { try FileManager.default.removeItem(at: url) }
            }
            let originalInventory = scan()!
            try JSONEncoder().encode([other]).write(to: history)
            precondition(!originalInventory.isCurrent())
            let historical = scan()!
            let denied = Builder(accountId: scope.accountId, scope: scope)
            precondition(denied.projectDrafts([draft], reserved: [], includedIds: [], inventory: historical))
            precondition(denied.payload.drafts.isEmpty)
            let edit = BearyDraftStore.BearyEditCheckpoint(entryId: "protected", accountId: 77,
                content: "hidden-edit", images: draft.images, voice: draft.voice, updatedAt: draft.updatedAt)
            try JSONEncoder().encode(edit).write(to: checkpoint)
            precondition(!historical.isCurrent())
            try JSONEncoder().encode([BearyDraft]()).write(to: history, options: .atomic)
            let editing = scan()!
            precondition(editing.excludedFiles.contains(stem.lowercased()))
            precondition(!denied.projectDrafts([draft], reserved: [], includedIds: [], inventory: editing))
            try bad.write(to: checkpoint, options: .atomic)
            precondition(scan() == nil && !editing.isCurrent())
            try FileManager.default.removeItem(at: checkpoint)
            var pending = draft
            pending.attachments = nil
            let editBytes = try JSONEncoder().encode(edit)
            let beforeOpen = Builder(accountId: scope.accountId, scope: scope)
            precondition(beforeOpen.projectDrafts([pending], reserved: [], includedIds: [], inventory: scan()!))
            try editBytes.write(to: checkpoint, options: .atomic)
            beforeOpen.collectDraftFiles(resolveLocal: { _, _, _ in preconditionFailure() })
            precondition(beforeOpen.draftProofs.isEmpty && beforeOpen.payload.draftFiles.isEmpty)
            try FileManager.default.removeItem(at: checkpoint)

            // After resolution the checks are pre-prepare, prepare entry,
            // hashFile open and first chunk. Change only the inventory.
            var resolved = false
            var polls = 0
            let changing = BearyOrdinaryExportScope.syntheticLease {
                if resolved {
                    polls += 1
                    if polls == 4 {
                        do { try editBytes.write(to: checkpoint, options: .atomic) }
                        catch { preconditionFailure("Synthetic checkpoint write failed") }
                    }
                }
                return true
            }
            let duringRead = Builder(accountId: changing.accountId, scope: changing)
            precondition(duringRead.projectDrafts([pending], reserved: [], includedIds: [], inventory: scan()!))
            duringRead.collectDraftFiles(resolveLocal: { kind, name, owner in
                precondition(!resolved)
                resolved = true
                return local(kind, name, owner)
            })
            precondition(polls >= 4 && duringRead.draftProofs.isEmpty && duringRead.payload.draftFiles.isEmpty)
            try FileManager.default.removeItem(at: checkpoint)
            let revisionProbe = Builder(accountId: scope.accountId, scope: scope)
            precondition(revisionProbe.projectDrafts([pending], reserved: [], includedIds: [], inventory: scan()!))
            revisionProbe.collectDraftFiles(resolveLocal: local)
            precondition(revisionProbe.draftSnapshotCurrent())
            try JSONEncoder().encode([other]).write(to: history, options: .atomic)
            precondition(!revisionProbe.draftSnapshotCurrent())
            if case .success = revisionProbe.finish() { preconditionFailure() }
            try JSONEncoder().encode([BearyDraft]()).write(to: history, options: .atomic)
            let inventory = scan()!
            let published = Builder(accountId: scope.accountId, scope: scope)
            precondition(!published.projectDrafts([draft], reserved: [voice.lowercased()],
                                                  includedIds: [], inventory: inventory))
            // A matching digest is valid even when the file is newer than the draft.
            // Revoke in the middle of the first attachment, before resolving the second.
            let large = Data(repeating: 0x61, count: 2 * 1024 * 1024 + 1)
            let largeURL = directory.appendingPathComponent("large")
            try large.write(to: largeURL)
            var hashed = draft
            hashed.updatedAt = 1
            hashed.images = []
            hashed.voice = nil
            hashed.video = nil
            hashed.attachments = [item("large", BearyCrypto.sha256Hex(large)), item("draft-good", hash)]
            let allowed = Builder(accountId: scope.accountId, scope: scope)
            precondition(allowed.projectDrafts([hashed], reserved: [], includedIds: [], inventory: inventory))
            allowed.collectDraftFiles(resolveAttachment: { record, _ in record.id == "large" ? largeURL : draftURL })
            precondition(allowed.draftProofs.count == 2 && allowed.draftSnapshotCurrent())
            var started = false
            var reads = 0
            let revocable = BearyOrdinaryExportScope.syntheticLease {
                if started { reads += 1 }
                return reads < 5
            }
            let cancelled = Builder(accountId: revocable.accountId, scope: revocable)
            precondition(cancelled.projectDrafts([hashed], reserved: [], includedIds: [], inventory: inventory))
            cancelled.collectDraftFiles(resolveAttachment: { record, _ in
                precondition(!started && record.id == "large")
                started = true
                return largeURL
            })
            precondition(reads >= 5 && cancelled.draftProofs.isEmpty && cancelled.payload.draftFiles.isEmpty)
            if case .success = cancelled.finish() { preconditionFailure() }
            try bad.write(to: largeURL, options: .atomic)
            precondition(!allowed.draftSnapshotCurrent())
            let conflict = Builder(accountId: scope.accountId, scope: scope)
            precondition(conflict.projectDrafts([draft, other], reserved: [], includedIds: [], inventory: inventory))
            precondition(conflict.payload.drafts.isEmpty)
            conflict.collectDraftFiles(resolveLocal: { _, _, _ in preconditionFailure() })

            var ordinary = draft
            ordinary.attachments = nil
            var authorized = true
            let lease = BearyOrdinaryExportScope.syntheticLease { authorized }
            let probe = Builder(accountId: lease.accountId, scope: lease)
            precondition(probe.projectDrafts([ordinary], reserved: [], includedIds: [], inventory: inventory))
            probe.collectDraftFiles(resolveLocal: local)
            precondition(probe.draftProofs.count == names.count && probe.draftSnapshotCurrent())
            authorized = false
            precondition(!probe.draftSnapshotCurrent())
            if case .success = probe.finish() { preconditionFailure() }
            let swapped = Builder(accountId: scope.accountId, scope: scope)
            precondition(swapped.projectDrafts([ordinary], reserved: [], includedIds: [], inventory: inventory))
            swapped.collectDraftFiles(resolveLocal: local)
            precondition(swapped.draftSnapshotCurrent())
            let original = directory.appendingPathComponent(names[2])
            try bad.write(to: original, options: .atomic)
            precondition(!swapped.draftSnapshotCurrent())
            if case .success = swapped.finish() { preconditionFailure() }
            ordinary.updatedAt = 1
            let stale = Builder(accountId: scope.accountId, scope: scope)
            precondition(stale.projectDrafts([ordinary], reserved: [], includedIds: [], inventory: inventory))
            stale.collectDraftFiles(resolveLocal: local)
            precondition(stale.payload.draftFiles.isEmpty && stale.missingMedia == names.count)
            try samples[2].write(to: original, options: .atomic)
            draft.updatedAt = Date().timeIntervalSince1970
            precondition(builder.projectDrafts([draft], reserved: [], includedIds: [], inventory: inventory))
            builder.collectDraftFiles(resolveLocal: local, resolveAttachment: { record, _ in
                precondition(record.id != "draft-legacy")
                return record.id == "draft-good" ? draftURL : badURL
            })
            precondition(Set(builder.payload.draftFiles.map { $0.name }) == Set(names + ["draft-good"]))
            precondition(builder.draftSnapshotCurrent())
            // A mutable source changes after admission. ZIP must use the frozen copy.
            try bad.write(to: goodURL)
            let comment = Data("ordinary-comment-image".utf8)
            let commentURL = directory.appendingPathComponent("comment")
            try comment.write(to: commentURL)
            let commentHash = BearyCrypto.sha256Hex(comment)
            let comments = [commentHash, hash, "legacy"].enumerated().map { index, key in
                BearyCommentSyncRecord(uuid: "comment-\(index)", entryId: "visible", content: "note",
                                       imageHash: key, createdAt: 1, deleted: false)
            }
            builder.payload.collections.comments = comments
            builder.payload.collections.commentImageData = BearyExportCollections.verifiedCommentImages(comments) {
                $0 == commentHash ? [badURL, commentURL] : [badURL]
            }
            builder.missingMedia += BearyExportCollections.missingMediaCount(builder.payload.collections)
            let report = try builder.finish().get()
            defer { try? FileManager.default.removeItem(at: report.zipURL) }
            let data = try Data(contentsOf: report.zipURL)
            precondition(report.missingMedia == 6 && report.counts.attachments == 2)
            precondition(samples.allSatisfy { data.range(of: $0) != nil })
            precondition(data.range(of: bytes) != nil && data.range(of: bad) == nil)
            precondition(data.range(of: bad.base64EncodedData()) == nil)
            precondition(data.range(of: comment.base64EncodedData()) != nil)
            let unchanged = try Data(contentsOf: badURL)
            precondition(unchanged == bad)
            return data
        }
        #endif

        private static func zipFileURL() -> URL {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd-HHmmss"
            let stamp = formatter.string(from: Date())
                + "-" + String(UUID().uuidString.prefix(8))
            let name = String(
                format: NSLocalizedString("settings.backup.file_name", comment: ""),
                stamp)
            let withExtension = name.lowercased().hasSuffix(".zip") ? name : name + ".zip"
            return FileManager.default.temporaryDirectory.appendingPathComponent(withExtension)
        }
    }

    // MARK: - 解析与校验（导入侧）

    /// 从解压文件表认备份包：有 manifest.json 且格式对才算；
    /// 校验或数据解码任一失败回 failure，调用方整包拒绝、
    /// 明说损坏，不落到通用识别把 data.json 当日记猜。
    static func parseRestorePackage(
        files: [BearyDiaryImport.ZipReader.FileEntry]
    ) -> Result<RestorePackage, BearyBackupPackage.VerifyFailure>? {
        var byName: [String: URL] = [:]
        var manifestData: Data?
        var dataJSON: Data?
        for file in files where !file.name.hasSuffix("/") {
            if let url = file.fileURL {
                byName[file.name] = url
            }
            if file.name == BearyBackupPackage.manifestFileName {
                manifestData = file.loadData()
            }
            if file.name == BearyBackupPackage.dataFileName {
                dataJSON = file.loadData()
            }
        }
        guard let manifestData = manifestData else { return nil }
        guard let manifest = BearyBackupPackage.decodeManifest(manifestData),
              manifest.format == BearyBackupPackage.formatName else {
            return nil
        }
        if let failure = BearyBackupPackage.verify(
            manifest: manifest, filesOnDisk: byName) {
            return .failure(failure)
        }
        guard let dataJSON = dataJSON else {
            return .failure(.missingFile(BearyBackupPackage.dataFileName))
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let payload: Payload
        do {
            payload = try decoder.decode(BearyBackupPackage.RestorePayload.self, from: dataJSON).value
        } catch BearyBackupPackage.VerifyFailure.collectionLimitExceeded(let issue) {
            return .failure(.collectionLimitExceeded(issue))
        } catch {
            return .failure(.manifestUnreadable)
        }
        guard payload.permitsVersion(manifest.formatVersion) else { return .failure(.manifestUnreadable) }
        return .success(RestorePackage(
            manifest: manifest, payload: payload,
            filesOnDisk: byName, tempDirectory: nil))
    }

    // MARK: - 恢复

    /// 合并恢复（后台队列）：媒体先落盘并把旧 key 重映射到
    /// 内容哈希，日记按原 id 合并（本机更新的篇保留不覆盖），
    /// 其余集合按各自合并口径。暗格篇即使被夹带也跳过。
    /// 完成时在主线程回调。
    static func restore(
        _ package: RestorePackage,
        accountId: Int,
        retry: DiaryRetry? = nil,
        shouldContinue: @escaping () -> Bool = { true },
        completion: @escaping (RestoreReport) -> Void
    ) {
        let owner = SessionManager.shared.handoffLocalOwner()
        let ownerGeneration = BearyPeoplePublicationFence.shared.rowOwnerGeneration
        let draftTicket = BearyLocalClearDurableState.captureLocalMutation()
        let sessionGeneration = SessionManager.shared.currentSessionGeneration
        let authEpoch = SessionManager.shared.currentAuthEpoch
        let purgeGeneration = BearyEntrySync.shared.purgeGeneration(forAccountId: accountId)
        let clearEpoch = BearyCloudKitCheckpointStore.currentClearEpoch
        let scopeIsCurrent = {
            owner == accountId && ownerGeneration == BearyPeoplePublicationFence.shared.rowOwnerGeneration
                && BearyLocalClearDurableState.acceptsLocalMutation(draftTicket)
                && shouldContinue() && SessionManager.shared.currentSessionGeneration == sessionGeneration
                && SessionManager.shared.currentAuthEpoch == authEpoch
                && BearyEntrySync.shared.purgeGeneration(forAccountId: accountId) == purgeGeneration
                && BearyCloudKitCheckpointStore.currentClearEpoch == clearEpoch
        }
        restoreQueue.async {
            // Directly constructed RestorePackage objects also pass the
            // same admission check, off-main and before journal recovery.
            if let issue = package.payload.collections.collectionLimitIssue {
                var report = RestoreReport()
                report.failed = 1
                report.collectionLimitIssue = issue
                let rejected = report
                DispatchQueue.main.async { completion(rejected) }
                return
            }
            let (restored, pendingSettings) = restoreSync(
                package, accountId: accountId, retry: retry, draftTicket: draftTicket, shouldContinue: scopeIsCurrent)
            DispatchQueue.main.async {
                var report = restored
                // 设置副作用（主题／语言／提醒重排）须主线程应用：
                // R2 P1-15 根除后台 semaphore.wait 等主线程，改在
                // completion 前的主线程块里应用；apply 前再查账号，
                // 排队期间切号不把旧包设置写进新账号。
                func finish() {
                    if !scopeIsCurrent() { report.cancelled = true }
                    if !report.cancelled && report.spaceIssue == nil {
                        BearyEntrySync.shared.kickIfNeeded(userId: accountId, force: true)
                    }
                    completion(report)
                }
                guard !pendingSettings.isEmpty, !report.cancelled, scopeIsCurrent() else {
                    finish()
                    return
                }
                BearySettingsSync.applyBackupSnapshot(
                    pendingSettings, exportedAtMs: BearySettingsBackupMerge
                        .exportedAtMs(fromISO8601: package.manifest.exportedAt),
                    accountId: accountId, isCurrent: scopeIsCurrent
                ) { applied, failed, cancelled in
                    report.settings = applied
                    report.failed += failed
                    if cancelled { report.cancelled = true }
                    finish()
                }
            }
        }
    }

    private typealias BackupVoiceOwnerKind = BearyBackupPackage.VoiceOwnerBucket

    private enum BackupVoiceDecision {
        case notApplicable
        case keepLocal
        case unavailable
        case missing
        case ready(hash: String, fileExtension: String)
    }

    /// A VoiceRef names a physical entry ID, not a record revision. Only a
    /// unique archive owner may claim it. Both explicit refs and legacy
    /// media/voiceKey refs end at the same content-addressed store, never
    /// the mutable per-entry audio path which a re-recording can own.
    private struct BackupVoiceSources {
        let refs: [String: [VoiceRef]]
        let ownerCounts: [String: Int]
        let scopedIds: Set<String>
        let mediaRefs: [String: [MediaRef]]
        let stemOwners: [String: Set<String>]

        init(payload: Payload, localVoiceIds: Set<String>, localVoiceStems: Set<String>) {
            refs = Dictionary(grouping: payload.voice, by: \.entryId)
            mediaRefs = Dictionary(grouping: payload.media, by: \.key)
            var counts: [String: Int] = [:]
            var aliases: [String: Set<String>] = [:]
            var ids = Set(refs.keys)
            let localStems = Set(localVoiceIds.map { BearyVoiceStore.sanitizedId($0).precomposedStringWithCanonicalMapping.lowercased() })
                .union(localVoiceStems)
            func noteOwner(_ id: String) {
                let stem = BearyVoiceStore.sanitizedId(id).precomposedStringWithCanonicalMapping.lowercased()
                counts[id, default: 0] += 1
                aliases[stem, default: []].insert(id)
                if localStems.contains(stem) { ids.insert(id) }
            }
            func hasVoice(_ entry: Entry) -> Bool {
                entry.voiceKey?.nonBlank != nil || entry.voiceDuration != nil
                    || entry.voiceFileExtension?.nonBlank != nil
            }
            for entry in payload.diaries {
                guard let id = entry.id, !id.isEmpty else { continue }
                noteOwner(id)
                if hasVoice(entry) { ids.insert(id) }
            }
            for item in payload.trash {
                noteOwner(item.id)
                if let entry = item.entrySnapshot, hasVoice(entry) { ids.insert(item.id) }
            }
            // A ref can itself supply a competing lossy/case alias even if
            // the other owner record is missing or invalid.
            for id in refs.keys { aliases[BearyVoiceStore.sanitizedId(id).precomposedStringWithCanonicalMapping.lowercased(), default: []].insert(id) }
            // Both halves of a voice alias must enter the owner proof, even
            // if only one row in the imported package carries voice fields.
            for alias in aliases.values where alias.count > 1 && !alias.isDisjoint(with: ids) { ids.formUnion(alias) }
            ownerCounts = counts
            scopedIds = ids
            stemOwners = aliases
        }
    }

    /// Read only: a missing directory can be empty; permission/I/O failure is
    /// unknown. The playback lookup is by stem and supported extension (not
    /// just the extension in this backup), so alternate files count too.
    private static func currentBackupVoiceStems(accountId: Int) -> Set<String>? {
        guard let dir = BearyVoiceStore.readOnlyDirectory(forAccount: accountId) else { return nil }
        do {
            let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            return Set<String>(names.compactMap { name in
                guard BearyVoiceStore.supportedExtensions.contains((name as NSString).pathExtension.lowercased()),
                      let stem = name.firstIndex(of: "."), stem != name.startIndex else { return nil }
                return String(name[..<stem]).precomposedStringWithCanonicalMapping.lowercased()
            })
        } catch let error as NSError where error.domain == NSCocoaErrorDomain
            && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) { return [] }
        catch { return nil }
    }

    private static func currentBackupVoiceFiles(entryId: String, accountId: Int) -> [URL]? {
        guard let dir = BearyVoiceStore.readOnlyDirectory(forAccount: accountId) else { return nil }
        let stem = BearyVoiceStore.sanitizedId(entryId)
        // Lossy stem aliases have no unique physical owner proof here.
        guard stem == entryId else { return nil }
        do {
            let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            return names.filter {
                $0.precomposedStringWithCanonicalMapping.lowercased().hasPrefix(stem.precomposedStringWithCanonicalMapping.lowercased() + ".") && BearyVoiceStore.supportedExtensions.contains(
                    ($0 as NSString).pathExtension.lowercased())
            }.map { dir.appendingPathComponent($0) }
        } catch let error as NSError where error.domain == NSCocoaErrorDomain
            && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
            return []
        } catch { return nil }
    }

    private static func backupVoicePlaybackMatches(entryId: String, hash: String,
                                                    fileExtension: String, accountId: Int) -> Bool {
        guard let files = currentBackupVoiceFiles(entryId: entryId, accountId: accountId),
              files.count <= 1 else { return false }
        if let file = files.first {
            guard file.lastPathComponent.hasPrefix(entryId + "."),
                  file.pathExtension.lowercased() == fileExtension,
                  let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true else { return false }
            return BearyDiaryAttachmentStore.fileHash(at: file) == hash
        }
        return BearyCloudKitSync.ensurePersistentMedia(forKey: hash)
    }

    /// Resolve a candidate before changing its record. Different-domain
    /// claims, ambiguous/unknown source, and any different existing local
    /// recording are not a license to replace the owner's current data.
    /// A newer backup with different audio remains a partial restore until
    /// the real archive + voice writer have a shared transactional receipt.
    private static func prepareBackupVoice(
        entryId: String, entry: Entry?, kind: BackupVoiceOwnerKind, version: Int?,
        sources: BackupVoiceSources, package: RestorePackage, keyMap: [String: String],
        accountId: Int, shouldContinue: () -> Bool
    ) -> BackupVoiceDecision {
        let stem = BearyVoiceStore.sanitizedId(entryId).precomposedStringWithCanonicalMapping.lowercased()
        // Unknown primary/trash/recording state cannot prove this is a
        // non-voice write. Re-read current owners even when the package omitted
        // voice fields: a hash-only local recording may have arrived meanwhile.
        guard shouldContinue(), let publication = BearyPeoplePublicationFence.shared.current(),
              let live = BearyEntrySyncStore.strictBackupVoiceOwners(
                accountId: accountId, matching: [entryId]),
              let trash = BearyTrashSyncStore.completeExportItems(accountId: accountId),
              let localFiles = currentBackupVoiceFiles(entryId: entryId, accountId: accountId)
        else { return .unavailable }
        let trashed = trash.filter { $0.id == entryId }
        func hasVoice(_ entry: Entry) -> Bool {
            entry.voiceKey?.nonBlank != nil || entry.voiceDuration != nil
                || entry.voiceFileExtension?.nonBlank != nil
        }
        if !sources.scopedIds.contains(entryId), localFiles.isEmpty,
           !live.contains(where: hasVoice),
           !trashed.compactMap(\.entrySnapshot).contains(where: hasVoice),
           !trash.contains(where: { $0.id != entryId
               && BearyVoiceStore.sanitizedId($0.id).precomposedStringWithCanonicalMapping.lowercased() == stem }),
           BearyPeoplePublicationFence.shared.current() == publication {
            return .notApplicable
        }
        guard sources.stemOwners[stem] == Set([entryId]),
              let entry, entry.id == entryId, !entry.isArchived, !entry.isSample,
              let tombstones = BearyTombstoneStore.strictBackupVoiceTombstones(accountId: accountId)
        else { return .unavailable }
        guard !trash.contains(where: { $0.id != entryId
            && BearyVoiceStore.sanitizedId($0.id).precomposedStringWithCanonicalMapping.lowercased() == stem }) else { return .unavailable }
        let local = live.first ?? trashed.first?.entrySnapshot
        let localVersion = live.first.map { $0.updatedAt ?? $0.createdAt ?? 0 }
            ?? trashed.first.map { $0.deletedAt ?? 0 }
        let tombstoneAllowsOwner: Bool
        switch (kind, tombstones[entryId]) {
        case (_, .some(.purge)), (.diary, .some(.delete)), (.trash, .some(.restore)):
            tombstoneAllowsOwner = false
        default: tombstoneAllowsOwner = true
        }
        switch BearyBackupPackage.voiceOwnerDecision(packageOwnerCount: sources.ownerCounts[entryId] ?? 0,
            liveCount: live.count, trashCount: trashed.count, incoming: kind,
            incomingVersion: version, localVersion: localVersion, tombstoneAllowsOwner: tombstoneAllowsOwner) {
        case .unavailable: return .unavailable
        case .keepCurrent: return .keepLocal
        case .candidate: break
        }
        guard BearyPeoplePublicationFence.shared.current() == publication else { return .unavailable }
        let sameVersion = localVersion != nil && localVersion == version
        if let currentTrash = trashed.first, currentTrash.isVaulted || currentTrash.entrySnapshot == nil {
            return .unavailable
        }
        if let local, local.isArchived || local.isFaceLocked != entry.isFaceLocked {
            return .unavailable
        }
        let refs = sources.refs[entryId] ?? []
        guard refs.count <= 1 else { return .unavailable }
        let originalKey = entry.voiceKey?.nonBlank
        if let originalKey, (sources.mediaRefs[originalKey] ?? []).count > 1 { return .unavailable }
        let declaredExtension = entry.voiceFileExtension?.nonBlank?.lowercased()
        let ext = refs.first?.fileExtension.lowercased() ?? declaredExtension ?? "m4a"
        guard BearyVoiceStore.supportedExtensions.contains(ext),
              declaredExtension == nil || declaredExtension == ext else { return .unavailable }
        var source: URL?
        var digest: String?
        if let ref = refs.first {
            source = package.filesOnDisk[ref.path]
            if let source { digest = BearyDiaryAttachmentStore.fileHash(at: source) }
            guard digest != nil else {
                return local == nil && localFiles.isEmpty ? .missing : .unavailable
            }
            if let originalKey, BearyCloudKitSync.isContentHash(originalKey),
               digest != originalKey.lowercased() { return .unavailable }
            if let originalKey, let mapped = keyMap[originalKey], digest != mapped {
                return .unavailable
            }
        } else if let originalKey {
            let media = sources.mediaRefs[originalKey] ?? []
            guard media.count <= 1 else { return .unavailable }
            digest = keyMap[originalKey]
            if digest == nil, BearyCloudKitSync.isContentHash(originalKey) { digest = originalKey.lowercased() }
            if BearyCloudKitSync.isContentHash(originalKey), digest != originalKey.lowercased() {
                return .unavailable
            }
        }
        guard let hash = digest, BearyCloudKitSync.isContentHash(hash) else {
            // No verified audio in this backup. Preserve existing owners; a
            // genuinely new record may recover its text with a missing count.
            return local == nil && localFiles.isEmpty ? .missing : .unavailable
        }
        // Saving a changed voiceKey for an existing record can delete its
        // local recording in saveDay. Reject that cross-file change until
        // there is a single writer/receipt, rather than leave mismatched
        // metadata which playback would resolve to the old per-ID file.
        if sameVersion {
            guard local?.voiceKey == hash,
                  (local?.voiceFileExtension?.lowercased() ?? "m4a") == ext else { return .unavailable }
        } else if let old = local?.voiceKey?.nonBlank, old != hash { return .unavailable }
        guard localFiles.count <= 1 else { return .unavailable }
        if let file = localFiles.first {
            guard local != nil, file.lastPathComponent.hasPrefix(entryId + "."),
                  file.pathExtension.lowercased() == ext,
                  let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true,
                  BearyDiaryAttachmentStore.fileHash(at: file) == hash else { return .unavailable }
        }
        guard shouldContinue(), BearyPeoplePublicationFence.shared.current() == publication else { return .unavailable }
        // The original per-entry file is never deleted/replaced here. The
        // persistent content hash is verified before metadata can bind it.
        if let source {
            guard BearyCloudKitSync.installMediaFile(from: source, expectedHash: hash) else {
                return .unavailable
            }
        }
        guard BearyCloudKitSync.ensurePersistentMedia(forKey: hash), shouldContinue(),
              BearyPeoplePublicationFence.shared.current() == publication else { return .unavailable }
        return sameVersion ? .keepLocal : .ready(hash: hash, fileExtension: ext)
    }

    private static let restoreQueue = DispatchQueue(label: "beary.restore.serial", qos: .userInitiated)

    // Same queue, owner checks and original clear ticket as cold launch.
    static func retryInterruptedRestoreFromSettings(_ completion: @escaping () -> Void) {
        dispatchPrecondition(condition: .onQueue(.main))
        resumeInterruptedRestore()
        restoreQueue.async { DispatchQueue.main.async { completion() } }
    }

    static func resumeInterruptedRestore() {
        guard BearyPaths.restoreAdmission.blocked else { return }
        guard Thread.isMainThread else {
            DispatchQueue.main.async { resumeInterruptedRestore() }
            return
        }
        guard let owner = SessionManager.shared.handoffLocalOwner() else {
            restoreQueue.async { releaseAfterRecovery() }
            return
        }
        let generation = BearyPeoplePublicationFence.shared.rowOwnerGeneration
        let auth = SessionManager.shared.currentAuthEpoch
        let session = SessionManager.shared.currentSessionGeneration
        let ticket = BearyLocalClearDurableState.captureLocalMutation()
        let purge = BearyEntrySync.shared.purgeGeneration(forAccountId: owner)
        let epoch = BearyCloudKitCheckpointStore.currentClearEpoch
        restoreQueue.async {
            defer { releaseAfterRecovery() }
            _ = recover(owner, ticket: ticket) {
                generation == BearyPeoplePublicationFence.shared.rowOwnerGeneration &&
                    session == SessionManager.shared.currentSessionGeneration &&
                    auth == SessionManager.shared.currentAuthEpoch &&
                    purge == BearyEntrySync.shared.purgeGeneration(forAccountId: owner) &&
                    epoch == BearyCloudKitCheckpointStore.currentClearEpoch
            }
        }
    }

    // Serial with the original writer. Never lift a barrier on a failed
    // replay, unknown file state or an unresolved explicit clear.
    private static func releaseAfterRecovery() {
        guard !BearyLocalClearDurableState.hasUnresolved,
              BearyPaths.restoreAdmission.reconcile() else { return }
        DispatchQueue.main.async {
            guard !BearyPaths.restoreAdmission.blocked else { return }
            BearyBroadcast.post(name: .restoreBucketAvailable, object: nil)
        }
    }

    private static func recoveryURL() -> URL? { BearyPaths.restoreIntent }

    private static func recoveryRootIdentity(_ url: URL) -> Int? {
        guard case let .present(_, inode, _, _, _, _, _, _)? =
            BearyEditorPreparedFile.stamp(url.deletingLastPathComponent()) else { return nil }
        return Int(truncatingIfNeeded: inode)
    }

    private static func recover(_ owner: Int, ticket: BearyLocalClearDurableState.LocalMutationTicket?,
                                current: () -> Bool) -> Bool {
        guard current(), !BearyLocalClearDurableState.hasUnresolved, let url = recoveryURL() else { return false }
        if BearyEditorPreparedFile.stamp(url) == .absent { return true }
        guard BearyEditorPreparedFile.safeRestorePath(url), let data = try? Data(contentsOf: url),
              let intent = try? JSONDecoder().decode(BearyRestoreJournal.Intent.self, from: data),
              intent.owner == owner, intent.epoch == recoveryRootIdentity(url) else { return false }
        return BearyEntrySync.shared.runDiaryDiskWriteSync(accountId: owner) {
            BearyLocalClearDurableState.withLocalMutation(ticket) {
                let revision = BearyTombstoneStore.currentPeopleExposureRevision()
                func replay() -> Bool {
                    BearyRestoreJournal.replay(url: url, owner: owner, epoch: intent.epoch, current: {
                        current() && BearyLocalClearDurableState.acceptsLocalMutation(ticket) &&
                            revision == BearyTombstoneStore.currentPeopleExposureRevision()
                    }, authorize: { log in
                        guard log.kind == intent.kind, log.ids == intent.ids,
                              let root = BearyPaths.appSupport,
                              let terminal = log.pairs.last else { return false }
                        let home = URL(fileURLWithPath: NSHomeDirectory())
                        let primary = home.appendingPathComponent(terminal.path)
                        let shelfRoot = root.appendingPathComponent("beary_entry_attachments_-1")
                            .appendingPathComponent(".sticker-library-\(owner)")
                        for pair in log.pairs.dropLast() {
                            let file = home.appendingPathComponent(pair.path)
                            let parent = file.deletingLastPathComponent()
                            if log.kind == .draft {
                                guard pair.old == .absent, parent.deletingLastPathComponent().path == root.path,
                                      ["beary_draft_images_-1", "beary_draft_attachments_-1", "beary_voice_-1"]
                                        .contains(parent.lastPathComponent) else { return false }
                            } else {
                                if parent.deletingLastPathComponent().path == shelfRoot.path {
                                    guard log.ids.contains(parent.lastPathComponent),
                                          BearyDiaryAttachmentStore.isValidSyncId(parent.lastPathComponent),
                                          file.lastPathComponent == "meta.json" ||
                                            file.lastPathComponent == pair.hash + ".pdf" else { return false }
                                    continue
                                }
                                guard log.ids.contains(parent.lastPathComponent),
                                      parent.deletingLastPathComponent().path ==
                                        root.appendingPathComponent("beary_entry_attachments_-1").path,
                                      file.lastPathComponent == "meta.json" ||
                                        BearyDiaryAttachmentStore.isValidStoredNameShape(file.lastPathComponent)
                                else { return false }
                            }
                        }
                        // Only replay can resolve these paths while normal
                        // readers, repair-on-read and writers are suspended.
                        let trash = root.appendingPathComponent("beary_trash_sync_-1/trash.json")
                        switch log.kind {
                        case .draft:
                            return primary.path == root.appendingPathComponent("beary_draft_v3_-1.json").path
                        case .day:
                            guard primary.deletingLastPathComponent().path ==
                                root.appendingPathComponent("beary_entry_sync_-1").path,
                                  primary.pathExtension == "json" else { return false }
                        case .trash:
                            guard primary.path == trash.path else { return false }
                        case .retry:
                            guard let id = log.ids.first, BearyDiaryAttachmentStore.isValidSyncId(id),
                                  primary.path == shelfRoot.appendingPathComponent(id).appendingPathComponent("meta.json").path ||
                                  primary.path == root.appendingPathComponent("beary_entry_attachments_-1")
                                    .appendingPathComponent(id).appendingPathComponent("meta.json").path,
                                  let proof = log.retryTrash,
                                  BearyEditorPreparedFile.hashFile(trash, isCurrent: current) == proof else { return false }
                        }
                        if let proof = log.deletionProof {
                            guard BearyDiaryAttachmentStore.restoreDeletionProofLocked() == proof else { return false }
                        } else if log.pairs.count > 1 { return false }
                        guard let table = BearyTombstoneStore.strictBackupVoiceTombstones(accountId: owner)
                        else { return false }
                        return log.ids.allSatisfy {
                            table[$0] != .purge && table[$0] != (log.kind == .day ? .delete : .restore)
                        }
                    })
                }
                if intent.kind == .draft {
                    return BearyDraftStore.performAdmittedAsyncMutation(ticket: ticket, mutation: replay)
                }
                return BearyDiaryAttachmentStore.withRestoreLocks {
                    BearyTrashSyncStore.withRestoreLock(replay)
                }
            } == true
        }
    }

    private static func requiredVisualKeys(_ entry: Entry) -> Set<String> {
        var keys = Set(entry.images ?? [])
        keys.formUnion(entry.quote?.images ?? [])
        for (still, clip) in entry.liveVideos ?? [:] {
            keys.insert(still)
            keys.insert(clip)
        }
        if let key = entry.videoKey { keys.insert(key) }
        if let key = entry.videoPosterKey { keys.insert(key) }
        return Set(keys.compactMap { $0.nonBlank })
    }

    static func availableRestoreBytes(at directory: URL) -> Int64? {
        if let bytes = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage, bytes >= 0 { return bytes }
        return (try? directory.resourceValues(forKeys: [.volumeAvailableCapacityKey])
            .volumeAvailableCapacity).map { Int64($0) }
    }

    static func spaceIssue(for package: RestorePackage, retry: DiaryRetry? = nil)
        -> BearyBackupPackage.RestoreSpaceIssue? {
        let payload = package.payload
        var paths: Set<String>?
        if let ids = retry?.failedIDs {
            // Don't make a single failed entry pay for successful videos again.
            var keys = Set<String>()
            for row in payload.diaries where ids.contains(row.id ?? "") {
                keys.formUnion(requiredVisualKeys(row))
                if let key = row.voiceKey?.nonBlank { keys.insert(key) }
            }
            var selected: Set<String> = [BearyBackupPackage.dataFileName]
            for ref in payload.media where keys.contains(ref.key) { selected.insert(ref.path) }
            for ref in payload.voice where ids.contains(ref.entryId) { selected.insert(ref.path) }
            for ref in payload.attachments where ids.contains(ref.entryId) { selected.insert(ref.path) }
            for ref in payload.stickerLibrary?.refs ?? [] where ids.contains(ref.entryId) { selected.insert(ref.path) }
            for ref in payload.transcriptSidecars ?? [] where ids.contains(ref.key) { selected.insert(ref.path) }
            paths = selected
        }
        var bytes: Int64 = 0
        for file in package.manifest.files where paths?.contains(file.path) != false {
            guard file.bytes >= 0, file.bytes <= Int64.max - bytes else { return .unavailable }
            bytes += file.bytes
        }
        return BearyBackupPackage.restoreSpaceIssue(
            available: availableRestoreBytes(at: BearyPaths.temporary), installation: bytes)
    }

    private static func restoreSync(
        _ package: RestorePackage,
        accountId: Int,
        retry: DiaryRetry?,
        draftTicket: BearyLocalClearDurableState.LocalMutationTicket?,
        shouldContinue: @escaping () -> Bool
    ) -> (RestoreReport, [(key: String, value: String, updatedAtMs: Int64?)]) {
        var report = RestoreReport()
        guard shouldContinue() else { report.cancelled = true; return (report, []) }
        guard package.payload.permitsVersion(package.manifest.formatVersion),
              let package = package.recovering(accountId, retry: retry) else {
            report.failed = 1
            return (report, [])
        }
        // User confirmation may have been open for a while. Recheck on the
        // restore queue before touching the journal, media cache or diaries.
        if let issue = spaceIssue(for: package, retry: retry) {
            report.spaceIssue = issue
            report.failed = 1
            return (report, [])
        }
        guard let support = BearyPaths.appSupport, BearyEditorPreparedFile.safeRestorePath(support),
              (try? FileManager.ensureDirectory(at: support)) != nil,
              let logURL = recoveryURL(), let rootIdentity = recoveryRootIdentity(logURL) else {
            report.failed += 1
            return (report, [])
        }
        guard recover(accountId, ticket: draftTicket, current: shouldContinue) else {
            report.interrupted = BearyEditorPreparedFile.stamp(logURL) != .absent
            report.failed += 1
            return (report, [])
        }
        releaseAfterRecovery()
        guard !BearyPaths.restoreAdmission.blocked else { report.interrupted = true; return (report, []) }
        func transaction(_ kind: BearyRestoreJournal.Kind, _ ids: [String]) -> BearyRestoreJournal {
            BearyRestoreJournal(url: logURL, owner: accountId,
                epoch: rootIdentity, kind: kind, ids: ids)
        }
        var payload = package.payload
        if let retry {
            guard !retry.failedIDs.isEmpty,
                  BearyBackupPackage.verify(manifest: package.manifest, filesOnDisk: package.filesOnDisk) == nil,
                  shouldContinue() else {
                report.failed += 1
                return (report, [])
            }
            // Retain the original owner/duplicate proof, but only attempt the
            // failed diary rows. Never replay drafts, trash or preferences.
            payload.diaries.removeAll { !retry.failedIDs.contains($0.id ?? "") }
            let required = payload.diaries.reduce(into: Set<String>()) { keys, row in
                keys.formUnion(requiredVisualKeys(row))
                if let voice = row.voiceKey?.nonBlank { keys.insert(voice) }
            }
            payload.media.removeAll { !required.contains($0.key) }
            payload.drafts = []
            payload.trash = []
            payload.draftFiles = []
            payload.settings = []
            payload.avatar = nil
            payload.draftSongs = nil
            payload.templates = []
            payload.attachmentTombstones = []
        } else {
            report.missingMedia = package.manifest.missingMedia
        }
        // Only filter incoming material. A restored marker is never a deletion
        // instruction for this device, the sync service, or the recycle bin.
        guard let priorMarkers = BearyDiaryBackupMarkers.snapshot(owner: accountId), shouldContinue() else {
            report.failed += 1
            return (report, [])
        }
        let incoming = payload.diaryBackupRetiredHashes ?? []
        guard let tombstones = BearyTombstoneStore.strictBackupVoiceTombstones(accountId: accountId) else {
            report.failed += 1
            return (report, [])
        }
        let protectedHashes = priorMarkers.inbound.union(incoming)
        func retired(_ id: String) -> Bool {
            tombstones[id] == .purge || (!protectedHashes.isEmpty && protectedHashes.contains(BearyBackupPackage.diaryDigest(id)))
        }
        if !protectedHashes.isEmpty || tombstones.values.contains(.purge) {
            let count = payload.diaries.count + payload.trash.count
            payload.diaries.removeAll { $0.id.map(retired) == true }
            payload.trash.removeAll { retired($0.id) }
            report.skippedRetiredDiaries += count - payload.diaries.count - payload.trash.count
            // Quotes can embed the removed entry even when their own parent survives.
            func withoutRetiredQuote(_ row: Entry) -> Entry {
                guard row.quoteId.map(retired) == true || row.quote?.id.map(retired) == true else { return row }
                var clean = row
                clean.quoteId = nil
                clean.quote = nil
                return clean
            }
            payload.diaries = payload.diaries.map(withoutRetiredQuote)
            for i in payload.trash.indices {
                let parent = payload.trash[i].entrySnapshot
                payload.trash[i].entrySnapshot = parent.map(withoutRetiredQuote)
            }
            for i in payload.drafts.indices where payload.drafts[i].quoteId.map(retired) == true {
                var draft = payload.drafts[i].quoteReferenceOnly
                draft.quoteId = nil
                payload.drafts[i] = draft
            }
            payload.stickerLibrary?.refs?.removeAll { retired($0.entryId) }
            payload.voice.removeAll { retired($0.entryId) }
            payload.attachments.removeAll { retired($0.entryId) }
            payload.conflictSnapshots?.removeAll { retired($0.entryId) }
            let required = Set(Builder.mediaKeys(entries: payload.diaries, trash: payload.trash, payload: payload))
            payload.media.removeAll { !required.contains($0.key) }
        }
        let initialEntries = BearyDiaryBookStore.localEntries(accountId: accountId)
        // These tolerant reads can only expand the reject scope. The actual
        // owner decision still requires strict current primary/trash proof.
        var localVoiceIds = Set(initialEntries.filter {
            $0.voiceKey?.nonBlank != nil || $0.voiceDuration != nil || $0.voiceFileExtension?.nonBlank != nil
        }.compactMap { $0.id })
        for item in BearyTrashSyncStore.loadAll(accountId: accountId) ?? [] {
            if let snapshot = item.entrySnapshot,
               snapshot.voiceKey?.nonBlank != nil || snapshot.voiceDuration != nil || snapshot.voiceFileExtension?.nonBlank != nil {
                localVoiceIds.insert(item.id)
            }
        }
        let voiceSources = BackupVoiceSources(payload: package.payload, localVoiceIds: localVoiceIds,
            localVoiceStems: currentBackupVoiceStems(accountId: accountId) ?? [])
        // A detached explicit VoiceRef cannot be restored by any record.
        if retry == nil {
            report.missingMedia += payload.voice.filter { voiceSources.ownerCounts[$0.entryId] == nil }.count
        }

        // 媒体落盘：字节进内容寻址缓存，旧 key → 哈希映射。
        var keyMap: [String: String] = [:]
        for ref in payload.media {
            guard shouldContinue() else { report.cancelled = true; return (report, []) }
            guard let source = package.filesOnDisk[ref.path] else {
                report.missingMedia += 1
                continue
            }
            let size = ((try? FileManager.default.attributesOfItem(
                atPath: source.path))?[.size] as? NSNumber)?.int64Value ?? 0
            if let hash = try? BearyCloudKitSync.cacheMediaFile(
                at: source, totalBytes: size, progress: nil, isCancelled: { !shouldContinue() }),
                BearyCloudKitSync.ensurePersistentMedia(forKey: hash) {
                keyMap[ref.key] = hash
                report.mediaFiles += 1
            } else {
                report.missingMedia += 1
            }
        }
        // Never fall back to an old key after a failed import. Only an
        // unlisted, verified local content hash can fill a legacy omission.
        func visualMediaReady(_ keys: Set<String>) -> Bool {
            for key in keys {
                let references = voiceSources.mediaRefs[key]?.count ?? 0
                let canonical = key.lowercased()
                guard BearyEntrySyncStore.acceptsRestoreMedia(
                    key: key, referenceCount: references, installed: keyMap[key],
                    localCopyVerified: BearyCloudKitSync.ensurePersistentMedia(forKey: canonical))
                else { return false }
                if references == 0 { keyMap[key] = canonical }
            }
            return true
        }
        func remap(_ key: String?) -> String? {
            guard let clean = key?.nonBlank else { return nil }
            return keyMap[clean] ?? clean
        }
        func remapEntry(_ entry: Entry) -> Entry {
            var copy = entry
            copy.images = entry.images?.compactMap { remap($0) }
            copy.tags = entry.tags?.normalizedTags
            if !BearyText.isValidWeatherKey(copy.weather) { copy.weather = nil }
            copy.temperatureC = BearyText.validatedTemperatureC(copy.temperatureC)
            if let live = entry.liveVideos {
                var mapped: [String: String] = [:]
                for (still, liveKey) in live {
                    guard let key = remap(still), let clip = remap(liveKey) else { continue }
                    mapped[key] = clip
                }
                copy.liveVideos = mapped
            }
            if var quote = copy.quote {
                quote.images = quote.images?.compactMap {
                    ($0.nonBlank).map { keyMap[$0] ?? $0 }?.nonBlank
                }
                copy.quote = quote
            }
            copy.videoKey = remap(entry.videoKey)
            copy.videoPosterKey = remap(entry.videoPosterKey)
            copy.voiceKey = remap(entry.voiceKey)
            if let dims = entry.imgDims {
                var mapped: [String: [Int]] = [:]
                for (key, value) in dims {
                    if let image = remap(key) { mapped[image] = value }
                }
                copy.imgDims = mapped
            }
            copy.videoUrl = nil
            copy.videoPosterUrl = nil
            return copy
        }

        // 日记：本机同 id 且更新则保留本机（恢复不回滚新编辑）。
        let existing = BearyDiaryBookStore.localEntries(accountId: accountId)
        var existingById: [String: Entry] = [:]
        for entry in existing {
            if let id = entry.id, !id.isEmpty { existingById[id] = entry }
        }
        let recoveredIDs = Set(package.copyIDs.values)
        var installedIds = Set<String>()
        // Also quarantine the reserved namespace from pre-release mixed backups.
        func reserved(_ ref: AttachmentRef) -> Bool {
            ref.item.id.hasPrefix(BearyDiaryAttachmentStore.shelfPrefix)
                || ref.item.storedName.hasPrefix("stlib1.") || ref.path.hasPrefix("sticker-library/")
        }
        let ordinary = payload.attachments.filter { !reserved($0) }
        let legacy = payload.attachments.filter(reserved)
        let extra = payload.stickerLibrary?.refs ?? []
        let shelfRefs = legacy + extra
        let ordinaryPaths = Set(ordinary.map { $0.path })
        let shelfPaths = Dictionary(grouping: shelfRefs, by: { $0.path })
        let shelfItems = Dictionary(grouping: shelfRefs, by: { $0.item.id })
        let shelfGroups = Dictionary(grouping: shelfRefs, by: { $0.entryId })
        let invalidIndex = payload.stickerLibrary != nil && payload.stickerLibrary?.refs == nil
        report.incompleteStickerLibrary = invalidIndex || !shelfRefs.isEmpty
        let byEntry = Dictionary(grouping: ordinary, by: { $0.entryId })
        let byItem = Dictionary(grouping: ordinary, by: { $0.item.id })
        let diaryCounts = Dictionary(grouping: payload.diaries.compactMap { $0.id }, by: { $0 })
        let records = Dictionary(grouping: package.manifest.files, by: { $0.path })
        func matchesManifest(_ path: String, _ plan: BearyEditorPreparedFile) -> Bool {
            guard let listed = records[path], listed.count == 1, let item = listed.first else { return false }
            return plan.bytes == item.bytes && plan.hash == item.sha256.lowercased()
        }
        func prepareAttachments(_ refs: [AttachmentRef], library: Bool = false, current: () -> Bool)
            -> [(BearyDiaryAttachment, BearyEditorPreparedFile)]? {
            var plans: [(BearyDiaryAttachment, BearyEditorPreparedFile)] = []
            for ref in refs {
                guard current(), (library ? shelfItems : byItem)[ref.item.id]?.count == 1,
                      let source = package.filesOnDisk[ref.path],
                      let dest = BearyDiaryAttachmentStore.restoreTarget(
                        for: ref.item, entryId: ref.entryId, accountId: accountId),
                      let file = BearyEditorPreparedFile.prepareRestore(
                        source: source, target: dest, isCurrent: current),
                      matchesManifest(ref.path, file) else { return nil }
                plans.append((ref.item, file))
            }
            return plans
        }
        let admitted = {
            shouldContinue() && BearyLocalClearDurableState.acceptsLocalMutation(draftTicket)
        }
        // Admit the entire optional group before attaching it to the original
        // day/trash journal. No second publication or trash-only retry for live rows.
        var preparedShelf = Set<String>()
        let legacyPaths = Set(legacy.map { $0.path })
        let trashOccurrences = Dictionary(grouping: package.payload.trash, by: { $0.id })
        func libraryPlans(_ id: String, row: Entry?) -> [(BearyDiaryAttachment, BearyEditorPreparedFile)] {
            guard DiaryStamp.enabled, !invalidIndex, let refs = shelfGroups[id],
                  let row, row.id == id, row.authorId == accountId, row.isMine != false,
                  BearyDiaryBookStore.ordinaryExportAllows(row),
                  (diaryCounts[id]?.count ?? 0) + (trashOccurrences[id]?.count ?? 0) == 1,
                  refs.allSatisfy({ ref in
                      shelfPaths[ref.path]?.count == 1 && !ordinaryPaths.contains(ref.path)
                          && (ref.path.hasPrefix("sticker-library/") ||
                              (legacyPaths.contains(ref.path) && ref.path.hasPrefix("attachments/")))
                          && ref.permitsLibraryRestore(account: accountId, enabled: DiaryStamp.enabled)
                  }), let plans = prepareAttachments(refs, library: true, current: admitted),
                  plans.allSatisfy({ item, file in
                      item.contentHash == file.hash && Int(exactly: file.bytes) == item.size
                          && (file.targetStamp == .absent || file.temporary == nil)
                  }) else { return [] }
            preparedShelf.insert(id)
            return plans
        }
        var restoredEntryIds = Set<String>()
        var newerParents: [String: Entry] = [:]
        let allDiaryIDs = Set(package.payload.diaries.compactMap { $0.id })
        func retainFailedDiary(_ id: String) {
            report.failed += 1
            report.retry.failedIDs.insert(id)
            report.retry.original[id] = existingById[id]
        }
        for var entry in payload.diaries {
            guard BearyEditorPreparedFile.stamp(logURL) == .absent else { report.interrupted = true; return (report, []) }
            let backupVoiceVersion = entry.updatedAt ?? entry.createdAt
            guard shouldContinue() else { report.cancelled = true; return (report, []) }
            if entry.isSample { continue }
            guard !entry.isArchived, let id = entry.id, !id.isEmpty else {
                report.failed += 1
                continue
            }
            if recoveredIDs.contains(id), existingById[id] != nil {
                report.keptUnverified += 1
                continue
            }
            if let retry, !BearyEntrySyncStore.matchesRestoreOrigin(existingById[id], retry.original[id]) {
                report.keptUnverified += 1
                continue
            }
            if entry.isDeviceOnly || entry.isPlaceholder ||
                existingById[id].map({ !BearyEntrySyncStore.permitsBackupReplacement($0, with: entry) }) == true {
                report.protectedDiaries += 1
                continue
            }
            // Compare the package revision before synthesizing any display date.
            let now = Date.nowMs
            let latest = now + Int(BearyClockClamp.toleranceMs)
            let revision = BearyEntrySyncStore.restoreRevision(updated: entry.updatedAt,
                created: entry.createdAt, existing: existingById[id] != nil, latest: latest)
            if let local = existingById[id] {
                guard let revision, entry.updatedAt == revision, let prior = local.updatedAt ?? local.createdAt,
                      prior > 0 else {
                    report.keptUnverified += 1
                    continue
                }
                guard prior <= revision else {
                    // These rows can still have newer independent metadata.
                    // Re-prove their live identity before admitting any of it.
                    if retry == nil, diaryCounts[id]?.count == 1, trashOccurrences[id] == nil {
                        newerParents[id] = entry
                    }
                    report.diariesSkippedNewer += 1
                    continue
                }
                if (entry.createdAt ?? 0) <= 0 { entry.createdAt = local.createdAt ?? revision }
                entry.updatedAt = revision
                if let before = local.createdAt, let after = BearyClockClamp.entry(entry).createdAt,
                   BearyBeijingDay.dayKey(ofMs: before, tzName: local.tzName) !=
                    BearyBeijingDay.dayKey(ofMs: after, tzName: entry.tzName) {
                    report.keptCrossDay += 1
                    continue
                }
            } else {
                // N112: only an absent ID may acquire a restore-time revision.
                if (entry.createdAt ?? 0) <= 0 || (entry.createdAt ?? 0) > latest { entry.createdAt = now }
                entry.updatedAt = revision ?? entry.createdAt
            }
            guard diaryCounts[id]?.count == 1 else { report.failed += 1; continue }
            let visualKeys = requiredVisualKeys(entry)
            guard visualMediaReady(visualKeys) else {
                // Only a failed installation with a real source can be retried.
                let recoverable = visualKeys.allSatisfy { key in
                    let refs = voiceSources.mediaRefs[key] ?? []
                    if refs.isEmpty {
                        return BearyEntrySyncStore.isContentHashMediaKey(key)
                            && BearyCloudKitSync.ensurePersistentMedia(forKey: key.lowercased())
                    }
                    guard refs.count == 1, let ref = refs.first, package.filesOnDisk[ref.path] != nil else { return false }
                    if let installed = keyMap[key], BearyEntrySyncStore.isContentHashMediaKey(key) {
                        return key.lowercased() == installed
                    }
                    return true
                }
                if recoverable { retainFailedDiary(id) } else { report.failed += 1 }
                continue
            }
            let refs = byEntry[id] ?? []
            guard let ordinaryPlans = prepareAttachments(refs, current: admitted) else {
                let retryable = refs.allSatisfy {
                    byItem[$0.item.id]?.count == 1 && records[$0.path]?.count == 1
                        && package.filesOnDisk[$0.path] != nil
                }
                if retryable { retainFailedDiary(id) } else { report.failed += 1 }
                report.missingMedia += refs.count
                continue
            }
            let plans = ordinaryPlans + libraryPlans(id, row: entry)
            var mapped = remapEntry(entry)
            var keptVoiceOwner = false
            var missingVoice = false
            var published = false
            let saved = BearyEntrySync.shared.runDiaryDiskWriteSync(
                accountId: accountId) {
                guard shouldContinue() else { return false }
                if revision == nil {
                    guard let owners = BearyEntrySyncStore.strictBackupVoiceOwners(
                        accountId: accountId, matching: [id]) else { return false }
                    guard owners.isEmpty else { keptVoiceOwner = true; return false }
                }
                guard let day = BearyEntrySyncStore.captureRestoreDay(
                    accountId: accountId, incoming: mapped, expected: existingById[id],
                    authorized: admitted) else { return false }
                defer { published = day.installation.published }
                let decision = prepareBackupVoice(entryId: id, entry: entry, kind: .diary,
                    version: backupVoiceVersion, sources: voiceSources, package: package,
                    keyMap: keyMap, accountId: accountId, shouldContinue: shouldContinue)
                switch decision {
                case .keepLocal: keptVoiceOwner = true; return false
                case .unavailable: missingVoice = true; return false
                case .missing: missingVoice = true
                case .ready(let hash, let ext):
                    mapped.voiceKey = hash
                    mapped.voiceFileExtension = ext
                case .notApplicable: break
                }
                let committed = BearyLocalClearDurableState.withLocalMutation(draftTicket) {
                    func publish() -> Bool {
                        guard admitted() else { return false }
                        return BearyEntrySyncStore.upsertEntry(
                            accountId: accountId, entry: mapped, removeFromOtherDays: true, restoreDay: day)
                    }
                    let journal = transaction(.day, [id])
                    day.installation.journal = journal
                    if plans.isEmpty {
                        let verified = publish()
                        journal.finish(verified || day.installation.published)
                        return verified
                    }
                    var verified = false
                    let installed = BearyDiaryAttachmentStore.restoreAttachment(plans,
                        entryId: id, accountId: accountId, isCurrent: admitted, journal: journal) {
                        verified = publish()
                        // A late retirement cannot undo a published row. Keep
                        // matching media, but do not count an unverified write.
                        return verified || day.installation.published
                    }
                    preparedShelf.subtract(journal.omittedLibraries)
                    return installed && verified
                }
                guard committed == true else { return false }
                if case .ready(let hash, let ext) = decision {
                    let expected = BearyClockClamp.entry(mapped)
                    guard let actual = BearyEntrySyncStore.strictBackupVoiceOwners(
                        accountId: accountId, matching: [id]), actual.count == 1,
                          actual.first?.voiceKey == hash, actual.first?.voiceFileExtension == ext,
                          actual.first?.createdAt == expected.createdAt,
                          actual.first?.updatedAt == expected.updatedAt,
                          let trash = BearyTrashSyncStore.completeExportItems(accountId: accountId),
                          !trash.contains(where: { $0.id == id }),
                          let tombstones = BearyTombstoneStore.strictBackupVoiceTombstones(accountId: accountId),
                          tombstones[id] != .delete, tombstones[id] != .purge,
                          backupVoicePlaybackMatches(entryId: id, hash: hash, fileExtension: ext, accountId: accountId)
                    else { missingVoice = true; return false }
                }
                return true
            }
            if missingVoice { report.missingMedia += 1 }
            if keptVoiceOwner {
                report.diariesSkippedNewer += 1
            } else if saved {
                report.diaries += 1
                restoredEntryIds.insert(id)
                installedIds.formUnion(refs.map { $0.item.id })
                report.attachments += refs.count
                existingById[id] = mapped
            } else if published {
                // Late receipt failure: do not issue a second write.
                report.failed += 1
            } else {
                retainFailedDiary(id)
            }
        }

        // R2 P1-16：段前查账号，切号后后续段不再写入。
        guard shouldContinue() else { report.cancelled = true; return (report, []) }

        // Published voice bytes are bound only by prepareBackupVoice's
        // verified content hash and actual record receipt. Do not write an
        // entry-ID audio file from either explicit or legacy backup refs.

        // R2 P1-16：段前查账号，切号后后续段不再写入。
        guard shouldContinue() else { report.cancelled = true; return (report, []) }

        // 草稿：按 draftId 以 updatedAt 新者为准；文件只随
        // 胜出的草稿落，本地更新的草稿文件不动。
        var draftsById: [String: BearyDraft] = [:]
        var winningDraftIds = Set<String>()
        var draftsSaved = false
        func restoreDrafts() {
            guard !payload.drafts.isEmpty else { return }
            func isCurrent() -> Bool {
                shouldContinue() && BearyLocalClearDurableState.acceptsLocalMutation(draftTicket)
            }
            guard isCurrent(), let source = try? DraftRestoreSource.read(accountId: accountId),
                  payload.drafts.allSatisfy({ $0.draftId.nonBlank != nil }) else {
                report.failed += Set(payload.drafts.map(\.draftId)).count
                return
            }
            draftsById = source.rows
            let conflicts = BearyBackupPackage.draftConflicts(payload.drafts, local: source.rows)
            report.failed += conflicts.count
            for var draft in payload.drafts {
                guard !conflicts.contains(draft.draftId) else { continue }
                // N112/N122 旧兼容补值仅限本机原库无同号稿，不能用于覆盖原稿。
                if source.rows[draft.draftId] == nil, !BearyBackupPackage.validDraftVersion(draft.updatedAt) {
                    draft.updatedAt = Date().timeIntervalSince1970
                }
                if let local = draftsById[draft.draftId],
                   local.updatedAt >= draft.updatedAt { continue }
                if var attachments = draft.attachments {
                    for index in attachments.indices {
                        if let ref = payload.draftFiles.first(where: { $0.kind == "draft-attachment" && $0.name == attachments[index].storedName }),
                           let source = package.filesOnDisk[ref.path],
                           let measured = (try? FileManager.default.attributesOfItem(atPath: source.path))?[.size] as? NSNumber {
                            attachments[index].size = measured.intValue
                        }
                    }
                    draft.attachments = attachments
                }
                for index in draft.images.indices {
                    draft.images[index].serverKey = remap(draft.images[index].serverKey)
                    draft.images[index].liveVideoKey = remap(draft.images[index].liveVideoKey)
                }
                if var video = draft.video {
                    video.serverKey = remap(video.serverKey)
                    video.posterKey = remap(video.posterKey)
                    draft.video = video
                }
                draft = draft.quoteReferenceOnly
                draftsById[draft.draftId] = draft
                winningDraftIds.insert(draft.draftId)
            }
            guard !winningDraftIds.isEmpty else { return }
            let saved = BearyLocalClearDurableState.withLocalMutation(draftTicket) {
                BearyDraftStore.performAdmittedAsyncMutation(ticket: draftTicket) {
                    guard isCurrent(), source.isCurrent(), isCurrent() else { return false }
                    var files: [BearyEditorPreparedFile] = []
                    var committed = false
                    let journal = transaction(.draft, Array(winningDraftIds))
                    defer { journal.finish(committed) }
                    guard restoreDraftFiles(
                        package, payload: payload,
                        winningDraftIds: winningDraftIds,
                        draftsById: &draftsById, accountId: accountId, installed: &files,
                        matchesManifest: matchesManifest,
                        isCurrent: isCurrent, sourceCurrent: { source.isCurrent() && isCurrent() },
                        report: &report) else { return false }
                    journal.media = files
                    let merged = Array(draftsById.values)
                    guard let expected = DraftRestoreSource.receipt(merged.map(\.quoteReferenceOnly)) else { return false }
                    guard isCurrent(), source.isCurrent(), isCurrent(),
                          BearyDraftStore.saveAll(merged, forAccount: accountId, restore: { tmp, url in
                              guard url == source.url,
                                    let index = BearyEditorPreparedFile.prepareRestore(
                                        source: tmp, target: url, forceSwap: true, isCurrent: isCurrent),
                                    journal.begin(index, current: { source.isCurrent() && isCurrent() }),
                                    source.isCurrent(), files.allSatisfy({ $0.restoreIntact }),
                                    index.installRestore(isCurrent: isCurrent) else { return false }
                              guard index.restoreIntact, isCurrent(),
                                    let data = try? Data(contentsOf: url),
                                    BearyCrypto.sha256Hex(data) == index.hash,
                                    let rows = BearyStoreSchema.decodeArrayForCompleteExport(
                                        BearyDraft.self, from: data, decoder: JSONDecoder()),
                                    DraftRestoreSource.receipt(rows) == expected else {
                                  index.finishRestore(commit: false)
                                  return false
                              }
                              committed = true
                              guard index.finishRestore(commit: true) else { return false }
                              journal.finish(true)
                              return !BearyPaths.restoreAdmission.blocked
                          }),
                          let verified = try? DraftRestoreSource.read(accountId: accountId),
                          DraftRestoreSource.receipt(Array(verified.rows.values)) == expected
                    else { return false }
                    return isCurrent()
                }
            }
            guard saved == true else {
                report.failed += winningDraftIds.count
                return
            }
            draftsSaved = true
            report.drafts += winningDraftIds.count
        }
        guard BearyEditorPreparedFile.stamp(logURL) == .absent else { report.interrupted = true; return (report, []) }
        restoreDrafts()

        // R2 P1-16：段前查账号，切号后后续段不再写入。
        guard shouldContinue() else { report.cancelled = true; return (report, []) }

        // 回收站：并集，deletedAt 新者为准；彻底删除墓碑由
        // saveAll 拦回桶，暗格条目不恢复。
        guard BearyEditorPreparedFile.stamp(logURL) == .absent else { report.interrupted = true; return (report, []) }
        let trashBaseline = BearyTrashSyncStore.currentWriteSequence()
        guard let localTrash = BearyTrashSyncStore.completeExportItems(accountId: accountId),
              Set(localTrash.map(\.id)).count == localTrash.count,
              let trashURL = BearyTrashSyncStore.fileURL(accountId: accountId),
              let trashPrior = BearyEditorPreparedFile.stamp(trashURL) else {
            report.failed += 1
            return (report, [])
        }
        var scopedTrashWrites = Set<String>()
        var trashById: [String: TrashItem] = [:]
        var restoredTrashIds = Set<String>()
        var trashRetry = [String: TrashItem]()
        for item in localTrash { trashById[item.id] = item }
        var preparedTrashVoices: [String: (hash: String, fileExtension: String)] = [:]
        var trashPlans: [String: [(BearyDiaryAttachment, BearyEditorPreparedFile)]] = [:]
        let occurrences = Dictionary(grouping: payload.trash, by: { $0.id })
        for var item in payload.trash where !item.isVaulted && !item.isSample {
            guard occurrences[item.id]?.count == 1 else { report.failed += 1; continue }
            guard shouldContinue() else { report.cancelled = true; return (report, []) }
            guard BearyEntrySyncStore.permitsTrashRestore(item, replacing: trashById[item.id]),
                  existingById[item.id] == nil, !allDiaryIDs.contains(item.id) else {
                report.protectedDiaries += 1
                continue
            }
            var keys = Set((item.imageKeys ?? []).compactMap { $0.nonBlank })
            if let snapshot = item.entrySnapshot { keys.formUnion(requiredVisualKeys(snapshot)) }
            guard visualMediaReady(keys) else {
                report.failed += 1
                report.missingMedia += 1
                continue
            }
            let decision = prepareBackupVoice(entryId: item.id, entry: item.entrySnapshot,
                kind: .trash, version: item.deletedAt, sources: voiceSources, package: package,
                keyMap: keyMap, accountId: accountId, shouldContinue: shouldContinue)
            switch decision {
            case .keepLocal: continue
            case .unavailable: report.missingMedia += 1; report.failed += 1; continue
            case .missing: report.missingMedia += 1
            case .ready(let hash, let ext): preparedTrashVoices[item.id] = (hash, ext)
            case .notApplicable: break
            }
            item.imageKeys = item.imageKeys?.compactMap { ($0.nonBlank).map { keyMap[$0] ?? $0 }?.nonBlank }
            if let days = item.daysLeft { item.daysLeft = max(0, days) }
            if (item.createdAt ?? 1) <= 0 { item.createdAt = nil }
            if (item.deletedAt ?? 1) <= 0 { item.deletedAt = nil }
            if let snapshot = item.entrySnapshot {
                item.entrySnapshot = snapshot.isArchived ? nil : remapEntry(snapshot)
                if let voice = preparedTrashVoices[item.id] {
                    item.entrySnapshot?.voiceKey = voice.hash
                    item.entrySnapshot?.voiceFileExtension = voice.fileExtension
                }
            }
            if let local = trashById[item.id],
               (local.deletedAt ?? 0) >= (item.deletedAt ?? 0) {
                if let deleted = item.deletedAt, deleted > 0, local.deletedAt == deleted {
                    trashRetry[item.id] = item
                }
                continue
            }
            let optionalPlans = item.isContentVisible && !item.isDeviceOnly
                ? libraryPlans(item.id, row: item.entrySnapshot) : []
            if let refs = byEntry[item.id] {
                guard diaryCounts[item.id] == nil, let plans = prepareAttachments(refs, current: admitted),
                      plans.allSatisfy({ $0.0.contentHash == nil || $0.0.contentHash == $0.1.hash }) else {
                    report.failed += 1
                    report.missingMedia += refs.count
                    continue
                }
                trashPlans[item.id] = plans + optionalPlans
            } else if !optionalPlans.isEmpty {
                trashPlans[item.id] = optionalPlans
            }
            trashById[item.id] = item
            restoredTrashIds.insert(item.id)
            switch decision {
            case .notApplicable where trashPlans[item.id] == nil: break
            default: scopedTrashWrites.insert(item.id)
            }
            report.trash += 1
        }
        if report.trash > 0 {
            let saved: Bool
            scopedTrashWrites.formUnion(restoredTrashIds)
            saved = BearyEntrySync.shared.runDiaryDiskWriteSync(accountId: accountId) {
                    let revision = BearyTombstoneStore.currentPeopleExposureRevision()
                    guard shouldContinue(),
                          let live = BearyEntrySyncStore.strictBackupVoiceOwners(
                            accountId: accountId, matching: scopedTrashWrites), live.isEmpty,
                          let tombstones = BearyTombstoneStore.strictBackupVoiceTombstones(accountId: accountId),
                          scopedTrashWrites.allSatisfy({ tombstones[$0] != .purge && tombstones[$0] != .restore }),
                          preparedTrashVoices.allSatisfy({ id, voice in
                              !scopedTrashWrites.contains(id) || backupVoicePlaybackMatches(
                                entryId: id, hash: voice.hash, fileExtension: voice.fileExtension, accountId: accountId)
                          }) else { return false }
                    let journal = transaction(.trash, Array(restoredTrashIds))
                    func valid() -> Bool {
                        admitted() && BearyTombstoneStore.currentPeopleExposureRevision() == revision
                    }
                    return BearyLocalClearDurableState.withLocalMutation(draftTicket) {
                        BearyDiaryAttachmentStore.withRestoreLocks {
                            var done = false
                            defer { journal.finish(done) }
                            for (id, plans) in trashPlans {
                                guard BearyDiaryAttachmentStore.collectRestoreAttachment(plans,
                                    entryId: id, accountId: accountId, isCurrent: valid, journal: journal)
                                else { return false }
                            }
                            preparedShelf.subtract(journal.omittedLibraries)
                            guard valid(), BearyEditorPreparedFile.stamp(trashURL) == trashPrior else { return false }
                            done = BearyTrashSyncStore.saveAll(accountId: accountId, items: Array(trashById.values),
                                unchangedSince: trashBaseline, restore: { tmp, url, rows in
                                    guard url == trashURL, valid(),
                                          restoredTrashIds.allSatisfy({ id in
                                              let matches = rows.filter { $0.id == id }
                                              guard matches.count == 1, let expected = trashById[id] else { return false }
                                              return matches[0].deletedAt == BearyClockClamp.trashItem(expected).deletedAt
                                                  && matches[0].entrySnapshot?.voiceKey == expected.entrySnapshot?.voiceKey
                                          }),
                                          let primary = BearyEditorPreparedFile.prepareRestore(
                                            source: tmp, target: url, forceSwap: true, isCurrent: valid),
                                          primary.targetStamp == trashPrior, journal.begin(primary, current: valid)
                                    else { return false }
                                    var installed = false
                                    var verified = false
                                    defer { if !verified { primary.finishRestore(commit: false) } }
                                    _ = BearyTombstoneStore.performIfPeopleExposureCurrent(revision) {
                                        installed = primary.installRestore(isCurrent: valid)
                                    }
                                    guard installed, primary.restoreIntact, valid(),
                                          BearyEditorPreparedFile.hashFile(url, isCurrent: valid) == primary.hash,
                                          primary.restoreIntact, valid() else {
                                        return false
                                    }
                                    verified = primary.finishRestore(commit: true)
                                    return verified
                                })
                            if done { BearyDiaryAttachmentStore.refreshRestoreIndexes(journal) }
                            return done
                        }
                    } == true
            }
            if !saved {
                report.failed += 1
                report.trash = 0
                report.missingMedia += scopedTrashWrites.count
                restoredTrashIds = []
            } else if !scopedTrashWrites.isEmpty {
                // saveAll can filter a purged item or preserve a different
                // snapshot. Its success is not an individual voice receipt.
                let actual = BearyTrashSyncStore.completeExportItems(accountId: accountId) ?? []
                for id in scopedTrashWrites where restoredTrashIds.contains(id) {
                    let matches = actual.filter { $0.id == id }
                    let requested = trashById[id].map { BearyClockClamp.trashItem($0) }
                    let voiceMatches = preparedTrashVoices[id].map { voice in
                        matches.first?.entrySnapshot?.voiceKey == voice.hash
                            && matches.first?.entrySnapshot?.voiceFileExtension == voice.fileExtension
                            && backupVoicePlaybackMatches(entryId: id, hash: voice.hash,
                                fileExtension: voice.fileExtension, accountId: accountId)
                    } ?? true
                    if matches.count != 1 || matches.first?.deletedAt != requested?.deletedAt || !voiceMatches {
                        restoredTrashIds.remove(id)
                        report.trash -= 1
                        report.failed += 1
                        // Missing media was reported for the partial plan already.
                        if preparedTrashVoices[id] != nil { report.missingMedia += 1 }
                    }
                }
            }
        }

        // Resolve media only after both primary and trash decisions. A payload
        // ID alone is not a receipt. Never use the tolerant display projection.
        guard BearyEditorPreparedFile.stamp(logURL) == .absent else { report.interrupted = true; return (report, []) }
        let attachmentOwners = retry == nil ? Set(byEntry.keys).subtracting(allDiaryIDs) : Set<String>()
        if !attachmentOwners.isEmpty {
            let trashCounts = Dictionary(grouping: payload.trash, by: { $0.id })
            let publication = BearyPeoplePublicationFence.shared.current()
            let sequence = BearyTrashSyncStore.currentWriteSequence()
            let deletionRevision = BearyTombstoneStore.currentPeopleExposureRevision()
            var retryJournal: BearyRestoreJournal?
            func mediaCurrent() -> Bool {
                shouldContinue() && BearyLocalClearDurableState.acceptsLocalMutation(draftTicket)
                    && publication != nil && BearyPeoplePublicationFence.shared.restorePublication(retryJournal) == publication
                    && BearyTrashSyncStore.currentWriteSequence() == sequence
                    && BearyTombstoneStore.currentPeopleExposureRevision() == deletionRevision
            }
            let primary = BearyEntrySyncStore.strictBackupVoiceOwners(
                accountId: accountId, matching: attachmentOwners)
            let tombstones = BearyTombstoneStore.strictBackupVoiceTombstones(accountId: accountId)
            let trash = BearyTrashSyncStore.completeExportItems(accountId: accountId)
            let liveRows = Dictionary(grouping: primary ?? [], by: { $0.id ?? "" })
            let deletedRows = Dictionary(grouping: trash ?? [], by: { $0.id })
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            func matches<T: Encodable>(_ actual: T, _ expected: T) -> Bool {
                guard let data = try? encoder.encode(actual) else { return false }
                return data == (try? encoder.encode(expected))
            }
            var winners = Set<String>()
            for id in attachmentOwners where primary != nil && trash != nil && tombstones != nil {
                if liveRows[id] == nil, trashCounts[id]?.count == 1, tombstones?[id] != .purge,
                          tombstones?[id] != .restore,
                          let expected = (restoredTrashIds.contains(id) ? trashById[id] : trashRetry[id]),
                          let rows = deletedRows[id], rows.count == 1,
                          matches(rows[0], BearyClockClamp.trashItem(expected)) {
                    winners.insert(id)
                }
            }
            for (id, refs) in byEntry where winners.contains(id) {
                guard BearyEditorPreparedFile.stamp(logURL) == .absent else { report.interrupted = true; return (report, []) }
                if trashPlans[id] != nil {
                    guard mediaCurrent(), restoredTrashIds.contains(id) else {
                        report.missingMedia += refs.count
                        continue
                    }
                    installedIds.formUnion(refs.map { $0.item.id })
                    report.attachments += refs.count
                    continue
                }
                let retry = transaction(.retry, [id])
                retryJournal = retry
                guard mediaCurrent(), let plans = prepareAttachments(refs, current: mediaCurrent),
                      BearyEntrySync.shared.runDiaryDiskWriteSync(accountId: accountId, {
                          BearyLocalClearDurableState.withLocalMutation(draftTicket) {
                              BearyDiaryAttachmentStore.restoreAttachment(plans,
                                  entryId: id, accountId: accountId, isCurrent: mediaCurrent,
                                  journal: retry, commit: mediaCurrent)
                          } == true
                      }) else { report.missingMedia += refs.count; continue }
                installedIds.formUnion(refs.map { $0.item.id })
                report.attachments += refs.count
            }
            report.missingMedia += ordinary.filter {
                !winners.contains($0.entryId) && restoredTrashIds.contains($0.entryId)
            }.count
        }
        guard BearyEditorPreparedFile.stamp(logURL) == .absent else { report.interrupted = true; return (report, []) }
        // The wire record has no original owner/clear receipt. A successful
        // diary write does not authorize deleting independently edited files.
        // Never route imported history through the live deletion clock.
        let installedShelf = preparedShelf.intersection(restoredEntryIds.union(restoredTrashIds))
        let scopedShelfIDs = Set(shelfGroups.keys).filter { retry?.failedIDs.contains($0) ?? true }
        report.incompleteStickerLibrary = invalidIndex || installedShelf.count != scopedShelfIDs.count
        report.deferredAttachmentDeletes = payload.deferredAttachmentDeletes(installed: installedIds)

        // 转录 sidecar（R3 15-02）：只给本次实际写入的篇／
        // 回收站篇／胜出且已落盘草稿配对落，不拿包内 id 集
        // 合冒充（本机更新篇被保留时其 sidecar 不被旧包盖）。
        // 本机已有记录且不旧于包内时保留本机（分段进度／
        // 幂等键不回滚）；解码失败只跳过该条计 missingMedia，
        // 不中断其余恢复、不覆盖本机记录。
        if let sidecars = payload.transcriptSidecars, shouldContinue() {
            let writtenKeys = restoredEntryIds.union(restoredTrashIds)
            var voiceTargets: [String: Set<String>] = [:]
            if draftsSaved {
                for draftId in winningDraftIds {
                    if let voiceId = draftsById[draftId]?.voice?.voiceId,
                       let original = payload.drafts.first(where: { $0.draftId == draftId })?.voice?.voiceId {
                        voiceTargets[original, default: []].insert(voiceId)
                    }
                }
            }
            for ref in sidecars {
                var targets = voiceTargets[ref.key] ?? []
                if writtenKeys.contains(ref.key) { targets.insert(ref.key) }
                guard !targets.isEmpty else { continue }
                guard targets.count == 1, let key = targets.first, admitted() else {
                    report.missingMedia += 1
                    continue
                }
                guard let source = package.filesOnDisk[ref.path],
                      let data = try? Data(contentsOf: source),
                      let record = try? JSONDecoder().decode(
                          BearyTranscriptRecord.self, from: data) else {
                    report.missingMedia += 1
                    continue
                }
                // 本机空占位（无文本无分段）不挡包内有效记录，
                // 哪怕它的 updatedAt 更新（镜像播种／建行时刻）。
                if let local = BearyTranscriptStore.load(
                        forKey: key, accountId: accountId),
                   local.updatedAt >= record.updatedAt,
                   (local.transcriptText ?? "").isEmpty == false
                       || local.segmentTexts.contains(where: { $0 != nil }) {
                    continue
                }
                if !BearyTranscriptStore.saveRestored(
                        record, forKey: key, accountId: accountId) {
                    report.missingMedia += 1
                }
            }
        }

        // A newer local body is not a reason to drop independent records.
        // Unlike restored rows it has no write receipt, so use the strict
        // owner, tombstone, trash and publication proof, never localEntries.
        let writtenParents = restoredEntryIds.union(restoredTrashIds)
        func eligibleParents() -> Set<String> {
            guard !newerParents.isEmpty,
                  let scope = BearyOrdinaryExportScope.forConflictRestore(accountId: accountId, admitted: admitted),
                  let live = scope.projection(), scope.current() else { return writtenParents }
            let visible = Set(live.entries.compactMap { $0.id })
            var parents = writtenParents
            for row in live.entries {
                guard let id = row.id, let source = newerParents[id],
                      var expected = existingById[id] else { continue }
                // Compare like for like: the strict projection strips embedded
                // quotes and references whose parents cannot be exported.
                expected.quote = nil
                if !visible.contains(expected.quoteId ?? "") { expected.quoteId = nil }
                guard BearyEntrySyncStore.matchesRestoreOrigin(row, expected),
                      BearyBackupPackage.conflictParentMatches(id: id, source: source,
                        target: row, restored: false, ordinaryAllows: BearyDiaryBookStore.ordinaryExportAllows)
                else { continue }
                parents.insert(id)
            }
            return scope.current() ? parents : writtenParents
        }

        // 歌曲 sidecar：只认包内已含篇（日记＋回收站）的记录，
        // 本机暗格篇夹带也不挂；合并按 epoch／revision／墓碑
        // 判定（旧包不回滚、不复活已删歌曲）。草稿歌只给本次
        // 胜出且已落盘的草稿补缺。合并失败计 failed 明说。
        if shouldContinue() {
            if let songs = payload.songs {
                let vaultIds = Set(existing.filter { $0.isArchived }
                    .compactMap { $0.id })
                let includedIds = eligibleParents().subtracting(vaultIds)
                let scoped = songs.filter { includedIds.contains($0.entryId) }
                if retry == nil { report.skippedRelatedRecords += songs.count - scoped.count }
                if let applied = BearyPublishedSongStore
                    .mergeBackupRecords(scoped) {
                    report.songs += applied
                } else {
                    report.failed += 1
                }
            }
            if let draftSongs = payload.draftSongs, draftsSaved {
                report.songs += BearyDraftSongStore.mergeBackupRecords(
                    draftSongs.filter { winningDraftIds.contains($0.draftId) })
            }
        }

        // R2 P1-16：段前查账号，切号后后续段不再写入。
        guard shouldContinue() else { report.cancelled = true; return (report, []) }

        if retry == nil {
            guard let restored = BearyLocalClearDurableState.withLocalMutation(draftTicket, {
                BearyBackupPackage.restoreTemplates(payload.templates, accountId: accountId,
                    backupTombstones: payload.templateBackupTombstones, shouldContinue: shouldContinue)
            }), shouldContinue() else { report.cancelled = true; return (report, []) }
            report.templates += restored.saved
            report.failed += restored.failed
        }

        // 头像：LWW 合并（旧备份不盖更新的头像）；有 hash 却
        // 包内无字节时不落记录（缺失已在导出计数明说），墓碑
        // 记录照常合并，移除意图不被旧包复活。
        if let avatar = payload.avatar, shouldContinue() {
            let bytesReady = avatar.hash.map {
                keyMap[$0] != nil
                    || BearyProfileAssetsStore.hasAssetData(forHash: $0)
            } ?? true
            if bytesReady {
                _ = BearyProfileAssetsStore.applyRemote(
                    BearyProfileAssetsSet(avatar: avatar, comments: []),
                    accountId: accountId)
            }
        }

        // 四类集合：原 id 直挂（日记 id 未变），合并口径与
        // 同步一致；暗格记录夹带也滤掉。
        var collections = payload.collections
        let excluded = Set(existing.filter { $0.isArchived || $0.isDeviceOnly }.compactMap { $0.id })
        let allowed = eligibleParents().subtracting(excluded)
        if retry != nil {
            collections.books = []
            collections.defaultsSeeded = false
            collections.bookCoverImageData = [:]
        }
        func skipRelated(_ id: String) -> Bool {
            guard !allowed.contains(id) else { return false }
            if retry == nil { report.skippedRelatedRecords += 1 }
            return true
        }
        collections.comments.removeAll { skipRelated($0.entryId) }
        collections.snapshots.removeAll { skipRelated($0.entryId) }
        collections.bookAssignments.removeAll { skipRelated($0.entryId) }
        collections.bookmarks.removeAll { skipRelated($0.entryId) }
        // Native attachments use verified plans, never an alternate collection path.
        collections.entryFiles = []
        let acceptedImages = Set(collections.comments.filter { !$0.deleted }.compactMap { $0.imageHash })
        collections.commentImageData = collections.commentImageData.filter { acceptedImages.contains($0.key) }
        if !collections.isEmpty, shouldContinue() {
            let applied = BearyExportCollections.apply(
                collections, accountId: accountId, entryIdMap: [:],
                commentClearTicket: draftTicket, commentAuthorized: shouldContinue)
            report.collections = applied.total
            report.missingMedia += applied.missingCommentImages
            if applied.booksSaveFailed || applied.capacityExceeded { report.failed += 1 }
        }

        // Opt-in conflict text is an independent local-only list. Verify the
        // source parent and re-read the actual current owner AFTER remapping
        // and publishing diaries. The current backup preserves entry IDs;
        // do not infer a remap by text, filenames or dates alone.
        if retry != nil {
            payload.conflictSnapshots?.removeAll { !restoredEntryIds.contains($0.entryId) }
        }
        if let incoming = payload.conflictSnapshots, !incoming.isEmpty {
            report.skippedConflictCount = incoming.count
            guard BearyBackupPackage.validConflictTexts(incoming) else {
                report.failed += 1
                return (report, [])
            }
            let sources = Dictionary(grouping: payload.diaries, by: { $0.id ?? "" })
            let trashed = Set(payload.trash.map(\.id))
            let groups = Dictionary(grouping: incoming, by: \.entryId)
            var added = 0
            var duplicates = 0
            var failedGroups = 0
            let authorized = BearyEntrySync.shared.runDiaryDiskWriteSync(accountId: accountId) {
                BearyLocalClearDurableState.withLocalMutation(draftTicket) {
                    guard admitted(), let scope = BearyOrdinaryExportScope.forConflictRestore(
                        accountId: accountId, admitted: admitted),
                          let live = scope.projection(), scope.current() else { return false }
                    let targets = Dictionary(grouping: live.entries, by: { $0.id ?? "" })
                    for (id, rows) in groups {
                        guard scope.current() else { return false }
                        guard !trashed.contains(id), sources[id]?.count == 1,
                              let source = sources[id]?.first,
                              targets[id]?.count == 1, let target = targets[id]?.first,
                              BearyBackupPackage.conflictParentMatches(id: id, source: source, target: target,
                                restored: restoredEntryIds.contains(id), ordinaryAllows: BearyDiaryBookStore.ordinaryExportAllows)
                        else { continue }
                        guard let count = BearySyncConflictSnapshotStore.restoreBackupConflictTexts(
                            rows, accountId: accountId, entryId: id, current: scope.current) else {
                            failedGroups += 1
                            continue
                        }
                        added += count.added
                        duplicates += count.duplicates
                    }
                    return scope.current()
                } == true
            }
            report.restoredConflictCount = added
            report.existingConflictCount = duplicates
            report.skippedConflictCount = incoming.count - added - duplicates
            report.failed += failedGroups + (authorized ? 0 : 1)
        }

        // 设置最后应用（主线程副作用：主题／语言／提醒重排）：
        // 不在此等主线程，交 restore() 主线程块应用（R2 P1-15）；
        // 已切号则整段不交、标 cancelled。
        guard shouldContinue() else { report.cancelled = true; return (report, []) }
        // Commit only the confirmed package's restore-only markers. A retry
        // handles failed rows only, never the rest of the original package.
        let installedParents = restoredEntryIds.union(restoredTrashIds)
        if retry == nil, !report.interrupted, !report.cancelled,
           !incoming.isEmpty || !installedParents.isEmpty {
            var ignored = 0
            let remembered = BearyEntrySync.shared.runDiaryDiskWriteSync(accountId: accountId) {
                BearyLocalClearDurableState.withLocalMutation(draftTicket) {
                    guard shouldContinue(),
                          let scope = BearyOrdinaryExportScope.forConflictRestore(accountId: accountId, admitted: shouldContinue),
                          let signal = scope.projection(includeTrash: true), scope.current() else { return false }
                    let admittedIDs = Set(signal.entries.compactMap(\.id) + signal.trash.map(\.id)).intersection(installedParents)
                    if !incoming.isEmpty {
                        let existingDigests = Set(signal.presentIDs.map(BearyBackupPackage.diaryDigest))
                        ignored = existingDigests.intersection(incoming).count
                    }
                    return BearyDiaryBackupMarkers.rememberImported(incoming, owner: accountId, present: signal.presentIDs, admitted: admittedIDs)
                        && scope.current()
                } == true
            }
            guard remembered, shouldContinue() else {
                report.failed += 1
                return (report, [])
            }
            report.acceptedDiaryMarkers = incoming.count - ignored
            report.ignoredDiaryMarkers = ignored
        }
        let pendingSettings = payload.settings.map {
            (key: $0.key, value: $0.value, updatedAtMs: $0.updatedAtMs)
        }
        return (report, pendingSettings)
    }

    /// Backup cannot use a cached, normalized, partially salvaged or unowned draft list.
    private struct DraftRestoreSource {
        let global: URL
        let v2: URL
        let url: URL
        let stamp: BearyEditorPreparedFile.Stamp
        let version: UInt64
        let rows: [String: BearyDraft]
        let digest: String?

        enum ReadError: Error {
            case unreadable, invalidData, unsupportedVersion, ambiguousSource
        }

        // The shared decoder accepts an absent version for legacy arrays.
        // An explicit malformed or conflicting version cannot prove write eligibility.
        private struct Header: Decodable {
            enum Key: String, CodingKey { case schemaVersion, schema_version }

            init(from decoder: Decoder) throws {
                if (try? decoder.unkeyedContainer()) != nil { return }
                let box = try decoder.container(keyedBy: Key.self)
                let keys: [Key] = [.schemaVersion, .schema_version]
                let versions = try keys.filter { box.contains($0) }.map { try box.decode(Int.self, forKey: $0) }
                guard Set(versions).count <= 1 else { throw ReadError.invalidData }
                guard versions.allSatisfy({ (0...BearyStoreSchema.currentVersion).contains($0) })
                else { throw ReadError.unsupportedVersion }
            }
        }

        static func receipt(_ drafts: [BearyDraft]) -> Data? {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            return try? encoder.encode(drafts.sorted { $0.draftId < $1.draftId })
        }

        func isCurrent() -> Bool {
            if let digest {
                guard let data = FileManager.default.contents(atPath: url.path),
                      BearyCrypto.sha256Hex(data) == digest else { return false }
            }
            guard BearyDraftStore.currentCommittedVersion() == version,
                  BearyEditorPreparedFile.stamp(url) == stamp,
                  BearyEditorPreparedFile.stamp(global) == .absent,
                  BearyEditorPreparedFile.stamp(v2) == .absent,
                  UserDefaults.standard.object(forKey: BearyDraftStore.v1Key) == nil else { return false }
            let directory = url.deletingLastPathComponent()
            guard let parent = BearyEditorPreparedFile.stamp(directory) else { return false }
            if parent == .absent { return stamp == .absent }
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return false }
            return ![url, global, v2].contains { file in
                let prefix = file.lastPathComponent
                return names.contains { $0 == prefix + ".tmp" || $0.hasPrefix(prefix + ".bad-")
                    || $0.hasPrefix(prefix + ".corrupt-") }
            }
        }

        static func read(accountId: Int) throws -> DraftRestoreSource {
            BearyDraftStore.writeLock.lock()
            defer { BearyDraftStore.writeLock.unlock() }
            guard let global = BearyDraftStore.legacyGlobalFileURL(),
                  let v2 = BearyDraftStore.legacyV2FileURL(),
                  let url = BearyDraftStore.fileURL(for: accountId, createDirectory: false),
                  let stamp = BearyEditorPreparedFile.stamp(url) else { throw ReadError.unreadable }
            let drafts: [BearyDraft]
            let digest: String?
            if stamp == .absent {
                drafts = []
                digest = nil
            } else {
                // Validate and decode the very bytes covered by the source receipt.
                let data = try Data(contentsOf: url)
                _ = try JSONDecoder().decode(Header.self, from: data)
                guard let complete = BearyStoreSchema.decodeArrayForCompleteExport(
                    BearyDraft.self, from: data, decoder: JSONDecoder()) else { throw ReadError.invalidData }
                drafts = complete
                digest = BearyCrypto.sha256Hex(data)
            }
            var rows: [String: BearyDraft] = [:]
            for draft in drafts {
                guard draft.draftId.nonBlank != nil, rows[draft.draftId] == nil else { throw ReadError.invalidData }
                rows[draft.draftId] = draft
            }
            let source = Self(global: global, v2: v2, url: url, stamp: stamp, version: BearyDraftStore.currentCommittedVersion(),
                              rows: rows, digest: digest)
            guard source.isCurrent() else { throw ReadError.ambiguousSource }
            return source
        }
    }

    private static func restoreDraftFiles(
        _ package: RestorePackage,
        payload: Payload,
        winningDraftIds: Set<String>,
        draftsById: inout [String: BearyDraft],
        accountId: Int,
        installed: inout [BearyEditorPreparedFile],
        matchesManifest: (String, BearyEditorPreparedFile) -> Bool,
        isCurrent: () -> Bool, sourceCurrent: () -> Bool,
        report: inout RestoreReport
    ) -> Bool {
        // 只落胜出草稿引用的文件，避免旧包文件盖掉本地新草稿。
        func references(_ draft: BearyDraft) -> Set<String> {
            var wanted = Set<String>()
            for image in draft.images {
                if let name = image.localFile { wanted.insert("draft-image/" + name) }
                if let name = image.liveVideoFile { wanted.insert("draft-image/" + name) }
                if let name = image.originalFile { wanted.insert("draft-image/" + name) }
            }
            if let name = draft.video?.localFile { wanted.insert("draft-image/" + name) }
            if let name = draft.video?.posterFile { wanted.insert("draft-image/" + name) }
            for item in draft.attachments ?? [] {
                wanted.insert("draft-attachment/" + item.storedName)
            }
            if let voice = draft.voice {
                wanted.insert("draft-voice/" + voice.voiceId + "." + voice.fileExtension)
            }
            return wanted
        }
        var wanted = Set<String>()
        for (id, draft) in draftsById where winningDraftIds.contains(id) {
            wanted.formUnion(references(draft))
        }
        // Never overwrite a shared draft namespace. Preserve paired Live Photo
        // and poster stems. Only the winning metadata points at these new files.
        var stems: [String: String] = [:]
        var names: [String: String] = [:]
        for ref in payload.draftFiles where wanted.contains(ref.kind + "/" + ref.name) {
            let key = ref.kind + "/" + ref.name
            guard let source = package.filesOnDisk[ref.path], names[key] == nil,
                  let stem = ref.name.split(whereSeparator: { $0 == "." || $0 == "_" }).first,
                  UUID(uuidString: String(stem)) != nil, ref.name.hasPrefix(String(stem)), !ref.name.contains("/"), !ref.name.contains("\\") else {
                report.missingMedia += 1
                return false
            }
            let group = ref.kind + "/" + String(stem)
            let fresh = stems[group] ?? UUID().uuidString
            stems[group] = fresh
            let name = fresh + String(ref.name.dropFirst(stem.count))
            names[key] = name
            let dest: URL?
            switch ref.kind {
            case "draft-image":
                dest = BearyDraftImageStore.fileURL(for: name, accountId: accountId)
            case "draft-attachment":
                dest = BearyDiaryAttachmentStore.draftDirectory(forAccount: accountId)
                    .flatMap { dir in
                        BearyDiaryAttachmentStore.isAllowedStoredName(name, in: dir)
                            ? dir.appendingPathComponent(name) : nil
                    }
            case "draft-voice":
                let stem = (name as NSString).deletingPathExtension
                let ext = (name as NSString).pathExtension.lowercased()
                dest = BearyVoiceStore.supportedExtensions.contains(ext)
                    ? BearyVoiceStore.fileURL(
                        forVoiceId: stem, fileExtension: ext, accountId: accountId)
                    : nil
            default:
                dest = nil
            }
            guard let dest, let file = BearyEditorPreparedFile.prepareRestore(
                source: source, target: dest, isCurrent: isCurrent),
                  matchesManifest(ref.path, file), file.targetStamp == .absent,
                  ref.kind != "draft-attachment" || winningDraftIds.allSatisfy({ id in
                      (draftsById[id]?.attachments ?? []).allSatisfy {
                          $0.storedName != ref.name || $0.contentHash == nil || $0.contentHash == file.hash
                      }
                  }),
                  sourceCurrent(), file.isUnchanged() else {
                report.missingMedia += 1
                return false
            }
            installed.append(file)
        }
        let missing = wanted.subtracting(names.keys)
        guard missing.isEmpty else {
            report.missingMedia += missing.count
            return false
        }
        func image(_ name: String?) -> String? {
            name.flatMap { names["draft-image/" + $0] ?? $0 }
        }
        for id in winningDraftIds {
            guard var draft = draftsById[id] else { return false }
            for i in draft.images.indices {
                draft.images[i].localFile = image(draft.images[i].localFile)
                draft.images[i].originalFile = image(draft.images[i].originalFile)
                draft.images[i].liveVideoFile = image(draft.images[i].liveVideoFile)
            }
            if var video = draft.video {
                video.localFile = image(video.localFile)
                video.posterFile = image(video.posterFile)
                draft.video = video
            }
            if var items = draft.attachments {
                for i in items.indices {
                    let old = items[i].storedName
                    items[i].storedName = names["draft-attachment/" + old] ?? old
                }
                draft.attachments = items
            }
            if var voice = draft.voice,
               let name = names["draft-voice/" + voice.voiceId + "." + voice.fileExtension] {
                voice.voiceId = (name as NSString).deletingPathExtension
                draft.voice = voice
            }
            draftsById[id] = draft
        }
        return true
    }
}

// MARK: - Markdown 等显式分享旧视频下载（普通备份不调用）

/// 旧服务端视频原字节下载暂存（R3-14 M2）：此前两处各写一份
/// URLSessionConfiguration.default——资源超时默认 7 天、无大小
/// 上限，慢链占住 4 路信号量一槽拖长整单，异常大文件可写爆
/// 盘。现在一份实现：请求超时 60 秒（无数据即断）、资源总
/// 时限 30 分钟兜底；大小不设固定上限（Plus 视频不限、旧大
/// 视频合法），改按开工时剩余可用空间动态预算——下载字节超
/// 过可用空间一半即取消（另一半留给 zip 里那份拷贝），取不
/// 到可用空间时不设预算。验 https＋2xx＋视频 MIME，错误页
/// 不冒充视频入包；失败回 nil，调用方计缺失明说。回调在
/// URLSession 串行委托队列，调用方自行切 ioQueue。
final class BearyExportVideoDownloader: NSObject, URLSessionDownloadDelegate {
    static let resourceTimeout: TimeInterval = 1800
    private let destDirectory: URL
    private let filePrefix: String
    private let byteBudget: Int64
    private let completion: (URL?) -> Void
    private var session: URLSession?
    private var finished = false

    private init(destDirectory: URL, filePrefix: String,
                 completion: @escaping (URL?) -> Void) {
        self.destDirectory = destDirectory
        self.filePrefix = filePrefix
        let available = try? destDirectory
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage
        byteBudget = available.map { max($0 / 2, 0) } ?? Int64.max
        self.completion = completion
    }

    static func download(url: URL, toDirectory directory: URL,
                         filePrefix: String,
                         completion: @escaping (URL?) -> Void) {
        guard url.scheme?.lowercased() == "https" else {
            completion(nil)
            return
        }
        // session 强持有 delegate 到 invalidate，本对象随之存活
        // 到下载收尾，不另建静态持有表。
        let downloader = BearyExportVideoDownloader(
            destDirectory: directory, filePrefix: filePrefix,
            completion: completion)
        let config = URLSessionConfiguration.default
        config.urlCache = nil
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = Self.resourceTimeout
        let session = URLSession(configuration: config, delegate: downloader,
                                 delegateQueue: nil) // local-first: allow 用户主动分享导出时下载旧服务端视频原字节
        downloader.session = session
        session.downloadTask(with: url).resume()
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        if totalBytesWritten > byteBudget {
            downloadTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        guard let http = downloadTask.response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let mime = http.mimeType,
              mime.hasPrefix("video/") || mime == "application/octet-stream"
        else {
            finish(nil)
            return
        }
        let dest = destDirectory.appendingPathComponent(
            filePrefix + UUID().uuidString)
        do {
            try FileManager.default.moveItem(at: location, to: dest)
            finish(dest)
        } catch {
            finish(nil)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didCompleteWithError error: Error?) {
        // 成功路径已在 didFinishDownloadingTo 回调；此处只收
        // 失败／取消／超时，finish 内部去重只回一次。
        if error != nil {
            finish(nil)
        }
        session.finishTasksAndInvalidate()
        self.session = nil
    }

    private func finish(_ url: URL?) {
        guard !finished else { return }
        finished = true
        completion(url)
    }
}
