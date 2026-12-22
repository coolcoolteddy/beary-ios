import UIKit
import Photos
import PhotosUI
import CryptoKit
import AVFoundation
import ImageIO

// ===== 实况（Live Photos）App 端 =====
// 统一对接口径（与后端并行分支一致）：
// - 静态图仍走现行 /beary/api/images/upload（dataUrl + 缩略图）；实况视频
//   随静态图一起传，附带 videoDataUrl（mov，video/quicktime），后端把视频存
//   R2，key = 静态图 key + "_live"，回包多一个 live_key。
// - 日记新建/编辑 payload 在 images 数组之外加 live_videos：{"<静态图key>": "<视频key>"}，
//   无实况的图不出现在映射里；读接口 entry.live_videos 同样是这个映射，旧纯
//   静态图日记 live_videos 为空/缺失，按无实况处理。
// - 视频访问权限与静态图同口径：同一 /beary/api/images/<key> 端口、同一会话
//   cookie，私密图仅作者与 id=1 可看，公开图按现行公开口径（服务端判定，
//   App 端不另做权限判断，不把视频 URL 拼到别处）。
// 显示口径：卡片/详情/灯箱里实况图平时仍显示原静态帧（原 UIImageView 一字
// 不动），本覆盖层只在实况就绪后才显现（其静态帧即服务端原图，与槽位图同
// 内容），长按播实况；点图进灯箱等原有交互不动（长按后的抬手点按由调用方
// 凭 suppressTapUntil 压住一次，见各调用点）。
// 标识对齐（实况不播根因，2026-11-06）：服务端静帧是重编码后上传的 JPEG
// （BearyImagePrep.jpegData：UIGraphicsImageRenderer 重绘 + UIImage.jpegData），
// 元数据全丢，包括 Live Photo 配对用的 content identifier；视频是
// PHAssetResource 导出的原始 MOV，仍带原始标识。PHLivePhoto.request 要求
// 两者标识一致，否则返回 nil——组装前把视频的标识写进静帧 JPEG
// （MakerApple 字典 key "17"），再调 request；已上传的老图也因此能播，
// 不用重传、不改上传接口与服务端。

enum BearyLivePhoto {
    /// App 端实况视频单条上限：10MB（原始 mov 大小，base64 之前算）。
    /// iOS 实况视频通常 2–5MB，10MB 覆盖绝大多数；超限在选图时直接拒收
    /// （toast 说明、不进图片条），不静默降级为静态图。
    static let maxVideoBytes = 10 * 1024 * 1024
    /// 实况元数据加载限时 5 秒（可复用资源 27 遍 B-A3）：剥位置元数据与读
    /// content identifier 两处信号量等待共用；导出等待 30 秒语义不同，不并入。
    static let livePhotoLoadTimeout: TimeInterval = 5

    static func videoDataURL(_ data: Data) -> String {
        return BearyImagePrep.dataURL(data, mimeType: "video/quicktime")
    }

    /// R12C：上传前清掉实况视频里的 GPS 位置元数据。拍摄时开了定位，
    /// MOV 文件级 QuickTime 元数据里会带 com.apple.quicktime.location.ISO6709；
    /// 原始字节原样上传会把经纬度存上服务端，违背 Info.plist「日记本身只保存
    /// 地点文字、不保存经纬度」的承诺。只删位置项，其余元数据（尤其 Live Photo
    /// 配对用的 content-identifier）原样保留，否则下载回来组装不成实况。
    /// 无位置项时原样返回，不重写；剥离失败返回 nil，调用方按读取失败处理，
    /// 不把带 GPS 的原始字节发出。AVAssetExportSession passthrough 只重写
    /// 容器、不重编码音视频轨。
    static func videoDataByStrippingLocation(_ data: Data) -> Data? {
        let tmpDir = BearyPaths.temporary
        let inputURL = tmpDir.appendingPathComponent("beary-live-strip-in-\(UUID().uuidString).mov")
        let outputURL = tmpDir.appendingPathComponent("beary-live-strip-out-\(UUID().uuidString).mov")
        defer {
            try? FileManager.default.removeItem(at: inputURL)
            try? FileManager.default.removeItem(at: outputURL)
        }
        do {
            try data.writeAtomically(to: inputURL)
        } catch {
            return nil
        }
        let asset = AVURLAsset(url: inputURL)
        let loadSemaphore = DispatchSemaphore(value: 0)
        asset.loadValuesAsynchronously(forKeys: ["metadata"]) {
            loadSemaphore.signal()
        }
        guard loadSemaphore.wait(timeout: .now() + livePhotoLoadTimeout) == .success else { return nil }
        var loadError: NSError?
        guard asset.statusOfValue(forKey: "metadata", error: &loadError) == .loaded else { return nil }
        let kept = asset.metadata.filter { !isLocationMetadataItem($0) }
        guard kept.count != asset.metadata.count else {
            // 无位置项：原样返回，不重写（本轮新选的图走这里居多）。
            return data
        }
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else { return nil }
        session.outputURL = outputURL
        session.outputFileType = .mov
        session.metadata = kept
        let exportSemaphore = DispatchSemaphore(value: 0)
        session.exportAsynchronously {
            exportSemaphore.signal()
        }
        guard exportSemaphore.wait(timeout: .now() + 30) == .success,
              session.status == .completed else {
            session.cancelExport()
            return nil
        }
        guard let stripped = try? Data(contentsOf: outputURL), !stripped.isEmpty else { return nil }
        return stripped
    }

    /// 实况视频同裁（2026-12-19 Li 定）：静图裁剪框（显示空间归一化
    /// 坐标，Mantis CropInfo.cropRegion）原样套到配对视频逐帧裁，
    /// 裁后仍是实况，不再变静态。口径：
    /// - 全分辨率重编码（HighestQuality、renderSize 为裁后显示尺寸、
    ///   不缩边），色彩标记（primaries／transfer／matrix）从源轨
    ///   format description 抄到 videoComposition；导出后回读校验
    ///   content-identifier 与源一致、色彩标记未丢、HDR 源仍是
    ///   HEVC、源有 timed metadata 轨时导出仍有——任一不符返回
    ///   nil，调用方回落既有「裁后变静态」确认弹窗，不静默降级、
    ///   不把组装不成的实况留下来。
    /// - 静图与视频显示宽高比对不上（差 1% 以上）、clean aperture
    ///   与 naturalSize 不一致、任一轨起始时间非零、裁框过小，
    ///   一律返回 nil 走同一回落，不猜映射。
    /// - 音频轨全量复制；文件级元数据只删位置项（同剥离口径），
    ///   content-identifier 原值保留，静图侧组装时凭它盖章配对。
    /// 同步阻塞（信号量等导出），只能在后台队列调。
    static func croppedVideoData(_ data: Data, normalizedRect: CGRect, stillAspectRatio: CGFloat) -> Data? {
        guard normalizedRect.width > 0, normalizedRect.height > 0,
              stillAspectRatio > 0 else { return nil }
        let rect = normalizedRect.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard rect.width > 0.02, rect.height > 0.02 else { return nil }
        let tmpDir = BearyPaths.temporary
        let inputURL = tmpDir.appendingPathComponent("beary-live-crop-in-\(UUID().uuidString).mov")
        let outputURL = tmpDir.appendingPathComponent("beary-live-crop-out-\(UUID().uuidString).mov")
        defer {
            try? FileManager.default.removeItem(at: inputURL)
            try? FileManager.default.removeItem(at: outputURL)
        }
        do {
            try data.writeAtomically(to: inputURL)
        } catch {
            return nil
        }
        let asset = AVURLAsset(url: inputURL)
        let loadSemaphore = DispatchSemaphore(value: 0)
        asset.loadValuesAsynchronously(forKeys: ["duration", "tracks", "metadata"]) {
            loadSemaphore.signal()
        }
        guard loadSemaphore.wait(timeout: .now() + livePhotoLoadTimeout) == .success else { return nil }
        var loadError: NSError?
        guard asset.statusOfValue(forKey: "tracks", error: &loadError) == .loaded,
              asset.statusOfValue(forKey: "duration", error: &loadError) == .loaded,
              let videoTrack = asset.tracks(withMediaType: .video).first else { return nil }
        // 轨起始非零时相对偏移（尤其 still-image-time）保不住，回落。
        for track in asset.tracks where CMTimeGetSeconds(track.timeRange.start) > 0.1 {
            return nil
        }
        let naturalSize = videoTrack.naturalSize
        guard naturalSize.width > 0, naturalSize.height > 0 else { return nil }
        if let cleanAperture = cleanApertureSize(of: videoTrack),
           abs(cleanAperture.width - naturalSize.width) > 1
            || abs(cleanAperture.height - naturalSize.height) > 1 {
            return nil
        }
        let displayRect = CGRect(origin: .zero, size: naturalSize)
            .applying(videoTrack.preferredTransform).standardized
        guard displayRect.width > 0, displayRect.height > 0 else { return nil }
        let videoAspect = displayRect.width / displayRect.height
        guard abs(videoAspect - stillAspectRatio) / stillAspectRatio < 0.01 else { return nil }
        // 裁框落到显示像素：原点与宽高都偶对齐（4:2:0 色度），
        // 只往内收不越界。
        let alignedMinX = (rect.minX * displayRect.width / 2).rounded(.down) * 2
        let alignedMinY = (rect.minY * displayRect.height / 2).rounded(.down) * 2
        let cropOrigin = CGPoint(
            x: displayRect.origin.x + alignedMinX,
            y: displayRect.origin.y + alignedMinY)
        let renderWidth = Int(((rect.maxX * displayRect.width - alignedMinX) / 2)
            .rounded(.down)) * 2
        let renderHeight = Int(((rect.maxY * displayRect.height - alignedMinY) / 2)
            .rounded(.down)) * 2
        guard renderWidth >= 16, renderHeight >= 16 else { return nil }
        guard let sourceIdentifier = contentIdentifier(of: asset) else { return nil }
        let sourceColor = colorTags(of: videoTrack)
        let sourceMetadataTrackCount = asset.tracks(withMediaType: .metadata).count

        let composition = AVMutableComposition()
        guard let compositionVideoTrack = composition.addMutableTrack(
            withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else { return nil }
        do {
            try compositionVideoTrack.insertTimeRange(
                videoTrack.timeRange, of: videoTrack, at: .zero)
            for audioTrack in asset.tracks(withMediaType: .audio) {
                guard let compositionAudioTrack = composition.addMutableTrack(
                    withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { return nil }
                try compositionAudioTrack.insertTimeRange(
                    audioTrack.timeRange, of: audioTrack, at: .zero)
            }
            // timed metadata（still-image-time）随轨复制，保配对时刻。
            for metadataTrack in asset.tracks(withMediaType: .metadata) {
                guard let compositionMetadataTrack = composition.addMutableTrack(
                    withMediaType: .metadata, preferredTrackID: kCMPersistentTrackID_Invalid) else { return nil }
                try compositionMetadataTrack.insertTimeRange(
                    metadataTrack.timeRange, of: metadataTrack, at: .zero)
            }
        } catch {
            return nil
        }
        let videoComposition = AVMutableVideoComposition()
        videoComposition.renderSize = CGSize(width: renderWidth, height: renderHeight)
        videoComposition.renderScale = 1
        if videoTrack.nominalFrameRate > 0 {
            videoComposition.frameDuration = CMTime(
                value: 1, timescale: CMTimeScale(videoTrack.nominalFrameRate.rounded()))
        } else if videoTrack.minFrameDuration.isValid,
                  CMTimeGetSeconds(videoTrack.minFrameDuration) > 0 {
            videoComposition.frameDuration = videoTrack.minFrameDuration
        } else {
            videoComposition.frameDuration = CMTime(value: 1, timescale: 30)
        }
        videoComposition.colorPrimaries = sourceColor.primaries
        videoComposition.colorTransferFunction = sourceColor.transfer
        videoComposition.colorYCbCrMatrix = sourceColor.matrix
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: videoTrack.timeRange.duration)
        let layerInstruction = AVMutableVideoCompositionLayerInstruction(
            assetTrack: compositionVideoTrack)
        // 显示空间裁剪：preferredTransform 把自然坐标送到显示坐标，
        // 再整体平移 -cropOrigin 落进 renderSize；只改 tx／ty，
        // 旋转与镜像部分原样保留（前置镜像视频同理）。
        var transform = videoTrack.preferredTransform
        transform.tx -= cropOrigin.x
        transform.ty -= cropOrigin.y
        layerInstruction.setTransform(transform, at: .zero)
        instruction.layerInstructions = [layerInstruction]
        videoComposition.instructions = [instruction]

        guard let session = AVAssetExportSession(
            asset: composition, presetName: AVAssetExportPresetHighestQuality) else { return nil }
        session.outputURL = outputURL
        session.outputFileType = .mov
        session.videoComposition = videoComposition
        if asset.statusOfValue(forKey: "metadata", error: &loadError) == .loaded {
            session.metadata = asset.metadata.filter { !isLocationMetadataItem($0) }
        }
        let exportSemaphore = DispatchSemaphore(value: 0)
        session.exportAsynchronously {
            exportSemaphore.signal()
        }
        guard exportSemaphore.wait(timeout: .now() + 60) == .success,
              session.status == .completed,
              let cropped = try? Data(contentsOf: outputURL), !cropped.isEmpty,
              cropped.count <= maxVideoBytes else {
            session.cancelExport()
            return nil
        }
        // 回读校验：配对标识、timed metadata、色彩／HDR 未降级。
        let exportedAsset = AVURLAsset(url: outputURL)
        let verifySemaphore = DispatchSemaphore(value: 0)
        exportedAsset.loadValuesAsynchronously(forKeys: ["tracks", "metadata"]) {
            verifySemaphore.signal()
        }
        guard verifySemaphore.wait(timeout: .now() + livePhotoLoadTimeout) == .success,
              exportedAsset.statusOfValue(forKey: "tracks", error: &loadError) == .loaded,
              let exportedTrack = exportedAsset.tracks(withMediaType: .video).first,
              contentIdentifier(of: exportedAsset) == sourceIdentifier else { return nil }
        if sourceMetadataTrackCount > 0,
           exportedAsset.tracks(withMediaType: .metadata).isEmpty {
            return nil
        }
        if hasStillImageTime(asset), !hasStillImageTime(exportedAsset) {
            return nil
        }
        let exportedColor = colorTags(of: exportedTrack)
        if let primaries = sourceColor.primaries, exportedColor.primaries != primaries {
            return nil
        }
        if let transfer = sourceColor.transfer, exportedColor.transfer != transfer {
            return nil
        }
        if let matrix = sourceColor.matrix, exportedColor.matrix != matrix {
            return nil
        }
        if isHDRTransfer(sourceColor.transfer),
           codecType(of: exportedTrack) != kCMVideoCodecType_HEVC {
            return nil
        }
        return cropped
    }

    /// 视频文件里的 Live Photo content identifier（文件级与轨级都扫，
    /// 与加载器组装时读法同口径）。
    static func contentIdentifier(of asset: AVAsset) -> String? {
        let wanted = AVMetadataIdentifier.quickTimeMetadataContentIdentifier.rawValue
        let candidates: [[AVMetadataItem]] = [asset.metadata] + asset.tracks.map { $0.metadata }
        for items in candidates {
            for item in items {
                let key = item.identifier?.rawValue ?? (item.key as? String) ?? ""
                if key == wanted, let value = item.stringValue, !value.isEmpty {
                    return value
                }
            }
        }
        return nil
    }

    /// timed metadata 里有没有 still-image-time（Live Photo 配对
    /// 时刻）：扫 metadata 轨的元数据项标识。
    private static func hasStillImageTime(_ asset: AVAsset) -> Bool {
        for track in asset.tracks(withMediaType: .metadata) {
            for item in track.metadata {
                let key = item.identifier?.rawValue ?? (item.key as? String) ?? ""
                if key.contains("still-image-time") {
                    return true
                }
            }
        }
        return false
    }

    private static func codecType(of track: AVAssetTrack) -> CMVideoCodecType? {
        for description in track.formatDescriptions {
            guard CFGetTypeID(description as CFTypeRef) == CMFormatDescriptionGetTypeID()
            else { continue }
            let desc = description as! CMFormatDescription
            return CMFormatDescriptionGetMediaSubType(desc)
        }
        return nil
    }

    private static func isHDRTransfer(_ transfer: String?) -> Bool {
        guard let transfer = transfer else { return false }
        return transfer == (kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String)
            || transfer == (kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String)
    }

    /// 源轨色彩标记（format description 扩展）；无标记返回全 nil，
    /// videoComposition 不设、导出走系统默认，与源同口径。
    private static func colorTags(of track: AVAssetTrack)
        -> (primaries: String?, transfer: String?, matrix: String?) {
        for description in track.formatDescriptions {
            guard CFGetTypeID(description as CFTypeRef) == CMFormatDescriptionGetTypeID()
            else { continue }
            let desc = description as! CMFormatDescription
            guard let extensions = CMFormatDescriptionGetExtensions(desc) as? [String: Any] else {
                continue
            }
            return (
                primaries: extensions[kCMFormatDescriptionExtension_ColorPrimaries as String] as? String,
                transfer: extensions[kCMFormatDescriptionExtension_TransferFunction as String] as? String,
                matrix: extensions[kCMFormatDescriptionExtension_YCbCrMatrix as String] as? String)
        }
        return (primaries: nil, transfer: nil, matrix: nil)
    }

    private static func cleanApertureSize(of track: AVAssetTrack) -> CGSize? {
        for description in track.formatDescriptions {
            guard CFGetTypeID(description as CFTypeRef) == CMFormatDescriptionGetTypeID()
            else { continue }
            let desc = description as! CMFormatDescription
            guard let extensions = CMFormatDescriptionGetExtensions(desc) as? [String: Any],
                  let aperture = extensions[kCMFormatDescriptionExtension_CleanAperture as String]
                    as? [String: Any],
                  let width = aperture[kCMFormatDescriptionKey_CleanApertureWidth as String] as? NSNumber,
                  let height = aperture[kCMFormatDescriptionKey_CleanApertureHeight as String] as? NSNumber
            else { continue }
            return CGSize(width: width.doubleValue, height: height.doubleValue)
        }
        return nil
    }

    /// 位置元数据判定：文件级 QuickTime 位置项（ISO6709）与通用 location
    /// 键、旧式 udta ©xyz；其余元数据（content-identifier、创建时间等）
    /// 一律保留。
    private static func isLocationMetadataItem(_ item: AVMetadataItem) -> Bool {
        if let identifier = item.identifier?.rawValue,
           identifier == AVMetadataIdentifier.quickTimeMetadataLocationISO6709.rawValue {
            return true
        }
        if item.commonKey == .commonKeyLocation {
            return true
        }
        if let key = item.key as? String {
            if key == "©xyz" || key.lowercased().contains("location") {
                return true
            }
        }
        return false
    }
}

extension BearyImageURLs {
    /// 实况视频地址：liveKey 本身就是完整 R2 key（静态图 key + "_live"），
    /// 走与静态图同一端口，不拼 thumb 后缀。
    static func liveVideoURL(liveKey: String) -> URL? {
        return imageURL(key: liveKey, thumb: false)
    }
}

/// 实况加载：视频与静态原图各只下缺的那一份（磁盘命中即复用、不重复
/// 下载；双命中时视频只凭文件 URL 组装，不把整段 mov 读进内存），与
/// 图片加载同款会话 + 重定向守门 + 会话 cookie，落系统 caches 目录按
/// 账号分桶，内存再缓存一份 PHLivePhoto 供卡片复用滚动时复用；同一资
/// 源对的在途加载共用一份，不另发下载；任一步失败返回 nil，调用方只
/// 显示静态帧，不亮失败态（实况是静态图之上的加分项，失败不破坏原图）。
final class BearyLivePhotoLoader {
    static let shared = BearyLivePhotoLoader()
    private let cache = NSCache<NSString, PHLivePhoto>()
    private let session: URLSession

    /// 磁盘读 + TTL/上限 sweep 只走这里，不占主线程（原实现在调用线程同步读盘，
    /// 调用方是主线程的卡片 configure，实况 mov 可达 10MB，首帧可卡）。
    private static let diskQueue = DispatchQueue(label: "com.beary.live-disk", qos: .userInitiated)
    /// 磁盘缓存 TTL 24 小时：与图片桶（BearyImageLoader）同款口径，单源见
    /// BearyDiskCacheBudget.maxAge。实况视频与静态图同一可见性口径：
    /// 转私密后旧盘缓存至多再活 24 小时，之后强制走网络、服务端按最新
    /// 可见性判定，不无限期可读。
    /// 每账号桶磁盘上限 200MB：与图片桶共用单账号总盘点
    ///（BearyDiskCacheBudget：图片桶 + 实况桶合计 200MB，不再各算各的 200MB）；
    /// 合计超了按修改时间删最旧文件直至回落（上限见 totalCapBytes）。

    private let stateLock = NSLock()
    /// 第十一轮 06：写盘与清理的共享锁（图片加载器 diskWriteLock 同款）——
    /// 代次校验与落盘在同一临界区内完成，purge 的代次推进与目录删除在同一
    /// 锁内，两者互斥、窗口闭合。锁顺序：本锁 → stateLock（校验时代次读），
    /// 与 purgeAccount 一致；stateLock 内不取任何其他锁，无反向嵌套，无死锁。
    private let diskWriteLock = NSLock()
    /// 按账号桶的下载代次（与图片加载器 BearyImageLoader.generations 同口径）：
    /// purgeAccount / 切桶只推进对应桶的代次，该桶在途写入（磁盘 / 内存 /
    /// 交付）在落点前复核代次，代次已变即弃写；其他桶在途任务不受影响。
    /// 内存键本身也含桶（见 memoryKey），切号后旧号条目即不可达。
    private var generations: [String: UInt64] = [:]
    private var activeBucket: String?
    /// 在途网络任务按桶记：切桶 / purge 只取消对应桶的任务，不掐断其他桶。
    private var inFlightTasks: [String: [URLSessionDataTask]] = [:]
    /// 同一资源对（桶 + liveKey）的在途加载共用一份：滚动复用或重复
    /// configure 撞上同一实况在途加载时只挂等待，不再另发下载，回包
    /// 分发给所有等待方（见 load 的 finish）。
    private final class InFlightLiveLoad {
        var completions: [(PHLivePhoto?) -> Void] = []
    }
    private var inFlightLoads: [NSString: InFlightLiveLoad] = [:]
    /// 写盘累计记账见 BearyDiskCacheBudget.Tracker（与图片桶同款）；
    /// stateLock 仍护代次与在途表，不动。
    private let diskCacheTracker = BearyDiskCacheBudget.Tracker()

    private init() {
        // 私密图片会话走共享工厂（见 BearyPrivateImageSession）：与图片加载器
        // 同口径；每 host 6 并发（原内联值，不变）。
        self.session = BearyPrivateImageSession.makeSession(maxConnectionsPerHost: 6)
        // PHLivePhoto 内存条目偏大（视频），NSCache 仍会在内存压力下自动逐出；
        // countLimit 只作后备上限，不作日常淘汰依据。
        cache.countLimit = 20
    }

    private func bucket() -> String {
        "local" // 单桶：缓存不认账号
    }

    private func memoryKey(bucket: String, liveKey: String) -> NSString {
        return "\(bucket)|\(liveKey)" as NSString
    }

    private func fileURL(key: String, ext: String, bucket: String) -> URL? {
        guard let caches = BearyPaths.caches else { return nil }
        let name = BearyCrypto.sha256Hex(key) + "." + ext
        let dir = caches.appendingPathComponent("BearyLiveCache").appendingPathComponent(bucket, isDirectory: true)
        try? FileManager.ensureDirectory(at: dir)
        return dir.appendingPathComponent(name)
    }

    private func generation(for bucket: String) -> UInt64 {
        stateLock.lock()
        defer { stateLock.unlock() }
        return generations[bucket] ?? 0
    }

    private func bumpGeneration(for bucket: String) {
        stateLock.lock()
        generations[bucket, default: 0] += 1
        stateLock.unlock()
    }

    private func isCurrentGeneration(_ gen: UInt64, bucket: String) -> Bool {
        return gen == generation(for: bucket)
    }

    /// 退出/401 清态：清该账号实况内存 + 磁盘桶（SessionManager 退出路径调用，
    /// 与图片桶 purgeAccount 同口径；切换账号不走这里，旧桶保留、切回可复用）。
    /// 顺序与图片桶一致：先取消该桶在途下载，再清内存、删目录、清累计字节。
    /// 第七轮审计 06：先推进代次、取消在途下载，再清内存、删目录。代次屏障使
    /// 删除前已在途、删除后才到写盘点的旧下载在完成回调守卫处即被丢弃，不再
    /// 调 writeDisk 重新创建刚删除的目录；取消任务使仍在途的网络任务不再跑
    /// 完整个回调链。只删目录不做这两件，迟到回包会把缓存目录重新建回来
    /// （writeDisk 经 fileURL 先 createDirectory 再写盘）。
    /// 第十一轮 06：上述屏障仍留一道窗口——writeDisk 的校验与落盘之间，
    /// purge 可能夹进来删目录，旧写入随后重建目录写回文件。现与图片加载器
    /// 第十轮 08 同款：代次推进与目录删除在 diskWriteLock 内原子完成，
    /// 写盘侧的校验＋落盘在同一锁内，两者任一先行，最终状态都是目录已删、
    /// 旧写入未落盘。
    func purgeAccount(_ id: Int) {
        let bucket = "local"
        stateLock.lock()
        let stale = inFlightTasks[bucket] ?? []
        inFlightTasks[bucket] = nil
        stateLock.unlock()
        stale.forEach { $0.cancel() }
        cache.removeAllObjects()
        let dir = BearyPaths.caches?
            .appendingPathComponent("BearyLiveCache").appendingPathComponent(bucket)
        // 代次推进与目录删除在 diskWriteLock 内原子完成（见本方法注释）；
        // 写盘侧的校验＋落盘在同一锁内，两者互斥，旧写入不再重建目录。
        diskWriteLock.lock()
        bumpGeneration(for: bucket)
        if let dir = dir {
            try? FileManager.default.removeItem(at: dir)
        }
        diskWriteLock.unlock()
        stateLock.lock()
        diskCacheTracker.reset(bucket: bucket)
        stateLock.unlock()
    }

    private func diskData(key: String, ext: String, bucket: String) -> Data? {
        guard let file = fileURL(key: key, ext: ext, bucket: bucket) else { return nil }
        if let values = try? file.resourceValues(forKeys: [.contentModificationDateKey]),
           let mtime = values.contentModificationDate,
           Date().timeIntervalSince(mtime) > BearyDiskCacheBudget.maxAge {
            try? FileManager.default.removeItem(at: file)
            return nil
        }
        guard let data = try? Data(contentsOf: file), !data.isEmpty else { return nil }
        return data
    }

    /// 只判文件在不在且未过期（TTL 过期即清掉、按缺失算），不读内容：
    /// 实况视频组装只凭文件 URL，命中时不必把整段 mov 读进内存。
    private func diskFileValid(key: String, ext: String, bucket: String) -> Bool {
        guard let file = fileURL(key: key, ext: ext, bucket: bucket) else { return false }
        if let values = try? file.resourceValues(forKeys: [.contentModificationDateKey]),
           let mtime = values.contentModificationDate,
           Date().timeIntervalSince(mtime) > BearyDiskCacheBudget.maxAge {
            try? FileManager.default.removeItem(at: file)
            return false
        }
        guard let size = FileManager.default.fileSize(at: file), size > 0 else { return false }
        return true
    }

    /// 第七轮审计 06：写盘前再验一次代次——下载完成回调的守卫与真正落盘之间
    /// 仍有一道窗口（purge 可能正好夹在中间），这里是最后一道门；代次已变
    /// 即弃写，不重新创建刚删除的缓存目录。
    /// 第十一轮 06：仅在写盘点之前校验仍不够——校验通过后、落盘之前，
    /// purge 可能删目录，旧写入随后重建目录写回文件。现与图片加载器
    /// 第十轮 08 同款：校验与落盘在 diskWriteLock 同一临界区内完成，
    /// purge 的代次推进与目录删除在同一锁内，两者互斥。fileURL 内会建
    /// 目录，故须在校验通过后、锁内再算文件路径。淘汰走 stateLock，
    /// 与本锁不嵌套：先放锁再调（见 enforceDiskCacheCap）。
    private func writeDisk(data: Data, key: String, ext: String, bucket: String, generation gen: UInt64) {
        diskWriteLock.lock()
        // 权威代次门控——校验与落盘同一临界区，过期写入在建目录之前即被
        // 丢弃，不会重建刚被 purge 删掉的桶目录。
        guard isCurrentGeneration(gen, bucket: bucket) else {
            diskWriteLock.unlock()
            return
        }
        guard let file = fileURL(key: key, ext: ext, bucket: bucket) else {
            diskWriteLock.unlock()
            return
        }
        try? FileManager.ensureDirectory(at: file.deletingLastPathComponent())
        let oldSize = FileManager.default.fileSize(at: file) ?? 0
        try? data.writeAtomically(to: file)
        let newSize = FileManager.default.fileSize(at: file) ?? 0
        let delta = newSize - oldSize
        diskWriteLock.unlock()
        enforceDiskCacheCap(bucket: bucket, writtenDelta: delta)
    }

    /// 第十一轮 07：淘汰扫盘不再持 stateLock——枚举、读属性、排序、删文件
    /// 全在专用串行队列 diskQueue 上做；stateLock 只护累计值等短内存操作，
    /// 列表加载入口的短锁不再被整段扫盘挡住。淘汰口径不变：同上限、同最
    /// 旧优先、同本进程首写校准；累计值只作触发依据，淘汰决策永远用枚举
    /// 出的真实总量（高估只提前触发一次校准，低估至多延迟到下次越限校准，
    /// 与图片加载器同款容差）。
    /// 合并口径（第二批体验检查第 6 项）：淘汰走两桶合计（图片桶 + 实况桶，
    /// BearyDiskCacheBudget.enforceCombined），删最旧文件直至合计回落，
    /// 写回本桶淘汰后的真实总量；枚举失败时累计值保持越限、下次写重试。
    private func enforceDiskCacheCap(bucket: String, writtenDelta: Int64) {
        guard let caches = BearyPaths.caches else { return }

        let dir = caches.appendingPathComponent("BearyLiveCache").appendingPathComponent(bucket)

        // 记账与越限判定已收进 BearyDiskCacheBudget.Tracker（与图片桶同款）；
        // 扫盘仍在专用串行队列 diskQueue 上做、代次门仍在派发时校验，不动。
        guard diskCacheTracker.noteWritten(bucket: bucket, writtenDelta: writtenDelta).needsScan else { return }

        // 派发时代次：purge/切桶已推进该桶代次时，本次扫盘即过期，跳过——
        // 免得把 purge 后刚重下的同名文件误删；累计值已由 purge 清零，
        // 下次写盘即重新校准。
        let scanGeneration = generation(for: bucket)

        Self.diskQueue.async { [weak self] in
            guard let self = self, self.isCurrentGeneration(scanGeneration, bucket: bucket) else { return }

            guard FileManager.default.fileExists(atPath: dir.path) else { return }

            let swept = BearyDiskCacheBudget.enforceCombined(bucket: bucket)

            guard swept.ok else {
                // 枚举失败不静默低估：累计值仍是越限值，下次写重试枚举。
                return
            }

            self.diskCacheTracker.recordSwept(bucket: bucket, total: swept.liveTotal)
        }
    }

    private func untrackTask(_ task: URLSessionDataTask, bucket: String) {
        stateLock.lock()
        inFlightTasks[bucket]?.removeAll { $0 === task }
        stateLock.unlock()
    }

    private func download(url: URL, key: String, ext: String, bucket: String, generation gen: UInt64, mimePrefix: String, completion: @escaping (Data?) -> Void) {
        // iCloud：内容寻址键先查 iCloud 媒体缓存——本机已有的字节不走网络
        // （实况视频与静态图同款；见 BearyCloudKitSync.localMediaData(forKey:)）。
        if let local = BearyCloudKitSync.localMediaData(forKey: key), !local.isEmpty,
           isCurrentGeneration(gen, bucket: bucket) {
            // 本地命中也要物化进实况磁盘缓存再回调：buildLivePhoto 只认
            // BearyLiveCache 里的视频/静图文件（PHLivePhoto.request 凭文件
            // URL 组装），只回 data 不写盘会让本地发布的实况必失败
            // （2026-12-15 真机：静帧正常、角标「实况加载失败」）。
            // writeDisk 同步落盘且自带代次门控，与网络路径同口径；
            // 缓存 TTL/容量淘汰与已下载的私密媒体一致。
            writeDisk(data: local, key: key, ext: ext, bucket: bucket, generation: gen)
            completion(local)
            return
        }
        var task: URLSessionDataTask?
        task = session.dataTask(with: url) { [weak self] data, response, _ in
            if let task = task { self?.untrackTask(task, bucket: bucket) }
            // 与图片加载器同口径：验 HTTP 2xx + MIME 前缀，不符按脏数据失败、
            // 不写缓存（错误页/HTML 误当视频或图片不再入库）。视频验 video/*、
            // 静态图验 image/*，见两处调用点。
            guard let self = self, self.isCurrentGeneration(gen, bucket: bucket),
                  let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let mime = http.mimeType, mime.hasPrefix(mimePrefix),
                  let data = data, !data.isEmpty else {
                completion(nil)
                return
            }
            self.writeDisk(data: data, key: key, ext: ext, bucket: bucket, generation: gen)
            completion(data)
        }
        guard let task = task else {
            completion(nil)
            return
        }
        stateLock.lock()
        inFlightTasks[bucket, default: []].append(task)
        stateLock.unlock()
        task.resume()
    }

    func load(staticKey: String, liveKey: String, contentMode: PHImageContentMode, completion: @escaping (PHLivePhoto?) -> Void) {
        // 桶在 load 起始固定：整条链路（磁盘读 / 网络写盘 / 内存键）都用它，
        // 切号夹在请求与回包之间时不再写进新号桶；桶变了即取消旧桶在途任务。
        let bucket = self.bucket()
        stateLock.lock()
        if activeBucket != bucket {
            // 切桶只失效旧桶：推进旧桶代次、取消旧桶在途任务；新桶代次不动，
            // 其旧任务早在离开该桶时已失效，切回不重复推进。
            let oldBucket = activeBucket
            let stale: [URLSessionDataTask]
            if let oldBucket = oldBucket {
                generations[oldBucket, default: 0] += 1
                stale = inFlightTasks[oldBucket] ?? []
                inFlightTasks[oldBucket] = nil
            } else {
                stale = []
            }
            activeBucket = bucket
            // 旧桶在途加载的等待方仍由各自链路的 finish 分发 nil（任务取消即
            // 回包）；注册表只清旧桶条目，不让新桶同 key 误接旧链（finish
            // 清表时凭对象身份比对，新链不受旧链终结牵连）。
            // 键含桶前缀（"桶|liveKey"），按旧桶前缀过滤，只清旧桶条目。
            if let oldBucket = oldBucket {
                inFlightLoads = inFlightLoads.filter { !($0.key as String).hasPrefix("\(oldBucket)|") }
            }
            stateLock.unlock()
            stale.forEach { $0.cancel() }
        } else {
            stateLock.unlock()
        }
        let gen = generation(for: bucket)
        if let cached = cache.object(forKey: memoryKey(bucket: bucket, liveKey: liveKey)) {
            completion(cached)
            return
        }
        guard let videoURL = BearyImageURLs.liveVideoURL(liveKey: liveKey),
              let stillURL = BearyImageURLs.imageURL(key: staticKey, thumb: false) else {
            completion(nil)
            return
        }
        // 同一资源对的在途加载共用：已在途时只挂等待，不再另发下载。
        let key = memoryKey(bucket: bucket, liveKey: liveKey)
        stateLock.lock()
        if let existing = inFlightLoads[key] {
            existing.completions.append(completion)
            stateLock.unlock()
            return
        }
        let box = InFlightLiveLoad()
        box.completions.append(completion)
        inFlightLoads[key] = box
        stateLock.unlock()
        // 终点唯一出口：清注册表、在主线程把同一份回包分发给所有等待方。
        let finish: (PHLivePhoto?) -> Void = { [weak self, box] photo in
            if let self = self {
                self.stateLock.lock()
                if self.inFlightLoads[key] === box { self.inFlightLoads.removeValue(forKey: key) }
                self.stateLock.unlock()
            }
            DispatchQueue.main.async { box.completions.forEach { $0(photo) } }
        }
        Self.diskQueue.async { [weak self] in
            guard let self = self, self.isCurrentGeneration(gen, bucket: bucket) else {
                // 过期任务也要结束回调（第七轮审计 07）：finish 在主线程回 nil，
                // 让视图清掉失败态；直接 return 会丢掉 completion，currentLiveKey
                // 永久残留，同一张图再 configure 会被跳过、实况永远不再出现。
                finish(nil)
                return
            }
            // 只补缺的那一份：视频只凭文件存在性判定（TTL 过期即清掉、按缺失
            // 算），不把整段 mov 读进内存；静图仍需读盘做占位图。
            let videoOnDisk = self.diskFileValid(key: liveKey, ext: "mov", bucket: bucket)
            let stillData = self.diskData(key: staticKey, ext: "jpg", bucket: bucket)
            if videoOnDisk, let stillData = stillData {
                // 磁盘双命中：视频只凭文件 URL 组装，不再读盘。
                self.buildLivePhoto(stillData: stillData, bucket: bucket, liveKey: liveKey, staticKey: staticKey, generation: gen, contentMode: contentMode, completion: finish)
                return
            }
            if videoOnDisk {
                // 视频已落盘，只下静图。
                self.download(url: stillURL, key: staticKey, ext: "jpg", bucket: bucket, generation: gen, mimePrefix: "image/") { [weak self] stillData in
                    guard let self = self, let stillData = stillData, self.isCurrentGeneration(gen, bucket: bucket) else {
                        finish(nil)
                        return
                    }
                    self.buildLivePhoto(stillData: stillData, bucket: bucket, liveKey: liveKey, staticKey: staticKey, generation: gen, contentMode: contentMode, completion: finish)
                }
                return
            }
            if let stillData = stillData {
                // 静图已落盘，只下视频。
                self.download(url: videoURL, key: liveKey, ext: "mov", bucket: bucket, generation: gen, mimePrefix: "video/") { [weak self] videoData in
                    guard let self = self, videoData != nil, self.isCurrentGeneration(gen, bucket: bucket) else {
                        finish(nil)
                        return
                    }
                    self.buildLivePhoto(stillData: stillData, bucket: bucket, liveKey: liveKey, staticKey: staticKey, generation: gen, contentMode: contentMode, completion: finish)
                }
                return
            }
            self.download(url: videoURL, key: liveKey, ext: "mov", bucket: bucket, generation: gen, mimePrefix: "video/") { [weak self] videoData in
                guard let self = self, videoData != nil, self.isCurrentGeneration(gen, bucket: bucket) else {
                    finish(nil)
                    return
                }
                self.download(url: stillURL, key: staticKey, ext: "jpg", bucket: bucket, generation: gen, mimePrefix: "image/") { stillData in
                    guard let stillData = stillData, self.isCurrentGeneration(gen, bucket: bucket) else {
                        finish(nil)
                        return
                    }
                    self.buildLivePhoto(stillData: stillData, bucket: bucket, liveKey: liveKey, staticKey: staticKey, generation: gen, contentMode: contentMode, completion: finish)
                }
            }
        }
    }

    /// 从视频文件读 Live Photo content identifier：QuickTime 元数据
    /// com.apple.quicktime.content-identifier（原始 MOV 由 PHAssetResource
    /// 导出，标识原样保留；个别写入器把它放在视频轨元数据里，一并扫）。
    /// 本地文件用 loadValuesAsynchronously + 信号量同步取，限时 5 秒；
    /// 超时/无标识返回 nil，调用方走旧路（request 仍会失败并记日志）。
    private static func livePhotoIdentifier(fromVideoFile videoFile: URL) -> String? {
        let asset = AVURLAsset(url: videoFile)
        let semaphore = DispatchSemaphore(value: 0)
        var identifier: String?
        asset.loadValuesAsynchronously(forKeys: ["metadata", "tracks"]) {
            defer { semaphore.signal() }
            var error: NSError?
            guard asset.statusOfValue(forKey: "metadata", error: &error) == .loaded else { return }
            identifier = BearyLivePhoto.contentIdentifier(of: asset)
        }
        _ = semaphore.wait(timeout: .now() + BearyLivePhoto.livePhotoLoadTimeout)
        return identifier
    }

    /// 把 content identifier 写进 JPEG 元数据：EXIF MakerApple 字典 key "17"
    /// 即 Live Photo 配对标识的存放位置（与视频 MOV 里的
    /// com.apple.quicktime.content-identifier 同值）。源图无任何 EXIF 时
    /// 也能写（新建 MakerApple 字典）；失败返回 nil。
    private static func jpegDataByStampingIdentifier(_ stillData: Data, identifier: String) -> Data? {
        guard let source = CGImageSourceCreateWithData(stillData as CFData, nil),
              let uttype = CGImageSourceGetType(source) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, uttype, 1, nil) else { return nil }
        var properties = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]) ?? [:]
        var makerApple = (properties[kCGImagePropertyMakerAppleDictionary as String] as? [String: Any]) ?? [:]
        makerApple["17"] = identifier
        properties[kCGImagePropertyMakerAppleDictionary as String] = makerApple
        CGImageDestinationAddImageFromSource(destination, source, 0, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    private func buildLivePhoto(stillData: Data, bucket: String, liveKey: String, staticKey: String, generation gen: UInt64, contentMode: PHImageContentMode, completion: @escaping (PHLivePhoto?) -> Void) {
        guard let videoFile = self.fileURL(key: liveKey, ext: "mov", bucket: bucket),
              let stillFile = self.fileURL(key: staticKey, ext: "jpg", bucket: bucket),
              FileManager.default.fileExists(atPath: videoFile.path),
              FileManager.default.fileExists(atPath: stillFile.path) else {
            DispatchQueue.main.async { completion(nil) }
            return
        }
        guard let placeholder = UIImage(data: stillData) else {
            // 静态数据解不出图：MIME 已验仍损坏的字节即无效缓存，删盘上下
            // 次重下；视频文件已验 MIME 且与本失败无关，保留。
            try? FileManager.default.removeItem(at: stillFile)
            DispatchQueue.main.async { completion(nil) }
            return
        }
        // 标识对齐：服务端静帧是重编码后上传的 JPEG，元数据（含 content
        // identifier）已丢；视频是原始 MOV，仍带原始标识。PHLivePhoto.request
        // 要求两者标识一致，否则返回 nil。组装前把视频的标识写进静帧 JPEG，
        // 再调 request；已上传的老图也因此能播，不用重传。
        if let identifier = Self.livePhotoIdentifier(fromVideoFile: videoFile) {
            if let stamped = Self.jpegDataByStampingIdentifier(stillData, identifier: identifier) {
                // 覆盖写回同一缓存文件：本文件只供实况组装用（图片加载器另有
                // 自己的缓存），带标识的 JPEG 仍是同一张图的有效 JPEG，下次
                // 加载直接复用，不用重复盖章；重复盖章同值亦无害。
                try? stamped.writeAtomically(to: stillFile)
            } else {
                BearyLog.debug(tag: "BearyLivePhoto", "stamp identifier failed liveKey=%@ staticKey=%@", liveKey, staticKey)
            }
        } else {
            BearyLog.debug(tag: "BearyLivePhoto", "no content identifier in video liveKey=%@ staticKey=%@", liveKey, staticKey)
        }
        let scale = UIScreen.main.scale
        let targetSize = CGSize(width: placeholder.size.width * scale, height: placeholder.size.height * scale)
        _ = PHLivePhoto.request(
            withResourceFileURLs: [stillFile, videoFile],
            placeholderImage: placeholder,
            targetSize: targetSize,
            contentMode: contentMode
        ) { [weak self] photo, info in
            if let infoError = info[PHLivePhotoInfoErrorKey] as? Error {
                // 组装失败不再静默：此前 error 直接丢弃（photo, _ in），
                // 标识对不上时静默退化成静态帧，用户只看到“不播放”。
                BearyLog.debug(tag: "BearyLivePhoto", "PHLivePhoto.request failed liveKey=%@ staticKey=%@: %@", liveKey, staticKey, infoError.localizedDescription)
            }
            DispatchQueue.main.async {
                // 桶已切换的回包直接丢弃、不进新桶内存缓存（视图层 token 同样守门）。
                guard let photo = photo, let self = self, self.isCurrentGeneration(gen, bucket: bucket) else {
                    // 组装失败且静态帧已验有效、代次仍有效：无效方在视频侧，
                    // 删视频盘缓存以便下次重下；静态盘缓存保留，调用方仍可
                    // 用原静态帧降级展示（本加载器只叠加实况层，不动原图）。
                    if photo == nil, let self = self, self.isCurrentGeneration(gen, bucket: bucket) {
                        try? FileManager.default.removeItem(at: videoFile)
                    }
                    completion(nil)
                    return
                }
                self.cache.setObject(photo, forKey: self.memoryKey(bucket: bucket, liveKey: liveKey))
                completion(photo)
            }
        }
    }
}

/// 实况覆盖层：盖在原 UIImageView 槽位之上，平时隐藏（原静态帧可见），
/// 实况就绪后显现，长按由调用方调 startPlayback；自身不接任何手势，
/// 点按/滑动/缩放等原有交互一律透传给下层视图。
/// 角标与加载态：只要配了 liveKey 就亮左上“实况”角标（网页版同款：
/// 黑底 55%、白字 11pt bold、左上 6pt），加载中亮“实况”＋居中转圈；
/// 加载失败时角标改写“实况加载失败”，与就绪态区分开——用户能分清
/// “是实况但没加载出来”还是“根本不是实况”；失败时长按重试一次。
/// 读屏（第 25 轮 71、72）：角标是本视图唯一的无障碍元素，上面挂
/// “播放实况／重试实况”自定义操作，失败时标签也说明加载失败。

/// 详情页与卡片共用的实况长按接线（可复用资源 26 遍第 6 条）：两处 setLiveOverlay
/// 与 liveLongPressed 原逐字相同，抽到这里；灯箱实现刻意不同，不并入。
/// 0.4 秒长按播实况；began 立 3 秒点按压制，ended/cancelled 抬手补 0.35 秒窗
/// （按住超 0.35 秒后的抬手仍在 began 的 3 秒窗内，不缩短）。
enum BearyLiveLongPress {
    static let minimumPressDuration: TimeInterval = 0.4
    static let playbackSuppressDuration: TimeInterval = 3
    static let releaseSuppressDuration: TimeInterval = 0.35

    /// 有 liveKey 时配覆盖层并给槽位挂长按手势（只挂实况槽）；无 liveKey 时清覆盖层并摘手势。
    /// presses 以 inout 传入：新建的手势存回对应槽位，摘下时置 nil。
    /// 手势目标仍是调用方自己（须持有槽位数组的对象），故 setup 与处理分开：
    /// 这里只负责挂手势，处理走下方的 handleLongPress。
    static func setLiveOverlay(index: Int, staticKey: String?, liveKey: String?,
                               liveViews: [BearyLivePhotoView], slots: [UIImageView],
                               presses: inout [UILongPressGestureRecognizer?],
                               target: Any?, action: Selector) {
        guard index >= 0, index < liveViews.count, index < slots.count,
              index < presses.count else { return }
        let overlay = liveViews[index]
        let slot = slots[index]
        if let liveKey = liveKey, !liveKey.isEmpty, let staticKey = staticKey, !staticKey.isEmpty {
            overlay.configure(staticKey: staticKey, liveKey: liveKey)
            if presses[index] == nil {
                let press = UILongPressGestureRecognizer(target: target, action: action)
                press.minimumPressDuration = minimumPressDuration
                slot.addGestureRecognizer(press)
                presses[index] = press
            }
        } else {
            overlay.clear()
            if let press = presses[index] {
                slot.removeGestureRecognizer(press)
                presses[index] = nil
            }
        }
    }

    /// 点是否落在实况照片区域：命中视图及其祖先的直接子视图里有可见且
    /// 已配 liveKey 的实况覆盖层即算（覆盖层本身不接触摸，命中落到槽位/
    /// 格子上）。多选长按入口凭此避让：实况图上长按只播实况，图片外
    /// 长按才进多选（2026-12-15 Li 定）；非实况图无覆盖层，照常进多选。
    static func isLivePhotoArea(_ hitView: UIView?) -> Bool {
        var view = hitView
        while let current = view {
            if let overlay = current as? BearyLivePhotoView, !overlay.isHidden, overlay.hasLiveKey {
                return true
            }
            if current.subviews.contains(where: {
                guard let overlay = $0 as? BearyLivePhotoView else { return false }
                return !overlay.isHidden && overlay.hasLiveKey
            }) {
                return true
            }
            view = current.superview
        }
        return false
    }

    /// 长按处理：began 播实况并立 3 秒点按压制；ended/cancelled 抬手补 0.35 秒窗。
    static func handleLongPress(_ sender: UILongPressGestureRecognizer, liveViews: [BearyLivePhotoView]) {
        let index = sender.view?.tag ?? -1
        guard index >= 0, index < liveViews.count else { return }
        handleLongPress(sender, overlay: liveViews[index])
    }

    /// 单覆盖层版（时间线缩略图/九宫格格子自带覆盖层，不走槽位数组）。
    static func handleLongPress(_ sender: UILongPressGestureRecognizer, overlay: BearyLivePhotoView) {
        if sender.state == .began {
            // 震动由 startPlayback 统一给（手动才震，自动播放不震）。
            _ = overlay.startPlayback()
            // 抬手点按压制：播完抬手那次点按不进灯箱（3 秒覆盖按住时长）。
            overlay.suppressTapUntil = Date().addingTimeInterval(playbackSuppressDuration)
        } else if sender.state == .ended || sender.state == .cancelled {
            // 松手即停（2026-12-15 Li 定）：长按播、抬手停，不播完整段。
            overlay.stopPlayback()
            let until = Date().addingTimeInterval(releaseSuppressDuration)
            if let existing = overlay.suppressTapUntil, existing > until {
                // 按住超 0.35 秒后的抬手仍在 began 的 3 秒窗内，不缩短。
            } else {
                overlay.suppressTapUntil = until
            }
        }
    }
}

final class BearyLivePhotoView: UIView {
    private let liveView = PHLivePhotoView()
    /// 自动播放是否带声（2026-12-22 Li 定）：默认静音，只有灯箱（点进去）
    /// 建覆盖层时传 true；长按/读屏主动播一律有声，见 startPlayback。
    private let autoplayWithSound: Bool
    private var photoContentMode: PHImageContentMode
    private var currentLiveKey: String?
    private var loadToken = 0
    /// 失败后长按重试要用的 key（configure 时记下，clear 时清掉）。
    private var pendingStaticKey: String?
    private var pendingLiveKey: String?
    private var isLoading = false
    /// 实况加载失败后为真：角标改写失败文案、读屏操作改成重试（第 25 轮 72）。
    private var loadFailed = false
    private let badgeView = UIView()
    private let badgeLabel = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)

    /// 长按播完抬手时，调用方凭此压住紧随其后的那次点按（防长按变进灯箱）。
    var suppressTapUntil: Date?

    /// 轮播完整显示（aspect fit）／横列裁切（aspectFill）切换：
    /// 调用方按图片排版档调用，静态帧与实况播放同口径不裁切。
    func setPhotoContentMode(_ mode: PHImageContentMode) {
        photoContentMode = mode
        liveView.contentMode = (mode == .aspectFill) ? .scaleAspectFill : .scaleAspectFit
    }

    var hasLivePhoto: Bool {
        return liveView.livePhoto != nil
    }

    /// 已配实况 key（加载中/失败都为真）：角标可见时为真，长按可重试。
    var hasLiveKey: Bool {
        return pendingLiveKey != nil
    }

    init(contentMode: PHImageContentMode, autoplayWithSound: Bool = false) {
        self.photoContentMode = contentMode
        self.autoplayWithSound = autoplayWithSound
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isUserInteractionEnabled = false
        isHidden = true
        liveView.translatesAutoresizingMaskIntoConstraints = false
        liveView.isUserInteractionEnabled = false
        liveView.contentMode = (contentMode == .aspectFill) ? .scaleAspectFill : .scaleAspectFit
        liveView.backgroundColor = .clear
        // 默认静音：自动播放不许突然出声；每次播放前由 play(withSound:)
        // 按入口显式设，播完/停播/复用再落回静音，防串声。
        liveView.isMuted = true
        liveView.delegate = self
        addSubview(liveView)
        NSLayoutConstraint.activate([
            liveView.topAnchor.constraint(equalTo: topAnchor),
            liveView.bottomAnchor.constraint(equalTo: bottomAnchor),
            liveView.leadingAnchor.constraint(equalTo: leadingAnchor),
            liveView.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        // “实况”角标（网页版 liveBadgeHtml 同款）：黑底 55%、白字 11pt bold、
        // pill 圆角、左上 6pt；只在配了 liveKey 时显现。
        badgeView.translatesAutoresizingMaskIntoConstraints = false
        badgeView.backgroundColor = UIColor(white: 0, alpha: 0.55)
        badgeView.clipsToBounds = true
        badgeView.isHidden = true
        badgeLabel.translatesAutoresizingMaskIntoConstraints = false
        badgeLabel.text = NSLocalizedString("live_photo.badge", comment: "")
        // 2026-11-08 实况角标单列 11 bold 语义档（Li 定，T3-D2）：尺寸不变，跟系统字号。
        badgeLabel.font = BearyDynamicType.liveBadgeFont()
        badgeLabel.adjustsFontForContentSizeCategory = true
        badgeLabel.textColor = .white
        badgeLabel.isAccessibilityElement = true
        badgeLabel.accessibilityLabel = NSLocalizedString("live_photo.badge", comment: "")
        badgeView.addSubview(badgeLabel)
        addSubview(badgeView)
        NSLayoutConstraint.activate([
            badgeView.topAnchor.constraint(equalTo: topAnchor, constant: BearySpace.tightGap),
            badgeView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: BearySpace.tightGap),
            badgeLabel.topAnchor.constraint(equalTo: badgeView.topAnchor, constant: 3),
            badgeLabel.bottomAnchor.constraint(equalTo: badgeView.bottomAnchor, constant: -3),
            badgeLabel.leadingAnchor.constraint(equalTo: badgeView.leadingAnchor, constant: 8),
            badgeLabel.trailingAnchor.constraint(equalTo: badgeView.trailingAnchor, constant: -8),
        ])
        // 加载圈：居中、白、加载中才转；静态帧仍在下层可见，转圈只表示
        // “实况视频还在下”，不是整图加载。
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.color = .white
        spinner.hidesWhenStopped = true
        addSubview(spinner)
        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 读屏操作与失败说明（第 25 轮 71、72）：角标是本视图唯一的无障碍
    /// 元素，在它上面挂自定义操作——就绪时“播放实况”，失败时“重试实况”；
    /// 失败时角标文字与读屏标签都说明加载失败，加载中不挂操作。
    private func updateAccessibility() {
        if loadFailed {
            badgeLabel.text = NSLocalizedString("live_photo.badge_load_failed", comment: "")
            badgeLabel.accessibilityLabel = NSLocalizedString("live_photo.load_failed_accessibility", comment: "")
            badgeLabel.accessibilityHint = NSLocalizedString("live_photo.load_failed_hint", comment: "")
            badgeLabel.accessibilityCustomActions = [
                UIAccessibilityCustomAction(name: NSLocalizedString("live_photo.retry_action", comment: "")) { [weak self] _ in
                    return self?.startPlayback() ?? false
                }
            ]
        } else if liveView.livePhoto != nil {
            badgeLabel.text = NSLocalizedString("live_photo.badge", comment: "")
            badgeLabel.accessibilityLabel = NSLocalizedString("live_photo.badge", comment: "")
            // 审查批2-31：就绪态补长按提示（自定义 action「播放实况」已有）。
            badgeLabel.accessibilityHint = NSLocalizedString("live_photo.hint_play", comment: "")
            badgeLabel.accessibilityCustomActions = [
                UIAccessibilityCustomAction(name: NSLocalizedString("live_photo.play_action", comment: "")) { [weak self] _ in
                    return self?.startPlayback() ?? false
                }
            ]
        } else {
            badgeLabel.text = NSLocalizedString("live_photo.badge", comment: "")
            badgeLabel.accessibilityLabel = NSLocalizedString("live_photo.badge", comment: "")
            badgeLabel.accessibilityHint = isLoading ? NSLocalizedString("live_photo.loading_hint", comment: "") : nil
            badgeLabel.accessibilityCustomActions = nil
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        badgeView.layer.cornerRadius = badgeView.bounds.height / 2
    }

    /// staticKey/liveKey 任一为空即按无实况处理（旧静态图、非实况图走这里）。
    /// 同一 liveKey 重复调用不重复加载；换 key 时旧加载回包凭 token 丢弃。
    /// 有 liveKey 即亮角标＋转圈（加载中/失败都亮角标，见类注释）。
    func configure(staticKey: String?, liveKey: String?) {
        guard let staticKey = staticKey, !staticKey.isEmpty,
              let liveKey = liveKey, !liveKey.isEmpty else {
            clear()
            return
        }
        if liveKey == currentLiveKey {
            return
        }
        clear()
        currentLiveKey = liveKey
        pendingStaticKey = staticKey
        pendingLiveKey = liveKey
        isLoading = true
        loadFailed = false
        isHidden = false
        // 角标/转圈淡入（减动效/未入窗时 setHidden 与 alpha 直设终值）。
        BearyMotion.setHidden(false, on: badgeView)
        spinner.startAnimating()
        if BearyMotion.animated(true), window != nil {
            spinner.alpha = 0
            UIView.animate(withDuration: BearyMotion.micro, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]) {
                self.spinner.alpha = 1
            }
        } else {
            spinner.alpha = 1
        }
        updateAccessibility()
        loadToken += 1
        let token = loadToken
        BearyLivePhotoLoader.shared.load(staticKey: staticKey, liveKey: liveKey, contentMode: photoContentMode) { [weak self] photo in
            guard let self = self, token == self.loadToken, self.currentLiveKey == liveKey else { return }
            self.isLoading = false
            // 转圈淡出再停；淡出窗内换了新加载（token 变）则不误停新圈。
            if BearyMotion.animated(true), self.window != nil {
                UIView.animate(withDuration: BearyMotion.micro, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction], animations: {
                    self.spinner.alpha = 0
                }, completion: { [weak self] finished in
                    guard finished, let self = self, token == self.loadToken else { return }
                    self.spinner.stopAnimating()
                    self.spinner.alpha = 1
                })
            } else {
                self.spinner.stopAnimating()
                self.spinner.alpha = 1
            }
            if let photo = photo {
                self.liveView.livePhoto = photo
                self.loadFailed = false
                // 自动播放实况：开关开时就绪后播一次（默认关，长按仍可随时播）。
                // 没点开的自动播默认静音，只有灯箱里的自动播带声。
                if BearyLivePhotoAutoplay.shouldAutoplay, !UIAccessibility.isReduceMotionEnabled {
                    self.play(withSound: self.autoplayWithSound, haptic: false)
                }
            } else {
                // 失败仍亮角标（不静默退化成纯静态），但角标改写失败文案、
                // 读屏操作改成重试，与就绪态区分开（第 25 轮 72）；
                // currentLiveKey 清掉，下次 configure 或长按重试可重新加载；
                // 加载中的同 key 调用仍由 token＋currentLiveKey 守门，不会重复拉。
                self.currentLiveKey = nil
                self.loadFailed = true
            }
            self.updateAccessibility()
        }
    }

    func clear() {
        loadToken += 1
        currentLiveKey = nil
        pendingStaticKey = nil
        pendingLiveKey = nil
        isLoading = false
        loadFailed = false
        spinner.layer.removeAllAnimations()
        spinner.stopAnimating()
        spinner.alpha = 1
        badgeView.layer.removeAllAnimations()
        badgeView.isHidden = true
        badgeView.alpha = 1
        liveView.livePhoto = nil
        liveView.isMuted = true
        isHidden = true
        suppressTapUntil = nil
        updateAccessibility()
    }

    /// 长按播实况：已就绪即播；加载中已有转圈可见（不是空操作）；加载
    /// 失败时长按重试一次。返回 true 表示播了或触发了重试，false 表示
    /// 正在加载中（调用方不立抬手压制窗，点按照常）。
    /// 统一播放入口：每次开播前显式定静音，不依赖上次残留状态
    /// （自然播完不走 stopPlayback，残留有声会让下次自动播串声）。
    /// haptic 只许手动入口传 true（2026-12-22 Li 定）：自动播放不震，
    /// 长按/读屏主动播才震。震动收口在这里，调用方不再各自震，
    /// 防自动播误带震动、防手动双震。
    private func play(withSound: Bool, haptic: Bool) {
        if haptic { BearyHaptics.selection() }
        liveView.isMuted = !withSound
        liveView.startPlayback(with: .full)
    }

    /// 松手停播：PHLivePhotoView 停回静态帧，并落回默认静音。
    func stopPlayback() {
        liveView.stopPlayback()
        liveView.isMuted = true
    }

    @discardableResult
    func startPlayback() -> Bool {
        if liveView.livePhoto != nil {
            // Reduce Motion 不播（2026-12-15 Li 定）；长按仍算被消费，
            // 调用方照常压制抬手点按，不误进灯箱/多选。
            guard !UIAccessibility.isReduceMotionEnabled else { BearyHaptics.selection(); return true }
            // 主动播（长按/读屏）有声：解静音后重新开播。不能先 stop 再播——
            // stop 的结束回调可能晚于新播放到达，delegate 会把新播放重新静音。
            play(withSound: true, haptic: true)
            return true
        }
        if isLoading {
            return false
        }
        guard let staticKey = pendingStaticKey, let liveKey = pendingLiveKey else {
            return false
        }
        configure(staticKey: staticKey, liveKey: liveKey)
        BearyHaptics.selection()
        return true
    }
}

/// 自然播完/被打断也落回默认静音：这类结束不走 stopPlayback，
/// 不重置的话长按有声状态会残留到下一次自动播放。
extension BearyLivePhotoView: PHLivePhotoViewDelegate {
    func livePhotoView(_ livePhotoView: PHLivePhotoView,
                       didEndPlaybackWith playbackStyle: PHLivePhotoViewPlaybackStyle) {
        livePhotoView.isMuted = true
    }
}
