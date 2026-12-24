import Foundation
import UIKit

/// Markdown 导出：本地日记 → 每篇一个 .md 文件＋图片／视频／实况视频／
/// 文件附件／语音 → zip → 分享。媒体原样字节（HDR／4K 不降），但照片
/// 默认剥定位 EXIF（2026-12-19 Li 定，隐私优先）；用户显式选「原图
/// 导出」才保留定位。剥失败的照片不进包并计入缺图，不带定位发出。
/// 只读本地落盘（BearyDiaryBookStore.localEntries），不走登录、不走服务端；
/// 未登录也能导（游客读 -1 号桶）。JSON 导出（设置里“导出我的数据”）另行
/// 补视频与附件元数据（字节只进本 zip）。编辑器不加 Markdown 功能。
enum BearyMarkdownExport {

    enum ExportError: Error {
        case empty
        case buildFailed
    }

    /// 导出结果：zip URL＋完整度（缺图数、视频未包含的篇数、缺附件数），
    /// 调用方须把不完整说清，备份场景不静默缺失。
    struct ExportReport {
        var zipURL: URL
        var missingImages: Int
        var videosNotIncluded: Int
        var missingAttachments: Int
        /// 四类集合侧车写失败（条11）：评论／快照／日记本／
        /// 收藏整类没进包，分享前确认必须明说。
        var collectionsMissing: Bool = false
    }

    /// 导出全部本地日记，打成一个 zip；完成时在主线程回调结果报告。
    /// 图片逐张经 BearyImageLoader 取原图（内存→磁盘→网络），失败的图跳过、
    /// 正文里不留它的引用并计入 missingImages；图片全失败也不影响正文导出。
    /// lockedVerified：调用方本次已过 Face ID 才传 true；默认 false 时
    /// 上锁篇在入口即剔除，任一调用点忘验也不会把上锁篇打包明文。
    static func exportAll(accountId: Int, lockedVerified: Bool = false, keepOriginalPhotos: Bool = false, completion: @escaping (Result<ExportReport, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            // 暗格篇不进导出（2026-12-09 暗格）：导出是整库打包，暗格内容不得混进去。
            guard let allEntries = BearyDiaryBookStore.completeExportEntries(accountId: accountId) else {
                DispatchQueue.main.async { completion(.failure(ExportError.buildFailed)) }
                return
            }
            let entries = allEntries.filter { !$0.isSample && (lockedVerified ? !$0.isArchived : $0.isContentVisible) }
            guard !entries.isEmpty else {
                DispatchQueue.main.async { completion(.failure(ExportError.empty)) }
                return
            }
            // 空间预检（10 主要 4，R3-14 M1 补全）：按峰值占用估——
            // 图片／附件／语音先拷进暂存再写 zip，两份同时在盘计
            // 双份；视频／实况本地原文件只引用、zip 写一份计单份。
            // 远端媒体大小未知不估，预检只拦确定不够的情形（下界
            // 预检，不保证通过即够）。同一文件多篇引用按路径去重。
            var estimatedBytes: Int64 = 0
            var estimatedKeys = Set<String>()
            var estimatedPaths = Set<String>()
            func addEstimate(url: URL, copies: Int64) {
                guard estimatedPaths.insert(url.path).inserted,
                      let size = FileManager.default.fileSize(at: url) else { return }
                estimatedBytes += size * copies
            }
            for entry in entries {
                for key in entry.images ?? []
                where !key.isEmpty && estimatedKeys.insert(key).inserted {
                    if let url = BearyCloudKitSync.localMediaFileURL(forKey: key) {
                        addEstimate(url: url, copies: 2)
                    }
                }
                let videoKeys = [entry.videoKey].compactMap { $0 }
                    + Array((entry.liveVideos ?? [:]).values)
                for key in videoKeys
                where !key.isEmpty && estimatedKeys.insert(key).inserted {
                    if let url = BearyCloudKitSync.localMediaFileURL(forKey: key) {
                        addEstimate(url: url, copies: 1)
                    }
                }
                guard let entryId = entry.id, !entryId.isEmpty else { continue }
                for item in BearyDiaryAttachmentStore.entryAttachments(
                    entryId: entryId, accountId: accountId) {
                    if let url = BearyDiaryAttachmentStore.entryFileURL(
                        for: item, entryId: entryId, accountId: accountId) {
                        addEstimate(url: url, copies: 2)
                    }
                }
                // Preflight and Builder use the same reference-aware
                // source order; synchronized voice bytes may only be cached.
                let voice = exportVoiceSources(entry: entry, accountId: accountId, entryId: entryId)
                if let source = voice.candidates.first(where: {
                    BearyBackupPackage.verifiedExportMediaSize(at: $0.url, expectedHash: voice.hash) != nil
                }) {
                    addEstimate(url: source.url, copies: 2)
                }
            }
            if estimatedBytes > 0,
               let available = try? BearyPaths.temporary
                   .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                   .volumeAvailableCapacityForImportantUsage,
               available < estimatedBytes {
                DispatchQueue.main.async { completion(.failure(ExportError.buildFailed)) }
                return
            }
            // 暂存残留清扫：上次导出被杀留下的 beary-markdown-* 暂存
            // 目录超 1 小时删掉，不占盘到系统清理。
            let tempDir = BearyPaths.temporary
            if let names = try? FileManager.default.contentsOfDirectory(atPath: tempDir.path) {
                for name in names where name.hasPrefix("beary-markdown-") {
                    let url = tempDir.appendingPathComponent(name)
                    let modified = FileManager.default.modificationDate(at: url)
                    if let modified, Date().timeIntervalSince(modified) > 3600 {
                        try? FileManager.default.removeItem(at: url)
                    }
                }
            }
            Builder(entries: entries, accountId: accountId, keepOriginalPhotos: keepOriginalPhotos).run { result in
                DispatchQueue.main.async { completion(result) }
            }
        }
    }

    private struct ExportVoiceSource {
        let url: URL
        let fileExtension: String
    }

    private static func expectsExportVoice(_ entry: Entry) -> Bool {
        BearyBackupPackage.expectsExportVoice(key: entry.voiceKey, duration: entry.voiceDuration,
            declaredExtension: entry.voiceFileExtension)
    }

    /// Prefer the existing local recording if it matches the current
    /// reference; otherwise use the synchronized hash bytes, including
    /// legacy/rescue candidates. Never invoke playback's materializing path
    /// or localMediaFileURL's asynchronous legacy migration.
    private static func exportVoiceSources(entry: Entry, accountId: Int, entryId: String)
        -> (candidates: [ExportVoiceSource], hash: String?, expected: Bool) {
        guard expectsExportVoice(entry) else { return ([], nil, false) }
        let hash = entry.voiceKey.flatMap { BearyCloudKitSync.isContentHash($0) ? $0 : nil }
        // Never replace an invalid declared reference with an arbitrary
        // entryId-named orphan. Metadata-only legacy voice is still valid.
        if entry.voiceKey?.isEmpty == false, hash == nil { return ([], nil, true) }
        let supported = BearyVoiceStore.supportedExtensions
        let declared = entry.voiceFileExtension?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let declared, !declared.isEmpty, !supported.contains(declared) {
            return ([], hash, true)
        }
        let locals = BearyVoiceStore.readOnlyDirectory(forAccount: accountId).map {
            BearyBackupPackage.exactVoiceCandidates(directory: $0,
                stem: BearyVoiceStore.sanitizedId(entryId), supported: supported)
        } ?? []
        var candidates: [ExportVoiceSource] = []
        if let hash {
            // The hash authenticates bytes; try all exact local candidates
            // so a stale extension cannot mask the matching recording.
            candidates = locals.map {
                ExportVoiceSource(url: $0, fileExtension: $0.pathExtension.lowercased())
            }
            let ext = declared.flatMap { $0.isEmpty ? nil : $0 } ?? "m4a"
            if supported.contains(ext) {
                candidates += BearyCloudKitSync.localMediaCandidates(forKey: hash, createDirectories: false).map {
                    ExportVoiceSource(url: $0, fileExtension: ext)
                }
            }
        } else if let local = BearyBackupPackage.exactLegacyVoiceCandidate(
            candidates: locals, declaredExtension: entry.voiceFileExtension, supported: supported) {
            candidates.append(ExportVoiceSource(url: local, fileExtension: local.pathExtension.lowercased()))
        }
        return (candidates, hash, true)
    }

    /// 本次导出会包含的上锁篇数（与 exportAll 同一过滤口径：暗格排除、
    /// 上锁包含）。调用方据此在导出前走 Face ID 并明说篇数，导出不得
    /// 绕过上锁。同步读盘，调用方须在后台队列调。
    static func lockedCount(accountId: Int) -> Int {
        BearyDiaryBookStore.localEntries(accountId: accountId)
            .filter { !$0.isArchived && !$0.isSample && $0.isFaceLocked }.count
    }

    /// 一次导出的构建状态机：图片下载（异步）→ 写 .md → 打包 → 清暂存。
    /// 图片先落暂存盘再读回打包，不常驻内存；.md 只在内存里拼。
    private final class Builder {
        let entries: [Entry]
        let accountId: Int
        let keepOriginalPhotos: Bool
        let stagingDir: URL
        let imagesDir: URL
        let videosDir: URL
        /// 串行队列：媒体写盘、计数、map 与收尾全走这里，不另加锁。
        let ioQueue = DispatchQueue(label: "beary.markdown-export.io")
        var imageFileByKey: [String: String] = [:]
        var imageCounter = 0
        var requestedImageKeys: Set<String> = []
        /// 视频 key → (zip 内相对路径, 源文件)。源文件可能是本地媒体
        /// 原文件（直接引用不拷贝，大视频不占双份盘）或下载暂存文件。
        var videoFileByKey: [String: (relativePath: String, fileURL: URL)] = [:]
        var videoCounter = 0

        init(entries: [Entry], accountId: Int, keepOriginalPhotos: Bool) {
            self.entries = entries
            self.accountId = accountId
            self.keepOriginalPhotos = keepOriginalPhotos
            let dir = BearyPaths.temporary.appendingPathComponent(
                "beary-markdown-" + UUID().uuidString, isDirectory: true)
            stagingDir = dir
            imagesDir = dir.appendingPathComponent("images", isDirectory: true)
            videosDir = dir.appendingPathComponent("videos", isDirectory: true)
        }

        func run(completion: @escaping (Result<ExportReport, Error>) -> Void) {
            let interval = BearyPerf.begin("export.markdown.collect")
            do {
                try FileManager.ensureDirectory(at: imagesDir)
                try FileManager.ensureDirectory(at: videosDir)
            } catch {
                BearyPerf.end(interval)
                completion(.failure(ExportError.buildFailed))
                return
            }
            var keys: [String] = []
            var seen = Set<String>()
            for entry in entries {
                for key in entry.images ?? [] where !key.isEmpty && seen.insert(key).inserted {
                    keys.append(key)
                }
            }
            requestedImageKeys = Set(keys)
            let group = DispatchGroup()
            // 并发上限（10 主要 4）：图片＋视频共用 4 路信号量，
            // 大库导出不再全部原图同时驻内存等写盘。
            let mediaSlots = DispatchSemaphore(value: 4)
            for key in keys {
                guard let url = BearyImageURLs.imageURL(key: key, thumb: false) else { continue }
                mediaSlots.wait()
                group.enter()
                // 回调持有 self 直至收尾跑完，不存在中途释放导致 completion 丢包。
                BearyImageLoader.shared.loadImageData(url: url) { result in
                    self.ioQueue.async {
                        if case .success(let data) = result {
                            // 默认剥照片定位 EXIF；剥失败不进包（计缺图），
                            // 绝不把带定位的原字节发出去。原图导出才原样。
                            let exportData = self.keepOriginalPhotos ? data : BearyImagePrep.strippedGPSData(data)
                            if let exportData = exportData {
                                self.imageCounter += 1
                                let name = String(format: "%03d.%@", self.imageCounter, Self.fileExtension(forImageData: exportData, key: key))
                                let fileURL = self.imagesDir.appendingPathComponent(name)
                                if (try? exportData.writeAtomically(to: fileURL)) != nil {
                                    self.imageFileByKey[key] = "images/" + name
                                }
                            }
                        }
                        mediaSlots.signal()
                        group.leave()
                    }
                }
            }
            // 视频与实况视频：日记视频（videoKey）＋实况配对视频
            // （liveVideos 的值）去重后逐个取原样字节——本地媒体文件
            // 直接引用，服务端历史视频走签名链接／图片端口下载暂存。
            // 取不到的计入 videosNotIncluded，不静默缺失。
            var videoJobs: [(key: String, remoteURL: URL?)] = []
            var seenVideoKeys = Set<String>()
            for entry in entries {
                if let videoKey = entry.videoKey, !videoKey.isEmpty, seenVideoKeys.insert(videoKey).inserted {
                    let remote = BearyImageURLs.allowedMediaURL(entry.videoUrl)
                        ?? BearyImageURLs.imageURL(key: videoKey, thumb: false)
                    videoJobs.append((key: videoKey, remoteURL: remote))
                }
                for liveKey in (entry.liveVideos ?? [:]).values where !liveKey.isEmpty && seenVideoKeys.insert(liveKey).inserted {
                    videoJobs.append((key: liveKey, remoteURL: BearyImageURLs.imageURL(key: liveKey, thumb: false)))
                }
            }
            for job in videoJobs {
                mediaSlots.wait()
                group.enter()
                Self.fetchVideoFile(key: job.key, remoteURL: job.remoteURL, stagingDir: videosDir) { fileURL in
                    self.ioQueue.async {
                        if let fileURL = fileURL {
                            self.videoCounter += 1
                            let ext = Self.fileExtension(forVideoFile: fileURL, key: job.key)
                            let name = String(format: "%03d.%@", self.videoCounter, ext)
                            // 下载暂存文件改名到编号名；本地原文件只引用不搬动。
                            var sourceURL = fileURL
                            if fileURL.deletingLastPathComponent() == self.videosDir {
                                let renamed = self.videosDir.appendingPathComponent(name)
                                if (try? FileManager.default.moveItem(at: fileURL, to: renamed)) != nil {
                                    sourceURL = renamed
                                }
                            }
                            self.videoFileByKey[job.key] = (relativePath: "videos/" + name, fileURL: sourceURL)
                        }
                        mediaSlots.signal()
                        group.leave()
                    }
                }
            }
            group.notify(queue: ioQueue) {
                BearyPerf.end(interval)
                completion(BearyPerf.measure("export.markdown.finish") { self.finish() })
            }
        }

        /// 收尾（ioQueue 上跑）：先验媒体文件可读，再拼 .md、流式打包、
        /// 清暂存。读盘失败的媒体从引用表里剔掉，.md 里不留断链。
        /// zip 流式写出（逐文件读块算 CRC 再写块），原图／原视频再大
        /// 也不整份进内存。
        private func finish() -> Result<ExportReport, Error> {
            var files: [(name: String, source: ZipSource)] = []
            var availableImageFileByKey: [String: String] = [:]
            for (key, relativePath) in imageFileByKey {
                let fileURL = stagingDir.appendingPathComponent(relativePath)
                guard FileManager.default.fileExists(atPath: fileURL.path) else { continue }
                availableImageFileByKey[key] = relativePath
                files.append((name: relativePath, source: .file(fileURL)))
            }
            var availableVideoFileByKey: [String: String] = [:]
            for (key, video) in videoFileByKey {
                guard let size = FileManager.default.fileSize(at: video.fileURL), size > 0 else { continue }
                availableVideoFileByKey[key] = video.relativePath
                files.append((name: video.relativePath, source: .file(video.fileURL)))
            }
            // 文件附件与语音（本地文件，原样字节拷贝进暂存再打包）：
            // 附件按 entryId 读 BearyDiaryAttachmentStore，语音读
            // BearyVoiceStore；meta 有、文件没的附件计入缺失数。
            var attachmentRefsByEntryId: [String: [(relativePath: String, displayName: String)]] = [:]
            var voiceRefByEntryId: [String: String] = [:]
            var missingAttachments = 0
            var attachmentCounter = 0
            var voiceCounter = 0
            let attachmentsDir = stagingDir.appendingPathComponent("attachments", isDirectory: true)
            let audioDir = stagingDir.appendingPathComponent("audio", isDirectory: true)
            for entry in entries {
                guard let entryId = entry.id, !entryId.isEmpty else {
                    if BearyMarkdownExport.expectsExportVoice(entry) { missingAttachments += 1 }
                    continue
                }
                for item in BearyDiaryAttachmentStore.entryAttachments(entryId: entryId, accountId: accountId) {
                    guard let source = BearyDiaryAttachmentStore.entryFileURL(for: item, entryId: entryId, accountId: accountId),
                          FileManager.default.fileExists(atPath: source.path) else {
                        missingAttachments += 1
                        continue
                    }
                    attachmentCounter += 1
                    let safeName = Self.sanitizedFileNameComponent((item.fileName as NSString).deletingPathExtension)
                    let ext = (item.fileName as NSString).pathExtension.lowercased()
                    let name = String(format: "%03d-%@%@", attachmentCounter,
                                      safeName.isEmpty ? "file" : safeName,
                                      ext.isEmpty ? "" : "." + ext)
                    let dest = attachmentsDir.appendingPathComponent(name)
                    do {
                        try FileManager.ensureDirectory(at: attachmentsDir)
                        // 图片附件同照片口径：默认剥定位，剥失败计缺失不进包。
                        // 扩展名未知/缺失时按文件头魔数认图片，防改名绕过。
                        if !keepOriginalPhotos,
                           ["jpg", "jpeg", "png", "heic", "heif", "webp", "gif", "tiff", "tif", "avif", "jfif", "dng"].contains(ext)
                            || Self.isImageFileHeader(source) {
                            guard let raw = try? Data(contentsOf: source),
                                  let stripped = BearyImagePrep.strippedGPSData(raw) else {
                                missingAttachments += 1
                                continue
                            }
                            try stripped.writeAtomically(to: dest)
                        } else {
                            try FileManager.default.copyItem(at: source, to: dest)
                        }
                    } catch {
                        missingAttachments += 1
                        continue
                    }
                    files.append((name: "attachments/" + name, source: .file(dest)))
                    attachmentRefsByEntryId[entryId, default: []].append(
                        (relativePath: "attachments/" + name, displayName: item.fileName))
                }
                let voice = BearyMarkdownExport.exportVoiceSources(
                    entry: entry, accountId: accountId, entryId: entryId)
                if voice.expected {
                    voiceCounter += 1
                    var included = false
                    if (try? FileManager.ensureDirectory(at: audioDir)) != nil {
                        let stem = BearyVoiceStore.sanitizedId(String(entryId.prefix(8)))
                        for source in voice.candidates {
                            let name = String(format: "%03d-%@.%@", voiceCounter,
                                              stem.isEmpty ? "voice" : stem, source.fileExtension)
                            let dest = audioDir.appendingPathComponent(name)
                            guard BearyBackupPackage.stageExportMedia(
                                source: source.url, destination: dest, expectedHash: voice.hash) else { continue }
                            files.append((name: "audio/" + name, source: .file(dest)))
                            voiceRefByEntryId[entryId] = "audio/" + name
                            included = true
                            break
                        }
                    }
                    // Missing or mismatched bytes must not silently produce
                    // a dangling reference or masquerade as a complete export.
                    if !included { missingAttachments += 1 }
                }
            }
            let dateTimeFormatter = DateFormatter()
            dateTimeFormatter.locale = Locale(identifier: "en_US_POSIX")
            dateTimeFormatter.dateFormat = "yyyy-MM-dd HH:mm"
            let dayFormatter = DateFormatter()
            dayFormatter.locale = Locale(identifier: "en_US_POSIX")
            dayFormatter.dateFormat = "yyyy-MM-dd"
            var usedNames = Set<String>()
            var entryFiles: [BearyExportCollections.EntryFile] = []
            for entry in entries {
                let date = Self.entryDate(entry)
                dateTimeFormatter.timeZone = entry.diaryTimeZone
                dayFormatter.timeZone = entry.diaryTimeZone
                let dayString = dayFormatter.string(from: date)
                let title = convertInlineTokens(in: entry.title ?? "", entry: entry, imageFileByKey: availableImageFileByKey)
                    .trimmed
                var baseName = dayString
                if !title.isEmpty {
                    baseName += "-" + Self.sanitizedFileNameComponent(title)
                } else if let id = entry.id, !id.isEmpty {
                    baseName += "-" + String(id.prefix(8))
                }
                var fileName = baseName + ".md"
                var suffix = 2
                while usedNames.contains(fileName) {
                    fileName = baseName + "-\(suffix).md"
                    suffix += 1
                }
                usedNames.insert(fileName)
                let text = markdownDocument(for: entry, date: date, title: title,
                                            dateTimeFormatter: dateTimeFormatter,
                                            imageFileByKey: availableImageFileByKey,
                                            videoFileByKey: availableVideoFileByKey,
                                            attachmentRefs: entry.id.flatMap { attachmentRefsByEntryId[$0] } ?? [],
                                            voiceRef: entry.id.flatMap { voiceRefByEntryId[$0] })
                guard let data = text.data(using: .utf8) else {
                    cleanup()
                    return .failure(ExportError.buildFailed)
                }
                files.append((name: fileName, source: .data(data)))
                if let entryId = entry.id, !entryId.isEmpty {
                    entryFiles.append(BearyExportCollections.EntryFile(
                        entryId: entryId, fileName: fileName))
                }
            }
            // 四类集合侧车（Li 2026-12-19 导出所有东西都含）：只收
            // 本包已含篇目的评论／快照／收藏／指派（暗格篇已排除、
            // 上锁篇经 Face ID 才在本包，其记录随篇走），日记本只
            // 收被已含篇指派的本；entry_files 把 .md 文件名对回原
            // entryId，导入据此把集合挂到实际落盘 id。侧车写不出
            // 不拦整单（.md 本体照常出），与语音拷贝失败同口径。
            let includedIds = Set(entries.compactMap { $0.id }.filter { !$0.isEmpty })
            let completeCollections = BearyExportCollections.collectExport(
                accountId: accountId, entryIds: includedIds, entryFiles: entryFiles, requireComplete: true)
            let collections = completeCollections ?? BearyExportCollections.Payload()
            var collectionsMissing = completeCollections == nil
                || collections.comments.contains { !$0.deleted && $0.imageHash.map {
                    collections.commentImageData[$0] == nil
                } == true }
                || collections.books.contains {
                    ($0.customCoverImageFileName != nil || $0.customCoverImageKey != nil)
                        && collections.bookCoverImageData[$0.id] == nil
                }
            if var sidecar = BearyExportCollections.dictionary(collections) {
                sidecar["format_version"] = 1
                if let sidecarData = try? JSONSerialization.data(
                    withJSONObject: sidecar, options: [.sortedKeys]) {
                    files.append((name: "beary-collections.json", source: .data(sidecarData)))
                } else {
                    collectionsMissing = true
                }
            } else if !collections.isEmpty {
                // 有集合却写不出侧车：整类丢，计入报告明说（条11）；
                // 集合为空不写侧车不算失败。
                collectionsMissing = true
            }
            let zipURL = Self.zipFileURL()
            guard Self.writeZip(files: files, to: zipURL) else {
                try? FileManager.default.removeItem(at: zipURL)
                cleanup()
                return .failure(ExportError.buildFailed)
            }
            cleanup()
            let missingImages = requestedImageKeys.subtracting(availableImageFileByKey.keys).count
            let videosNotIncluded = entries.filter { entry in
                if let videoKey = entry.videoKey, !videoKey.isEmpty,
                   availableVideoFileByKey[videoKey] == nil { return true }
                return (entry.liveVideos ?? [:]).values.contains {
                    !$0.isEmpty && availableVideoFileByKey[$0] == nil
                }
            }.count
            return .success(ExportReport(
                zipURL: zipURL, missingImages: missingImages,
                videosNotIncluded: videosNotIncluded,
                missingAttachments: missingAttachments,
                collectionsMissing: collectionsMissing))
        }

        private func cleanup() {
            try? FileManager.default.removeItem(at: stagingDir)
        }

        private static func frontMatter(for entry: Entry, dateLine: String) -> String {
            func quoted(_ value: String) -> String {
                guard let data = try? JSONSerialization.data(
                    withJSONObject: [value]),
                      let text = String(data: data, encoding: .utf8)
                else { return "\"\"" }
                return String(text.dropFirst().dropLast())
            }
            func iso(_ ms: Int?) -> String? {
                guard let ms else { return nil }
                let formatter = ISO8601DateFormatter()
                formatter.formatOptions = [.withInternetDateTime]
                return formatter.string(
                    from: Date(millisecondsSince1970: ms))
            }
            var lines = ["---", "beary: 1", "date: " + dateLine]
            if let tzName = entry.tzName, !tzName.isEmpty {
                lines.append("timezone: " + tzName)
            }
            if entry.isFaceLocked { lines.append("face_locked: true") }
            if entry.isDeviceOnly { lines.append("device_only: true") }
            if entry.isPinned { lines.append("pinned: true") }
            if let value = iso(entry.faceLockedAt) {
                lines.append("face_locked_at: " + value)
            }
            if let value = iso(entry.pinnedAt) {
                lines.append("pinned_at: " + value)
            }
            if let weather = entry.weather, !weather.isEmpty {
                lines.append("weather: " + weather)
            }
            if let temperature = entry.temperatureC {
                lines.append("temperature_c: \(temperature)")
            }
            let locationFields: [(String, String?)] = [
                ("location_name", entry.locationName),
                ("location_district", entry.locationDistrict),
                ("location_region", entry.locationRegion),
                ("location_country", entry.locationCountry),
                ("location_city", entry.locationCity),
                ("location_street", entry.locationStreet),
            ]
            for (key, value) in locationFields {
                if let value, !value.isEmpty {
                    lines.append(key + ": " + quoted(value))
                }
            }
            if let latitude = entry.locationLatitude {
                lines.append("location_latitude: \(latitude)")
            }
            if let longitude = entry.locationLongitude {
                lines.append("location_longitude: \(longitude)")
            }
            if let transcript = entry.transcriptText, !transcript.isEmpty {
                lines.append("transcript_text: " + quoted(transcript))
            }
            if let quote = entry.quote {
                if let id = quote.id, !id.isEmpty {
                    lines.append("quote_id: " + quoted(id))
                }
                if let content = quote.content, !content.isEmpty {
                    lines.append("quote_content: " + quoted(content))
                }
                if let images = quote.images, !images.isEmpty {
                    lines.append(
                        "quote_image_keys: " + images.joined(separator: ","))
                }
                if let value = iso(quote.createdAt) {
                    lines.append("quote_created_at: " + value)
                }
                if let locked = quote.locked {
                    lines.append("quote_locked: \(locked)")
                }
                if let gone = quote.gone {
                    lines.append("quote_gone: \(gone)")
                }
                if let isPublic = quote.isPublic {
                    lines.append("quote_is_public: \(isPublic)")
                }
                if let name = quote.authorName, !name.isEmpty {
                    lines.append("quote_author_name: " + quoted(name))
                }
                if let handle = quote.authorHandle, !handle.isEmpty {
                    lines.append("quote_author_handle: " + quoted(handle))
                }
                if let tzName = quote.tzName, !tzName.isEmpty {
                    lines.append("quote_tz_name: " + tzName)
                }
            }
            if let emotes = entry.emotes, !emotes.isEmpty {
                let parts = emotes.compactMap { item -> String? in
                    guard let emote = item.emote else { return nil }
                    return emote + ":\(item.count ?? 0):\(item.mine == true ? 1 : 0)"
                }
                if !parts.isEmpty {
                    lines.append("emotes: " + parts.joined(separator: ","))
                }
            }
            lines.append("---")
            return lines.joined(separator: "\n")
        }

        /// 一篇的 .md 全文：标题、日期、正文、图片、视频／实况、语音、
        /// 附件、标签，空段不留空行。媒体引用一律相对路径指 zip 内原文件。
        private func markdownDocument(for entry: Entry, date: Date, title: String,
                                      dateTimeFormatter: DateFormatter,
                                      imageFileByKey: [String: String],
                                      videoFileByKey: [String: String],
                                      attachmentRefs: [(relativePath: String, displayName: String)],
                                      voiceRef: String?) -> String {
            dateTimeFormatter.timeZone = entry.diaryTimeZone
            let dateLine = dateTimeFormatter.string(from: date)
            var blocks: [String] = []
            // frontmatter 带回标记（条2）：上锁／只留本机／置顶／
            // 天气／地点／引用／转录／时区，导入认回；旧文件无
            // frontmatter 导入走原路。字符串值 JSON 转义单行。
            blocks.append(Self.frontMatter(for: entry, dateLine: dateLine))
            blocks.append("# " + (title.isEmpty ? dateLine : title))
            if !title.isEmpty {
                blocks.append(dateLine)
            }
            let body = convertInlineTokens(in: entry.content ?? "", entry: entry, imageFileByKey: imageFileByKey)
                .trimmed
            if !body.isEmpty {
                blocks.append(body)
            }
            let photoRefs = (entry.images ?? []).compactMap { imageFileByKey[$0] }.map { "![](\($0))" }
            if !photoRefs.isEmpty {
                blocks.append(photoRefs.joined(separator: "\n"))
            }
            var mediaRefs: [String] = []
            if let videoKey = entry.videoKey, let path = videoFileByKey[videoKey] {
                mediaRefs.append(Self.markdownLink(displayName: (path as NSString).lastPathComponent, relativePath: path))
            }
            for liveKey in (entry.liveVideos ?? [:]).values.sorted() {
                if let path = videoFileByKey[liveKey] {
                    mediaRefs.append(Self.markdownLink(displayName: (path as NSString).lastPathComponent, relativePath: path))
                }
            }
            if let voiceRef = voiceRef {
                mediaRefs.append(Self.markdownLink(displayName: (voiceRef as NSString).lastPathComponent, relativePath: voiceRef))
            }
            for attachment in attachmentRefs {
                mediaRefs.append(Self.markdownLink(displayName: attachment.displayName, relativePath: attachment.relativePath))
            }
            if !mediaRefs.isEmpty {
                blocks.append(mediaRefs.joined(separator: "\n"))
            }
            let tagLine = (entry.tags ?? []).filter { !$0.isEmpty }.map { "#\($0)" }.joined(separator: " ")
            if !tagLine.isEmpty {
                blocks.append(tagLine)
            }
            return blocks.joined(separator: "\n\n") + "\n"
        }

        /// 正文／标题里的记号转可读文字：[mood:key] → key 本身（40 只内置表情的
        /// key 就是英文名，如 happy）；[gif:rand] → 对应图片的引用，没对应的
        /// 记号留“自定义表情”占位，不留记号原文、不丢内容。末尾手打残段去掉。
        private func convertInlineTokens(in text: String, entry: Entry,
                                         imageFileByKey: [String: String]) -> String {
            var result = text
            if let regex = try? NSRegularExpression(pattern: "\\[gif:([a-z0-9]+)\\]") {
                let matches = regex.matches(in: result, range: NSRange(result.startIndex..., in: result))
                for match in matches.reversed() {
                    guard let randRange = Range(match.range(at: 1), in: result),
                          let fullRange = Range(match.range, in: result) else { continue }
                    let rand = String(result[randRange])
                    let replacement: String
                    if let key = (entry.images ?? []).first(where: { $0.contains("_" + rand + ".") }),
                       let file = imageFileByKey[key] {
                        replacement = "![](\(file))"
                    } else {
                        replacement = NSLocalizedString("settings.markdown_export.custom_emote", comment: "")
                    }
                    result.replaceSubrange(fullRange, with: replacement)
                }
            }
            result = result.replacingOccurrences(of: "\\[mood:([a-z]+)\\]", with: "$1", options: .regularExpression)
            return BearyText.stripTrailingPartialInlineToken(result)
        }

        private static func entryDate(_ entry: Entry) -> Date {
            let ms = entry.createdAt ?? entry.publishAt ?? Date.nowMs
            return Date(millisecondsSince1970: ms)
        }

        /// 标题进文件名：禁掉路径分隔符与非法字符，超长截断；空标题由调用方补 id。
    /// 文件头魔数认图片（JPEG/PNG/GIF/WEBP/TIFF/HEIC/AVIF/DNG 同 TIFF 头）。
    private static func isImageFileHeader(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 16), head.count >= 4 else { return false }
        let b = [UInt8](head)
        if b[0] == 0xFF, b[1] == 0xD8 { return true }
        if b.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return true }
        if b.starts(with: [0x47, 0x49, 0x46, 0x38]) { return true }
        if b.starts(with: [0x52, 0x49, 0x46, 0x46]), head.count >= 12,
           [UInt8](head[8..<12]) == [0x57, 0x45, 0x42, 0x50] { return true }
        if b.starts(with: [0x49, 0x49, 0x2A, 0x00]) || b.starts(with: [0x4D, 0x4D, 0x00, 0x2A]) { return true }
        if head.count >= 12, [UInt8](head[4..<8]) == [0x66, 0x74, 0x79, 0x70] {
            let brand = String(bytes: head[8..<12], encoding: .ascii) ?? ""
            if ["heic", "heix", "hevc", "mif1", "mif2", "avif", "avis"].contains(brand) { return true }
        }
        return false
    }

        private static func sanitizedFileNameComponent(_ title: String) -> String {
            var result = title
            for separator in ["/", "\\", ":", "*", "?", "\"", "<", ">", "|"] {
                result = result.replacingOccurrences(of: separator, with: "-")
            }
            result = result.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            result = result.trimmed
            if result.count > 60 {
                result = String(result.prefix(60))
            }
            return result
        }

        /// 图片扩展名：先嗅字节头（内容哈希 key 无扩展名，HEIC／PNG 原图
        /// 不能一律叫 .jpg），嗅不到再看 key 后缀，最后回落 jpg。
        private static func fileExtension(forImageData data: Data, key: String) -> String {
            let head = [UInt8](data.prefix(12))
            if head.count >= 3, head[0] == 0xFF, head[1] == 0xD8, head[2] == 0xFF { return "jpg" }
            if head.count >= 4, head[0] == 0x89, head[1] == 0x50, head[2] == 0x4E, head[3] == 0x47 { return "png" }
            if head.count >= 4, head[0] == 0x47, head[1] == 0x49, head[2] == 0x46, head[3] == 0x38 { return "gif" }
            if head.count >= 12, head[4] == 0x66, head[5] == 0x74, head[6] == 0x79, head[7] == 0x70 {
                let brand = String(bytes: head[8..<12], encoding: .ascii) ?? ""
                if brand.hasPrefix("hei") || brand.hasPrefix("mif") || brand.hasPrefix("msf") { return "heic" }
                if brand.hasPrefix("avif") { return "avif" }
            }
            if head.count >= 12, head[0] == 0x52, head[1] == 0x49, head[2] == 0x46, head[3] == 0x46,
               head[8] == 0x57, head[9] == 0x45, head[10] == 0x42, head[11] == 0x50 { return "webp" }
            let ext = (key as NSString).pathExtension.lowercased()
            switch ext {
            case "jpg", "jpeg", "png", "gif", "heic", "webp", "avif":
                return ext
            default:
                return "jpg"
            }
        }

        /// 视频扩展名：嗅 ftyp 品牌（qt 为 mov，其余 mp4），嗅不到看 key 后缀。
        private static func fileExtension(forVideoFile fileURL: URL, key: String) -> String {
            if let handle = try? FileHandle(forReadingFrom: fileURL) {
                let head = [UInt8](handle.readData(ofLength: 12))
                try? handle.close()
                if head.count >= 12, head[4] == 0x66, head[5] == 0x74, head[6] == 0x79, head[7] == 0x70 {
                    let brand = String(bytes: head[8..<12], encoding: .ascii) ?? ""
                    return brand.hasPrefix("qt") ? "mov" : "mp4"
                }
            }
            let ext = (key as NSString).pathExtension.lowercased()
            return ["mov", "mp4", "m4v"].contains(ext) ? ext : "mov"
        }

        /// .md 媒体链接：显示名去方括号防断链，路径逐段百分号编码。
        private static func markdownLink(displayName: String, relativePath: String) -> String {
            let label = displayName
                .replacingOccurrences(of: "[", with: "(")
                .replacingOccurrences(of: "]", with: ")")
            let encoded = relativePath
                .split(separator: "/", omittingEmptySubsequences: false)
                .map { String($0).urlPathEscaped }
                .joined(separator: "/")
            return "[\(label)](\(encoded))"
        }

        /// 取一份视频原文件：本地媒体命中直接引用原文件；否则下载到
        /// 暂存（downloadTask 落盘，不整份进内存），验 HTTP 2xx 与
        /// video/*（或 octet-stream）MIME，错误页不冒充视频入包。
        /// 回调在任意队列，调用方自行切 ioQueue。失败回 nil 计缺失。
        private static func fetchVideoFile(key: String, remoteURL: URL?, stagingDir: URL,
                                           completion: @escaping (URL?) -> Void) {
            if let local = BearyCloudKitSync.localMediaFileURL(forKey: key) {
                completion(local)
                return
            }
            guard let remoteURL = remoteURL else {
                completion(nil)
                return
            }
            // 与真备份同款下载器（R3-14 M2）：https／2xx／视频 MIME
            // 校验＋资源超时＋按剩余空间动态预算，错误页不冒充视频。
            BearyExportVideoDownloader.download(
                url: remoteURL, toDirectory: stagingDir,
                filePrefix: "dl-", completion: completion)
        }

        /// zip 文件名：beary-导出-YYYY-MM-DD-HHmmss-<uuid8>.zip（时间戳＋uuid
        /// 后缀防同名覆盖，沿用 JSON 导出的做法；文案走本地化，英文为 agent 译法）。
        private static func zipFileURL() -> URL {
            let stampFormatter = DateFormatter()
            stampFormatter.locale = Locale(identifier: "en_US_POSIX")
            stampFormatter.dateFormat = "yyyy-MM-dd-HHmmss"
            let stamp = stampFormatter.string(from: Date()) + "-" + String(UUID().uuidString.prefix(8))
            // 本地化文件名格式不带扩展名：无扩展名的临时文件经分享
            // 保存会被系统按未知类型落成 .bin，导入选择器按 zip/md
            // 过滤选不中（2026-12-19 Li 实报导出包无法导入）。
            // 导出即带 .zip，分享建议名与 UTI 都认 zip。
            let name = BearyExportCollections.markdownExportFileName(
                base: String(format: NSLocalizedString("settings.markdown_export.file_name", comment: ""), stamp))
            return BearyPaths.temporary.appendingPathComponent(name)
        }

        // MARK: - 最小 zip 写出（STORED 不压缩，流式）

        /// zip 条目来源：.md 在内存、媒体在盘上流式读，永不整份进内存。
        enum ZipSource {
            case data(Data)
            case file(URL)
        }

        /// 只有标准库可用时的最小 zip：本地头＋中央目录＋结束记录，文件名
        /// 一律标 UTF-8（bit 11），中文文件名不乱码。逐文件先流式算
        /// CRC＋大小、再流式写出；条目超上限或单文件／总偏移超 4GB
        /// （非 ZIP64 格式上限）返回 false，调用方删半成品报失败，
        /// 不写出截断的坏包冒充完整备份。
        private static func writeZip(files: [(name: String, source: ZipSource)], to zipURL: URL) -> Bool {
            guard files.count < 65535 else { return false }
            guard FileManager.default.createFile(atPath: zipURL.path, contents: nil),
                  let out = try? FileHandle(forWritingTo: zipURL) else { return false }
            defer { try? out.close() }
            var central: [(name: Data, crc: UInt32, size: UInt32, offset: UInt32, time: UInt16, date: UInt16)] = []
            let (dosTime, dosDate) = dosDateTime(Date())
            var offset: UInt64 = 0
            func write(_ data: Data) -> Bool {
                do {
                    try out.write(contentsOf: data)
                    offset += UInt64(data.count)
                    return true
                } catch {
                    return false
                }
            }
            for file in files {
                guard let nameData = file.name.data(using: .utf8),
                      offset <= UInt64(UInt32.max) else { return false }
                let entryOffset = UInt32(offset)
                let crc: UInt32
                let size: UInt64
                switch file.source {
                case .data(let data):
                    crc = crc32(data)
                    size = UInt64(data.count)
                case .file(let fileURL):
                    guard let measured = crc32(fileURL: fileURL) else { return false }
                    crc = measured.crc
                    size = measured.size
                }
                guard size <= UInt64(UInt32.max) else { return false }
                var header = Data()
                header.append(contentsOf: [0x50, 0x4B, 0x03, 0x04])
                header.appendZipUInt16(20)
                header.appendZipUInt16(0x0800)
                header.appendZipUInt16(0)
                header.appendZipUInt16(dosTime)
                header.appendZipUInt16(dosDate)
                header.appendZipUInt32(crc)
                header.appendZipUInt32(UInt32(size))
                header.appendZipUInt32(UInt32(size))
                header.appendZipUInt16(UInt16(nameData.count))
                header.appendZipUInt16(0)
                header.append(nameData)
                guard write(header) else { return false }
                switch file.source {
                case .data(let data):
                    guard write(data) else { return false }
                case .file(let fileURL):
                    guard let input = try? FileHandle(forReadingFrom: fileURL) else { return false }
                    var written: UInt64 = 0
                    var ok = true
                    var done = false
                    while !done {
                        // 每块一个 autoreleasepool（R3 审计 18-M01）：
                        // 大文件逐块读写的临时 Data 不攒到整包结束。
                        autoreleasepool {
                            let chunk = input.readData(ofLength: 1024 * 1024)
                            if chunk.isEmpty {
                                done = true
                            } else if !write(chunk) {
                                ok = false
                                done = true
                            } else {
                                written += UInt64(chunk.count)
                            }
                        }
                    }
                    try? input.close()
                    // 写出字节数与预先测得不一致（文件在导出中被改／删）
                    // 即整包作废，不留 CRC 对不上的条目。
                    guard ok, written == size else { return false }
                }
                central.append((name: nameData, crc: crc, size: UInt32(size),
                                offset: entryOffset, time: dosTime, date: dosDate))
            }
            guard offset <= UInt64(UInt32.max) else { return false }
            let centralOffset = UInt32(offset)
            for entry in central {
                var record = Data()
                record.append(contentsOf: [0x50, 0x4B, 0x01, 0x02])
                record.appendZipUInt16(20)
                record.appendZipUInt16(20)
                record.appendZipUInt16(0x0800)
                record.appendZipUInt16(0)
                record.appendZipUInt16(entry.time)
                record.appendZipUInt16(entry.date)
                record.appendZipUInt32(entry.crc)
                record.appendZipUInt32(entry.size)
                record.appendZipUInt32(entry.size)
                record.appendZipUInt16(UInt16(entry.name.count))
                record.appendZipUInt16(0)
                record.appendZipUInt16(0)
                record.appendZipUInt16(0)
                record.appendZipUInt16(0)
                record.appendZipUInt32(0)
                record.appendZipUInt32(entry.offset)
                record.append(entry.name)
                guard write(record) else { return false }
            }
            let centralSize = UInt64(offset) - UInt64(centralOffset)
            guard centralSize <= UInt64(UInt32.max) else { return false }
            var end = Data()
            end.append(contentsOf: [0x50, 0x4B, 0x05, 0x06])
            end.appendZipUInt16(0)
            end.appendZipUInt16(0)
            end.appendZipUInt16(UInt16(central.count))
            end.appendZipUInt16(UInt16(central.count))
            end.appendZipUInt32(UInt32(centralSize))
            end.appendZipUInt32(centralOffset)
            end.appendZipUInt16(0)
            return write(end)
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

        /// 流式算文件 CRC＋大小（1MB 一块），大视频不进内存。
        private static func crc32(fileURL: URL) -> (crc: UInt32, size: UInt64)? {
            guard let input = try? FileHandle(forReadingFrom: fileURL) else { return nil }
            defer { try? input.close() }
            var crc: UInt32 = 0xFFFFFFFF
            var size: UInt64 = 0
            var done = false
            while !done {
                autoreleasepool {
                    let chunk = input.readData(ofLength: 1024 * 1024)
                    if chunk.isEmpty {
                        done = true
                    } else {
                        crc = chunk.withUnsafeBytes { crc32Update(crc, bytes: $0) }
                        size += UInt64(chunk.count)
                    }
                }
            }
            return (crc ^ 0xFFFFFFFF, size)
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
}

private extension Data {
    mutating func appendZipUInt16(_ value: UInt16) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
    }

    mutating func appendZipUInt32(_ value: UInt32) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
        append(UInt8((value >> 16) & 0xFF))
        append(UInt8((value >> 24) & 0xFF))
    }
}
