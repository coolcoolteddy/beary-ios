import UIKit
import ImageIO
import AVFoundation
import Darwin

// O-2 拆分：图片文件落盘（自 BearyDraftFiles.swift 纯搬移，零行为变化；directory(forAccount:)/fileURL(for:accountId:) 由 fileprivate 放宽为内部可见，供 BearyDraftStore 跨文件调用）

// MARK: - 图片文件落盘

/// Process-local ownership of physical draft media. A lease starts before
/// bytes enter the shared directory and follows the live editor item. Durable
/// records separately protect those bytes across process restarts.
final class BearyDraftMediaLeaseRegistry {
    final class Lease {
        private let id: UUID
        private let registry: BearyDraftMediaLeaseRegistry

        fileprivate init(id: UUID, registry: BearyDraftMediaLeaseRegistry) {
            self.id = id
            self.registry = registry
        }

        deinit { registry.release(id) }
    }

    private let lock = NSLock()
    private var owners: [UUID: Set<String>] = [:]

    func acquire(_ names: Set<String>) -> Lease {
        lock.lock()
        defer { lock.unlock() }
        let id = UUID()
        owners[id] = names
        return Lease(id: id, registry: self)
    }

    private func release(_ id: UUID) {
        lock.lock()
        defer { lock.unlock() }
        owners.removeValue(forKey: id)
    }

    /// Snapshot is only an optimization. Deletion rechecks under this same
    /// lock so an acquisition after inventory cannot be missed.
    var referencedNames: Set<String> {
        lock.lock()
        defer { lock.unlock() }
        return owners.values.reduce(into: Set<String>()) { $0.formUnion($1) }
    }

    @discardableResult
    func withUnleasedFiles(_ names: Set<String>, _ body: () -> Void) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !owners.values.contains(where: { !$0.isDisjoint(with: names) }) else { return false }
        body()
        return true
    }
}

enum BearyDraftImageStore {
    static let directoryName = "beary_draft_images"
    static let mediaLeases = BearyDraftMediaLeaseRegistry()

    /// 单桶图片目录恒 beary_draft_images_-1，不认账号；nil 同归本地桶。
    static func directory() -> URL? {
        return directory(forAccount: BearyDraftStore.currentAccountId)
    }

    /// 捕获账号版图片目录：后台写任务归一化时按入队账号查图，
    /// 执行中不再重读全局 currentAccountId；其余调用方仍用 directory()。
    /// 内部可见：BearyDraftStore 的后台迁移（mergeLegacyImageDir）
    /// 按捕获账号算目标目录。
    static func directory(forAccount accountId: Int?) -> URL? {
        _ = accountId
        guard let base = BearyPaths.restoredStoreRoot else { return nil }
        let dir = base.appendingPathComponent("\(directoryName)_-1", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.ensureDirectory(at: dir)
        }
        // D1：备份完整草稿——图片目录不再排除备份，文字与图片整份草稿都可备份。
        return dir
    }

    /// 文件名白名单：只接受 newFileName 产出的 UUID + .jpg，及 thumbFileName
    /// 派生的 <uuid>_t.jpg，及 videoFileName 派生的 <uuid>.mov；其余（含 ../、/
    /// 等路径穿越名）一律拒绝，返回 nil。
    /// 另校验最终路径仍在草稿目录内（standardized 前缀比对），双重兜底。
    static func fileURL(for name: String) -> URL? {
        return fileURL(for: name, accountId: BearyDraftStore.currentAccountId)
    }

    /// 捕获账号版（内部可见：BearyDraftStore 的归一化在后台写任务内
    /// 按捕获账号查图；其余调用方仍用 fileURL(for:) 读当前账号）。
    static func fileURL(for name: String, accountId: Int?, createDirectory: Bool = true) -> URL? {
        guard isAllowedDraftFileName(name) else { return nil }
        let path = createDirectory ? directory(forAccount: accountId)
            : BearyPaths.restoredStoreRoot?.appendingPathComponent("\(directoryName)_-1", isDirectory: true)
        guard let dir = path else { return nil }
        let url = dir.appendingPathComponent(name)
        let dirPath = dir.standardized.path
        let filePath = url.standardized.path
        guard filePath.hasPrefix(dirPath + "/") else { return nil }
        return url
    }

    private static func isAllowedDraftFileName(_ name: String) -> Bool {
        // UUID：8-4-4-4-12 位十六进制（大小写均可，UUID().uuidString 为大写）。
        let uuid = "[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}"
        // 媒体迁移片4：补视频日记的 .mp4 与 _poster.jpg——
        // 缺这两项时 saveDiaryVideo／diaryVideoFileURL 恒返
        // nil，本地组装（发布待同步／编辑保存）永远读不到
        // 视频文件。
        let pattern = "^(?:\(uuid)\\.jpg|\(uuid)_t\\.jpg|\(uuid)\\.mov|\(uuid)\\.mp4|\(uuid)_poster\\.jpg|\(uuid)\\.orig)$"
        return name.range(of: pattern, options: .regularExpression) != nil
    }

    /// B1：实况视频文件名由静图文件名派生：<uuid>.jpg → <uuid>.mov（同 stem，
    /// deletePair/sweep 按静图名即可找到视频文件，不另记映射）。
    static func videoFileName(for fullName: String) -> String {
        if fullName.hasSuffix(".jpg") {
            return String(fullName.dropLast(4)) + ".mov"
        }
        return fullName + ".mov"
    }

    /// New Live Photo admission requires both still/thumbnail and MOV.
    /// The isolated new still name is not exposed to any draft until both
    /// writes succeed. On MOV failure delete only this unadopted pair.
    static func commitLivePair(saveStill: () -> String?, saveVideo: (String) -> String?,
                               discard: (String) -> Void) -> (still: String, video: String)? {
        guard let still = saveStill() else { return nil }
        guard let video = saveVideo(still) else {
            discard(still)
            return nil
        }
        return (still, video)
    }

    /// B1：实况 mov 落盘（原子写；失败返回 nil，调用方不得以静图成功）。
    /// 文件名由静图名派生，与静图一一对应。
    static func saveVideo(data: Data, forStill fullName: String) -> String? {
        saveVideo(data: data, forStill: fullName, accountId: BearyDraftStore.currentAccountId)
    }

    /// 捕获账号版（实况同裁后台落盘用）：路径只由入队时捕获的
    /// 账号决定，不读全局当前账号，与 videoData 捕获版同口径。
    static func saveVideo(data: Data, forStill fullName: String, accountId: Int?) -> String? {
        let name = videoFileName(for: fullName)
        guard let url = fileURL(for: name, accountId: accountId) else { return nil }
        do {
            try data.writeAtomically(to: url)
            return name
        } catch {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
    }

    /// B1：读回落盘的实况 mov（空文件按缺失计，调用方按“视频已丢”处理）。
    static func videoData(for name: String) -> Data? {
        return videoData(for: name, accountId: BearyDraftStore.currentAccountId)
    }

    /// 捕获账号版读视频：从指定账号的图片目录读，不读全局当前账号。
    static func videoData(for name: String, accountId: Int?) -> Data? {
        guard let url = fileURL(for: name, accountId: accountId),
              let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        return data
    }

    /// B1：删实况 mov（静图删文件时同调，见 deletePair）。
    static func deleteVideo(_ name: String) {
        deleteVideo(name, accountId: BearyDraftStore.currentAccountId)
    }

    /// 捕获账号版（后台删图专用）：路径只由入队时捕获的账号决定。
    static func deleteVideo(_ name: String, accountId: Int?) {
        guard let url = fileURL(for: name, accountId: accountId) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// 视频日记压缩产物落盘：mp4 与首帧封面 JPEG 一起落盘（原子写；
    /// 任一失败返回 nil，调用方按无本地文件降级，不静默谎称已存）。
    /// 文件名同 stem：<uuid>.mp4 与 <uuid>_poster.jpg（与图片对的
    /// <uuid>.jpg / <uuid>_t.jpg 同款派生口径）。
    static func saveDiaryVideo(data: Data, posterData: Data, forAccount accountId: Int?) -> (videoFile: String, posterFile: String, lease: BearyDraftMediaLeaseRegistry.Lease)? {
        let stem = UUID().uuidString
        let videoFile = stem + ".mp4"
        let posterFile = stem + "_poster.jpg"
        let lease = mediaLeases.acquire([videoFile, posterFile])
        guard let videoURL = fileURL(for: videoFile, accountId: accountId),
              let posterURL = fileURL(for: posterFile, accountId: accountId) else { return nil }
        do {
            try data.writeAtomically(to: videoURL)
            try posterData.writeAtomically(to: posterURL)
            return (videoFile, posterFile, lease)
        } catch {
            try? FileManager.default.removeItem(at: videoURL)
            try? FileManager.default.removeItem(at: posterURL)
            return nil
        }
    }

    /// 视频原图直通产物落盘：源文件整文件拷进草稿目录（不读进内存、不转码，
    /// HDR 原样保留）＋首帧封面 JPEG 一起落盘（原子写；任一失败返回 nil，
    /// 调用方按无本地文件降级，不静默谎称已存）。
    /// 文件名同 stem：<uuid>.<mov|mp4> 与 <uuid>_poster.jpg。
    static func saveDiaryVideoOriginalFile(sourceURL: URL, posterData: Data, fileExtension: String,
        forAccount accountId: Int?, clearTicket: BearyLocalClearDurableState.LocalMutationTicket?,
        admitted: () -> Bool)
        -> (videoFile: String, posterFile: String, lease: BearyDraftMediaLeaseRegistry.Lease,
            video: VideoFileFingerprint, poster: VideoFileFingerprint, discard: () -> Void)? {
        guard BearyLocalClearDurableState.acceptsLocalMutation(clearTicket) else { return nil }
        let stem = UUID().uuidString
        let ext = fileExtension.lowercased() == "mp4" ? "mp4" : "mov"
        let videoFile = stem + "." + ext
        let posterFile = stem + "_poster.jpg"
        let stagedPoster = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do { try posterData.writeAtomically(to: stagedPoster) } catch { return nil }
        guard let poster = VideoFileFingerprint.read(stagedPoster) else { return nil }
        defer { poster.discardIfCurrent(at: stagedPoster) }
        // sourceURL is the caller-owned prepared temporary video. The caller
        // already retires it regardless of result. Only the final two moves
        // and cleanup of our unique destinations belong to this claim.
        return BearyLocalClearDurableState.withLocalMutation(clearTicket) {
            let lease = mediaLeases.acquire([videoFile, posterFile])
            guard let videoURL = fileURL(for: videoFile, accountId: accountId),
                  let posterURL = fileURL(for: posterFile, accountId: accountId),
                  let video = VideoFileFingerprint.read(sourceURL),
                  poster == VideoFileFingerprint.read(stagedPoster), admitted() else { return nil }
            do {
                try FileManager.default.moveItem(at: sourceURL, to: videoURL)
                guard let installedVideo = video.afterMove(to: videoURL) else { return nil }
                do {
                    try FileManager.default.moveItem(at: stagedPoster, to: posterURL)
                    guard let installedPoster = poster.afterMove(to: posterURL) else {
                        installedVideo.discardIfCurrent(at: videoURL)
                        return nil
                    }
                    return (videoFile, posterFile, lease, installedVideo, installedPoster, {
                        installedVideo.discardIfCurrent(at: videoURL)
                        installedPoster.discardIfCurrent(at: posterURL)
                    })
                } catch {
                    installedVideo.discardIfCurrent(at: videoURL)
                    return nil
                }
            } catch { return nil }
        } ?? nil
    }

    /// 视频日记本地文件 URL（分片上传按片流式读盘用；文件不存在返 nil）。
    static func diaryVideoFileURL(for name: String, accountId: Int?) -> URL? {
        guard let url = fileURL(for: name, accountId: accountId, createDirectory: false),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    /// Cheap identity check for a validated immutable pair. ctime catches
    /// overwrites even when an old mtime and the same size are restored.
    struct VideoFileFingerprint: Equatable {
        let device: Int64
        let inode: UInt64
        let bytes: Int64
        let modifiedSeconds: Int64
        let modifiedNanos: Int64
        let changedSeconds: Int64
        let changedNanos: Int64

        // A rename changes ctime. Require the same inode and unchanged
        // content attributes, then pin the complete post-move fingerprint.
        func afterMove(to url: URL) -> Self? {
            guard let now = Self.read(url), device == now.device, inode == now.inode,
                  bytes == now.bytes, modifiedSeconds == now.modifiedSeconds,
                  modifiedNanos == now.modifiedNanos else { return nil }
            return now
        }

        func discardIfCurrent(at url: URL) {
            if Self.read(url) == self { _ = unlink(url.path) }
        }

        static func read(_ url: URL) -> Self? {
            var metadata = stat()
            guard url.path.withCString({ Darwin.lstat($0, &metadata) }) == 0,
                  metadata.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
                  metadata.st_size > 0 else { return nil }
            return Self(device: Int64(metadata.st_dev), inode: UInt64(metadata.st_ino),
                bytes: Int64(metadata.st_size), modifiedSeconds: Int64(metadata.st_mtimespec.tv_sec),
                modifiedNanos: Int64(metadata.st_mtimespec.tv_nsec), changedSeconds: Int64(metadata.st_ctimespec.tv_sec),
                changedNanos: Int64(metadata.st_ctimespec.tv_nsec))
        }
    }

    struct VideoPairTicket: Equatable {
        let videoURL: URL
        let posterURL: URL
        let duration: Int
        let video: VideoFileFingerprint
        let poster: VideoFileFingerprint
        var measuredSeconds: TimeInterval?

        func isCurrent() -> Bool {
            VideoFileFingerprint.read(videoURL) == video && VideoFileFingerprint.read(posterURL) == poster
        }
    }

    private static func localPairTicket(_ video: BearyDraftVideoItem, accountId: Int?) -> VideoPairTicket? {
        guard let duration = video.duration, duration >= 0, let name = video.localFile,
              let poster = video.posterFile,
              let url = diaryVideoFileURL(for: name, accountId: accountId),
              let posterURL = diaryVideoFileURL(for: poster, accountId: accountId),
              let videoFingerprint = VideoFileFingerprint.read(url),
              let posterFingerprint = VideoFileFingerprint.read(posterURL) else { return nil }
        return VideoPairTicket(videoURL: url, posterURL: posterURL, duration: duration,
            video: videoFingerprint, poster: posterFingerprint)
    }

    /// Actual media validation is a background operation. The ticket is
    /// minted only if the exact two files remain unchanged across validation.
    static func validatedVideoIntent(_ video: BearyDraftVideoItem?, accountId: Int?)
        -> (intent: BearyDraftVideoRecovery.Intent, ticket: VideoPairTicket?) {
        guard let video else { return (.none, nil) }
        if video.localFile == nil && video.posterFile == nil {
            return (BearyDraftVideoRecovery.intent(video, hasLocalVideo: false, hasLocalPoster: false), nil)
        }
        guard var ticket = localPairTicket(video, accountId: accountId),
              let seconds = measuredVideoPairDuration(videoURL: ticket.videoURL, posterURL: ticket.posterURL,
                                                      expectedDuration: ticket.duration),
              ticket.isCurrent() else { return (.unresolved, nil) }
        ticket.measuredSeconds = seconds
        return (BearyDraftVideoRecovery.intent(video, hasLocalVideo: true, hasLocalPoster: true), ticket)
    }

    static func videoIntent(_ video: BearyDraftVideoItem?, accountId: Int?) -> BearyDraftVideoRecovery.Intent {
        validatedVideoIntent(video, accountId: accountId).intent
    }

    /// Main-thread presentation/publish gate: no AVAsset load, no decoding.
    static func ticketVideoIntent(_ video: BearyDraftVideoItem?, accountId: Int?,
                                  ticket: VideoPairTicket?) -> BearyDraftVideoRecovery.Intent {
        guard let video else { return .none }
        if video.localFile == nil && video.posterFile == nil {
            return BearyDraftVideoRecovery.intent(video, hasLocalVideo: false, hasLocalPoster: false)
        }
        guard let ticket, var current = localPairTicket(video, accountId: accountId) else { return .unresolved }
        current.measuredSeconds = ticket.measuredSeconds
        guard current == ticket else { return .unresolved }
        return BearyDraftVideoRecovery.intent(video, hasLocalVideo: true, hasLocalPoster: true)
    }

    static func validVideoPair(videoURL: URL, posterURL: URL, expectedDuration: Int? = nil) -> Bool {
        measuredVideoPairDuration(videoURL: videoURL, posterURL: posterURL, expectedDuration: expectedDuration) != nil
    }

    private static func measuredVideoPairDuration(videoURL: URL, posterURL: URL,
                                                   expectedDuration: Int?) -> TimeInterval? {
        guard videoURL.isFileURL, posterURL.isFileURL,
              ["mov", "mp4"].contains(videoURL.pathExtension.lowercased()),
              posterURL.lastPathComponent == videoURL.deletingPathExtension().lastPathComponent + "_poster.jpg"
        else { return nil }
        for url in [videoURL, posterURL] {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true,
                  (values.fileSize ?? 0) > 0 else { return nil }
        }
        let asset = AVURLAsset(url: videoURL, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let seconds = CMTimeGetSeconds(asset.duration)
        guard seconds.isFinite, seconds > 0 else { return nil }
        if let expectedDuration {
            // Durations are saved rounded to seconds. Permit minor encoding
            // drift, but do not certify a missing/zeroed historical duration.
            if expectedDuration < 0 || abs(seconds - Double(expectedDuration)) > 1
                || (expectedDuration == 0 && seconds >= 0.55) { return nil }
        }
        guard !asset.tracks(withMediaType: .video).isEmpty,
              let source = CGImageSourceCreateWithURL(posterURL as CFURL, nil),
              let sourceType = CGImageSourceGetType(source), sourceType as String == "public.jpeg",
              CGImageSourceCreateThumbnailAtIndex(source, 0,
                  [kCGImageSourceCreateThumbnailFromImageAlways: true,
                   kCGImageSourceThumbnailMaxPixelSize: 32] as CFDictionary) != nil else { return nil }
        return seconds
    }

    /// 读回落盘的视频日记 mp4（空文件按缺失计，调用方按“视频已丢”处理）。
    static func diaryVideoData(for name: String, accountId: Int?) -> Data? {
        guard let url = fileURL(for: name, accountId: accountId),
              let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        return data
    }

    /// 读回落盘的视频日记封面图（恢复视频行预览用）。
    static func diaryVideoPosterImage(for name: String, accountId: Int?) -> UIImage? {
        return image(for: name, accountId: accountId)
    }

    /// 删视频日记本地文件（mp4 与封面 JPEG 一起删；已上传项的服务端
    /// key 不动，孤 key 残留与图片同款已知可接受项）。
    static func deleteDiaryVideo(videoFile: String?, posterFile: String?, accountId: Int?) {
        if let videoFile = videoFile {
            delete(videoFile, accountId: accountId)
        }
        if let posterFile = posterFile {
            delete(posterFile, accountId: accountId)
        }
    }

    /// Successful publish/discard is not ownership proof for the shared
    /// directory. Another durable draft/checkpoint or live editor may still
    /// own the same video. Leave any referenced pair to the later sweep.
    static func deleteDiaryVideoIfUnreferencedAsync(_ names: [String], accountId: Int?) {
        let candidates = Set(names)
        guard !candidates.isEmpty else { return }
        BearyDraftStore.ioQueue.async {
            BearyDraftStore.withStrictReferencedLocalFiles(forAccount: accountId) { referenced in
                guard referenced.isDisjoint(with: candidates) else { return }
                mediaLeases.withUnleasedFiles(candidates) {
                    for name in candidates { delete(name, accountId: accountId) }
                }
            }
        }
    }

    /// 原图文件名由静图文件名派生：<uuid>.jpg → <uuid>.orig（同 stem，
    /// deletePair/sweep 按静图名即可找到原图文件，不另记映射）。
    static func originalFileName(for fullName: String) -> String {
        if fullName.hasSuffix(".jpg") {
            return String(fullName.dropLast(4)) + ".orig"
        }
        return fullName + ".orig"
    }

    /// 原图原始字节落盘（不转码；原子写；失败返回 nil，调用方按无原图降级，
    /// 不静默谎称已存）。文件名由静图名派生，与静图一一对应。
    static func saveOriginal(data: Data, forStill fullName: String) -> String? {
        saveOriginal(data: data, forStill: fullName, accountId: BearyDraftStore.currentAccountId)
    }

    /// 捕获账号版（裁剪后台落盘专用）：.orig 与静图落进同一账号桶。
    static func saveOriginal(data: Data, forStill fullName: String, accountId: Int?) -> String? {
        let name = originalFileName(for: fullName)
        guard let url = fileURL(for: name, accountId: accountId) else { return nil }
        do {
            try data.writeAtomically(to: url)
            return name
        } catch {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
    }

    /// 读回落盘的原图原始字节（文件不存在返 nil）。
    static func originalData(for name: String, accountId: Int? = BearyDraftStore.currentAccountId) -> Data? {
        guard let url = fileURL(for: name, accountId: accountId, createDirectory: false) else { return nil }
        return try? Data(contentsOf: url)
    }

    /// 原图文件是否存在（恢复时判定 .orig 是否还在，不读整文件）。
    static func originalExists(_ name: String) -> Bool {
        guard let url = fileURL(for: name) else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    /// 删原图文件（静图删文件时同调，见 deletePair）。
    static func deleteOriginal(_ name: String) {
        deleteOriginal(name, accountId: BearyDraftStore.currentAccountId)
    }

    /// 捕获账号版（后台删图专用）：路径只由入队时捕获的账号决定。
    static func deleteOriginal(_ name: String, accountId: Int?) {
        guard let url = fileURL(for: name, accountId: accountId) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    static func newFileName() -> String {
        return UUID().uuidString + ".jpg"
    }

    /// 缩略图文件名由原图文件名派生：<uuid>.jpg → <uuid>_t.jpg。
    static func thumbFileName(for fullName: String) -> String {
        if fullName.hasSuffix(".jpg") {
            return String(fullName.dropLast(4)) + "_t.jpg"
        }
        return fullName + "_t"
    }

    /// 原图与缩略图一起落盘；任一失败返回 nil（调用方按无本地文件降级处理）。
    /// G19：双写任一失败即删已写的一半，不留孤文件供后续误认已保存。
    static func save(fullData: Data, thumbData: Data) -> String? {
        return save(fullData: fullData, thumbData: thumbData, forAccount: BearyDraftStore.currentAccountId)
    }

    /// A6：捕获账号版落盘——原图与缩略图路径一律用选图时捕获的账号解析，
    /// 后台执行中不再重读 currentAccountId；切号刚好遇上图片准备时，
    /// 两份文件仍落进同一账号桶，不与文字草稿的归属错开。
    static func save(fullData: Data, thumbData: Data, forAccount accountId: Int?) -> String? {
        let fullName = newFileName()
        let thumbName = thumbFileName(for: fullName)
        guard let fullURL = fileURL(for: fullName, accountId: accountId), let thumbURL = fileURL(for: thumbName, accountId: accountId) else { return nil }
        do {
            try fullData.writeAtomically(to: fullURL)
            try thumbData.writeAtomically(to: thumbURL)
            // D1：单文件不再排除备份；saveAll 原子替换的新文件备份属性随系统默认即可。
            return fullName
        } catch {
            try? FileManager.default.removeItem(at: fullURL)
            try? FileManager.default.removeItem(at: thumbURL)
            return nil
        }
    }

    /// B4：复用已落盘的原图 + 缩略图字节（重试/续传不再重新编码）——两份文件
    /// 都齐且原图可读出像素尺寸时直接返回已有字节；缺任一文件、读不出或
    /// 尺寸非法时返回 nil，调用方走现有编码兜底（旧草稿缺文件即此路）。
    /// 尺寸用 CGImageSource 只读图片头，不解码像素；返回的宽高即磁盘 JPEG
    /// 的实际像素，与 jpegData 上报口径一致。
    static func existingPreparedJPEG(fullName: String, accountId: Int?) -> (full: (data: Data, w: Int, h: Int), thumb: Data)? {
        guard let fullURL = fileURL(for: fullName, accountId: accountId),
              let thumbURL = fileURL(for: thumbFileName(for: fullName), accountId: accountId),
              let fullData = try? Data(contentsOf: fullURL),
              let thumbData = try? Data(contentsOf: thumbURL),
              !fullData.isEmpty, !thumbData.isEmpty,
              let source = CGImageSourceCreateWithData(fullData as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0 else { return nil }
        return (full: (data: fullData, w: w, h: h), thumb: thumbData)
    }

    /// Read only the exact confirmed local pair, without directory
    /// creation, original-data access, or re-encoding. The small thumbnail
    /// is a UI fallback, never a substitute for original media bytes.
    static func boundedPreparedPreview(fullName: String) -> UIImage? {
        guard fullName.hasSuffix(".jpg"), isAllowedDraftFileName(fullName),
              let base = BearyPaths.restoredStoreRoot else { return nil }
        let dir = base.appendingPathComponent("\(directoryName)_-1", isDirectory: true)
        return BearyPickerPreviewBudget.decodePreparedPair(full: dir.appendingPathComponent(fullName),
            thumb: dir.appendingPathComponent(thumbFileName(for: fullName)))
    }

    /// 可读性校验（归一化用）：只读图片头判定宽高合法，不解码像素；
    /// 文件为空、损坏/截断、非图片一律返回 false。
    /// 与 existingPreparedJPEG 同款 CGImageSource 只读头口径，本处不读
    /// 全文件字节、不要求缩略图齐全——归一化每次读库都走，须轻。
    static func isImageReadable(at url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(source) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0 else { return false }
        return true
    }

    static func image(for name: String) -> UIImage? {
        return image(for: name, accountId: BearyDraftStore.currentAccountId)
    }

    /// 捕获账号版读图：从指定账号的图片目录读，不读全局当前账号。
    static func image(for name: String, accountId: Int?) -> UIImage? {
        guard let url = fileURL(for: name, accountId: accountId) else { return nil }
        return UIImage(contentsOfFile: url.path)
    }

    static func delete(_ name: String) {
        delete(name, accountId: BearyDraftStore.currentAccountId)
    }

    /// 捕获账号版（后台删图专用）：路径只由入队时捕获的账号决定，
    /// 执行中不再重读 currentAccountId（与 BearyDraftStore.deleteAsync 同款）。
    static func delete(_ name: String, accountId: Int?) {
        guard let url = fileURL(for: name, accountId: accountId) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    static func deletePair(fullName: String) {
        deletePair(fullName: fullName, accountId: BearyDraftStore.currentAccountId)
    }

    /// 捕获账号版（后台删图专用）。
    static func deletePair(fullName: String, accountId: Int?) {
        delete(fullName, accountId: accountId)
        delete(thumbFileName(for: fullName), accountId: accountId)
        // B1：同 stem 的实况 mov 一并删（无视频的静图派生名不存在，删动作空转）。
        deleteVideo(videoFileName(for: fullName), accountId: accountId)
        // 原图 .orig 一并删（无原图的静图派生名不存在，删动作空转）。
        deleteOriginal(originalFileName(for: fullName), accountId: accountId)
    }

    /// P2-11 后台删图：主线程只捕获账号与文件名，实际删除走
    /// BearyDraftStore.ioQueue（与草稿记录读写同一串行队列），退场／
    /// onPublished／onUpdated／onCancelled 不再等删图完成（最多 9 图 ×
    /// 原图＋缩略图＝18 次 removeItem，原先全堵在退场开始之前）。
    /// 删前按 sweep(keeping:) 同款口径核对引用：读捕获账号全部草稿记录的
    /// localFile 并集，仍被引用的文件跳过不删；excludingDraftId 的那篇除外——
    /// 它的记录正在同批删除／重写，内存态里待删文件已不在其引用中，不因
    /// 磁盘记录尚未落盘而把本次删除漏掉。失败不回调、不 toast：删图只是
    /// 收尾清理，残留文件由下次 restoreDraft 的 sweep 回收；调用方不得
    /// 依赖删完时序。
    static func deletePairsIfUnreferencedAsync(_ names: [String], excludingDraftId: String? = nil, forAccount accountId: Int? = BearyDraftStore.currentAccountId) {
        deletePairsIfUnreferencedAsync(names, excludingDraftId: excludingDraftId, forAccount: accountId,
                                        clearTicket: BearyLocalClearDurableState.captureLocalMutation())
    }

    static func deletePairsIfUnreferencedAsync(_ names: [String], excludingDraftId: String? = nil,
                                               forAccount accountId: Int?, clearTicket: BearyLocalClearDurableState.LocalMutationTicket?) {
        let candidates = Array(Set(names)).filter { !$0.isEmpty }
        guard !candidates.isEmpty else { return }
        BearyDraftStore.ioQueue.async {
            _ = BearyLocalClearDurableState.withLocalMutation(clearTicket) {
                deletePairsIfUnreferenced(candidates, accountId: accountId, excludingDraftId: excludingDraftId)
            }
        }
    }

    /// ioQueue 内执行：核对引用后删原图＋缩略图对。只供 ioQueue 任务调，
    /// 调用方不得在主线程同步调（会读盘＋删文件，堵退场）。
    /// 第 11 轮审计 02：引用并集 = 全部普通草稿 + 全部编辑检查点（同账号，
    /// 见 withStrictReferencedLocalFiles）；草稿库读失败或任一检查点读失败时本轮
    /// 不删（宁留残留文件，不误删检查点图片——残留由下次清理回收）。
    private static func deletePairsIfUnreferenced(_ names: [String], accountId: Int?, excludingDraftId: String?) {
        // Never exclude the last durable version before its replacement is
        // written. Remaining bytes are swept after the new reference commits.
        _ = excludingDraftId
        BearyDraftStore.withStrictReferencedLocalFiles(forAccount: accountId) { referenced in
            for name in names where !referenced.contains(name) {
                let pair = Set([name, thumbFileName(for: name), videoFileName(for: name), originalFileName(for: name)])
                guard referenced.isDisjoint(with: pair) else { continue }
                mediaLeases.withUnleasedFiles(pair) { deletePair(fullName: name, accountId: accountId) }
            }
        }
    }

    /// 清理无主文件：只保留给定引用的原图与缩略图（调用方须传入全部草稿＋
    /// 全部编辑检查点的引用并集，见 withStrictReferencedLocalFiles；只传当前篇会误删
    /// 其他篇与检查点的图片，见编辑器 restoreDraft）。
    /// 第九轮 07：刚落盘的新图可能在草稿写库之前（图片准备走独立队列，落盘与
    /// 写库之间有窗口），引用集合里还没有它；保护期内的文件一律不删——孤文件
    /// 晚一轮清理无害，误删新图有害。读属性失败时也跳过（不删），下轮再清。
    private static let sweepGracePeriod: TimeInterval = 60
    static func sweep(keeping referencedFullNames: Set<String>) {
        sweep(keeping: referencedFullNames, accountId: BearyDraftStore.currentAccountId)
    }

    /// 捕获账号版清理无主文件：只清指定账号目录内的无主文件，不碰其他账号目录。
    static func sweep(keeping referencedFullNames: Set<String>, accountId: Int?) {
        guard let dir = directory(forAccount: accountId) else { return }
        let currentRefs = referencedFullNames.union(mediaLeases.referencedNames)
        for name in sweepCandidates(in: dir, keeping: currentRefs) {
            mediaLeases.withUnleasedFiles([name]) { delete(name, accountId: accountId) }
        }
    }

    /// Pure sweep decision over a caller-provided directory; production and
    /// synthetic fixtures share the same grace-period/reference policy.
    static func sweepCandidates(in dir: URL, keeping referencedFullNames: Set<String>) -> [String] {
        var keep = Set<String>()
        for name in referencedFullNames {
            keep.insert(name)
            keep.insert(thumbFileName(for: name))
            // B1：同 stem 的实况 mov 与静图同留（只留静图会误删待传视频）。
            keep.insert(videoFileName(for: name))
            // 原图 .orig 与静图同留（只留静图会误删待确认的原图）。
            keep.insert(originalFileName(for: name))
        }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return [] }
        let now = Date()
        var candidates: [String] = []
        for name in names {
            if !keep.contains(name) {
                // 读属性失败时也跳过（不删），下轮再清。
                guard let modified = FileManager.default.modificationDate(at: dir.appendingPathComponent(name)) else { continue }
                if now.timeIntervalSince(modified) < sweepGracePeriod {
                    continue
                }
                candidates.append(name)
            }
        }
        return candidates
    }

    /// 审计 A 批：一次性幂等 sweep，清除存量旧图的 isExcludedFromBackup 属性。
    /// #96 之前旧代码在目录与每个文件上都设了排除属性，#96 只删了设置动作；
    /// 同卷 moveItem 保留 xattr，旧图迁入新账号目录后仍被排除备份。本函数
    /// 遍历全部 beary_draft_images* 目录，只对当前确实带有该属性的文件清属性
    /// （#96 之后的新文件从不设该属性，读值即 false、不写不动）；成功后写完成
    /// 标记，后续 setAccount 直接跳过；任一文件失败则不写标记，下次登录再试。
    static func sweepClearExcludedFromBackupIfNeeded() {
        let flagKey = "bearyDraftBackupAttrSweepDone"
        guard UserDefaults.standard.bool(forKey: flagKey) == false else { return }
        guard let base = BearyPaths.restoredStoreRoot else { return }
        let names = FileManager.default.fileNames(in: base)
        var failed = false
        for name in names where name == directoryName || name.hasPrefix(directoryName + "_") {
            let dir = base.appendingPathComponent(name, isDirectory: true)
            let files = FileManager.default.fileNames(in: dir)
            for file in files {
                var url = dir.appendingPathComponent(file)
                guard let values = try? url.resourceValues(forKeys: [.isExcludedFromBackupKey]),
                      values.isExcludedFromBackup == true else { continue }
                do {
                    var newValues = URLResourceValues()
                    newValues.isExcludedFromBackup = false
                    try url.setResourceValues(newValues)
                } catch {
                    failed = true
                }
            }
        }
        if !failed {
            UserDefaults.standard.set(true, forKey: flagKey)
        }
    }
}
