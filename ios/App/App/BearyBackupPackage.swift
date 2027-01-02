import CryptoKit
import Darwin
import Foundation

// 真备份包的纯逻辑层（D25）：清单（manifest）编解码、逐文件
// SHA-256 校验、最小 zip 写出（STORED 流式）。只认 Foundation
// 与 CryptoKit，不碰任何 App 存储——本文件同时编进 App 与
// BearyCoreTests 两个 target，清单与校验口径有单测兜底。
// 收集与恢复（读各存储、落盘合并）在 BearyBackup.swift。

enum BearyBackupPackage {

    static let formatName = "beary-backup"
    // v1/v2 stay readable. Only nonempty permanent diary markers need a v3 reader.
    static let formatVersion = 2
    static let markedVersion = 3
    static let maxDiaryMarkers = 500_000

    static func diaryDigest(_ id: String) -> String {
        sha256(data: Data(("beary-backup-diaries-v1:" + id).utf8))
    }

    static func validDiaryMarkers(_ hashes: [String]) -> Bool {
        !hashes.isEmpty && hashes.count <= maxDiaryMarkers &&
        Set(hashes).count == hashes.count && hashes.allSatisfy {
            $0.utf8.count == 64 && $0.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        }
    }
    static let manifestFileName = "manifest.json"
    static let dataFileName = "data.json"

    struct MediaRef: Codable, Equatable {
        /// 原媒体 key（内容哈希或旧服务端 key）。
        var key: String
        /// 包内相对路径 media/<n>。
        var path: String
    }

    struct AttachmentRef: Codable, Equatable {
        var entryId: String
        var item: BearyDiaryAttachment
        var path: String

        func permitsLibraryRestore(account: Int, enabled: Bool) -> Bool {
            enabled && BearyDiaryAttachmentStore.shelfAccount(item, entry: entryId) == account
        }
    }

    // Optional v1 extension. A malformed index cannot make ordinary records undecodable.
    struct StickerLibrary: Codable {
        var refs: [AttachmentRef]?
        init() { refs = [] }
        init(from decoder: Decoder) throws {
            refs = try? [AttachmentRef](from: decoder)
        }
        func encode(to encoder: Encoder) throws {
            try (refs ?? []).encode(to: encoder)
        }
    }

    struct VoiceRef: Codable, Equatable {
        var entryId: String
        var fileExtension: String
        var path: String
    }

    /// The mutable audio filename has no record revision in it. A backup
    /// source can be staged only for a unique compatible current owner.
    enum VoiceOwnerBucket { case diary, trash }
    enum VoiceOwnerDecision: Equatable { case candidate, keepCurrent, unavailable }

    static func voiceOwnerDecision(packageOwnerCount: Int, liveCount: Int, trashCount: Int,
                                   incoming: VoiceOwnerBucket, incomingVersion: Int?,
                                   localVersion: Int?, tombstoneAllowsOwner: Bool) -> VoiceOwnerDecision {
        guard packageOwnerCount == 1, liveCount + trashCount <= 1, tombstoneAllowsOwner else {
            return .unavailable
        }
        switch incoming {
        case .diary: if trashCount != 0 { return .unavailable }
        case .trash: if liveCount != 0 { return .unavailable }
        }
        guard liveCount + trashCount == 1 else { return .candidate }
        guard let incomingVersion, incomingVersion > 0,
              let localVersion, localVersion > 0 else { return .unavailable }
        return localVersion > incomingVersion ? .keepCurrent : .candidate
    }

    /// 草稿本地文件（图片／实况／原图／视频／封面／草稿附件／
    /// 草稿语音）：kind 决定恢复落点目录，name 是原文件名。
    struct DraftFileRef: Codable, Equatable {
        var kind: String
        var name: String
        var path: String
    }

    /// 转录 sidecar（分段文本／幂等键／失败码／来源指纹）：
    /// key 为篇 id 或草稿 voiceId，path 为包内相对路径。
    /// 主文本另有 Entry／草稿镜像兜底，sidecar 保的是断点
    /// 续跑与不重复扣配额的状态（R3 15-02）。
    struct TranscriptSidecarRef: Codable, Equatable {
        var key: String
        var path: String
    }

    struct AttachmentTombstone: Codable, Equatable {
        var entryId: String
        var item: BearyDiaryAttachment
    }

    struct SettingEntry: Codable, Equatable {
        var key: String
        var value: String
        /// 该键在本机的真实修改时刻（毫秒）：恢复逐键 LWW 用，
        /// 不再盖「现在」。旧包无此键解为 nil，恢复以清单
        /// exportedAt 为该段版本上界；旧版读新包忽略未知键。
        var updatedAtMs: Int64? = nil
    }

    static func mergedTemplateBackupTombstones(_ source: [BearyDiaryTemplateStore.Tombstone],
                                               _ incoming: [BearyDiaryTemplateStore.Tombstone]) -> [BearyDiaryTemplateStore.Tombstone]? {
        var markers: [String: BearyDiaryTemplateStore.Tombstone] = [:]
        for marker in source + incoming {
            guard !marker.id.hasPrefix("preset-"), BearyTemplateSync.record(forTombstone: marker) != nil else { return nil }
            if markers[marker.id].map({ $0.deletedAt >= marker.deletedAt }) != true {
                markers[marker.id] = marker
            }
        }
        return markers.values.sorted { $0.id < $1.id }
    }

    static func restoreTemplates(_ incoming: [BearyDiaryTemplate], accountId: Int,
                                 backupTombstones: [BearyDiaryTemplateStore.Tombstone]? = nil,
                                 shouldContinue: () -> Bool) -> (saved: Int, failed: Int) {
        guard !incoming.isEmpty || backupTombstones?.isEmpty == false else { return (0, 0) }
        return BearyDiaryTemplateStore.withSyncStateTransaction {
            guard shouldContinue(), var state = BearyDiaryTemplateStore.loadStateStrict(accountId: accountId) else { return (0, 1) }
            var rows = [String: BearyDiaryTemplate]()
            for row in state.templates { rows[row.id] = row }
            var seen = Set<String>()
            var repeated = Set<String>()
            for row in incoming where !seen.insert(row.id).inserted { repeated.insert(row.id) }
            // Backup markers are restore-only. Do not install them in the sync tombstone table.
            guard let backupMarkers = mergedTemplateBackupTombstones(state.backupRestoreTombstones ?? [], backupTombstones ?? []) else { return (0, 1) }
            let markerChange = backupMarkers != (state.backupRestoreTombstones ?? [])
            let deleted = Dictionary(grouping: state.tombstones + backupMarkers, by: { $0.id })
            var changed = Set<String>()
            var rejected = Set<String>()
            for var row in incoming where !row.id.hasPrefix("preset-") {
                guard let name = row.name.nonBlank, let body = row.body.nonBlank else { continue }
                row.name = name
                row.body = body
                // The restore clock is never evidence of a newer version.
                let versioned = row.createdAt > 0 && BearyTemplateSync.updatedAtMs(of: row) != nil
                if let markers = deleted[row.id] {
                    let records = markers.compactMap { BearyTemplateSync.record(forTombstone: $0) }
                    guard versioned, records.count == markers.count, records.allSatisfy({ $0.updatedAt > 0 }),
                          let candidate = BearyTemplateSync.record(for: row) else {
                        rejected.insert(row.id)
                        continue
                    }
                    // Same millisecond ordering and deletion tie-break as LAN and CloudKit.
                    let winner = BearyTemplateSync.mergedSet(local: records, remote: [candidate])
                    guard winner.count == 1, winner.first?.deleted == 0 else { continue }
                }
                if !versioned && (rows[row.id] != nil || repeated.contains(row.id)) {
                    rejected.insert(row.id)
                    continue
                }
                if let local = rows[row.id] {
                    guard local.createdAt > 0,
                          BearyTemplateSync.updatedAtMs(of: local) != nil else {
                        rejected.insert(row.id)
                        continue
                    }
                    guard max(row.updatedAt, row.createdAt) > max(local.updatedAt, local.createdAt) else { continue }
                } else {
                    if !row.createdAt.isFinite || row.createdAt <= 0 { row.createdAt = Date().timeIntervalSince1970 }
                    if !row.updatedAt.isFinite || row.updatedAt < 0 { row.updatedAt = 0 }
                    guard BearyTemplateSync.updatedAtMs(of: row) != nil else {
                        rejected.insert(row.id)
                        continue
                    }
                }
                rows[row.id] = row
                changed.insert(row.id)
            }
            guard !changed.isEmpty || markerChange else { return (0, rejected.count) }
            state.backupRestoreTombstones = backupMarkers.isEmpty ? nil : backupMarkers
            state.templates = rows.values.sorted { $0.createdAt < $1.createdAt }
            guard shouldContinue(), BearyDiaryTemplateStore.saveState(
                accountId: accountId, state: state, shouldContinue: shouldContinue) else {
                return (0, rejected.count + 1)
            }
            return (changed.count, rejected.count)
        }
    }

    static func validDraftVersion(_ seconds: TimeInterval) -> Bool {
        seconds.isFinite && seconds > 0 && seconds <= 4_102_444_800
    }

    /// 只判定与本机原稿的冲突。文件、转录及歌曲按稿号关联，
    /// 同号备份中任一版本不可信就整组保留本机，只报一次失败。
    static func draftConflicts(_ drafts: [BearyDraft], local: [String: BearyDraft]) -> Set<String> {
        var conflicts = Set<String>()
        for draft in drafts {
            guard let current = local[draft.draftId] else { continue }
            if !validDraftVersion(draft.updatedAt) || !validDraftVersion(current.updatedAt)
                || (current.deviceOnly && !draft.deviceOnly && draft.updatedAt > current.updatedAt) {
                conflicts.insert(draft.draftId)
            }
        }
        return conflicts
    }

    /// Opt-in local conflict text, deliberately separate from normal snapshots.
    /// The decoder admits only the four known scalar fields, never arbitrary
    /// file paths, audio, image arrays, metadata or nested diary objects.
    struct ConflictText: Codable, Equatable {
        let entryId: String
        let title: String?
        let content: String
        let createdAt: Int

        init(entryId: String, title: String?, content: String, createdAt: Int) {
            self.entryId = entryId; self.title = title; self.content = content; self.createdAt = createdAt
        }

        private enum CodingKeys: String, CodingKey { case entryId, title, content, createdAt }
        private struct Marker: Decodable { init(from decoder: Decoder) {} }

        init(from decoder: Decoder) throws {
            let literals = try decoder.singleValueContainer().decode([String: Marker].self)
            var names = Set<String>()
            for key in literals.keys {
                let name: String
                switch key {
                case "entryId", "entry_id": name = "entryId"
                case "createdAt", "created_at": name = "createdAt"
                case "title", "content": name = key
                default: throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                    debugDescription: "Unknown conflict text key"))
                }
                guard names.insert(name).inserted else {
                    throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                        debugDescription: "Ambiguous conflict text key"))
                }
            }
            let box = try decoder.container(keyedBy: CodingKeys.self)
            entryId = try box.decode(String.self, forKey: .entryId)
            title = try box.decodeIfPresent(String.self, forKey: .title)
            content = try box.decode(String.self, forKey: .content)
            createdAt = try box.decode(Int.self, forKey: .createdAt)
            guard BearyBackupPackage.validConflictTexts([self]) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                    debugDescription: "Invalid conflict text"))
            }
        }
    }

    static let maxConflictTexts = 10_000
    static let maxConflictBytes = 32 * 1024 * 1024
    static let maxConflictRecordBytes = 1024 * 1024
    static let maxConflictsPerEntry = 10

    static func validConflictTexts(_ rows: [ConflictText]) -> Bool {
        guard rows.count <= maxConflictTexts else { return false }
        var bytes = 0
        var counts: [String: Int] = [:]
        for row in rows {
            let size = row.entryId.utf8.count + (row.title?.utf8.count ?? 0) + row.content.utf8.count
            guard !row.entryId.isEmpty, row.entryId.utf8.count <= 512,
                  row.entryId.trimmingCharacters(in: .whitespacesAndNewlines) == row.entryId,
                  row.createdAt > 0, row.createdAt <= 4_102_444_800_000,
                  size <= maxConflictRecordBytes, size <= maxConflictBytes - bytes else { return false }
            bytes += size
            counts[row.entryId, default: 0] += 1
            guard counts[row.entryId, default: 0] <= maxConflictsPerEntry else { return false }
        }
        return true
    }

    static func conflictParentMatches(id: String, source: Entry, target: Entry,
                                      restored: Bool, ordinaryAllows: (Entry) -> Bool) -> Bool {
        guard source.id == id, target.id == id, ordinaryAllows(source), ordinaryAllows(target),
              !source.isSample, !source.isPlaceholder, !target.isSample, !target.isPlaceholder,
              let created = source.createdAt, created > 0,
              target.createdAt == created, target.tzName == source.tzName else { return false }
        return restored || target.authorId == source.authorId
    }

    // Existing conflict semantics deduplicate only within the SAME parent.
    // Never evict current conflicts to make room for an older backup.
    static func mergeConflictTexts(_ incoming: [ConflictText], existing: [ConflictText],
                                   entryId: String) -> (added: [ConflictText], duplicates: Int)? {
        guard validConflictTexts(incoming), validConflictTexts(existing),
              incoming.allSatisfy({ $0.entryId == entryId }),
              existing.allSatisfy({ $0.entryId == entryId }) else { return nil }
        var known = existing
        var added: [ConflictText] = []
        var duplicates = 0
        for row in incoming.sorted(by: { $0.createdAt > $1.createdAt }) {
            if known.contains(where: { $0.title == row.title && $0.content == row.content }) {
                duplicates += 1
                continue
            }
            guard known.count < maxConflictsPerEntry else { continue }
            known.append(row); added.append(row)
        }
        return (added, duplicates)
    }

    /// data.json 全文。Entry／TrashItem 走 snake_case 口径
    /// （BearyJSON），其余集合与各自落盘口径往返一致。
    struct Payload: Codable {
        var diaryBackupRetiredHashes: [String]? = nil
        func writeVersion() -> Int {
            diaryBackupRetiredHashes?.isEmpty == false ? BearyBackupPackage.markedVersion : BearyBackupPackage.formatVersion
        }

        func permitsVersion(_ version: Int) -> Bool {
            guard let hashes = diaryBackupRetiredHashes else { return (1...BearyBackupPackage.formatVersion).contains(version) }
            guard version == BearyBackupPackage.markedVersion, BearyBackupPackage.validDiaryMarkers(hashes) else { return false }
            let retired = Set(hashes)
            return !diaries.contains { row in
                row.id.map { retired.contains(BearyBackupPackage.diaryDigest($0)) } == true
            } && !trash.contains { retired.contains(BearyBackupPackage.diaryDigest($0.id)) }
        }

        var diaries: [Entry] = []
        var collections: BearyExportCollections.Payload = .init()
        var drafts: [BearyDraft] = []
        var trash: [TrashItem] = []
        var templates: [BearyDiaryTemplate] = []
        var templateBackupTombstones: [BearyDiaryTemplateStore.Tombstone]? = nil
        var settings: [SettingEntry] = []
        var media: [MediaRef] = []
        var attachments: [AttachmentRef] = []
        var stickerLibrary: StickerLibrary?
        var voice: [VoiceRef] = []
        var draftFiles: [DraftFileRef] = []
        var attachmentTombstones: [AttachmentTombstone] = []
        // No historical format carries the originating local clear ticket.
        // This path has no mutation authority, even for a winning parent.
        func deferredAttachmentDeletes(installed: Set<String>) -> Int {
            attachmentTombstones.filter { !installed.contains($0.item.id) }.count
        }
        /// 头像记录（hash＋LWW 时间戳）：字节随 media 段按 hash
        /// 进包，恢复按 LWW 合并，不盖更新的头像。可选同上。
        var avatar: BearyAvatarSyncRecord? = nil
        /// 转录 sidecar 引用：可选字段，旧包无此键解为 nil
        /// （恢复走镜像播种，主文本不丢）；旧版读新包忽略
        /// 未知键，格式版本不升。
        var transcriptSidecars: [TranscriptSidecarRef]? = nil
        /// 歌曲 sidecar（已发布篇含墓碑＋草稿歌）：可选段，旧包
        /// 无此键解为 nil、旧版读新包忽略未知键，格式版本不升
        /// （与 transcriptSidecars 同口径）。暗格篇歌曲随正文
        /// 同口径排除，收集层过滤。
        var songs: [BearySongBackupRecord]? = nil
        var draftSongs: [BearyDraftSongBackupRecord]? = nil
        var conflictSnapshots: [ConflictText]? = nil

        private enum CodingKeys: String, CodingKey, CaseIterable {
            case diaries, collections, drafts, trash, templates, settings, media
            case attachments, voice, draftFiles, attachmentTombstones, avatar, transcriptSidecars
            case songs, draftSongs, stickerLibrary, conflictSnapshots, templateBackupTombstones, diaryBackupRetiredHashes
        }

        /// The stream uses the same exhaustive key list as synthesized v1
        /// Codable. Only nil optional top-level values are omitted.
        func writeMetadata(to writer: MetadataJSONWriter) throws {
            guard permitsVersion(writeVersion()), conflictSnapshots.map(BearyBackupPackage.validConflictTexts) != false else {
                throw MetadataStreamError.capacityExceeded
            }
            let keys = CodingKeys.allCases.filter { key in
                switch key {
                case .stickerLibrary: return stickerLibrary != nil
                case .avatar: return avatar != nil
                case .transcriptSidecars: return transcriptSidecars != nil
                case .songs: return songs != nil
                case .draftSongs: return draftSongs != nil
                case .conflictSnapshots: return conflictSnapshots != nil
                case .templateBackupTombstones: return templateBackupTombstones != nil
                case .diaryBackupRetiredHashes: return diaryBackupRetiredHashes != nil
                default: return true
                }
            }
            try writer.object(keys: keys) { key in
                switch key {
                case .diaries: try writer.array(diaries)
                case .collections: try collections.writeBackupMetadata(to: writer)
                case .drafts: try writer.array(drafts)
                case .trash: try writer.array(trash)
                case .templates: try writer.array(templates)
                case .settings: try writer.array(settings)
                case .media: try writer.array(media)
                case .attachments: try writer.array(attachments)
                case .stickerLibrary: try writer.array(stickerLibrary?.refs ?? [])
                case .voice: try writer.array(voice)
                case .draftFiles: try writer.array(draftFiles)
                case .attachmentTombstones: try writer.array(attachmentTombstones)
                case .avatar: try writer.value(avatar)
                case .transcriptSidecars: try writer.array(transcriptSidecars ?? [])
                case .songs: try writer.array(songs ?? [])
                case .draftSongs: try writer.array(draftSongs ?? [])
                case .conflictSnapshots: try writer.array(conflictSnapshots ?? [])
                case .templateBackupTombstones: try writer.array(templateBackupTombstones ?? [])
                case .diaryBackupRetiredHashes: try writer.array(diaryBackupRetiredHashes ?? [])
                }
            }
        }
    }

    /// Inspect only the literal root keys on the existing decoder. A marker
    /// never requests a container for its value, including the diary array.
    /// Payload still owns all field decoding and optional-field compatibility.
    struct RestorePayload: Decodable {
        let value: Payload

        private struct Marker: Decodable {
            init(from decoder: Decoder) {}
        }

        init(from decoder: Decoder) throws {
            let keys = try decoder.singleValueContainer().decode([String: Marker].self).keys
            var seenDraftSongs = false
            for key in keys where key.filter({ $0 != "_" }).lowercased() == "draftsongs" {
                guard !seenDraftSongs, key == "draft_songs" || key == "draftSongs" else {
                    throw DecodingError.dataCorrupted(.init(
                        codingPath: decoder.codingPath, debugDescription: "Ambiguous draft song section"))
                }
                seenDraftSongs = true
            }
            let conflictKeys = keys.filter { $0.filter { $0 != "_" }.lowercased() == "conflictsnapshots" }
            guard conflictKeys.count <= 1, conflictKeys.allSatisfy({
                $0 == "conflict_snapshots" || $0 == "conflictSnapshots"
            }) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                    debugDescription: "Ambiguous conflict text section"))
            }
            let markerKeys = keys.filter { $0.filter { $0 != "_" }.lowercased() == "diarybackupretiredhashes" }
            guard markerKeys.count <= 1, markerKeys.allSatisfy({
                $0 == "diary_backup_retired_hashes" || $0 == "diaryBackupRetiredHashes"
            }) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Ambiguous diary markers"))
            }
            value = try Payload(from: decoder)
            guard markerKeys.isEmpty == (value.diaryBackupRetiredHashes == nil),
                  value.permitsVersion(value.writeVersion()) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Invalid diary markers"))
            }
            guard value.conflictSnapshots.map(BearyBackupPackage.validConflictTexts) != false else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                    debugDescription: "Oversize conflict text section"))
            }
            if let issue = value.collections.collectionLimitIssue {
                throw VerifyFailure.collectionLimitExceeded(issue)
            }
        }
    }

    /// Backup originals may have arbitrary filenames, including a prefix
    /// also used by an export downloader. Ownership comes only from the
    /// per-operation UUID staging directory, never from a filename prefix.
    static func cleanupExportStagingDirectory(at directory: URL) {
        try? FileManager.default.removeItem(at: directory)
    }

    /// A timed-out downloader may still deliver its own temporary file.
    /// Do not touch a path outside this operation's dedicated directory.
    static func discardLateExportVideo(at file: URL, within directory: URL) {
        guard file.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path else {
            return
        }
        try? FileManager.default.removeItem(at: file)
    }

    /// One terminal receipt per download. A provider that never replies
    /// cannot hold a backup's group open indefinitely. A late/duplicate
    /// callback cannot publish bytes or release the same group slot twice.
    final class MediaFetchCompletion<Value> {
        enum Resolution: Equatable {
            case accepted
            case lateAfterMissing
            case lateAfterValue
        }

        private let lock = NSLock()
        private var completion: ((Value?) -> Void)?
        private var timer: DispatchSourceTimer?
        private var acceptedValue = false

        init(timeout: TimeInterval, completion: @escaping (Value?) -> Void) {
            self.completion = completion
            let deadline = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
            timer = deadline
            deadline.schedule(deadline: .now() + timeout)
            // The timer must survive even if a provider drops its callback.
            // resolve detaches the handler and cancels it on every terminal path.
            deadline.setEventHandler { [self] in _ = resolve(nil) }
            deadline.resume()
        }

        @discardableResult
        func resolve(_ value: Value?) -> Resolution {
            lock.lock()
            guard let callback = completion else {
                let late: Resolution = acceptedValue ? .lateAfterValue : .lateAfterMissing
                lock.unlock()
                return late
            }
            acceptedValue = value != nil
            completion = nil
            let deadline = timer
            timer = nil
            lock.unlock()
            deadline?.setEventHandler(handler: nil)
            deadline?.cancel()
            callback(value)
            return .accepted
        }
    }

    /// 清单里的逐文件记录：包内相对路径＋字节数＋SHA-256。
    /// 恢复前逐项核对，任一对不上整包拒绝，不部分恢复。
    struct FileRecord: Codable, Equatable {
        var path: String
        var bytes: Int64
        var sha256: String
    }

    /// 各集合计数（清单自带，恢复确认时明说范围，不靠猜）。
    struct Counts: Codable, Equatable {
        var diaries: Int = 0
        var mediaFiles: Int = 0
        var comments: Int = 0
        var snapshots: Int = 0
        var books: Int = 0
        var bookmarks: Int = 0
        var drafts: Int = 0
        var trash: Int = 0
        var templates: Int = 0
        var settings: Int = 0
        var attachments: Int = 0
        /// 活歌曲数（墓碑不计）：旧包清单无此键容缺解 0。
        var songs: Int = 0
    }

    struct Manifest: Codable, Equatable {
        var format: String
        var formatVersion: Int
        var exportedAt: String
        /// 加密口径预留：本版恒为 none，可选密码另支落地时
        /// 写 password，旧版读到非 none 必须拒绝而不是乱解。
        var encryption: String
        /// 明示不含什么（恢复确认与分享格式标注同口径）。
        var excludes: [String]
        /// 导出时取不到字节的媒体数：包内明记，恢复时明说，
        /// 不把缺媒体的包冒充完整备份。
        var missingMedia: Int
        var counts: Counts
        var files: [FileRecord]
    }

    enum VerifyFailure: Error, Equatable {
        case manifestUnreadable
        case collectionLimitExceeded(BearyExportCollections.CollectionLimitIssue)
        case unsupportedFormat
        case unsupportedVersion(Int)
        case encryptedUnsupported
        case missingFile(String)
        case sizeMismatch(String)
        case hashMismatch(String)
        case unexpectedFile(String)
    }

    static func encodeManifest(_ manifest: Manifest) -> Data? {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(manifest)
    }

    static func decodeManifest(_ data: Data) -> Manifest? {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try? decoder.decode(Manifest.self, from: data)
    }

    /// 流式 SHA-256＋字节数，大视频不整份进内存。
    static func sha256(fileURL: URL) -> (hex: String, bytes: Int64)? {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        var total: Int64 = 0
        do {
            while let chunk = try handle.read(upToCount: 1024 * 1024), !chunk.isEmpty {
                hasher.update(data: chunk)
                total += Int64(chunk.count)
            }
        } catch {
            return nil
        }
        let hex = BearyCrypto.hex(hasher.finalize())
        return (hex, total)
    }

    static func sha256(data: Data) -> String {
        BearyCrypto.sha256Hex(data)
    }

    /// An export staging source must be actual, nonempty regular bytes.
    /// A content-addressed reference additionally requires the exact SHA.
    static func verifiedExportMediaSize(at url: URL, expectedHash: String?) -> Int64? {
        // A rejected staging file can be removed and recreated at the same URL.
        // URL resource values may still describe the previous file on retry.
        var info = stat()
        guard url.isFileURL, Darwin.lstat(url.path, &info) == 0,
              info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              info.st_size > 0 else { return nil }
        if let expectedHash {
            guard let measured = sha256(fileURL: url), measured.bytes == info.st_size,
                  measured.hex == expectedHash.lowercased() else { return nil }
        }
        return info.st_size
    }

    /// Exact basename identity, not a prefix scan. Only existing supported
    /// regular source bytes count. This read never creates a directory.
    static func exactVoiceCandidates(directory: URL, stem: String, supported: Set<String>) -> [URL] {
        guard !stem.isEmpty, stem != ".", stem != "..", !stem.contains("/"),
              let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return [] }
        return names.sorted().compactMap { name in
            let basename = (name as NSString).deletingPathExtension
            let ext = (name as NSString).pathExtension.lowercased()
            guard basename == stem, supported.contains(ext) else { return nil }
            let url = directory.appendingPathComponent(name)
            return verifiedExportMediaSize(at: url, expectedHash: nil) != nil ? url : nil
        }
    }

    /// Legacy records without a content hash only authorize their declared
    /// supported extension, or a single unambiguous exact-stem recording.
    static func exactLegacyVoiceCandidate(candidates: [URL], declaredExtension: String?,
                                          supported: Set<String>) -> URL? {
        let matching: [URL]
        if let ext = declaredExtension?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !ext.isEmpty {
            guard supported.contains(ext) else { return nil }
            matching = candidates.filter { $0.pathExtension.lowercased() == ext }
        } else {
            matching = candidates
        }
        return matching.count == 1 ? matching.first : nil
    }

    /// A retained file alone is not an attachment. Removed voices clear
    /// all three metadata fields; legacy entries may still declare duration
    /// or extension without a content key.
    static func expectsExportVoice(key: String?, duration: Int?, declaredExtension: String?) -> Bool {
        let ext = declaredExtension?.trimmingCharacters(in: .whitespacesAndNewlines)
        return key?.isEmpty == false || (duration ?? 0) > 0 || ext?.isEmpty == false
    }

    /// Only writes the caller's private export staging destination.
    /// Even legacy sources without a reference hash need a pre-copy SHA
    /// and byte count; the staged bytes must match that exact snapshot.
    static func stageExportMedia(source: URL, destination: URL, expectedHash: String?,
                                 copy: (URL, URL) throws -> Void = { try FileManager.default.copyItem(at: $0, to: $1) }) -> Bool {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: destination.path),
              let originalSize = verifiedExportMediaSize(at: source, expectedHash: nil),
              let original = sha256(fileURL: source), original.bytes == originalSize,
              expectedHash == nil || original.hex == expectedHash?.lowercased() else { return false }
        do {
            try copy(source, destination)
            if verifiedExportMediaSize(at: destination, expectedHash: original.hex) == originalSize {
                return true
            }
        } catch {
            // A partial staging file, if any, is not the source.
        }
        try? fm.removeItem(at: destination)
        return false
    }

    /// 校验解压产物与清单逐项一致：清单列的每个文件都在、
    /// 字节数与哈希都对；包内多出的文件（清单外）同样拒绝，
    /// 防夹带。manifest.json 本身不在 files 里（自指），
    /// 调用方把它的路径传进 allowedExtra。
    static func verify(
        manifest: Manifest,
        filesOnDisk: [String: URL],
        allowedExtra: Set<String> = [manifestFileName]
    ) -> VerifyFailure? {
        guard manifest.format == formatName else { return .unsupportedFormat }
        guard manifest.formatVersion >= 1, manifest.formatVersion <= markedVersion else {
            return .unsupportedVersion(manifest.formatVersion)
        }
        guard manifest.encryption == "none" else { return .encryptedUnsupported }
        var listed = Set<String>()
        for record in manifest.files {
            // 路径穿越与绝对路径一律拒绝（包不可信）。
            guard !record.path.isEmpty,
                  !record.path.hasPrefix("/"),
                  !record.path.split(separator: "/").contains("..")
            else { return .unexpectedFile(record.path) }
            guard listed.insert(record.path).inserted else {
                return .unexpectedFile(record.path)
            }
            guard let url = filesOnDisk[record.path] else {
                return .missingFile(record.path)
            }
            guard let measured = sha256(fileURL: url) else {
                return .missingFile(record.path)
            }
            guard measured.bytes == record.bytes else {
                return .sizeMismatch(record.path)
            }
            guard measured.hex == record.sha256.lowercased() else {
                return .hashMismatch(record.path)
            }
        }
        for path in filesOnDisk.keys where !listed.contains(path) && !allowedExtra.contains(path) {
            return .unexpectedFile(path)
        }
        return nil
    }

    // MARK: - 真备份 v1 STORED 容量契约

    /// 元数据仍需 JSON 解码，不能跟随流式媒体无限增大。data.json
    /// 保留原单文件上限；manifest 生成路径短，64 MiB 足够经典 ZIP
    /// 的全部条目。两端共用这些界限，不能导出后才发现无法恢复。
    static let maxManifestBytes = 64 * 1024 * 1024
    static let maxDataBytes = 256 * 1024 * 1024
    private static let maxClassicZipBytes = Int64(UInt32.max)
    private static let maxClassicZipEntries = Int(UInt16.max) - 1
    private static let storedFlags: UInt16 = 0x0800

    // Read the same volume resource for callers; keep their own unknown-space
    // fallback, reserve and required-byte decisions at the original boundary.
    static func importantAvailableBytes(at directory: URL) -> Int64? {
        try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage
    }

    // One copy for the extracted files, another for the destination. After
    // extraction the first is already charged to free space. A small reserve
    // covers metadata and temporary writes; this estimate isn't a reservation.
    enum RestoreSpaceIssue: Equatable {
        case unavailable
        case shortage(Int64)
    }

    static func restoreSpaceIssue(available: Int64?, extraction: Int64 = 0,
                                  installation: Int64) -> RestoreSpaceIssue? {
        guard let available, available >= 0, extraction >= 0, installation >= 0 else {
            return .unavailable
        }
        let (payload, overflow) = extraction.addingReportingOverflow(installation)
        let (required, tooLarge) = payload.addingReportingOverflow(16 * 1024 * 1024)
        guard !overflow, !tooLarge else { return .unavailable }
        return available < required ? .shortage(required - available) : nil
    }

    struct NativeCapacity: Equatable {
        let localBytes: Int64
        let centralBytes: Int64
        let payloadBytes: Int64
        let entryCount: Int
        var archiveBytes: Int64 { localBytes + centralBytes + 22 }
    }

    /// 与 writeZip 的经典 ZIP 本地头/中央目录精确对账，不将
    /// 第三方解压预算套到本机合法视频。路径与摘要也必须成套。
    static func nativeCapacity(manifest: Manifest, manifestBytes: Int) -> NativeCapacity? {
        guard manifest.format == formatName,
              manifest.formatVersion > 0, manifest.formatVersion <= markedVersion,
              manifest.encryption == "none",
              manifestBytes > 0, manifestBytes <= maxManifestBytes,
              manifest.files.count < maxClassicZipEntries
        else { return nil }
        let manifestNameBytes = Int64(manifestFileName.utf8.count)
        var local = Int64(30) + manifestNameBytes + Int64(manifestBytes)
        var central = Int64(46) + manifestNameBytes
        var payload = Int64(manifestBytes)
        var names = Set([manifestFileName])
        for file in manifest.files {
            let nameBytes = Int64(file.path.utf8.count)
            let components = file.path.split(separator: "/", omittingEmptySubsequences: false)
            guard nameBytes > 0, nameBytes <= Int64(UInt16.max),
                  !file.path.contains("\\"),
                  !components.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
                  names.insert(file.path).inserted,
                  file.bytes >= 0, file.bytes <= maxClassicZipBytes,
                  file.path != dataFileName || file.bytes <= Int64(maxDataBytes),
                  file.sha256.utf8.count == 64,
                  file.sha256.utf8.allSatisfy({
                      (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
                  })
            else { return nil }
            local += 30 + nameBytes + file.bytes
            central += 46 + nameBytes
            payload += file.bytes
            guard local <= maxClassicZipBytes, central <= maxClassicZipBytes else { return nil }
        }
        guard names.contains(dataFileName) else { return nil }
        return NativeCapacity(localBytes: local, centralBytes: central,
                              payloadBytes: payload, entryCount: names.count)
    }

    struct NativeEntry {
        let path: String
        let bodyOffset: Int
        let bytes: Int
    }

    struct NativeArchivePlan {
        let capacity: NativeCapacity
        let entries: [NativeEntry]
    }

    /// 文件扩展名或自称 manifest 不是信任凭据。仅接受现有导出器
    /// 的无压缩经典 ZIP 布局：本地头/中央目录一致、物理区间连续
    /// 无重叠、精确覆盖清单、无尾部夹带。解包输出量不超过输入
    /// 文件自身大小；伪造尺寸/重复指向同一条目/DEFLATE 均无法
    /// 越过第三方预算。真正恢复仍由 verify 校验所有文件 SHA-256。
    static func nativeArchivePlan(
        archiveBytes: Int, read: (Int, Int) -> Data?
    ) -> NativeArchivePlan? {
        func exact(_ offset: Int, _ count: Int) -> Data? {
            guard offset >= 0, count >= 0, offset <= archiveBytes,
                  count <= archiveBytes - offset,
                  let data = read(offset, count), data.count == count else { return nil }
            return data
        }
        func u16(_ data: Data, _ offset: Int) -> Int {
            let start = data.startIndex + offset
            return Int(data[start]) | (Int(data[start + 1]) << 8)
        }
        func u32(_ data: Data, _ offset: Int) -> Int {
            u16(data, offset) | (u16(data, offset + 2) << 16)
        }
        guard archiveBytes >= 22, let end = exact(archiveBytes - 22, 22),
              u32(end, 0) == 0x06054B50, u16(end, 4) == 0, u16(end, 6) == 0,
              u16(end, 8) == u16(end, 10), u16(end, 20) == 0
        else { return nil }
        let count = u16(end, 10)
        let centralBytes = u32(end, 12)
        let centralStart = u32(end, 16)
        guard count >= 2, count <= maxClassicZipEntries,
              centralStart + centralBytes == archiveBytes - 22,
              let first = exact(0, 30), u32(first, 0) == 0x04034B50,
              u16(first, 6) == Int(storedFlags), u16(first, 8) == 0,
              u16(first, 28) == 0,
              u32(first, 18) == u32(first, 22),
              u32(first, 22) > 0, u32(first, 22) <= maxManifestBytes,
              let name = exact(30, u16(first, 26)),
              name == Data(manifestFileName.utf8),
              let manifestData = exact(30 + name.count, u32(first, 22)),
              let manifest = decodeManifest(manifestData),
              let capacity = nativeCapacity(manifest: manifest, manifestBytes: manifestData.count),
              capacity.archiveBytes == Int64(archiveBytes),
              capacity.localBytes == Int64(centralStart),
              capacity.centralBytes == Int64(centralBytes),
              capacity.entryCount == count
        else { return nil }

        // nativeCapacity 已拒绝清单重复键及 manifest 自指。
        var sizes = Dictionary(uniqueKeysWithValues: manifest.files.map { ($0.path, Int($0.bytes)) })
        sizes[manifestFileName] = manifestData.count
        var local = 0
        var central = centralStart
        var entries: [NativeEntry] = []
        for _ in 0..<count {
            guard local < centralStart, central < archiveBytes - 22,
                  let c = exact(central, 46), u32(c, 0) == 0x02014B50,
                  u16(c, 8) == Int(storedFlags), u16(c, 10) == 0,
                  u32(c, 20) == u32(c, 24), u16(c, 30) == 0,
                  u16(c, 32) == 0, u16(c, 34) == 0,
                  u32(c, 42) == local,
                  let header = exact(local, 30), u32(header, 0) == 0x04034B50,
                  u16(header, 6) == Int(storedFlags), u16(header, 8) == 0,
                  u32(header, 14) == u32(c, 16),
                  u32(header, 18) == u32(c, 20), u32(header, 22) == u32(c, 24),
                  u16(header, 26) == u16(c, 28), u16(header, 28) == 0,
                  let localName = exact(local + 30, u16(header, 26)),
                  let centralName = exact(central + 46, u16(c, 28)),
                  localName == centralName,
                  let path = String(data: localName, encoding: .utf8),
                  let bytes = sizes.removeValue(forKey: path), bytes == u32(c, 24)
            else { return nil }
            let body = local + 30 + localName.count
            guard body <= centralStart, bytes <= centralStart - body else { return nil }
            entries.append(NativeEntry(path: path, bodyOffset: body, bytes: bytes))
            local = body + bytes
            central += 46 + localName.count
        }
        guard local == centralStart, central == archiveBytes - 22,
              sizes.isEmpty else { return nil }
        return NativeArchivePlan(capacity: capacity, entries: entries)
    }

    /// 只执行已通过物理布局校验的计划，临时文件名不用包内路径；
    /// 逐块写盘，磁盘不足/读取截断立即失败。调用方统一清理目录，
    /// 不将部分产物交给恢复。
    static func extractNativeArchive(
        plan: NativeArchivePlan, to directory: URL, availableBytes: Int64?,
        read: (Int, Int) -> Data?
    ) -> [String: URL]? {
        if let availableBytes, availableBytes < plan.capacity.payloadBytes { return nil }
        var files: [String: URL] = [:]
        for (index, entry) in plan.entries.enumerated() {
            let url = directory.appendingPathComponent("entry-\(index)")
            guard FileManager.default.createFile(atPath: url.path, contents: nil),
                  let output = try? FileHandle(forWritingTo: url) else { return nil }
            var cursor = 0
            var ok = true
            while cursor < entry.bytes && ok {
                autoreleasepool {
                    let count = min(1024 * 1024, entry.bytes - cursor)
                    guard let data = read(entry.bodyOffset + cursor, count), data.count == count else {
                        ok = false
                        return
                    }
                    do {
                        try output.write(contentsOf: data)
                        cursor += count
                    } catch {
                        ok = false
                    }
                }
            }
            do { try output.close() } catch { ok = false }
            guard ok, cursor == entry.bytes else { return nil }
            files[entry.path] = url
        }
        return files
    }

    // MARK: - 最小 zip 写出（STORED，流式；与 Markdown 导出同口径）

    enum ZipSource {
        case data(Data)
        case file(URL)
        case verifiedMetadata(VerifiedMetadata)
    }

    /// Injectable file operations for synthetic I/O fault fixtures only.
    struct ZipIO {
        var read: (FileHandle, Int) throws -> Data? = { try $0.read(upToCount: $1) }
        var write: (FileHandle, Data) throws -> Void = { try $0.write(contentsOf: $1) }
        var closeInput: (FileHandle) throws -> Void = { try $0.close() }
        var syncOutput: (FileHandle) throws -> Void = { try $0.synchronize() }
        var closeOutput: (FileHandle) throws -> Void = { try $0.close() }
    }

    enum MetadataStreamError: Error {
        case capacityExceeded
        case cancelled
        case invalidKey
        case verificationFailed
    }

    /// A bounded JSON sink for the v1 DTO's explicit CodingKeys. JSONEncoder
    /// still owns scalar/nested record encoding (including date, Data, escape
    /// and snake-case strategy). Only array/dictionary framing is streamed.
    final class MetadataJSONWriter {
        private struct DynamicKey: CodingKey {
            let stringValue: String
            let intValue: Int? = nil
            init?(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { return nil }
        }

        private struct KeyProbe: Encodable {
            let name: String
            func encode(to encoder: Encoder) throws {
                guard let key = DynamicKey(stringValue: name) else { throw MetadataStreamError.invalidKey }
                var object = encoder.container(keyedBy: DynamicKey.self)
                try object.encode(0, forKey: key)
            }
        }

        private let encoder: JSONEncoder = {
            let encoder = JSONEncoder()
            encoder.keyEncodingStrategy = .convertToSnakeCase
            encoder.outputFormatting = [.sortedKeys]
            return encoder
        }()
        private let handle: FileHandle
        private let io: ZipIO
        private let limit: Int
        private let isCancelled: () -> Bool
        private static let writeBufferLimit = 64 * 1024
        private var pendingBytes = Data()
        private var bytes = 0
        private var hasher = SHA256()

        fileprivate init(handle: FileHandle, io: ZipIO, limit: Int, isCancelled: @escaping () -> Bool) {
            self.handle = handle
            self.io = io
            self.limit = limit
            self.isCancelled = isCancelled
        }

        fileprivate func checkCancellation() throws {
            if isCancelled() { throw MetadataStreamError.cancelled }
        }

        fileprivate func flush() throws {
            try checkCancellation()
            guard !pendingBytes.isEmpty else { return }
            try io.write(handle, pendingBytes)
            pendingBytes.removeAll(keepingCapacity: true)
        }

        private func append(_ data: Data) throws {
            try checkCancellation()
            guard data.count <= limit - bytes else { throw MetadataStreamError.capacityExceeded }
            // Coalesce punctuation/small records to avoid a syscall per
            // field. A large record writes directly without copying into
            // the bounded buffer.
            let bufferLimit = Self.writeBufferLimit
            if data.count >= bufferLimit {
                try flush()
                try io.write(handle, data)
            } else {
                if pendingBytes.count > bufferLimit - data.count { try flush() }
                pendingBytes.append(data)
            }
            hasher.update(data: data)
            bytes += data.count
        }

        private func punctuation(_ text: String) throws { try append(Data(text.utf8)) }

        func value<T: Encodable>(_ value: T) throws {
            try checkCancellation()
            try autoreleasepool {
                try append(encoder.encode(value))
            }
        }

        func array<T: Encodable>(_ values: [T]) throws {
            try punctuation("[")
            for (index, item) in values.enumerated() {
                if index != 0 { try punctuation(",") }
                try value(item)
            }
            try punctuation("]")
        }

        /// Codable dictionaries use their literal String keys, not property
        /// key conversion. Encode each key as a JSON string and each value
        /// separately, retaining stable ordering without a full base64 map Data.
        func stringDictionary(_ dictionary: [String: String]) throws {
            try punctuation("{")
            for (index, key) in dictionary.keys.sorted().enumerated() {
                if index != 0 { try punctuation(",") }
                try value(key)
                try punctuation(":")
                guard let item = dictionary[key] else { throw MetadataStreamError.invalidKey }
                try value(item)
            }
            try punctuation("}")
        }

        /// Ask the very same JSONEncoder for the wire spelling of each
        /// CodingKey via a tiny actual keyed object, rather than implementing
        /// an independent camel-to-snake-case rule.
        func object<Key: CodingKey>(keys: [Key], field: (Key) throws -> Void) throws {
            var wireNames: [(Key, String)] = []
            var seen = Set<String>()
            for key in keys {
                try checkCancellation()
                let probe = try encoder.encode(KeyProbe(name: key.stringValue))
                guard let object = try JSONSerialization.jsonObject(with: probe) as? [String: Any],
                      object.count == 1, let name = object.keys.first,
                      seen.insert(name).inserted else { throw MetadataStreamError.invalidKey }
                wireNames.append((key, name))
            }
            wireNames.sort { $0.1 < $1.1 }
            try punctuation("{")
            for (index, pair) in wireNames.enumerated() {
                if index != 0 { try punctuation(",") }
                try value(pair.1)
                try punctuation(":")
                try field(pair.0)
            }
            try punctuation("}")
        }

        fileprivate func expectedRecord() -> FileRecord {
            FileRecord(path: BearyBackupPackage.dataFileName, bytes: Int64(bytes),
                       sha256: BearyCrypto.hex(hasher.finalize()))
        }
    }

    /// The read-only descriptor refers to the same unlinked inode from
    /// encoding through ZIP. The immutable record never follows a path.
    final class VerifiedMetadata {
        let record: FileRecord
        fileprivate let reader: FileHandle

        fileprivate init(record: FileRecord, reader: FileHandle) {
            self.record = record
            self.reader = reader
        }

        deinit { try? reader.close() }

        fileprivate func stream(io: ZipIO,
                                consume: (Data) -> Bool = { _ in true }) -> ZipFingerprint? {
            let duplicate = Darwin.dup(reader.fileDescriptor)
            guard duplicate >= 0 else { return nil }
            let input = FileHandle(fileDescriptor: duplicate, closeOnDealloc: true)
            guard let actual = BearyBackupPackage.streamZipInput(input, io: io,
                    maximumBytes: UInt64(record.bytes), rewind: true, consume: consume),
                  actual.size == UInt64(record.bytes),
                  actual.digest.map({ String(format: "%02x", $0) }).joined() == record.sha256 else {
                return nil
            }
            return actual
        }
    }

    /// Only the caller's unique 0700 staging directory is accepted; all
    /// pathname operations before unlink use a pinned, no-follow directory.
    /// Once protected, unlink before any private diary bytes are written.
    /// Even a failing write cannot leave metadata at its former pathname.
    static func writeMetadataFile(_ payload: Payload, to destination: URL,
                                  byteLimit: Int = maxDataBytes,
                                  io: ZipIO = ZipIO(),
                                  isCancelled: @escaping () -> Bool = { false }) throws -> VerifiedMetadata {
        guard byteLimit >= 0, byteLimit <= maxDataBytes else { throw MetadataStreamError.capacityExceeded }
        if isCancelled() { throw MetadataStreamError.cancelled }
        let directory = destination.deletingLastPathComponent()
        let name = destination.lastPathComponent
        let directoryFD = Darwin.open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard directoryFD >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { Darwin.close(directoryFD) }
        var directoryInfo = stat()
        guard Darwin.fstat(directoryFD, &directoryInfo) == 0,
              directoryInfo.st_mode & mode_t(0o777) == mode_t(0o700),
              directoryInfo.st_uid == Darwin.geteuid() else {
            throw MetadataStreamError.verificationFailed
        }
        let fd = Darwin.openat(directoryFD, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW,
                               mode_t(S_IRUSR | S_IWUSR))
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var identity = stat()
        guard Darwin.fstat(fd, &identity) == 0 else {
            try? handle.close()
            throw MetadataStreamError.verificationFailed
        }
        func isOwnPath() -> Bool {
            var current = stat()
            var parent = stat()
            return Darwin.lstat(directory.path, &parent) == 0
                && parent.st_dev == directoryInfo.st_dev && parent.st_ino == directoryInfo.st_ino
                && Darwin.fstatat(directoryFD, name, &current, AT_SYMLINK_NOFOLLOW) == 0
                && current.st_dev == identity.st_dev && current.st_ino == identity.st_ino
                && current.st_nlink == 1
        }
        var closed = false
        var unlinked = false
        defer {
            // Before unlink the inode is still pinned. This cleanup is only
            // within the caller's exclusively created staging directory.
            if !unlinked, isOwnPath() { _ = Darwin.unlinkat(directoryFD, name, 0) }
            if !closed { try? handle.close() }
        }
        // The app's private temporary directory is outside device backup.
        // Retain the existing after-first-unlock background protection.
        guard isOwnPath() else { throw MetadataStreamError.verificationFailed }
        #if os(iOS)
        let protection = FileProtectionType.completeUntilFirstUserAuthentication
        try FileManager.default.setAttributes([.protectionKey: protection], ofItemAtPath: destination.path)
        let stored = try FileManager.default.attributesOfItem(atPath: destination.path)[.protectionKey]
        let protectionMatches = (stored as? FileProtectionType)?.rawValue == protection.rawValue
            || (stored as? String) == protection.rawValue
        // Simulator accepts setAttributes but never records NSFileProtectionKey,
        // so a missing class is not a failed write there. A reported class still
        // has to match. Device read-back stays strict.
        #if targetEnvironment(simulator)
        guard protectionMatches || stored == nil else {
            throw MetadataStreamError.verificationFailed
        }
        #else
        guard protectionMatches else {
            throw MetadataStreamError.verificationFailed
        }
        #endif
        #endif
        guard isOwnPath() else { throw MetadataStreamError.verificationFailed }
        let readerFD = Darwin.openat(directoryFD, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard readerFD >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        let reader = FileHandle(fileDescriptor: readerFD, closeOnDealloc: true)
        var transferredReader = false
        defer { if !transferredReader { try? reader.close() } }
        var readIdentity = stat()
        guard Darwin.fstat(readerFD, &readIdentity) == 0,
              readIdentity.st_dev == identity.st_dev, readIdentity.st_ino == identity.st_ino,
              isOwnPath(), Darwin.unlinkat(directoryFD, name, 0) == 0 else {
            throw MetadataStreamError.verificationFailed
        }
        unlinked = true
        guard Darwin.fstat(readerFD, &readIdentity) == 0, readIdentity.st_nlink == 0 else {
            throw MetadataStreamError.verificationFailed
        }
        let writer = MetadataJSONWriter(handle: handle, io: io, limit: byteLimit, isCancelled: isCancelled)
        try payload.writeMetadata(to: writer)
        try writer.flush()
        try writer.checkCancellation()
        let expected = writer.expectedRecord()
        try io.syncOutput(handle)
        try io.closeOutput(handle)
        closed = true
        try writer.checkCancellation()
        let duplicate = Darwin.dup(readerFD)
        guard duplicate >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        let verificationReader = FileHandle(fileDescriptor: duplicate, closeOnDealloc: true)
        guard let actual = streamZipInput(verificationReader, io: io,
                maximumBytes: UInt64(expected.bytes), rewind: true, consume: { _ in !isCancelled() }),
              actual.size == UInt64(expected.bytes),
              actual.digest.map({ String(format: "%02x", $0) }).joined() == expected.sha256 else {
            try writer.checkCancellation()
            throw MetadataStreamError.verificationFailed
        }
        try writer.checkCancellation()
        transferredReader = true
        return VerifiedMetadata(record: expected, reader: reader)
    }

    fileprivate struct ZipFingerprint: Equatable {
        let crc: UInt32
        let size: UInt64
        let digest: Data
    }

    /// The classic end record stores the local section offset and central
    /// section length separately as UInt32. Their sum plus EOCD is UInt64.
    static func classicStoredZipArchiveBytes(localBytes: UInt64, centralBytes: UInt64) -> UInt64? {
        guard localBytes <= UInt64(UInt32.max), centralBytes <= UInt64(UInt32.max) else { return nil }
        return localBytes + centralBytes + 22
    }

    static func classicStoredZipCanFitEntries(_ count: Int) -> Bool {
        count >= 0 && count <= maxClassicZipEntries
    }

    /// Metadata-only lower bound. Each addition fits UInt32 independently,
    /// so the sum cannot overflow UInt64. No file content is read here.
    struct ClassicStoredZipPreflight {
        private(set) var localBytes: UInt64 = 0
        private(set) var centralBytes: UInt64 = 0

        mutating func include(nameBytes: Int, payloadBytes: UInt64) -> Bool {
            guard nameBytes >= 0, nameBytes <= Int(UInt16.max),
                  payloadBytes <= UInt64(UInt32.max) else { return false }
            let local = localBytes + 30 + UInt64(nameBytes) + payloadBytes
            let central = centralBytes + 46 + UInt64(nameBytes)
            guard BearyBackupPackage.classicStoredZipArchiveBytes(
                localBytes: local, centralBytes: central) != nil else { return false }
            localBytes = local
            centralBytes = central
            return true
        }
    }

    private static func preflightStoredZip(_ files: [(name: String, source: ZipSource)]) -> Bool {
        guard classicStoredZipCanFitEntries(files.count) else { return false }
        var budget = ClassicStoredZipPreflight()
        for file in files {
            let size: UInt64
            switch file.source {
            case .data(let data):
                size = UInt64(data.count)
            case .verifiedMetadata(let metadata):
                guard file.name == metadata.record.path, metadata.record.bytes >= 0 else { return false }
                size = UInt64(metadata.record.bytes)
            case .file(let url):
                // Only stat the same path. The actual writer still opens O_NOFOLLOW,
                // checks the descriptor and performs both full fingerprint reads.
                var info = stat()
                guard Darwin.lstat(url.path, &info) == 0,
                      info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
                      info.st_size >= 0 else { return false }
                size = UInt64(info.st_size)
            }
            guard budget.include(nameBytes: file.name.utf8.count, payloadBytes: size) else { return false }
        }
        return true
    }

    /// Shared stored ZIP writer for backup and Markdown export. Only this
    /// attempt's sibling staging file is removed on failure. A prior output
    /// or link at the final name is never replaced.
    static func writeZip(files: [(name: String, source: ZipSource)], to zipURL: URL,
                         io: ZipIO = ZipIO()) -> Bool {
        guard preflightStoredZip(files) else { return false }
        var existing = stat()
        guard Darwin.lstat(zipURL.path, &existing) != 0, errno == ENOENT else { return false }
        let staging = zipURL.deletingLastPathComponent()
            .appendingPathComponent(".beary-zip-\(UUID().uuidString).tmp")
        let fd = Darwin.open(staging.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(S_IRUSR | S_IWUSR))
        guard fd >= 0 else { return false }
        let out = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var outputClosed = false
        defer {
            if !outputClosed { try? out.close() }
            try? FileManager.default.removeItem(at: staging)
        }
        var central: [(name: Data, crc: UInt32, size: UInt32, offset: UInt32)] = []
        let (dosTime, dosDate) = dosDateTime(Date())
        var offset: UInt64 = 0
        var outputHash = SHA256()
        func write(_ data: Data) -> Bool {
            let (next, overflow) = offset.addingReportingOverflow(UInt64(data.count))
            guard !overflow else { return false }
            do {
                try io.write(out, data)
                outputHash.update(data: data)
                offset = next
                return true
            } catch {
                return false
            }
        }
        for file in files {
            guard let nameData = file.name.data(using: .utf8),
                  nameData.count <= Int(UInt16.max), offset <= UInt64(UInt32.max) else { return false }
            let entryOffset = UInt32(offset)
            let crc: UInt32
            let size: UInt64
            let sourceFingerprint: ZipFingerprint?
            switch file.source {
            case .data(let data):
                crc = crc32(data)
                size = UInt64(data.count)
                sourceFingerprint = nil
            case .file(let fileURL):
                guard let measured = streamZipFile(fileURL, io: io) else { return false }
                crc = measured.crc
                size = measured.size
                sourceFingerprint = measured
            case .verifiedMetadata(let metadata):
                guard file.name == metadata.record.path,
                      let measured = metadata.stream(io: io) else { return false }
                crc = measured.crc
                size = measured.size
                sourceFingerprint = measured
            }
            guard size <= UInt64(UInt32.max) else { return false }
            var header = Data()
            header.append(contentsOf: [0x50, 0x4B, 0x03, 0x04])
            header.appendBackupZipUInt16(20)
            header.appendBackupZipUInt16(storedFlags)
            header.appendBackupZipUInt16(0)
            header.appendBackupZipUInt16(dosTime)
            header.appendBackupZipUInt16(dosDate)
            header.appendBackupZipUInt32(crc)
            header.appendBackupZipUInt32(UInt32(size))
            header.appendBackupZipUInt32(UInt32(size))
            header.appendBackupZipUInt16(UInt16(nameData.count))
            header.appendBackupZipUInt16(0)
            header.append(nameData)
            guard write(header) else { return false }
            switch file.source {
            case .data(let data):
                guard write(data) else { return false }
            case .file(let fileURL):
                guard let sourceFingerprint,
                      let copied = streamZipFile(fileURL, io: io, consume: write),
                      copied == sourceFingerprint else { return false }
            case .verifiedMetadata(let metadata):
                guard let sourceFingerprint,
                      let copied = metadata.stream(io: io, consume: write),
                      copied == sourceFingerprint else { return false }
            }
            central.append((name: nameData, crc: crc, size: UInt32(size), offset: entryOffset))
        }
        guard offset <= UInt64(UInt32.max) else { return false }
        let centralOffset = UInt32(offset)
        for entry in central {
            var record = Data()
            record.append(contentsOf: [0x50, 0x4B, 0x01, 0x02])
            record.appendBackupZipUInt16(20)
            record.appendBackupZipUInt16(20)
            record.appendBackupZipUInt16(storedFlags)
            record.appendBackupZipUInt16(0)
            record.appendBackupZipUInt16(dosTime)
            record.appendBackupZipUInt16(dosDate)
            record.appendBackupZipUInt32(entry.crc)
            record.appendBackupZipUInt32(entry.size)
            record.appendBackupZipUInt32(entry.size)
            record.appendBackupZipUInt16(UInt16(entry.name.count))
            record.appendBackupZipUInt16(0)
            record.appendBackupZipUInt16(0)
            record.appendBackupZipUInt16(0)
            record.appendBackupZipUInt16(0)
            record.appendBackupZipUInt32(0)
            record.appendBackupZipUInt32(entry.offset)
            record.append(entry.name)
            guard write(record) else { return false }
        }
        let centralSize = offset - UInt64(centralOffset)
        guard let archiveBytes = classicStoredZipArchiveBytes(
            localBytes: UInt64(centralOffset), centralBytes: centralSize) else { return false }
        var end = Data()
        end.append(contentsOf: [0x50, 0x4B, 0x05, 0x06])
        end.appendBackupZipUInt16(0)
        end.appendBackupZipUInt16(0)
        end.appendBackupZipUInt16(UInt16(central.count))
        end.appendBackupZipUInt16(UInt16(central.count))
        end.appendBackupZipUInt32(UInt32(centralSize))
        end.appendBackupZipUInt32(centralOffset)
        end.appendBackupZipUInt16(0)
        guard write(end), offset == archiveBytes else { return false }
        do {
            try io.syncOutput(out)
            try io.closeOutput(out)
            outputClosed = true
        } catch { return false }
        // Validate the actual staged bytes after the successful close. This
        // is streaming, so even a large video package isn't read into memory.
        let expectedDigest = Data(outputHash.finalize())
        guard let actual = streamZipFile(staging, io: io, maximumBytes: archiveBytes),
              actual.size == archiveBytes, actual.digest == expectedDigest else { return false }
        // A same-directory hard link publishes exclusively: unlike a replace,
        // it refuses an existing final file (including a symbolic link).
        return Darwin.link(staging.path, zipURL.path) == 0
    }

    private static let crcTable: [UInt32] = {
        (0..<256).map { i in
            var c = UInt32(i)
            for _ in 0..<8 {
                c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
            }
            return c
        }
    }()

    private static func crc32Update(_ crc: UInt32, bytes: UnsafeRawBufferPointer) -> UInt32 {
        var value = crc
        for byte in bytes {
            let index = Int((value ^ UInt32(byte)) & 0xFF)
            value = crcTable[index] ^ (value >> 8)
        }
        return value
    }

    private static func crc32(_ data: Data) -> UInt32 {
        let crc = data.withUnsafeBytes { crc32Update(0xFFFFFFFF, bytes: $0) }
        return crc ^ 0xFFFFFFFF
    }

    private static func streamZipFile(
        _ fileURL: URL, io: ZipIO, maximumBytes: UInt64 = UInt64(UInt32.max),
        consume: (Data) -> Bool = { _ in true }
    ) -> ZipFingerprint? {
        let fd = Darwin.open(fileURL.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        return streamZipInput(input, io: io, maximumBytes: maximumBytes, consume: consume)
    }

    private static func streamZipInput(
        _ input: FileHandle, io: ZipIO, maximumBytes: UInt64,
        rewind: Bool = false, consume: (Data) -> Bool
    ) -> ZipFingerprint? {
        let fd = input.fileDescriptor
        var closed = false
        defer { if !closed { try? input.close() } }
        var info = stat()
        guard Darwin.fstat(fd, &info) == 0,
              info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              info.st_size >= 0, UInt64(info.st_size) <= maximumBytes else { return nil }
        if rewind {
            do { try input.seek(toOffset: 0) } catch { return nil }
        }
        var crc: UInt32 = 0xFFFFFFFF
        var size: UInt64 = 0
        var digest = SHA256()
        do {
            var done = false
            while !done {
                try autoreleasepool {
                    guard let chunk = try io.read(input, 1024 * 1024),
                          !chunk.isEmpty else {
                        done = true
                        return
                    }
                    let (next, overflow) = size.addingReportingOverflow(UInt64(chunk.count))
                    guard !overflow, next <= maximumBytes, consume(chunk)
                    else { throw CocoaError(.fileWriteUnknown) }
                    crc = chunk.withUnsafeBytes { crc32Update(crc, bytes: $0) }
                    digest.update(data: chunk)
                    size = next
                }
            }
            // An empty callback is EOF only if the descriptor confirms all
            // bytes were read; a short source or staged read is not success.
            var endInfo = stat()
            guard Darwin.fstat(fd, &endInfo) == 0, endInfo.st_size == info.st_size,
                  size == UInt64(info.st_size) else { return nil }
            try io.closeInput(input)
            closed = true
        } catch { return nil }
        return ZipFingerprint(crc: crc ^ 0xFFFFFFFF, size: size, digest: Data(digest.finalize()))
    }

    private static func dosDateTime(_ date: Date) -> (time: UInt16, date: UInt16) {
        let components = Calendar(identifier: .gregorian).dateComponents(
            [.year, .month, .day, .hour, .minute, .second], from: date)
        let year = max(1980, components.year ?? 1980)
        let dosDate = UInt16(((year - 1980) << 9) | ((components.month ?? 1) << 5) | (components.day ?? 1))
        let dosTime = UInt16(((components.hour ?? 0) << 11) | ((components.minute ?? 0) << 5) | ((components.second ?? 0) / 2))
        return (dosTime, dosDate)
    }
}

private extension Data {
    mutating func appendBackupZipUInt16(_ value: UInt16) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
    }

    mutating func appendBackupZipUInt32(_ value: UInt32) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
        append(UInt8((value >> 16) & 0xFF))
        append(UInt8((value >> 24) & 0xFF))
    }
}

// Counts 容缺解码：旧包清单缺后来新增的计数字段（如 attachments）
// 时按 0 解，不整包拒绝；合成 Decodable 不用默认值，缺键即抛，
// 故手写。放 extension 保住 memberwise 构造器。
extension BearyBackupPackage.Counts {
    private enum CodingKeys: String, CodingKey {
        case diaries, mediaFiles, comments, snapshots, books, bookmarks
        case drafts, trash, templates, settings, attachments, songs
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        diaries = try container.decodeIfPresent(Int.self, forKey: .diaries) ?? 0
        mediaFiles = try container.decodeIfPresent(Int.self, forKey: .mediaFiles) ?? 0
        comments = try container.decodeIfPresent(Int.self, forKey: .comments) ?? 0
        snapshots = try container.decodeIfPresent(Int.self, forKey: .snapshots) ?? 0
        books = try container.decodeIfPresent(Int.self, forKey: .books) ?? 0
        bookmarks = try container.decodeIfPresent(Int.self, forKey: .bookmarks) ?? 0
        drafts = try container.decodeIfPresent(Int.self, forKey: .drafts) ?? 0
        trash = try container.decodeIfPresent(Int.self, forKey: .trash) ?? 0
        templates = try container.decodeIfPresent(Int.self, forKey: .templates) ?? 0
        settings = try container.decodeIfPresent(Int.self, forKey: .settings) ?? 0
        attachments = try container.decodeIfPresent(Int.self, forKey: .attachments) ?? 0
        songs = try container.decodeIfPresent(Int.self, forKey: .songs) ?? 0
    }
}
