import UIKit
import CoreLocation
import Photos
import PhotosUI
import UniformTypeIdentifiers
import CoreText

// MARK: - 图片条单项（class，便于上传回调按身份认领，不受数组顺序变化影响）

final class ComposerVideoItem {
    var serverKey: String?
    var posterKey: String?
    var duration: Int
    var checkpointDurationKnown = true
    var validationTicket: BearyDraftImageStore.VideoPairTicket?
    var draftMediaLease: BearyDraftMediaLeaseRegistry.Lease?
    var width: Int
    var height: Int
    var localFile: String?
    var posterFile: String?
    var uploading: Bool
    var failed: Bool
    var uploadGeneration = 0
    var uploadAccountId: Int?
    var uploadTask: URLSessionTask?
    /// 原图标记（true=原图直通，false=720p 压缩）；分片续传态
    /// （uploadId／nextPartIndex／partSize／totalParts／partEtags／
    /// fileSize／mimeType）见 BearyDraftVideoItem。
    var isOriginal = false
    var uploadId: String?
    var nextPartIndex = 0
    var partSize = 0
    var totalParts = 0
    var partEtags: [Int: String] = [:]
    var fileSize = 0
    var mimeType: String?
    let posterView: UIImageView
    let durationLabel: UILabel
    let statusLabel: UILabel
    let spinner: UIActivityIndicatorView
    let retryButton: UIButton
    let removeButton: UIButton
    let textStack: UIStackView

    init(duration: Int, width: Int, height: Int, localFile: String?, posterFile: String?, serverKey: String?, posterKey: String?, uploading: Bool, failed: Bool, posterView: UIImageView, durationLabel: UILabel, statusLabel: UILabel, spinner: UIActivityIndicatorView, retryButton: UIButton, removeButton: UIButton, textStack: UIStackView) {
        self.duration = duration
        self.width = width
        self.height = height
        self.localFile = localFile
        self.posterFile = posterFile
        self.serverKey = serverKey
        self.posterKey = posterKey
        self.uploading = uploading
        self.failed = failed
        self.posterView = posterView
        self.durationLabel = durationLabel
        self.statusLabel = statusLabel
        self.spinner = spinner
        self.retryButton = retryButton
        self.removeButton = removeButton
        self.textStack = textStack
    }
}

final class ComposerVoiceItem {
    var voiceId: String
    var duration: Int
    var fileExtension: String
    let playerView: BearyVoicePlayerView
    let removeButton: UIButton

    init(voiceId: String, duration: Int, fileExtension: String, playerView: BearyVoicePlayerView, removeButton: UIButton) {
        self.voiceId = voiceId
        self.duration = duration
        self.fileExtension = fileExtension
        self.playerView = playerView
        self.removeButton = removeButton
    }
}

final class ComposerImageItem {
    var key: String?
    var uploading: Bool
    /// 审计-编辑器详情：上传代次 + 在途任务 + 发起账号。每次发起上传
    /// （编码开始）代次 +1 并绑定当前鉴权账号，由回包认领；取消/删图
    /// 时再 +1 并 cancel 任务，过期回包（代次不符或已不在条里）一律丢弃，
    /// 不得覆盖更新的上传态。代次与发起账号只在上传锁内读写（见
    /// BearyComposerViewController.uploadStateLock），编码完成后的起传
    /// 门控只认发起时捕获的（代次，账号），两者任一不符即不起传。
    var uploadGeneration = 0
    /// 本次上传发起时绑定的鉴权账号（BearyAPI.authAccountId 快照）；
    /// 取消时清掉。只在上传锁内读写。
    var uploadAccountId: Int?
    var uploadTask: URLSessionTask?
    var localFile: String?
    var localPreviewRequest: UUID?
    // Set at album admission, never refreshed by a late preparation callback.
    var pickerPreviewOriginScope: BearyPickerPreviewScope?
    var cropRevision: UInt64 = 0
    var failed: Bool
    /// 实况（待传视频已落盘 + 已上传 key）：
    /// liveVideoData = 本轮新选实况待上传的 mov（上传成功后清掉，只留 key）；
    /// liveVideoKey = 服务端视频 key（上传回包 live_key，或编辑回填的原实况）。
    /// liveVideoFile = 待传 mov 的本地文件名（<uuid>.mov，静图同 stem，
    /// B1：随静图一起落盘，杀 App 后从草稿读回 liveVideoData 再续传）；
    /// 上传成功/删图时随静图一起清（见 deletePair）；同裁时换新视频文件。
    /// liveVideoMissing = 草稿里有 liveVideoFile 但磁盘文件不在：静图预览
    /// 保留，不自动续传、不随发布静默降级为静态，须用户重新选择。
    var liveVideoData: Data?
    var liveVideoKey: String?
    var liveVideoFile: String?
    var liveVideoMissing = false
    /// 原图确认（2026-11-12 Li 定）：本次新选图的上传方式，nil=未确认。
    /// 原图/压缩二选一，按本次选的这批图生效；关闭弹窗后留待确认条重开；
    /// 发布时有未确认项先弹确认弹窗。设计上让 #1451（发布时统一上传）
    /// 合入后变基好接：届时发布中心按本标记逐项取原图或压缩字节上传。
    var uploadMode: BearyUploadMode?
    /// 原图本地文件名（与静图同 stem 的 <uuid>.orig）；nil=无原图
    ///（压缩项/裁剪项/老草稿/未取到原图时）。
    var originalFile: String?
    /// 原图字节数（弹窗展示用；恢复时读持久化值，不重读文件）。
    var originalBytes: Int?
    /// 原图是否超 5MB 已自动回落压缩（弹窗脚注与 toast 计数用）。
    var originalOversize = false
    /// 是否曾从原图回落压缩（超限/剥 GPS 失败/格式不明任一；提示去重用）。
    var fellBackFromOriginal = false
    let container: UIView
    let imageView: UIImageView
    let spinner: BearyWebRingSpinnerView
    /// F7：缩略图底边上传进度条（3pt 橙条，F9 同款）＋已展示到的最大进度
    ///（单调递增，防回包抖动回退；新一轮起传由 markUploading 清零）。
    let progressView: UIProgressView
    var uploadProgressValue: Float = 0
    let failView: UIView
    let removeButton: UIButton

    init(key: String?, uploading: Bool, localFile: String?, failed: Bool, container: UIView, imageView: UIImageView, spinner: BearyWebRingSpinnerView, progressView: UIProgressView, failView: UIView, removeButton: UIButton) {
        self.key = key
        self.uploading = uploading
        self.localFile = localFile
        self.failed = failed
        self.container = container
        self.imageView = imageView
        self.spinner = spinner
        self.progressView = progressView
        self.failView = failView
        self.removeButton = removeButton
    }
}
