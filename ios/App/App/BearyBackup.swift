import Foundation

// 真备份包（D25，可恢复闭环核心）：媒体原样字节＋全部集合
// （评论／快照／日记本／收藏）＋草稿／回收站／模板／设置／
// 留话（含撤回墓碑）／头像＋
// 校验清单，打成一个 .zip 分享；导入侧认清单先逐文件校验
// SHA-256，校验不过整包拒绝，校验过按原 id 合并恢复。
// 口径守定版：不含暗格（篇、回收站条目、其集合记录一律不进
// 包）；上锁篇明文进包，调用方导出前必须先过 Face ID（与
// JSON 导出同一道门）。可选密码不在本支：清单 encryption
// 字段预留，另支落地，旧版读到非 none 直接拒绝。
// JSON／Markdown 自此是分享格式，不承担恢复职责，入口与
// 文件内都明示不含什么。

enum BearyBackup {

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
    }

    struct VoiceRef: Codable, Equatable {
        var entryId: String
        var fileExtension: String
        var path: String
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
    }

    /// data.json 全文。Entry／TrashItem 走 snake_case 口径
    /// （BearyJSON），其余集合与各自落盘口径往返一致。
    struct Payload: Codable {
        var diaries: [Entry] = []
        var collections: BearyExportCollections.Payload = .init()
        var drafts: [BearyDraft] = []
        var trash: [TrashItem] = []
        var templates: [BearyDiaryTemplate] = []
        var settings: [SettingEntry] = []
        var media: [MediaRef] = []
        var attachments: [AttachmentRef] = []
        var voice: [VoiceRef] = []
        var draftFiles: [DraftFileRef] = []
        var attachmentTombstones: [AttachmentTombstone] = []
        /// 留话同步记录全集（含撤回墓碑台账）：走同步记录形而非
        /// PastSelfMessage 原样——后者显式 snake_case CodingKeys
        /// 与本包 convert 编解码器不兼容；同步记录已剥本地标志、
        /// 撤回正文剥空，恢复走同一 LWW／墓碑合并。可选字段：
        /// 旧包无此键解为 nil（合成 Decodable 不用默认值，非可选
        /// 新字段会让旧包整包解码失败）。
        var pastSelf: [BearyPastSelfSyncRecord]? = nil
        /// 头像记录（hash＋LWW 时间戳）：字节随 media 段按 hash
        /// 进包，恢复按 LWW 合并，不盖更新的头像。可选同上。
        var avatar: BearyAvatarSyncRecord? = nil
        /// 转录 sidecar 引用：可选字段，旧包无此键解为 nil
        /// （恢复走镜像播种，主文本不丢）；旧版读新包忽略
        /// 未知键，格式版本不升。
        var transcriptSidecars: [TranscriptSidecarRef]? = nil
    }

    struct ExportReport {
        var zipURL: URL
        var counts: BearyBackupPackage.Counts
        /// 取不到字节的媒体／附件／草稿文件数。调用方分享前
        /// 必须明说并确认，不静默丢。
        var missingMedia: Int
    }

    enum ExportError: Error {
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
    }

    struct RestoreReport {
        var diaries: Int = 0
        var diariesSkippedNewer: Int = 0
        var collections: Int = 0
        var drafts: Int = 0
        var trash: Int = 0
        var pastSelf: Int = 0
        var templates: Int = 0
        var settings: Int = 0
        var mediaFiles: Int = 0
        var attachments: Int = 0
        /// 包内记的缺失＋恢复时落盘失败的媒体数，明说不静默。
        var missingMedia: Int = 0
        var failed: Int = 0
        /// 恢复中途账号已切、后续段未再写入（已写入部分是幂等
        /// 合并、计数如实，界面须明说已取消不冒充完整恢复）。
        var cancelled: Bool = false
    }

    // MARK: - 导出

    /// 收集并打包。调用方须已过 Face ID（包含上锁篇明文）。
    /// 完成时在主线程回调。媒体先找本机字节，找不到的旧
    /// 服务端 key 尝试下载原图／原视频，仍取不到计入
    /// missingMedia 并写进清单，不静默当完整。
    static func exportAll(
        accountId: Int,
        completion: @escaping (Result<ExportReport, Error>) -> Void
    ) {
        DispatchQueue.global(qos: .userInitiated).async {
            Builder(accountId: accountId).run { result in
                DispatchQueue.main.async { completion(result) }
            }
        }
    }

    private final class Builder {
        let accountId: Int
        let stagingDir: URL
        let ioQueue = DispatchQueue(label: "beary.backup.io")
        var payload = Payload()
        var missingMedia = 0
        /// 包内文件：相对路径 → 源文件（媒体／附件／语音／草稿文件）。
        var stagedFiles: [(name: String, source: URL)] = []
        var counter = 0

        init(accountId: Int) {
            self.accountId = accountId
            stagingDir = FileManager.default.temporaryDirectory.appendingPathComponent(
                "beary-backup-" + UUID().uuidString, isDirectory: true)
        }

        func run(completion: @escaping (Result<ExportReport, Error>) -> Void) {
            do {
                try FileManager.default.createDirectory(
                    at: stagingDir, withIntermediateDirectories: true)
            } catch {
                completion(.failure(ExportError.buildFailed))
                return
            }
            collectRecords()
            guard !payload.diaries.isEmpty || !payload.drafts.isEmpty
                    || !payload.trash.isEmpty || !payload.templates.isEmpty
                    || !(payload.pastSelf ?? []).isEmpty
                    || !payload.collections.isEmpty else {
                cleanup()
                completion(.failure(ExportError.empty))
                return
            }
            // 本机已暂存文件必进 zip（STORED 原样字节）：可用空间
            // 连这部分都不够时下载旧图也是白下，开工前先拦。
            let stagedBytes = stagedFiles.reduce(Int64(0)) {
                $0 + (FileManager.default.fileSize(at: $1.source) ?? 0)
            }
            guard hasDiskSpace(forBytes: stagedBytes) else {
                cleanup()
                completion(.failure(ExportError.diskFull))
                return
            }
            fetchMissingMedia { [weak self] in
                guard let self = self else {
                    completion(.failure(ExportError.buildFailed))
                    return
                }
                self.ioQueue.async {
                    completion(self.finish())
                }
            }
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
            try? FileManager.default.removeItem(at: stagingDir)
            for staged in stagedFiles
            where staged.source.lastPathComponent.hasPrefix("backup-video-") {
                try? FileManager.default.removeItem(at: staged.source)
            }
        }

        private func nextPath(prefix: String) -> String {
            counter += 1
            return prefix + "/" + String(format: "%04d", counter)
        }

        /// 同步收集全部记录与本机文件引用（后台队列）。
        private func collectRecords() {
            let allEntries = BearyDiaryBookStore.localEntries(accountId: accountId)
            let vaultIds = Set(allEntries.filter { $0.isArchived }.compactMap { $0.id })
            // 示例日记不进包不计数（与集合侧排示例同口径）。
            let entries = allEntries.filter { !$0.isArchived && !$0.isSample }
            payload.diaries = entries

            let trash = (BearyTrashSyncStore.loadAll(accountId: accountId) ?? [])
                .filter {
                    !$0.isVaulted && !vaultIds.contains($0.id)
                        && !$0.isSample && $0.entrySnapshot?.isSample != true
                        && $0.entrySnapshot?.isArchived != true
                }
            payload.trash = trash

            // 集合全量收集后滤掉暗格篇的记录；日记本全量
            // （含空本与封面字节），指派只留非暗格篇的。
            var collections = BearyExportCollections.collect(accountId: accountId)
            let excludedIds = vaultIds.union(Entry.sampleEntryIds)
            collections.comments.removeAll { excludedIds.contains($0.entryId) }
            collections.snapshots.removeAll { excludedIds.contains($0.entryId) }
            collections.bookAssignments.removeAll { excludedIds.contains($0.entryId) }
            collections.bookmarks.removeAll { excludedIds.contains($0.entryId) }
            // 评论图字节只留仍在包内的评论引用的，暗格评论的
            // 图不随 base64 泄漏。
            let liveCommentHashes = Set(
                collections.comments.filter { !$0.deleted }.compactMap { $0.imageHash })
            collections.commentImageData = collections.commentImageData
                .filter { liveCommentHashes.contains($0.key) }
            collections.entryFiles = []
            payload.collections = collections

            payload.drafts = BearyDraftStore.loadAll(forAccount: accountId)
            payload.templates = BearyDiaryTemplateStore.loadTemplates(accountId: accountId)
                .filter { !$0.id.hasPrefix("preset-") }
            payload.attachmentTombstones = BearyDiaryAttachmentStore
                .attachmentTombstones()
                .filter { !vaultIds.contains($0.entryId) }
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
            collectPastSelf(vaultIds: vaultIds)
            let avatar = BearyProfileAssetsStore.set(accountId: accountId).avatar
            payload.avatar = avatar.isEmpty ? nil : avatar
            payload.settings = BearySettingsSync.backupSnapshot()
                .map { SettingEntry(key: $0.key, value: $0.value) }

            collectMediaKeys(entries: entries, trash: trash)
            collectAttachments(entries: entries, trash: trash)
            collectVoice(entries: entries, trash: trash)
            collectDraftFiles()
            collectTranscriptSidecars(entries: entries, trash: trash)
        }

        /// 留话全集进包：活行＋墓碑台账（行已被裁剪的墓碑仍带，
        /// 恢复不复活已撤回正文）。只留本机原篇的留话照常进包
        /// （只留本机篇本身进备份，与同步出集排除口径不同）；
        /// 暗格／示例原篇的留话随原篇一并排除。存储损坏时整段
        /// 缺失计入 missingMedia 明说不完整，不拿空集冒充。
        private func collectPastSelf(vaultIds: Set<String>) {
            let store = PastSelfStore(userId: accountId)
            guard !store.isStoreCorrupt else {
                missingMedia += 1
                payload.pastSelf = []
                return
            }
            func exportable(_ message: PastSelfMessage) -> Bool {
                !vaultIds.contains(message.originEntryId)
                    && !Entry.sampleEntryIds.contains(message.originEntryId)
            }
            var records: [BearyPastSelfSyncRecord] = []
            var seen = Set<String>()
            for message in store.loadAll() where exportable(message) {
                guard let record = BearyPastSelfSync.record(for: message) else { continue }
                records.append(record)
                seen.insert(message.id)
            }
            for tombstone in store.tombstoneMessages()
            where exportable(tombstone) && !seen.contains(tombstone.id) {
                guard let record = BearyPastSelfSync.record(for: tombstone) else { continue }
                records.append(record)
            }
            payload.pastSelf = records.sorted { $0.messageId < $1.messageId }
        }

        private func mediaKeys(entries: [Entry], trash: [TrashItem]) -> [String] {
            var keys: [String] = []
            var seen = Set<String>()
            func add(_ key: String?) {
                guard let key = key, !key.isEmpty, seen.insert(key).inserted else { return }
                keys.append(key)
            }
            func addEntry(_ entry: Entry) {
                for key in entry.images ?? [] { add(key) }
                for (still, live) in entry.liveVideos ?? [:] {
                    add(still); add(live); videoKeys.insert(live)
                }
                add(entry.videoKey)
                if let videoKey = entry.videoKey { videoKeys.insert(videoKey) }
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
                for key in draft.quoteImages { add(key) }
            }
            add(payload.avatar?.hash)
            return keys
        }

        private var pendingDownloads: [(key: String, url: URL, isVideo: Bool)] = []
        private var videoKeys = Set<String>()

        private func collectMediaKeys(entries: [Entry], trash: [TrashItem]) {
            for key in mediaKeys(entries: entries, trash: trash) {
                if let local = BearyCloudKitSync.localMediaFileURL(forKey: key),
                   FileManager.default.fileExists(atPath: local.path) {
                    let path = nextPath(prefix: "media")
                    payload.media.append(MediaRef(key: key, path: path))
                    stagedFiles.append((name: path, source: local))
                } else if let url = BearyImageURLs.imageURL(key: key, thumb: false) {
                    pendingDownloads.append((key: key, url: url, isVideo: videoKeys.contains(key)))
                } else {
                    missingMedia += 1
                }
            }
        }

        /// 本机没有的旧 key 尝试取原字节：图片走图片加载器，
        /// 视频走 https 下载暂存。取不到计缺失，不拦整包。
        private func fetchMissingMedia(completion: @escaping () -> Void) {
            guard !pendingDownloads.isEmpty else {
                completion()
                return
            }
            let group = DispatchGroup()
            // 并发上限（专家07 M-07-01）：图片 Data 驻内存、视频每路
            // 一个下载会话，全量发起会在大库导出时冲峰值；与 Markdown
            // 导出同款 4 路信号量。wait 在 exportAll 的后台线程（非
            // ioQueue、非主线程），signal 在 ioQueue 收尾恰好一次
            // （成功/失败同走下面两个回调的 ioQueue 块）。
            let mediaSlots = DispatchSemaphore(value: 4)
            for job in pendingDownloads {
                mediaSlots.wait()
                group.enter()
                if job.isVideo {
                    Self.downloadVideo(url: job.url) { [weak self] fileURL in
                        guard let self = self else {
                            mediaSlots.signal()
                            group.leave()
                            return
                        }
                        self.ioQueue.async {
                            if let fileURL = fileURL {
                                let path = self.nextPath(prefix: "media")
                                self.payload.media.append(MediaRef(key: job.key, path: path))
                                self.stagedFiles.append((name: path, source: fileURL))
                            } else {
                                self.missingMedia += 1
                            }
                            mediaSlots.signal()
                            group.leave()
                        }
                    }
                    continue
                }
                BearyImageLoader.shared.loadImageData(url: job.url) { [weak self] result in
                    guard let self = self else {
                        mediaSlots.signal()
                        group.leave()
                        return
                    }
                    self.ioQueue.async {
                        if case .success(let data) = result, !data.isEmpty {
                            let path = self.nextPath(prefix: "media")
                            let dest = self.stagingDir.appendingPathComponent(
                                path.replacingOccurrences(of: "/", with: "-"))
                            if (try? data.write(to: dest, options: .atomic)) != nil {
                                self.payload.media.append(MediaRef(key: job.key, path: path))
                                self.stagedFiles.append((name: path, source: dest))
                                mediaSlots.signal()
                                group.leave()
                                return
                            }
                        }
                        self.missingMedia += 1
                        mediaSlots.signal()
                        group.leave()
                    }
                }
            }
            group.notify(queue: ioQueue) { completion() }
        }

        /// 旧服务端视频原字节下载暂存（验 https＋2xx＋视频
        /// MIME，错误页不冒充视频入包；与 Markdown 导出同口径）。
        private static func downloadVideo(url: URL, completion: @escaping (URL?) -> Void) {
            // 与 Markdown 导出同款下载器（R3-14 M2）：https／2xx／
            // 视频 MIME 校验＋资源超时＋按剩余空间动态预算。
            BearyExportVideoDownloader.download(
                url: url, toDirectory: FileManager.default.temporaryDirectory,
                filePrefix: "backup-video-", completion: completion)
        }

        /// 附件字节：活篇＋回收站篇（恢复回收站后附件还在，
        /// 取不到计 missingMedia 明说，与活篇同口径）。
        private func collectAttachments(entries: [Entry], trash: [TrashItem]) {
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
            for entryId in entryIds {
                for item in BearyDiaryAttachmentStore.entryAttachments(
                    entryId: entryId, accountId: accountId) {
                    guard let source = BearyDiaryAttachmentStore.entryFileURL(
                        for: item, entryId: entryId, accountId: accountId),
                        FileManager.default.fileExists(atPath: source.path) else {
                        missingMedia += 1
                        continue
                    }
                    let path = nextPath(prefix: "attachments")
                    payload.attachments.append(
                        AttachmentRef(entryId: entryId, item: item, path: path))
                    stagedFiles.append((name: path, source: source))
                }
            }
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
                        missingMedia += 1
                    }
                    continue
                }
                let path = nextPath(prefix: "voice")
                payload.voice.append(VoiceRef(
                    entryId: entryId,
                    fileExtension: source.pathExtension.lowercased(),
                    path: path))
                stagedFiles.append((name: path, source: source))
            }
        }

        private func collectDraftFiles() {
            var seen = Set<String>()
            func add(kind: String, name: String?, source: URL?) {
                guard let name = name, !name.isEmpty,
                      seen.insert(kind + "/" + name).inserted else { return }
                guard let source = source,
                      FileManager.default.fileExists(atPath: source.path) else {
                    missingMedia += 1
                    return
                }
                let path = nextPath(prefix: "draft-files")
                payload.draftFiles.append(DraftFileRef(kind: kind, name: name, path: path))
                stagedFiles.append((name: path, source: source))
            }
            for draft in payload.drafts {
                for image in draft.images {
                    add(kind: "draft-image", name: image.localFile,
                        source: image.localFile.flatMap {
                            BearyDraftImageStore.fileURL(for: $0, accountId: accountId)
                        })
                    add(kind: "draft-image", name: image.liveVideoFile,
                        source: image.liveVideoFile.flatMap {
                            BearyDraftImageStore.fileURL(for: $0, accountId: accountId)
                        })
                    add(kind: "draft-image", name: image.originalFile,
                        source: image.originalFile.flatMap {
                            BearyDraftImageStore.fileURL(for: $0, accountId: accountId)
                        })
                }
                add(kind: "draft-image", name: draft.video?.localFile,
                    source: draft.video?.localFile.flatMap {
                        BearyDraftImageStore.fileURL(for: $0, accountId: accountId)
                    })
                add(kind: "draft-image", name: draft.video?.posterFile,
                    source: draft.video?.posterFile.flatMap {
                        BearyDraftImageStore.fileURL(for: $0, accountId: accountId)
                    })
                for item in draft.attachments ?? [] {
                    add(kind: "draft-attachment", name: item.storedName,
                        source: BearyDiaryAttachmentStore.draftFileURL(
                            for: item, accountId: accountId))
                }
                if let voice = draft.voice {
                    add(kind: "draft-voice",
                        name: voice.voiceId + "." + voice.fileExtension,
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
            var keys: [String] = []
            var seen = Set<String>()
            func add(_ key: String?) {
                guard let key = key, !key.isEmpty,
                      seen.insert(key).inserted else { return }
                keys.append(key)
            }
            for entry in entries { add(entry.id) }
            for item in trash { add(item.id) }
            for draft in payload.drafts { add(draft.voice?.voiceId) }
            var refs: [TranscriptSidecarRef] = []
            for key in keys {
                guard let source = BearyTranscriptStore.existingSidecarURL(
                        forKey: key, accountId: accountId) else { continue }
                let path = nextPath(prefix: "transcript")
                refs.append(TranscriptSidecarRef(key: key, path: path))
                stagedFiles.append((name: path, source: source))
            }
            payload.transcriptSidecars = refs.isEmpty ? nil : refs
        }

        private func finish() -> Result<ExportReport, Error> {
            // 媒体引用按 key 排序，包内容稳定可比对。
            payload.media.sort { $0.key < $1.key }
            let encoder = JSONEncoder()
            encoder.keyEncodingStrategy = .convertToSnakeCase
            encoder.outputFormatting = [.sortedKeys]
            guard let dataJSON = try? encoder.encode(payload) else {
                cleanup()
                return .failure(ExportError.buildFailed)
            }
            var records: [BearyBackupPackage.FileRecord] = [
                BearyBackupPackage.FileRecord(
                    path: BearyBackupPackage.dataFileName,
                    bytes: Int64(dataJSON.count),
                    sha256: BearyBackupPackage.sha256(data: dataJSON)),
            ]
            for staged in stagedFiles {
                guard let measured = BearyBackupPackage.sha256(fileURL: staged.source) else {
                    cleanup()
                    return .failure(ExportError.buildFailed)
                }
                records.append(BearyBackupPackage.FileRecord(
                    path: staged.name, bytes: measured.bytes, sha256: measured.hex))
            }
            records.sort { $0.path < $1.path }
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
                pastSelf: (payload.pastSelf ?? []).filter { $0.deleted == 0 }.count,
                settings: payload.settings.count,
                attachments: payload.attachments.count)
            let manifest = BearyBackupPackage.Manifest(
                format: BearyBackupPackage.formatName,
                formatVersion: BearyBackupPackage.formatVersion,
                exportedAt: ISO8601DateFormatter().string(from: Date()),
                encryption: "none",
                excludes: ["vault"],
                missingMedia: missingMedia,
                counts: counts,
                files: records)
            guard let manifestJSON = BearyBackupPackage.encodeManifest(manifest) else {
                cleanup()
                return .failure(ExportError.buildFailed)
            }
            var zipFiles: [(name: String, source: BearyBackupPackage.ZipSource)] = [
                (name: BearyBackupPackage.manifestFileName, source: .data(manifestJSON)),
                (name: BearyBackupPackage.dataFileName, source: .data(dataJSON)),
            ]
            for staged in stagedFiles {
                zipFiles.append((name: staged.name, source: .file(staged.source)))
            }
            // 写 zip 前按实测总字节复检（含下载暂存与 data/manifest；
            // 每条目留 512 字节头与中央目录开销）。
            let requiredBytes = records.reduce(Int64(0)) { $0 + $1.bytes }
                + Int64(manifestJSON.count)
                + Int64(zipFiles.count) * 512
            guard hasDiskSpace(forBytes: requiredBytes) else {
                cleanup()
                return .failure(ExportError.diskFull)
            }
            let zipURL = Self.zipFileURL()
            guard BearyBackupPackage.writeZip(files: zipFiles, to: zipURL) else {
                try? FileManager.default.removeItem(at: zipURL)
                cleanup()
                // 写到一半失败：复检空间，确是写爆了按 diskFull 报，
                // 其余（源文件消失／超 zip 边界）仍通用失败。
                return .failure(hasDiskSpace(forBytes: requiredBytes)
                    ? ExportError.buildFailed : ExportError.diskFull)
            }
            cleanup()
            return .success(ExportReport(
                zipURL: zipURL, counts: counts, missingMedia: missingMedia))
        }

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
        guard let payload = try? decoder.decode(Payload.self, from: dataJSON) else {
            return .failure(.manifestUnreadable)
        }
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
        shouldContinue: @escaping () -> Bool = { true },
        completion: @escaping (RestoreReport) -> Void
    ) {
        DispatchQueue.global(qos: .userInitiated).async {
            var (report, pendingSettings) = restoreSync(
                package, accountId: accountId, shouldContinue: shouldContinue)
            DispatchQueue.main.async {
                // 设置副作用（主题／语言／提醒重排）须主线程应用：
                // R2 P1-15 根除后台 semaphore.wait 等主线程，改在
                // completion 前的主线程块里应用；apply 前再查账号，
                // 排队期间切号不把旧包设置写进新账号。
                if !pendingSettings.isEmpty {
                    if shouldContinue() {
                        report.settings = BearySettingsSync.applyBackupSnapshot(
                            pendingSettings)
                    } else {
                        report.cancelled = true
                    }
                    pendingSettings = []
                }
                if !report.cancelled {
                    BearyEntrySync.shared.kickIfNeeded(userId: accountId, force: true)
                }
                completion(report)
            }
        }
    }

    /// 返回报告与待主线程应用的设置快照（空 = 无设置或已取消）。
    private static func restoreSync(
        _ package: RestorePackage,
        accountId: Int,
        shouldContinue: () -> Bool
    ) -> (RestoreReport, [(key: String, value: String)]) {
        var report = RestoreReport()
        report.missingMedia = package.manifest.missingMedia
        let payload = package.payload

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
                at: source, totalBytes: size, progress: nil, isCancelled: { false }),
                BearyCloudKitSync.ensurePersistentMedia(forKey: hash) {
                keyMap[ref.key] = hash
                report.mediaFiles += 1
            } else {
                report.missingMedia += 1
            }
        }
        func remap(_ key: String?) -> String? {
            guard let key = key else { return nil }
            return keyMap[key] ?? key
        }
        func remapEntry(_ entry: Entry) -> Entry {
            var copy = entry
            copy.images = entry.images?.compactMap { ($0.nonBlank).map { keyMap[$0] ?? $0 }?.nonBlank }
            copy.tags = entry.tags?.normalizedTags
            if !BearyText.isValidWeatherKey(copy.weather) { copy.weather = nil }
            copy.temperatureC = BearyText.validatedTemperatureC(copy.temperatureC)
            if let live = entry.liveVideos {
                var mapped: [String: String] = [:]
                for (still, liveKey) in live {
                    mapped[keyMap[still] ?? still] = keyMap[liveKey] ?? liveKey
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
                for (key, value) in dims { mapped[keyMap[key] ?? key] = value }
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
        var restoredEntryIds = Set<String>()
        for var entry in payload.diaries {
            guard shouldContinue() else { report.cancelled = true; return (report, []) }
            // N112：createdAt 缺失/<=0 补恢复时刻保内容，不显 1970 分组。
            if (entry.createdAt ?? 0) <= 0 { entry.createdAt = Date.nowMs }
            if (entry.updatedAt ?? 0) <= 0 { entry.updatedAt = entry.createdAt }
            // 旧包夹带的示例篇跳过不恢复（不算失败）。
            if entry.isSample { continue }
            guard !entry.isArchived, let id = entry.id, !id.isEmpty else {
                report.failed += 1
                continue
            }
            if let local = existingById[id],
               (local.updatedAt ?? 0) > (entry.updatedAt ?? 0) {
                report.diariesSkippedNewer += 1
                continue
            }
            let mapped = remapEntry(entry)
            let saved = BearyEntrySync.shared.runDiaryDiskWriteSync(
                accountId: accountId) {
                BearyEntrySyncStore.upsertEntry(
                    accountId: accountId, entry: mapped, removeFromOtherDays: true)
            }
            if saved {
                report.diaries += 1
                restoredEntryIds.insert(id)
                existingById[id] = mapped
            } else {
                report.failed += 1
            }
        }

        // R2 P1-16：段前查账号，切号后后续段不再写入。
        guard shouldContinue() else { report.cancelled = true; return (report, []) }

        // 附件字节＋meta 并集（同 id 以包内为准，本地独有保留）。
        // 回收站篇的附件同样落盘（按 entryId 挂，恢复回收站时
        // 附件随篇回来）；旧包无回收站附件段时此集为空集多余项。
        let trashEntryIds = Set(payload.trash
            .filter { !$0.isVaulted && !$0.isSample }
            .map { $0.id })
        var attachmentsByEntry: [String: [BearyDiaryAttachment]] = [:]
        for ref in payload.attachments where restoredEntryIds.contains(ref.entryId)
            || existingById[ref.entryId] != nil
            || trashEntryIds.contains(ref.entryId) {
            guard let source = package.filesOnDisk[ref.path],
                  let dir = BearyDiaryAttachmentStore.entryDirectory(
                    entryId: ref.entryId, accountId: accountId),
                  let dest = BearyDiaryAttachmentStore.entryFileURL(
                    for: ref.item, entryId: ref.entryId, accountId: accountId)
            else {
                report.missingMedia += 1
                continue
            }
            do {
                try FileManager.default.createDirectory(
                    at: dir, withIntermediateDirectories: true)
                if FileManager.default.fileExists(atPath: dest.path) {
                    try FileManager.default.removeItem(at: dest)
                }
                try FileManager.default.copyItem(at: source, to: dest)
                // N120：size 按拷贝后实测重写，不信任包内值。
                var item = ref.item
                if let measured = (try? FileManager.default.attributesOfItem(atPath: dest.path))?[.size] as? NSNumber {
                    item.size = measured.intValue
                }
                attachmentsByEntry[ref.entryId, default: []].append(item)
                report.attachments += 1
            } catch {
                report.missingMedia += 1
            }
        }
        for (entryId, items) in attachmentsByEntry {
            let local = BearyDiaryAttachmentStore.entryAttachments(
                entryId: entryId, accountId: accountId)
            var merged = local
            for item in items {
                if let index = merged.firstIndex(where: { $0.id == item.id }) {
                    merged[index] = item
                } else {
                    merged.append(item)
                }
            }
            BearyDiaryAttachmentStore.saveEntryAttachments(
                merged, entryId: entryId, accountId: accountId)
        }

        // 附件墓碑：包内已删附件的墓碑带回，同步不复活；
        // 本次恢复出的活附件同 id 不记墓碑。
        let restoredAttachmentIds = Set(
            attachmentsByEntry.values.flatMap { $0.map { $0.id } })
        for tombstone in payload.attachmentTombstones
        where !restoredAttachmentIds.contains(tombstone.item.id) {
            BearyDiaryAttachmentStore.recordAttachmentTombstone(
                tombstone.item, entryId: tombstone.entryId)
        }

        // 语音文件：给本次恢复的篇与回收站篇落，不盖本机更新
        // 篇的录音（回收站篇本机无活篇，不存在覆盖问题）。
        var restoredVoiceIds = Set<String>()
        for ref in payload.voice where restoredEntryIds.contains(ref.entryId)
            || trashEntryIds.contains(ref.entryId) {
            guard BearyVoiceStore.supportedExtensions.contains(ref.fileExtension),
                  let source = package.filesOnDisk[ref.path],
                  let dir = BearyVoiceStore.directory(forAccount: accountId)
            else {
                report.missingMedia += 1
                continue
            }
            let dest = dir.appendingPathComponent(
                BearyVoiceStore.sanitizedId(ref.entryId) + "." + ref.fileExtension)
            do {
                if FileManager.default.fileExists(atPath: dest.path) {
                    try FileManager.default.removeItem(at: dest)
                }
                try FileManager.default.copyItem(at: source, to: dest)
                restoredVoiceIds.insert(ref.entryId)
            } catch {
                report.missingMedia += 1
            }
        }
        // 旧包回收站语音无 VoiceRef 段：包内 media 段若带了
        // voiceKey 字节，按扩展名补落语音文件，旧包也能恢复。
        let voiceFallbackOwners: [(entryId: String, voiceKey: String?, ext: String?)] =
            payload.diaries.filter { restoredEntryIds.contains($0.id ?? "") }
                .map { ($0.id ?? "", $0.voiceKey, $0.voiceFileExtension) }
            + payload.trash.filter { trashEntryIds.contains($0.id) }
                .map { ($0.id, $0.entrySnapshot?.voiceKey,
                        $0.entrySnapshot?.voiceFileExtension) }
        for owner in voiceFallbackOwners
        where !restoredVoiceIds.contains(owner.entryId) {
            guard let voiceKey = owner.voiceKey, !voiceKey.isEmpty,
                  let ref = payload.media.first(where: { $0.key == voiceKey }),
                  let source = package.filesOnDisk[ref.path],
                  let dir = BearyVoiceStore.directory(forAccount: accountId)
            else { continue }
            let ext = (owner.ext ?? "m4a").lowercased()
            guard BearyVoiceStore.supportedExtensions.contains(ext) else { continue }
            let dest = dir.appendingPathComponent(
                BearyVoiceStore.sanitizedId(owner.entryId) + "." + ext)
            if FileManager.default.fileExists(atPath: dest.path) { continue }
            try? FileManager.default.copyItem(at: source, to: dest)
        }

        // R2 P1-16：段前查账号，切号后后续段不再写入。
        guard shouldContinue() else { report.cancelled = true; return (report, []) }

        // 草稿：按 draftId 以 updatedAt 新者为准；文件只随
        // 胜出的草稿落，本地更新的草稿文件不动。
        let localDrafts = BearyDraftStore.loadAll(forAccount: accountId)
        var draftsById: [String: BearyDraft] = [:]
        for draft in localDrafts { draftsById[draft.draftId] = draft }
        var winningDraftIds = Set<String>()
        var draftsSaved = false
        for var draft in payload.drafts {
            // N112/N122：updatedAt 非有限/<=0/巨额补恢复时刻，开草稿箱不崩不显 1970。
            if !draft.updatedAt.isFinite || draft.updatedAt <= 0 || draft.updatedAt > 4_102_444_800 {
                draft.updatedAt = Date().timeIntervalSince1970
            }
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
            if let local = draftsById[draft.draftId],
               local.updatedAt >= draft.updatedAt { continue }
            for index in draft.images.indices {
                draft.images[index].serverKey = remap(draft.images[index].serverKey)
                draft.images[index].liveVideoKey = remap(draft.images[index].liveVideoKey)
            }
            if var video = draft.video {
                video.serverKey = remap(video.serverKey)
                video.posterKey = remap(video.posterKey)
                draft.video = video
            }
            draft.quoteImages = draft.quoteImages.compactMap {
                ($0.nonBlank).map { keyMap[$0] ?? $0 }?.nonBlank
            }
            draftsById[draft.draftId] = draft
            winningDraftIds.insert(draft.draftId)
            report.drafts += 1
        }
        if !winningDraftIds.isEmpty {
            restoreDraftFiles(
                package, payload: payload,
                winningDraftIds: winningDraftIds,
                draftsById: draftsById, accountId: accountId,
                report: &report)
            if BearyDraftStore.saveAll(
                Array(draftsById.values), forAccount: accountId) {
                draftsSaved = true
            } else {
                report.failed += 1
            }
        }

        // R2 P1-16：段前查账号，切号后后续段不再写入。
        guard shouldContinue() else { report.cancelled = true; return (report, []) }

        // 回收站：并集，deletedAt 新者为准；彻底删除墓碑由
        // saveAll 拦回桶，暗格条目不恢复。
        let localTrash = BearyTrashSyncStore.loadAll(accountId: accountId) ?? []
        var trashById: [String: TrashItem] = [:]
        var restoredTrashIds = Set<String>()
        for item in localTrash { trashById[item.id] = item }
        for var item in payload.trash where !item.isVaulted && !item.isSample {
            item.imageKeys = item.imageKeys?.compactMap { ($0.nonBlank).map { keyMap[$0] ?? $0 }?.nonBlank }
            if let days = item.daysLeft { item.daysLeft = max(0, days) }
            if (item.createdAt ?? 1) <= 0 { item.createdAt = nil }
            if (item.deletedAt ?? 1) <= 0 { item.deletedAt = nil }
            if let snapshot = item.entrySnapshot {
                item.entrySnapshot = snapshot.isArchived ? nil : remapEntry(snapshot)
            }
            if let local = trashById[item.id],
               (local.deletedAt ?? 0) >= (item.deletedAt ?? 0) { continue }
            trashById[item.id] = item
            restoredTrashIds.insert(item.id)
            report.trash += 1
        }
        if report.trash > 0,
           !BearyTrashSyncStore.saveAll(
               accountId: accountId, items: Array(trashById.values)) {
            report.failed += 1
            restoredTrashIds = []
        }

        // 转录 sidecar（R3 15-02）：只给本次实际写入的篇／
        // 回收站篇／胜出且已落盘草稿配对落，不拿包内 id 集
        // 合冒充（本机更新篇被保留时其 sidecar 不被旧包盖）。
        // 本机已有记录且不旧于包内时保留本机（分段进度／
        // 幂等键不回滚）；解码失败只跳过该条计 missingMedia，
        // 不中断其余恢复、不覆盖本机记录。
        if let sidecars = payload.transcriptSidecars, shouldContinue() {
            var writtenKeys = restoredEntryIds.union(restoredTrashIds)
            if draftsSaved {
                for draftId in winningDraftIds {
                    if let voiceId = draftsById[draftId]?.voice?.voiceId {
                        writtenKeys.insert(voiceId)
                    }
                }
            }
            for ref in sidecars where writtenKeys.contains(ref.key) {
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
                        forKey: ref.key, accountId: accountId),
                   local.updatedAt >= record.updatedAt,
                   (local.transcriptText ?? "").isEmpty == false
                       || local.segmentTexts.contains(where: { $0 != nil }) {
                    continue
                }
                if !BearyTranscriptStore.saveRestored(
                        record, forKey: ref.key, accountId: accountId) {
                    report.missingMedia += 1
                }
            }
        }

        // R2 P1-16：段前查账号，切号后后续段不再写入。
        guard shouldContinue() else { report.cancelled = true; return (report, []) }

        // 模板：按 id 以 updatedAt（回落 createdAt）新者为准。
        if let state = BearyDiaryTemplateStore.loadStateStrict(accountId: accountId) {
            var templatesById: [String: BearyDiaryTemplate] = [:]
            for template in state.templates { templatesById[template.id] = template }
            for var template in payload.templates
            where !template.id.hasPrefix("preset-") {
                // N107：空白名/正文模板不恢复，存 trimmed 值与本地口径一致。
                guard let name = template.name.nonBlank, let body = template.body.nonBlank else { continue }
                template.name = name
                template.body = body
                if !template.createdAt.isFinite || template.createdAt <= 0 { template.createdAt = Date().timeIntervalSince1970 }
                if !template.updatedAt.isFinite || template.updatedAt < 0 { template.updatedAt = 0 }
                if let local = templatesById[template.id],
                   max(local.updatedAt, local.createdAt)
                       >= max(template.updatedAt, template.createdAt) { continue }
                templatesById[template.id] = template
                report.templates += 1
            }
            if report.templates > 0 {
                var newState = state
                newState.templates = Array(templatesById.values)
                    .sorted { $0.createdAt < $1.createdAt }
                if !BearyDiaryTemplateStore.saveState(
                    accountId: accountId, state: newState) {
                    report.failed += 1
                }
            }
        } else if !payload.templates.isEmpty {
            report.failed += 1
        }

        // 留话：同步记录整集 LWW／墓碑合并（旧包无此段跳过，
        // 不把缺失推断为删除）；暗格／示例原篇的夹带记录滤掉。
        if let pastSelf = payload.pastSelf, !pastSelf.isEmpty, shouldContinue() {
            let vaultEntryIds = Set(existing.filter { $0.isArchived }.compactMap { $0.id })
            let records = pastSelf.filter { record in
                guard let message = BearyPastSelfSync.message(from: record) else {
                    return false
                }
                return !vaultEntryIds.contains(message.originEntryId)
                    && !Entry.sampleEntryIds.contains(message.originEntryId)
            }
            if BearyPastSelfSync.shared.applyExchangeResult(records, accountId: accountId) {
                report.pastSelf = records.filter { $0.deleted == 0 }.count
            } else {
                report.failed += 1
            }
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
        let vaultIds = Set(existing.filter { $0.isArchived }.compactMap { $0.id })
        collections.comments.removeAll { vaultIds.contains($0.entryId) }
        collections.snapshots.removeAll { vaultIds.contains($0.entryId) }
        collections.bookAssignments.removeAll { vaultIds.contains($0.entryId) }
        collections.bookmarks.removeAll { vaultIds.contains($0.entryId) }
        if !collections.isEmpty, shouldContinue() {
            let applied = BearyExportCollections.apply(
                collections, accountId: accountId, entryIdMap: [:])
            report.collections = applied.total
            report.missingMedia += applied.missingCommentImages
            if applied.booksSaveFailed { report.failed += 1 }
        }

        // 设置最后应用（主线程副作用：主题／语言／提醒重排）：
        // 不在此等主线程，交 restore() 主线程块应用（R2 P1-15）；
        // 已切号则整段不交、标 cancelled。
        guard shouldContinue() else { report.cancelled = true; return (report, []) }
        let pendingSettings = payload.settings.map { (key: $0.key, value: $0.value) }
        return (report, pendingSettings)
    }

    private static func restoreDraftFiles(
        _ package: RestorePackage,
        payload: Payload,
        winningDraftIds: Set<String>,
        draftsById: [String: BearyDraft],
        accountId: Int,
        report: inout RestoreReport
    ) {
        // 只落胜出草稿引用的文件，避免旧包文件盖掉本地新草稿。
        var wanted = Set<String>()
        for draftId in winningDraftIds {
            guard let draft = draftsById[draftId] else { continue }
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
        }
        for ref in payload.draftFiles where wanted.contains(ref.kind + "/" + ref.name) {
            guard let source = package.filesOnDisk[ref.path] else {
                report.missingMedia += 1
                continue
            }
            let dest: URL?
            switch ref.kind {
            case "draft-image":
                dest = BearyDraftImageStore.fileURL(for: ref.name, accountId: accountId)
            case "draft-attachment":
                dest = BearyDiaryAttachmentStore.draftDirectory(forAccount: accountId)
                    .flatMap { dir in
                        BearyDiaryAttachmentStore.isAllowedStoredName(ref.name, in: dir)
                            ? dir.appendingPathComponent(ref.name) : nil
                    }
            case "draft-voice":
                let stem = (ref.name as NSString).deletingPathExtension
                let ext = (ref.name as NSString).pathExtension.lowercased()
                dest = BearyVoiceStore.supportedExtensions.contains(ext)
                    ? BearyVoiceStore.fileURL(
                        forVoiceId: stem, fileExtension: ext, accountId: accountId)
                    : nil
            default:
                dest = nil
            }
            guard let dest = dest else {
                report.missingMedia += 1
                continue
            }
            do {
                try FileManager.default.createDirectory(
                    at: dest.deletingLastPathComponent(),
                    withIntermediateDirectories: true)
                if FileManager.default.fileExists(atPath: dest.path) {
                    try FileManager.default.removeItem(at: dest)
                }
                try FileManager.default.copyItem(at: source, to: dest)
            } catch {
                report.missingMedia += 1
            }
        }
    }
}

// MARK: - 导出旧视频下载（真备份／Markdown 共用）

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
        config.timeoutIntervalForResource = 1800
        let session = URLSession(configuration: config, delegate: downloader,
                                 delegateQueue: nil) // local-first: allow 用户主动备份／导出时下载旧服务端视频原字节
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
