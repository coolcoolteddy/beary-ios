import UIKit


/// 第一次点按时拍下的不可变完整发布快照（quote-freeze）：正文、
/// 天气、气温、引用、可见性、标题、位置、clientReq 全在点按瞬间
/// 定格；发布在途期间用户改什么都不再进提交载荷，
/// 发布中心只读本快照。
/// （从 BearyComposerViewController 移出：发布中心持有它跑后台发布，
/// 编辑器退出后快照仍在。imageKeys/liveVideos 不在此：新模型下图片
/// 发布时才上传，keys 由发布中心按交接的图片清单顺序算出。）
struct PublishSnapshot {
    let content: String
    let weather: String?
    let temperature: Int?
    var quoteId: String?
    var published: Int
    /// 好友第一期：新建三档（private/friends/public）。
    /// 快照拍定后 publishEntry 按它发，published 同步作旧版兼容（friends→0）。
    var visibility: String
    let title: String?
    /// 标签完整版（2026-11-18）：新建时选中的标签列；空组不发 tags 键。
    let tags: [String]?
    /// 写一笔写选中日期：YYYY-MM-DD（今天或过去），nil = 今天（旧口径，
    /// 服务端按发布时间盖戳）。发布中心经 publishEntry 原样透传给服务端；
    /// 编辑器快照不填本字段，行为一字不变。
    var date: String? = nil
    var diaryInstantMs: Int? = nil
    let locationName: String?
    let locationDistrict: String?
    /// 发布快照里的地点经纬度（2026-11-14 Li 定改存经纬度，随文本一起发）。
    let locationLatitude: Double?
    let locationLongitude: Double?
    /// 2026-11-19 七组版：定位地址精度分级字段（随地点一起发，取自 placemark）。
    let locationCountry: String?
    let locationRegion: String?
    let locationCity: String?
    let locationStreet: String?
    /// 日记时区（2026-11-21 v21 §二，17:02 Li 改）：创建草稿时的设备时区 IANA 标识
    /// （草稿创建时取一次，之后编辑/发布都不改；无记录的旧草稿回落发布时设备时区）。
    /// 快照不做 Codable 持久化，只经 saveDraftNow 落草稿，加字段安全。
    /// 编辑不改时区：updateEntry 不发本键。
    let tzName: String?
    let clientReq: String
    /// 快照拍定时的发起账号：发布中心起飞前再校验一次，防发布在途期间
    /// 账号已变仍把旧篇以新账号发出。
    let originAccountId: Int?
    /// P0-2：提交时记录的草稿 id 与账号：成功回包只清理这一篇。
    /// 回包时 currentDraftId 可能已切到另一篇，绝不能按现值删。
    let draftId: String?
    let accountId: Int?
    /// P0-2：提交时本篇图片的本地文件名：成功后只删这些文件，
    /// 不碰切篇后新篇的图片。
    let imageLocalFiles: [String]
    /// #43：点按时刻的图片清单（按编辑器图片条顺序）：交接时直接用它，
    /// 不再从当前 imageItems 现场组装——写盘窗口内新增/删除的图片
    /// 不得混进本次发布；成功后删图仍只用上方的 imageLocalFiles。
    let images: [BearyPublishImage]
    /// 视频日记（旧预传已拿到的 key 才有值；新建态停预上传后
    /// 一般为 nil，视频靠下方本地文件＋时长由发布中心在 POST 前
    /// 上传，见 runPost；编辑态上传中/失败仍由编辑器发布门拦截）。
    /// 须是 var：let 带默认值不进成员逐项
    /// 构造器（见 BearyPublishJob.sourceAlreadyPublished 同款注释），
    /// 写 let 会让编辑器快照构造点报 extra argument。
    var video: EntryVideo? = nil
    /// 视频日记本地文件名（压缩 mp4 与封面 JPEG；成功后随草稿一起清，
    /// 见 succeed；须是 var，见上方 video 同款说明）。
    var videoLocalFiles: [String] = []
    /// 文件附件（点按时刻的附件列；只存本地，成功后由 succeed 搬进
    /// 日记 sidecar，见 adoptDraftAttachments；须是 var，见上方 video 同款说明）。
    var attachments: [BearyDiaryAttachment] = []
    /// 语音日记项（本地化批4支16）：本地组装时音频字节按哈希进
    /// 媒体缓存、Entry.voiceKey 引用；transport 发布后本地补丁
    /// 同口径（见 succeed 的 voice 补丁）。须是 var，同 attachments。
    var voice: BearyDraftVoiceItem? = nil
    var bookId: String? = nil
    let bookOwner = BearyBookmarkStore.currentOwner()
    let bookAdmission = BearyDiaryBookStore.editorAdmission()
    /// Original editor clear generation for book and song sidecars.
    var songClearTicket: BearyLocalClearDurableState.LocalMutationTicket? = nil
    var publicationSong: BearySong? = nil
    /// 只留在这台手机：开着时发布只存本地，不走 iCloud/LAN/服务端任何一路。
    /// 须是 var，见上方 video 同款说明。
    var deviceOnly: Bool = false
    /// 游客本地桶：未登录新建发布落 -1 桶、只写本地，与
    /// deviceOnly 正交（游客篇不标只留本机，登录并入后仍可
    /// 同步）。分流认 deviceOnly || localBucket。须是 var，
    /// 见上方 video 同款说明；旧构造点不填即 false。
    var localBucket: Bool = false
    /// 视频日记时长（秒）：本地-only 发布时 snapshot.video 为 nil（未预传），
    /// 凭本字段＋videoLocalFiles 重建视频引用；发布中心上传本地
    /// 视频时也凭本字段判有无视频并带 duration。须是 var，同上。
    var videoDuration: Int? = nil
    /// 视频原图标记与上传参数（媒体迁移片2）：新建态视频发布时
    /// 才上传。片3 起发布中心无服务器回落，本组字段暂无读者
    /// （transport 路自测文件大小、封面尺寸与扩展名；本地待
    /// 同步路直接缓存本地文件），保留供片5 原图／DNG 本地引用
    /// 模型使用。须是 var 带默认值，同上；旧构造点不填即压缩口径。
    var videoIsOriginal: Bool = false
    var videoMimeType: String? = nil
    var videoFileSize: Int = 0
    var videoWidth: Int = 0
    var videoHeight: Int = 0

    /// Checked at the last writer too: snapshots can outlive editor state
    /// or originate from the retry queue. Partial arrays cannot mean no video.
    func checkedVideoMedia() -> (intent: BearyDraftVideoRecovery.Intent, ticket: BearyDraftImageStore.VideoPairTicket?) {
        if videoLocalFiles.isEmpty {
            if let video {
                return BearyDraftImageStore.validatedVideoIntent(BearyDraftVideoItem(
                    serverKey: video.key, posterKey: video.posterKey, duration: video.duration),
                    accountId: accountId)
            }
            return (videoDuration == nil ? .none : .unresolved, nil)
        }
        guard videoLocalFiles.count == 2, let duration = videoDuration else { return (.unresolved, nil) }
        return BearyDraftImageStore.validatedVideoIntent(BearyDraftVideoItem(
            localFile: videoLocalFiles[0], serverKey: video?.key,
            posterKey: video?.posterKey, posterFile: videoLocalFiles[1], duration: duration),
            accountId: accountId)
    }

    func checkedVideoIntent() -> BearyDraftVideoRecovery.Intent {
        checkedVideoMedia().intent
    }
}

/// 交接给发布中心的图片（按编辑器图片条顺序）：已有服务端 key 的
/// 不再上传；只有本地文件的发布时上传；实况视频按现有路径走——
/// 内存里有 liveVideoData 即用它，没有则按 liveVideoFile 读盘。
struct BearyPublishImage {
    let localFile: String?
    let serverKey: String?
    let liveVideoKey: String?
    let liveVideoFile: String?
    let liveVideoData: Data?
    /// 原图上传方式（#46）：编辑器交接时传入；.original 且 .orig 在盘时
    /// 中心直接按原图上传，失败整单暂存重试。默认 nil＝存量口径（旧调用方兼容，
    /// 默认值在下方显式 init 参数上；let 属性带默认值时 init 内再赋值
    /// 会报 may only be initialized once，故此处不写 = nil）。
    let uploadMode: BearyUploadMode?
    /// 原图本地文件名（与静图同 stem 的 <uuid>.orig）；nil=无原图。
    let originalFile: String?

    /// 与 memberwise init 同语义的显式 init：后两个参数保留默认值，
    /// 旧 5 参数调用方（如详情页恢复发布）无需改动。显式写出是因
    /// CI 曾报 7 参数调用 extra arguments（#1927），不再依赖合成 init。
    init(localFile: String?, serverKey: String?, liveVideoKey: String?, liveVideoFile: String?, liveVideoData: Data?, uploadMode: BearyUploadMode? = nil, originalFile: String? = nil) {
        self.localFile = localFile
        self.serverKey = serverKey
        self.liveVideoKey = liveVideoKey
        self.liveVideoFile = liveVideoFile
        self.liveVideoData = liveVideoData
        self.uploadMode = uploadMode
        self.originalFile = originalFile
    }
}

/// 一次后台发布任务：快照＋图片清单＋门禁出路＋宿主视图＋回包闭包。
/// hostView 只弱持有（Chrome 的 view，编辑器退出后 pill 挂在它上面）；
/// onPublished/onRequireLogin 是编辑器交接来的容器闭包值（不持有编辑器
/// 本身），编辑器已退场时照常执行。onPublished 回传本次发布的代次
/// （publishToken），容器只在代次仍是最新且顶层无其他 modal 时才
/// dismiss＋切时间线；否则只刷新列表——旧发布的成功回调不得关掉用户
/// 后来打开的页面（如下一篇编辑器）。
struct BearyPublishJob {
    let snapshot: PublishSnapshot
    let images: [BearyPublishImage]
    /// 本次发布的代次（容器每次开编辑器发一个）：成功时原样回传给
    /// onPublished，供容器侧比对——旧代次的成功回调不得 dismiss／切页。
    let publishToken: UUID
    /// 原日记在本次发布前已公开（编辑器读草稿持久标记所得，或中心
    /// 一键重试沿用上次部分成功态）：只发新篇，不再走门禁；
    /// start() 内同样守卫。
    /// 须是 var：let 带默认值不进成员逐项构造器（SE-0242 只认 var），
    /// 写 let 会让两处构造点报 extra argument（2026-11-17 本支 CI 实证）。
    var sourceAlreadyPublished: Bool = false
    weak var hostView: UIView?
    /// 成功回调：新日记 id＋本次发布的代次。
    let onPublished: ((String, UUID) -> Void)?
    let onRequireLogin: (() -> Void)?
    /// 第 25 轮 18 项：实况失败等“打开草稿重试”入口——编辑器已退场时由容器
    /// 打开草稿箱；nil 时失败只按 pill／toast 展示，不提供入口。
    let onOpenDraft: (() -> Void)?
    /// 失败回调（含 401 走登录门）：速写器等交接方据此复位发布中状态、
    /// 保留输入内容；nil 时失败只按 pill／toast 展示。var 带默认值，
    /// 旧构造点不用改（同 sourceAlreadyPublished 口径）。
    var onFailed: (() -> Void)? = nil
    /// 起跑回调：任务登记进 running 后、任何同步失败判定前调。
    /// 速写器据此置发布中——旧任务一键重试复用原 job（含本回调），
    /// 重试在途期间发布钮同样被拦，不再生成新 clientReq 重复发布；
    /// 同步失败（账号失配等）随后走 onFailed 摘标记，顺序
    /// begin→end 不会灰死。var 带默认值，旧构造点不用改。
    var onStarted: (() -> Void)? = nil
}

/// 发布进度：单调、不回退。按步骤（图片 0..<n、POST 为第 n 步）记账：
/// 每步先按估计字节（base64 体量）立预算；任务首个 didSendBodyData
/// 回调带回 authoritative totalBytesExpectedToSend，此时把该步预算
/// 修正为实测值；任务完成即按预算计满。进度 = 已发 / 总预算，
/// 每次取 max（旧值，新值），重试任务从 0 重报也不回退。
/// 展示侧再封顶 0.95（见 BearyPublishCenter.reportProgress），
/// 只有成功瞬间才走满 1.0。
private final class BearyPublishProgress {
    private var budgets: [Int: Int64] = [:]
    private var sent: [Int: Int64] = [:]
    private var completedSteps: Set<Int> = []
    private var lastProgress: Double = 0
    private let lock = NSLock()

    func setEstimate(step: Int, bytes: Int64) {
        lock.lock()
        budgets[step] = max(budgets[step] ?? 0, bytes)
        lock.unlock()
    }

    func update(step: Int, sent newSent: Int64, expected: Int64) -> Double {
        lock.lock()
        defer { lock.unlock() }
        if expected > 0 {
            budgets[step] = max(budgets[step] ?? 0, expected)
        }
        sent[step] = max(sent[step] ?? 0, newSent)
        return currentLocked()
    }

    func complete(step: Int) -> Double {
        lock.lock()
        defer { lock.unlock() }
        completedSteps.insert(step)
        sent[step] = budgets[step] ?? sent[step] ?? 0
        return currentLocked()
    }

    private func currentLocked() -> Double {
        var total: Int64 = 0
        var done: Int64 = 0
        for (step, budget) in budgets {
            total += budget
            if completedSteps.contains(step) {
                done += budget
            } else {
                done += min(sent[step] ?? 0, budget)
            }
        }
        guard total > 0 else { return lastProgress }
        let value = Double(done) / Double(total)
        lastProgress = max(lastProgress, value)
        return lastProgress
    }
}

/// 后台发布中心：编辑器点发布即退场后，发布流程在此继续跑——持有
/// 快照、图片清单与回包闭包，编辑器析构不影响它。单例，活得比任何
/// 一页编辑器都久；同一 draftId 同时只跑一支任务（重入即拒收，
/// 调用方留页并 toast「发布中…」）。
/// 流程：起飞前账号校验 → 本地图片并行上传（拿到 keys，按原序组装）
/// → publishEntry（一并公开时带 publish_quote，服务端一次办完）。
/// 任一步失败即停，草稿保留（交接前已落盘），失败文案走 pill（本任务的 pill 仍在时）或 toast
/// （pill 已被新任务接管时，带重试入口），并留失败记录＋草稿持久标记
/// （pill 点开的状态表与草稿箱重试入口共用；原日记已公开时只重试新篇）；
/// 成功清草稿与本地图片、pill 对勾「已发布」、走 onPublished。
/// 杀 App／切后台时发布即停、草稿可重试（不加后台任务）；单张上传
/// 成功即把 key 写回草稿，失败重试只重传未成功的图（见 persistUploadedKey）。
final class BearyPublishCenter {

    static let shared = BearyPublishCenter()

    /// 图片并行上传上限（2026-11-14）：3 路——API 会话每 host 6 并发，
    /// 留一半给时间线等其他请求；9 张图时约 3 倍于串行。
    private static let maxConcurrentUploads = 3

    /// 图片准备（读盘＋base64）走本队列，不占主线程；与编辑器
    /// imagePrepQueue 同款分工。
    private let ioQueue = DispatchQueue(label: "beary.publishCenter", qos: .userInitiated)

    private var running: [String: RunningJob] = [:]
    /// 当前可见的 pill（同一时刻只一块；新任务接管时旧 pill 被 show 移除）。
    /// 多篇并行时 pill 报篇数（「正在发布 N 篇」）、点开列各篇状态；
    /// 被接管任务的失败不再走 pill，改走 toast＋失败记录＋草稿箱重试入口。
    private weak var currentPill: BearyPublishPillView?
    /// 发布失败记录（key = draftId ?? clientReq）：原任务＋失败文案＋
    /// 失败时原日记是否已公开＋失败时草稿原样（重试指纹）。供 pill 状态表
    /// 与一键重试用；重试开始／新一轮发布开始即失效（另见 start()）；
    /// 超 BearyRetryPolicy.publishFailureRecordLimit 条时丢最旧一条
    /// （内存 bound，不是重试次数）。草稿删除不另行通知——重试前按指纹核对，
    /// 草稿不在即失效、改走编辑器。
    private struct ReceiptKey: Hashable {
        let accountId: Int
        let draftId: String?
        let clientReq: String
    }
    private var receipts: [ReceiptKey: BearyPublishReceipt] = [:]

    private func receiptKey(_ snapshot: PublishSnapshot) -> ReceiptKey {
        ReceiptKey(accountId: snapshot.accountId ?? SessionManager.localAccountId,
                   draftId: snapshot.draftId, clientReq: snapshot.clientReq)
    }

    private func committedReceipt(_ snapshot: PublishSnapshot) -> BearyPublishReceipt? {
        let key = receiptKey(snapshot)
        if let receipt = receipts[key] { return receipt }
        guard let draftId = snapshot.draftId else { return nil }
        if let receipt = BearyDraftStore.loadAll(forAccount: snapshot.accountId)
            .first(where: { $0.draftId == draftId && $0.clientReq == snapshot.clientReq })?.committedReceipt {
            return receipt
        }
        if let accountId = snapshot.accountId {
            let lanId = BearyLANIdMap.lanId(forClientReq: snapshot.clientReq)
            if BearyLANIdMap.clientReq(forLanId: lanId, accountId: accountId) == snapshot.clientReq {
                return BearyPublishReceipt(entryId: lanId, clientReq: snapshot.clientReq, accountId: accountId,
                                           draftFingerprint: nil, expectedEntry: nil)
            }
        }
        return nil
    }

    private var failedJobs: [String: FailedPublish] = [:]

    private init() {}

    /// 同一草稿是否正在后台发布（草稿箱打开／删除的守卫）。
    func isPublishing(draftId: String?) -> Bool {
        guard let key = draftId else { return false }
        return running[key] != nil
    }

    /// 一键重试的结果：started = 已开始重跑；alreadyRunning = 该篇已在发布中；
    /// needsEditor = 中心无原任务／草稿已变／草稿不在，请从草稿箱打开再发布
    /// （编辑器读草稿持久标记后仍只发新篇）。
    enum PublishRetryResult {
        case started
        case alreadyRunning
        case needsEditor
    }

    /// 一次失败的发布：原任务（快照＋图片＋回调）＋失败文案＋失败时原日记
    /// 是否已公开＋失败时草稿原样（重试指纹）。草稿为 nil = 失败时草稿已不在，
    /// 重试一律走编辑器。
    private struct FailedPublish {
        let job: BearyPublishJob
        let message: String
        let sourcePublished: Bool
        let failedAt: Date
        let draft: BearyDraft?

        /// 草稿仍与失败时一致（正文／标题／天气／引用／@／位置／
        /// 可见性／图片清单逐项比对；updatedAt 每次保存都刷新，不能当改过依据）。
        func matches(draft: BearyDraft) -> Bool {
            guard let fingerprint = self.draft?.publicationFingerprint else { return false }
            return draft.publicationFingerprint == fingerprint
        }
    }

    /// 交接一支发布任务。返回 false = 同一草稿已有在途任务，本次拒收，
    /// 调用方不得退出编辑器。调用方须在主线程调（后台线程调时自动 hop）。
    @discardableResult
    func start(job: BearyPublishJob) -> Bool {
        if !Thread.isMainThread {
            var result = false
            DispatchQueue.main.sync { result = start(job: job) }
            return result
        }
        // 防御分流：只留本机／游客本地桶快照误入 start()（如
        // 一键重试旧路）时改走本地发布，绝不把本地篇发上
        // 服务端、也不让游客撞 401。
        // Commit a private diary with its song through the same local writer
        // used for pending sync. A transport ACK may precede the local row.
        // No change to visibility or deviceOnly, and existing receipts win.
        // Date-only transports cannot carry an explicit minute. Use the existing local writer and sync the committed entry.
        if committedReceipt(job.snapshot) != nil ||
            job.snapshot.diaryInstantMs != nil ||
            (job.snapshot.publicationSong != nil && job.snapshot.visibility == "private" && job.snapshot.draftId != nil) ||
            BearyGuestPublishPolicy.usesLocalPublish(deviceOnly: job.snapshot.deviceOnly, localBucket: job.snapshot.localBucket) {
            return publishLocalOnly(job: job)
        }
        // 片3：选路只定一次并冻结进 RunningJob。无可用同步路
        // （WebDAV／iCloud／LAN 都没有）不再回落服务器上传／
        // POST，改走本地发布待同步（条目 id 沿用 clientReq、
        // 图片视频全本地、deviceOnly 不置位；同步路可用后由
        // 同步轮次带走）。选路与起跑之间路况变化不影响本轮。
        let selection = Self.selectTransport(accountId: job.snapshot.accountId)
        if BearyGuestPublishPolicy.usesPendingSyncPublish(
            deviceOnly: job.snapshot.deviceOnly,
            localBucket: job.snapshot.localBucket,
            hasTransport: selection.transport != nil) {
            return publishLocalOnly(job: job)
        }
        let key = job.snapshot.draftId ?? job.snapshot.clientReq
        guard running[key] == nil else { return false }
        let runningJob = RunningJob(job: job, selection: selection)
        running[key] = runningJob
        // 起跑即通知交接方置发布中（速写器重试共用此标记防重复发布）；
        // 须在下方账号校验等同步 fail() 之前，失败的 onFailed 才能
        // 在 begin 之后摘标记。拒收（同 key 在途）上方已 return，不调。
        job.onStarted?()
        // 两阶段上传：暂存目录里超过一天的残留原图（上次补传中途被杀 App
        // 剩下的），起飞时顺手清掉。
        Self.sweepStaleStagedOriginals()
        // 新一轮发布开始即清旧失败记录与草稿持久标记（失败行与重试入口
        // 随之消失；本轮再失败由 fail() 重写）。只在有记录时写盘，
        // 不给首次发布多一次写盘。
        if failedJobs[key] != nil {
            failedJobs.removeValue(forKey: key)
            clearPublishFailureMark(draftId: job.snapshot.draftId, accountId: job.snapshot.accountId)
        }
        // 第 25 轮 17 项：发布前一次性估算全部步骤的总预算（图片＋POST），
        // 再开始第一步——进度分母从一开始就是总量，首图传完不再冲到 0.95。
        seedTotalEstimate(for: job, road: runningJob.transportKind, into: runningJob.progress)
        if let host = job.hostView {
            let pill = BearyPublishPill.show(in: host)
            currentPill = pill
            runningJob.pill = pill
            pill.setTapHandler { [weak self] in self?.presentStatusSheet() }
            refreshPillTitle()
        }
        // 起飞前账号校验：快照发起账号与当前账号失配即中止、不发请求，
        // 草稿保留（交接前已落盘），pill 用现有账号失配文案。
        // 原日记已公开的重试（sourceAlreadyPublished）同样可能在此失配，
        // 文案认 RunningJob 的部分成功态，不再一律按未公开写。
        if let expected = job.snapshot.originAccountId,
           BearyAPI.shared.authAccountId != expected {
            fail(runningJob, message: accountMismatchMessage())
            return true
        }
        // 原日记已公开的重试（sourceAlreadyPublished）只发新篇。
        uploadNext(runningJob)
        return true
    }

    // MARK: - 步骤

    /// 图片上传入口（主线程）：已有 key 的图直接记结果、不再上传；
    /// 其余图最多 3 路并行上传（见 pumpUploads），keys 按原序组装后转 POST。
    /// 2026-11-14（132 真机）：旧版逐张串行传，9 张图要等 9 个往返，
    /// 发布钮放开后用户点发布即交接、中心一次接多张未传图时串行太慢；
    /// 并行上限 3——API 会话每 host 6 并发，留一半给时间线等其他请求。
    /// 进度仍按步记账（BearyPublishProgress 各步独立预算，乱序完成不回退）。
    private func uploadNext(_ runningJob: RunningJob) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !runningJob.finished else { return }
        let job = runningJob.job
        // 起飞前账号校验（旧 uploadPrepared 令牌门控与 performPublish 入口
        // 同款）：切号后不再用新账号 cookie 传旧账号的图片或发帖，草稿保留；
        // 部分成功态（原日记已公开）用部分成功口径。
        if let expected = job.snapshot.originAccountId,
           BearyAPI.shared.authAccountId != expected {
            fail(runningJob, message: accountMismatchMessage())
            return
        }
        // 已有服务端 key 的图不再上传（旧草稿、旧版已传完的图），直接记结果。
        for (index, image) in job.images.enumerated() {
            if let key = image.serverKey {
                runningJob.uploadResults[index] = key
                // 入库 dims（补修组C）：已有 key 不走上传、拿不到上传
                // 宽高，量本地草稿文件／本机媒体文件头补上；都量不到
                // 留空，首帧回落实测缓存／280。
                if runningJob.uploadDims[index] == nil {
                    let localURL = image.localFile.flatMap {
                        BearyDraftImageStore.fileURL(for: $0, accountId: job.snapshot.accountId)
                    }
                    if let url = localURL ?? BearyCloudKitSync.localMediaFileURL(forKey: key),
                       let size = BearyImagePrep.pixelSize(ofFileAt: url),
                       size.width > 0, size.height > 0 {
                        runningJob.uploadDims[index] = [size.width, size.height]
                    }
                }
                if let liveKey = image.liveVideoKey {
                    runningJob.uploadLiveResults[index] = liveKey
                }
                runningJob.uploadFinished += 1
            }
        }
        if runningJob.uploadFinished >= job.images.count {
            finishUploadsAndPost(runningJob)
            return
        }
        pumpUploads(runningJob)
    }

    /// 并行泵：同时在途不超过 3 路；每路完成时补起下一张（见 uploadOne
    /// 完成分支）。无本地文件又无 key 的项是交接时已守卫的程序错误，
    /// 按图片失效处理，不编新文案（与旧串行版同款）。
    private func pumpUploads(_ runningJob: RunningJob) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !runningJob.finished else { return }
        let job = runningJob.job
        while runningJob.uploadInFlight < Self.maxConcurrentUploads,
              runningJob.uploadStarted < job.images.count {
            let index = runningJob.uploadStarted
            runningJob.uploadStarted += 1
            let image = job.images[index]
            if image.serverKey != nil { continue }
            guard image.localFile != nil else {
                fail(runningJob, message: Self.message(forPublishError: .server("image unavailable", nil)))
                return
            }
            runningJob.uploadInFlight += 1
            uploadOne(runningJob, index: index, image: image)
        }
    }

    /// 单张上传：ioQueue 上读盘＋base64，网络任务建好后回主线程记账。
    /// 完成分支在主线程跑：成功记结果、补起下一路、全部落袋后按序组装
    /// 转 POST；失败即停整单（草稿保留，旧串行版同款）。
    private func uploadOne(_ runningJob: RunningJob, index: Int, image: BearyPublishImage) {
        let job = runningJob.job
        guard let localFile = image.localFile else { return }
        let step = index
        let accountId = job.snapshot.accountId
        ioQueue.async { [weak self, weak runningJob] in
            guard let self = self, let runningJob = runningJob, !runningJob.finished else { return }
            guard let prepared = BearyDraftImageStore.existingPreparedJPEG(fullName: localFile, accountId: accountId) else {
                DispatchQueue.main.async {
                    self.fail(runningJob, message: Self.message(forPublishError: .server("image unavailable", nil)))
                }
                return
            }
            // 原画质定版（2026-12-14 Li 定）：原图档直接发原图字节
            // （剥 GPS、按实测格式），不再先发压缩版再后台补传换
            // key；原图不可用（缺文件／格式认不出／剥 GPS 失败／
            // 无尺寸）整单失败、草稿暂存待重试，绝不回落压缩。
            // 存量压缩草稿（uploadMode 非原图）发存量本地字节原样，
            // 不再二次编码。
            var fullData = prepared.full.data
            var fullWidth = prepared.full.w
            var fullHeight = prepared.full.h
            var fullMimeType = "image/jpeg"
            if image.uploadMode == .original {
                guard let originalFile = image.originalFile,
                      let rawData = BearyDraftImageStore.originalData(for: originalFile),
                      let stripped = BearyImagePrep.strippedGPSData(rawData),
                      let mime = BearyImagePrep.mimeType(of: stripped),
                      BearyImagePrep.originalUploadMimeTypes.contains(mime),
                      let pixelSize = BearyImagePrep.pixelSize(of: stripped),
                      pixelSize.width > 0, pixelSize.height > 0 else {
                    DispatchQueue.main.async {
                        self.fail(runningJob, message: NSLocalizedString("publish.failed_retry", comment: ""))
                    }
                    return
                }
                fullData = stripped
                fullWidth = pixelSize.width
                fullHeight = pixelSize.height
                fullMimeType = mime
            }
            var videoData = image.liveVideoData
            if videoData == nil, let videoFile = image.liveVideoFile {
                videoData = BearyDraftImageStore.videoData(for: videoFile)
                if videoData == nil {
                    DispatchQueue.main.async {
                        // 实况视频已丢：与编辑器恢复态同口径，不静默降级为静态。
                        self.fail(runningJob, message: NSLocalizedString("live_photo.video_missing_reselect", comment: ""))
                    }
                    return
                }
            }
            // 进度估算按实发字节算——transport（WebDAV／LAN／iCloud）
            // 是 raw 字节；+100 是本步固定开销。
            let estimate = fullData.count + prepared.thumb.count
                + (videoData?.count ?? 0) + 100
            runningJob.progress.setEstimate(step: step, bytes: Int64(estimate))
            let progressHandler: (Int64, Int64) -> Void = { [weak self, weak runningJob] sent, expected in
                guard let self = self, let runningJob = runningJob else { return }
                let value = runningJob.progress.update(step: step, sent: sent, expected: expected)
                DispatchQueue.main.async {
                    self.reportProgress(runningJob, value: value)
                }
            }
            // 片3：start() 已把无同步路的任务分流到本地待同步，
            // 本处 transport 必非空；防御性缺失时停单保留草稿，
            // 绝不回落服务器上传。
            guard let transport = runningJob.transport else {
                DispatchQueue.main.async {
                    self.fail(runningJob, message: NSLocalizedString("publish.failed_retry", comment: ""))
                }
                return
            }
            // transport 路：raw 字节流式上传（uploadMedia），不走 base64
            // dataURL。回包校验 key / liveKey 缺失即失败，再进共用的完成分支。
            let uploadedWidth = fullWidth
            let uploadedHeight = fullHeight
            transport.uploadMedia(data: fullData, mimeType: fullMimeType, width: fullWidth, height: fullHeight, thumbData: prepared.thumb, liveVideoData: videoData, fingerprint: nil, progress: progressHandler) { [weak self, weak runningJob] result in
                DispatchQueue.main.async {
                    guard let self = self, let runningJob = runningJob else { return }
                    let mapped: Result<BearyImageUploadAttempt.Success, BearyImageUploadAttempt.Failure>
                    switch result {
                    case .success(let uploaded):
                        if let key = uploaded.key, !key.isEmpty {
                            if videoData != nil, uploaded.liveKey == nil || uploaded.liveKey?.isEmpty == true {
                                mapped = .failure(.missingLiveKey)
                            } else {
                                mapped = .success(BearyImageUploadAttempt.Success(key: key, liveKey: uploaded.liveKey))
                            }
                        } else {
                            mapped = .failure(.missingKey)
                        }
                    case .failure(let error):
                        mapped = .failure(.network(error))
                    }
                    self.handleImageUploadResult(mapped, runningJob: runningJob, index: index, image: image, width: uploadedWidth, height: uploadedHeight)
                }
            }
        }
    }

    /// 单张上传完成分支（主线程）：成功记结果、补起下一路、全部落袋后按序组装
    /// 转 POST；失败即停整单（草稿保留，旧串行版同款）。transport 回包
    /// 先映射成同一 Failure 型（见 uploadOne）。
    private func handleImageUploadResult(_ result: Result<BearyImageUploadAttempt.Success, BearyImageUploadAttempt.Failure>, runningJob: RunningJob, index: Int, image: BearyPublishImage, width: Int, height: Int) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !runningJob.finished else { return }
        runningJob.uploadInFlight -= 1
        let value = runningJob.progress.complete(step: index)
        self.reportProgress(runningJob, value: value)
        switch result {
        case .success(let uploaded):
            // 回包校验已在 BearyImageUploadAttempt 内完成（key 缺失／
            // 附带实况时 liveKey 缺失按失败，见 .failure 分支）。
            runningJob.uploadResults[index] = uploaded.key
            // 入库 dims（补修组C）：上传实测宽高按下标记下，组装时
            // 按终态 key 写进条目 imgDims。
            if width > 0, height > 0 {
                runningJob.uploadDims[index] = [width, height]
            }
            if let liveKey = uploaded.liveKey {
                runningJob.uploadLiveResults[index] = liveKey
            }
            runningJob.uploadFinished += 1
            // #52：成功即把 key 写回草稿（见 persistUploadedKey），
            // 失败重试从草稿重建任务时这张图直接跳过，不再重传。
            self.persistUploadedKey(runningJob, index: index, image: image, key: uploaded.key, liveKey: uploaded.liveKey)
            self.pumpUploads(runningJob)
            if runningJob.uploadFinished >= runningJob.job.images.count {
                self.finishUploadsAndPost(runningJob)
            }
        case .failure(let failure):
            switch failure {
            case .missingKey:
                self.fail(runningJob, message: NSLocalizedString("publish.failed_retry", comment: ""))
            case .missingLiveKey:
                // 第 25 轮 18 项：编辑器已退场、pill 不可点，“请点图重试”
                // 无处可点——改提示打开草稿重试，并经 fail() 的草稿入口
                // 呈现（见 openDraftOnFailure）。
                runningJob.openDraftOnFailure = true
                self.fail(runningJob, message: NSLocalizedString("publish.live_video_upload_failed_saved_as_draft", comment: ""))
            case .network(let error):
                self.fail(runningJob, error: error)
            }
        }
    }

    /// #52：单张上传成功即把 key／liveKey 写回草稿，失败重试不再重传这张图。
    /// 只更新对应草稿图项的 serverKey／liveVideoKey／state（.uploaded），
    /// 本地文件与 liveVideoFile 不动；成功清草稿时整篇随之删除，无残留表。
    /// 写回走草稿 ioQueue（串行，并行 3 路的写回互不交错）；主线程只记内存态，
    /// 不再同步读盘写盘（B-P0-3：100+ 草稿时一次全库解码＋逐图读头会卡住发布进度）。
    /// 写盘失败只丢本次写回（重试时最多重传这一张），不阻塞发布流程；失败记日志。
    private func persistUploadedKey(_ runningJob: RunningJob, index: Int, image: BearyPublishImage, key: String, liveKey: String?) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard let draftId = runningJob.job.snapshot.draftId,
              let localFile = image.localFile else { return }
        let accountId = runningJob.job.snapshot.accountId
        // B-P0-3：整库读＋改＋写整段进 ioQueue（与草稿箱读写同队列，不插队）；
        // 读不到草稿（已删）时直接返回，发布本身不受影响。
        BearyDraftStore.ioQueue.async {
            guard var draft = BearyDraftStore.loadAll(forAccount: accountId).first(where: { $0.draftId == draftId }) else { return }
            // 按本地文件名定位（交接清单与草稿图片同序同源，localFile 唯一）；
            // 找不到时按同下标兜底（仅当该项尚未有 key）。
            var target = draft.images.firstIndex(where: { $0.localFile == localFile })
            if target == nil, index < draft.images.count, draft.images[index].serverKey == nil {
                target = index
            }
            guard let target = target else { return }
            draft.images[target].serverKey = key
            if let liveKey = liveKey {
                draft.images[target].liveVideoKey = liveKey
            }
            draft.images[target].state = .uploaded
            if !BearyDraftStore.save(draft, forAccount: accountId) {
                NSLog("[BearyPublishCenter] persistUploadedKey save failed account=\(accountId ?? -1) draft=\(draftId)")
            }
        }
    }

    /// 全部图片落袋后按原序组装 keys／liveVideos，再进 POST。
    private func finishUploadsAndPost(_ runningJob: RunningJob) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !runningJob.finished else { return }
        var keys: [String] = []
        var liveVideos: [String: String] = [:]
        for index in runningJob.job.images.indices {
            guard let key = runningJob.uploadResults[index] else {
                fail(runningJob, message: Self.message(forPublishError: .server("image unavailable", nil)))
                return
            }
            keys.append(key)
            if let liveKey = runningJob.uploadLiveResults[index] {
                liveVideos[key] = liveKey
            }
        }
        runningJob.imageKeys = keys
        runningJob.liveVideos = liveVideos
        var imgDims: [String: [Int]] = [:]
        for index in keys.indices {
            if let dims = runningJob.uploadDims[index], dims.count >= 2, dims[0] > 0, dims[1] > 0 {
                imgDims[keys[index]] = dims
            }
        }
        runningJob.imgDims = imgDims
        runPost(runningJob)
    }

    private func runPost(_ runningJob: RunningJob) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !runningJob.finished else { return }
        // POST 前再校验发起账号（旧串行版在 uploadNext 递归末尾校验，
        // 并行版的组装入口在此补同一道校验）：切号后不发帖，草稿保留。
        if let expected = runningJob.job.snapshot.originAccountId,
           BearyAPI.shared.authAccountId != expected {
            fail(runningJob, message: accountMismatchMessage())
            return
        }
        let job = runningJob.job
        let snapshot = job.snapshot
        let step = job.images.count
        // POST 体很小（正文＋keys＋小字段），估计 = 正文 UTF-8 字节＋1KB；
        // 首个 didSendBodyData 回调带回实测值修正。
        let estimate = snapshot.content.utf8.count + 1024
        runningJob.progress.setEstimate(step: step, bytes: Int64(estimate))
        let progressHandler: (Int64, Int64) -> Void = { [weak self, weak runningJob] sent, expected in
            guard let self = self, let runningJob = runningJob else { return }
            let value = runningJob.progress.update(step: step, sent: sent, expected: expected)
            DispatchQueue.main.async {
                self.reportProgress(runningJob, value: value)
            }
        }
        // 视频日记 POST 前先上传（媒体迁移片2：新建态停预上传，
        // snapshot.video 一般为 nil，不再以它为唯一门）——有本地
        // 视频文件（videoLocalFiles 两件＋时长）就先经 transport
        // 传再 POST（旧 server key 对端认不得，本地文件重传一遍）。
        // 片3：无同步路的任务已在 start() 分流本地待同步，不进
        // 本处；防御性 transport 缺失时停单保留草稿，绝不回落
        // 服务器上传、也不发无视频版。
        // Route every nonempty video intent through the background validator.
        // Do not parse AVAsset metadata on the main queue.
        if !snapshot.videoLocalFiles.isEmpty || snapshot.video != nil || snapshot.videoDuration != nil {
            guard let transport = runningJob.transport else {
                fail(runningJob, message: NSLocalizedString("publish.failed_retry", comment: ""))
                return
            }
            uploadTransportVideoForPost(runningJob, transport: transport, progressHandler: progressHandler, step: step)
            return
        }
        publishEntryForPost(runningJob, progressHandler: progressHandler, step: step)
    }

    /// transport 路视频日记预传：本地视频文件（videoLocalFiles[0]）与封面
    /// （videoLocalFiles[1]）经 uploadMediaFile 流式上传（与视频日记
    /// transport 流式上传）；成功后把 transportVideo 写进
    /// RunningJob 再进 POST；失败即停整单（不静默发无视频版）；本地
    /// 文件缺失同样失败（视频是本篇的一部分，不是可丢的附件）。
    private func uploadTransportVideoForPost(_ runningJob: RunningJob, transport: BearySyncTransport, progressHandler: @escaping (Int64, Int64) -> Void, step: Int) {
        let snapshot = runningJob.job.snapshot
        let epoch = BearyAPI.shared.authEpoch
        let key = snapshot.draftId ?? snapshot.clientReq
        DispatchQueue.global(qos: .userInitiated).async { [weak self, weak runningJob] in
            let checked = snapshot.checkedVideoMedia()
            var prepared: (ticket: BearyDraftImageStore.VideoPairTicket, duration: Int,
                           width: Int, height: Int, fileSize: Int64, posterData: Data)?
            if case .localPair(_, _, let duration) = checked.intent,
               let ticket = checked.ticket,
               let posterData = try? Data(contentsOf: ticket.posterURL), !posterData.isEmpty,
               let posterImage = UIImage(data: posterData),
               let fileSize = FileManager.default.fileSize(at: ticket.videoURL), fileSize > 0,
               ticket.isCurrent() {
                let width = Int(posterImage.size.width), height = Int(posterImage.size.height)
                if width > 0, height > 0 {
                    prepared = (ticket, duration, width, height, fileSize, posterData)
                }
            }
            let result = prepared
            DispatchQueue.main.async {
                guard let self = self, let runningJob = runningJob,
                      !runningJob.finished, self.running[key] === runningJob else { return }
                guard epoch == BearyAPI.shared.authEpoch,
                      snapshot.originAccountId == nil || snapshot.originAccountId == BearyAPI.shared.authAccountId else {
                    self.fail(runningJob, message: self.accountMismatchMessage())
                    return
                }
                guard let result, result.ticket.isCurrent() else {
                    self.fail(runningJob, message: Self.message(forPublishError: .server("video unavailable", nil)))
                    return
                }
                self.sendValidatedTransportVideo(runningJob, transport: transport,
                    ticket: result.ticket, duration: result.duration, width: result.width,
                    height: result.height, fileSize: result.fileSize, posterData: result.posterData,
                    progressHandler: progressHandler, step: step)
            }
        }
    }

    private func sendValidatedTransportVideo(_ runningJob: RunningJob, transport: BearySyncTransport,
                                             ticket: BearyDraftImageStore.VideoPairTicket,
                                             duration: Int, width: Int, height: Int, fileSize: Int64,
                                             posterData: Data, progressHandler: @escaping (Int64, Int64) -> Void,
                                             step: Int) {
        let videoURL = ticket.videoURL
        let mimeType = videoURL.pathExtension.lowercased() == "mov" ? "video/quicktime" : "video/mp4"
        transport.uploadMediaFile(
            fileURL: videoURL, mimeType: mimeType, duration: duration,
            width: width, height: height, fileSize: Int(fileSize), posterData: posterData,
            resume: BearyMediaResumeState(),
            progress: { _, _ in },
            onResumeState: { _ in },
            isCancelled: { [weak runningJob] in runningJob?.finished == true }
        ) { [weak self, weak runningJob] result in
            DispatchQueue.main.async {
                guard let self = self, let runningJob = runningJob, !runningJob.finished else { return }
                switch result {
                case .success(let uploaded):
                    guard let posterKey = uploaded.posterKey else {
                        self.fail(runningJob, message: Self.message(forPublishError: .server("video unavailable", nil)))
                        return
                    }
                    runningJob.transportVideo = EntryVideo(key: uploaded.key, posterKey: posterKey, duration: duration)
                    self.publishEntryForPost(runningJob, progressHandler: progressHandler, step: step)
                case .failure(let error):
                    self.fail(runningJob, error: error)
                }
            }
        }
    }

    /// POST 本体（只走 transport；片3 起无服务器 POST 回落）。
    /// LAN 成功时把 lanId -> clientReq 记进映射（接收端在
    /// servePublishEntry 里已记过同一对）；iCloud 回包 id 即
    /// clientReq（不是 lan id，不记映射）。transport 防御性
    /// 缺失时停单保留草稿。
    private func publishEntryForPost(_ runningJob: RunningJob, progressHandler: @escaping (Int64, Int64) -> Void, step: Int) {
        let job = runningJob.job
        let snapshot = job.snapshot
        let publishCompletion: (Result<BearyPublishResult, APIError>) -> Void = { [weak self, weak runningJob] result in
            DispatchQueue.main.async {
                guard let self = self, let runningJob = runningJob, !runningJob.finished else { return }
                let value = runningJob.progress.complete(step: step)
                self.reportProgress(runningJob, value: value)
                switch result {
                case .success(let resp):
                    if let entryId = resp.id {
                        if BearyLANIdMap.isLanId(entryId), let accountId = snapshot.accountId {
                            BearyLANIdMap.notePublished(accountId: accountId, lanId: entryId, clientReq: snapshot.clientReq)
                        }
                        var expected = Entry()
                        expected.id = entryId
                        expected.content = snapshot.content
                        expected.title = snapshot.title
                        expected.createdAt = resp.publishAt
                        expected.updatedAt = resp.publishAt
                        expected.images = runningJob.imageKeys
                        expected.liveVideos = runningJob.liveVideos
                        let video = runningJob.transportVideo ?? snapshot.video
                        expected.videoKey = video?.key
                        expected.videoPosterKey = video?.posterKey
                        expected.videoDuration = video?.duration
                        expected.weather = snapshot.weather
                        expected.temperatureC = snapshot.weather == nil ? nil : snapshot.temperature
                        expected.tags = snapshot.tags
                        expected.quoteId = snapshot.quoteId
                        expected.locationName = snapshot.locationName
                        expected.locationDistrict = snapshot.locationDistrict
                        expected.locationLatitude = snapshot.locationLatitude
                        expected.locationLongitude = snapshot.locationLongitude
                        expected.locationCountry = snapshot.locationCountry
                        expected.locationRegion = snapshot.locationRegion
                        expected.locationCity = snapshot.locationCity
                        expected.locationStreet = snapshot.locationStreet
                        if resp.deduped != true, let time = resp.publishAt {
                            runningJob.sproutReceipt.commit(entryId, time: time,
                                owner: snapshot.accountId ?? SessionManager.localAccountId, ticket: snapshot.songClearTicket)
                        }
                        self.succeed(runningJob, entryId: entryId, expectedEntry: expected, requireExistingPrimary: resp.deduped == true)
                    } else {
                        // 成功回包无 id：按旧口径发布失败，草稿保留。
                        self.fail(runningJob, message: NSLocalizedString("publish.failed_retry", comment: ""))
                    }
                case .failure(let error):
                    self.fail(runningJob, error: error)
                }
            }
        }
        guard let transport = runningJob.transport else {
            fail(runningJob, message: NSLocalizedString("publish.failed_retry", comment: ""))
            return
        }
        transport.publishEntry(
            content: snapshot.content, images: runningJob.imageKeys,
            weather: snapshot.weather, quoteId: snapshot.quoteId, published: snapshot.published,
            mentionedUserId: nil, title: snapshot.title,
            clientReq: snapshot.clientReq, locationName: snapshot.locationName,
            locationDistrict: snapshot.locationDistrict, locationLatitude: snapshot.locationLatitude,
            locationLongitude: snapshot.locationLongitude, locationCountry: snapshot.locationCountry,
            locationRegion: snapshot.locationRegion, locationCity: snapshot.locationCity,
            locationStreet: snapshot.locationStreet, temperature: snapshot.temperature,
            liveVideos: runningJob.liveVideos.nilIfEmpty,
            imgDims: runningJob.imgDims.nilIfEmpty,
            visibility: snapshot.visibility,
            tags: snapshot.tags,
            date: snapshot.date,
            timeZoneName: snapshot.tzName,
            video: runningJob.transportVideo ?? snapshot.video,
            publishQuote: false,
            uploadProgress: progressHandler,
            completion: publishCompletion
        )
    }

    // MARK: - 终态

    /// 成功：清草稿与本地图片、pill 对勾「已发布」、音效震动、走 onPublished。
    private func succeed(_ runningJob: RunningJob, entryId: String, expectedEntry: Entry? = nil,
                         retryReceipt: BearyPublishReceipt? = nil, requireExistingPrimary: Bool = false) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !runningJob.finished, !runningJob.finishing else { return }
        runningJob.finishing = true
        let snapshot = runningJob.job.snapshot
        let accountId = snapshot.accountId ?? SessionManager.localAccountId
        let receipt = retryReceipt ?? BearyPublishReceipt(
            entryId: entryId, clientReq: snapshot.clientReq, accountId: accountId,
            draftFingerprint: runningJob.draftFingerprint, expectedEntry: expectedEntry)
        receipts[receiptKey(snapshot)] = receipt
        BearyDraftStore.ioQueue.async {
            var songChangedAfterCommit = false
            // Use the primary diary serialization boundary. A receipt retry
            // never reconstructs, reinserts or changes the primary entry.
            let completed = BearyEntrySync.shared.runDiaryDiskWriteSync(accountId: accountId) {
                guard receipt.accountId == accountId, receipt.clientReq == snapshot.clientReq else { return false }
                if let draftId = snapshot.draftId {
                    guard BearyDraftStore.recordCommittedEntry(draftId: draftId, receipt: receipt, forAccount: accountId),
                          let expected = receipt.draftFingerprint,
                          BearyDraftStore.completeExportDrafts(forAccount: accountId)?.first(where: { $0.draftId == draftId })?.publicationFingerprint == expected
                    else { return false }
                }
                if let draftId = snapshot.draftId,
                   !BearyDraftSongStore.matchesPublication(snapshot.publicationSong, draftId: draftId) { return false }
                if let expectedAccount = snapshot.originAccountId,
                   BearyAPI.shared.authAccountId != expectedAccount { return false }
                guard let currentTrash = BearyTrashSyncStore.completeExportItems(accountId: accountId),
                      !currentTrash.contains(where: { $0.id == entryId || $0.id == receipt.entryId }),
                      BearyTombstoneStore.publicationTombstonesAreClear(
                        entryIds: [entryId, receipt.entryId], accountId: accountId, allowRestored: true)
                else { return false }
                // A transport acknowledgement alone is not a local diary.
                // Keep the source draft on a missing or mismatched receipt.
                if retryReceipt != nil || requireExistingPrimary || snapshot.publicationSong != nil {
                    guard let entries = BearyEntrySyncStore.strictReceiptEntries(accountId: accountId, matching: [entryId]),
                          entries.count == 1,
                          receipt.permitsSidecarRetry(accountId: accountId, clientReq: snapshot.clientReq,
                            draftFingerprint: runningJob.draftFingerprint, current: entries.first, resolvedId: entryId,
                            trashed: false, purged: false),
                          BearyDiaryAttachmentStore.permitsPublicationRetry(snapshot.attachments, entryId: entryId, accountId: accountId),
                          BearyVoiceStore.permitsPublicationRetry(voice: snapshot.voice, entryId: entryId, accountId: accountId)
                    else { return false }
                }
                let success = BearyCommitCompletion.run(primary: { true }, sidecars: [
                    {
                        guard let bookId = snapshot.bookId else { return true }
                        return BearyLocalClearDurableState.withLocalMutation(snapshot.songClearTicket) {
                            BearyDiaryBookStore.completePublicationBook(
                                accountId: accountId, entryId: entryId, bookId: bookId,
                                admission: snapshot.bookAdmission
                            ) {
                                snapshot.bookOwner.accountId == accountId &&
                                    snapshot.bookOwner == BearyBookmarkStore.currentOwner() &&
                                    BearyLocalClearDurableState.acceptsLocalMutation(snapshot.songClearTicket)
                            }
                        } ?? false
                    },
                    {
                        BearyDiaryAttachmentStore.adoptDraftAttachments(snapshot.attachments, entryId: entryId, accountId: accountId).isEmpty
                    },
                    {
                        guard let voice = snapshot.voice else { return true }
                        return BearyVoiceStore.copyForCommit(voiceId: voice.voiceId, fileExtension: voice.fileExtension, toEntryId: entryId, accountId: accountId)
                            && BearyTranscriptStore.copyForCommit(voiceId: voice.voiceId, toEntryId: entryId, accountId: accountId)
                    }
                ])
                guard success else { return false }
                // Check the exact draft again before writing any song. No
                // replacement draft may be consumed by a previous callback.
                BearyDraftStore.writeLock.lock()
                defer { BearyDraftStore.writeLock.unlock() }
                if let draftId = snapshot.draftId {
                    guard BearyDraftSongStore.matchesPublication(snapshot.publicationSong, draftId: draftId) else { return false }
                    if retryReceipt != nil,
                       let prior = BearyPublishedSongStore.read(entryID: entryId),
                       prior.operationID == "publish-entry:" + snapshot.clientReq,
                       prior.song != snapshot.publicationSong {
                        songChangedAfterCommit = true
                        return false
                    }
                }
                // The diary writer still owns this row and has excluded trash
                // and permanent deletion. Never write a song from a UI callback.
                if let song = snapshot.publicationSong {
                    func ownsSong() -> Bool {
                        snapshot.bookOwner.accountId == accountId &&
                            snapshot.bookOwner == BearyBookmarkStore.currentOwner() &&
                            BearyLocalClearDurableState.acceptsLocalMutation(snapshot.songClearTicket)
                    }
                    guard ownsSong(), BearyLocalClearDurableState.withLocalMutation(snapshot.songClearTicket, {
                        BearyPublishedSongStore.completeNewPublication(song, entryID: entryId,
                            clientRequest: snapshot.clientReq, owner: accountId, isCurrent: ownsSong)
                    }) == true else { return false }
                }
                if let draftId = snapshot.draftId {
                    guard let fingerprint = receipt.draftFingerprint,
                          BearyDraftSongStore.matchesPublication(snapshot.publicationSong, draftId: draftId),
                          BearyDraftStore.delete(draftId: draftId, forAccount: accountId, matchingFingerprint: fingerprint)
                    else { return false }
                    _ = BearyLocalClearDurableState.withLocalMutation(snapshot.songClearTicket) {
                        BearyDraftSongStore.set(nil, draftId: draftId)
                    }
                }
                return true
            }
            DispatchQueue.main.async { [songChangedAfterCommit] in
                if completed {
                    self.finishCommittedPublish(runningJob, entryId: entryId)
                } else if songChangedAfterCommit {
                    self.fail(runningJob, message: NSLocalizedString("composer.edit.conflict_kept", comment: ""))
                } else {
                    self.fail(runningJob, message: NSLocalizedString("publish.failed_retry", comment: ""))
                }
            }
        }
    }

    private func finishCommittedPublish(_ runningJob: RunningJob, entryId: String) {
        guard !runningJob.finished else { return }
        let snapshot = runningJob.job.snapshot
        let accountId = snapshot.accountId ?? SessionManager.localAccountId
        runningJob.finished = true
        running.removeValue(forKey: runningJob.key)
        receipts.removeValue(forKey: receiptKey(snapshot))
        BearyReviewPrompt.recordNewEntrySaved()
        BearyDraftImageStore.deletePairsIfUnreferencedAsync(snapshot.imageLocalFiles, excludingDraftId: nil, forAccount: snapshot.accountId)
        if let voice = snapshot.voice, voice.voiceId != BearyVoiceStore.sanitizedId(entryId) {
            BearyDraftStore.ioQueue.async {
                _ = BearyEntrySync.shared.runDiaryDiskWriteSync(accountId: accountId) {
                    BearyVoiceStore.deleteCommittedDraftSourceIfUnreferenced(voice, entryId: entryId, accountId: accountId)
                    return true
                }
            }
        }
        BearyDraftImageStore.deleteDiaryVideoIfUnreferencedAsync(snapshot.videoLocalFiles,
            accountId: snapshot.accountId)
        BearyHaptics.publishSuccess()
        BearySoundPlayer.play(.publishSuccess)
        if let pill = runningJob.pill, pill === currentPill {
            pill.finishSuccess()
            currentPill = nil
        } else {
            // 本任务的 pill 已被新任务接管（或本任务无 pill）：成功不另弹
            // 反馈，onPublished 的切页即反馈；只把当前 pill 的篇数刷下来。
            refreshPillTitle()
        }
        // 第 25 轮 15 项：最终成功回包再次核对发起账号——uploadNext 只在每步前
        // 校验，POST 回包前切号仍可能让旧账号结果走到新账号容器；失配时不走
        // onPublished（容器按当前账号刷新与 upsert 都不属于旧账号）。草稿清理
        // 仍按快照账号做（服务端已落盘），pill 照常显示已发布。
        if let expected = snapshot.originAccountId,
           BearyAPI.shared.authAccountId != expected {
            // 不走 onPublished，但终态须解除交接方的在途标记
            // （速写器发布中），否则发布钮永久灰死；输入内容保留，
            // 与失败同款处理，故借 onFailed 只做摘标记。
            runningJob.job.onFailed?()
            return
        }
        // 语音哈希引用补丁（本地化批4支16）：transport 发布建的
        // 远端条目不带 voiceKey（协议未带语音参数，单独后续），
        // 本地条目已落盘时补 voiceKey／时长／扩展名并抬 updatedAt
        // 后 kick，下一轮同步推阶段带走（WebDAV 推条目＋媒体、
        // iCloud 推记录＋voice0、LAN 随本地条目 JSON）。本地条目
        // 尚未落盘时不造条目，语音文件已 adopt 到 entryId、详情
        // 本机可播，引用补丁等编辑保存时再组装（PR 说明注明）。
        if let voice = snapshot.voice, !snapshot.deviceOnly {
            let bucket = snapshot.accountId ?? -1
            if var local = BearyEntrySyncStore.loadEntries(
                    accountId: bucket, byIds: Set([entryId]))?.first,
               local.voiceKey == nil,
               let voiceURL = BearyVoiceStore.audioURL(forEntryId: entryId, accountId: bucket)
                   ?? BearyVoiceStore.fileURL(forVoiceId: voice.voiceId,
                                              fileExtension: voice.fileExtension,
                                              accountId: bucket),
               let voiceSize = Self.fileSize(of: voiceURL),
               let voiceHash = try? BearyCloudKitSync.cacheMediaFile(
                    at: voiceURL, totalBytes: voiceSize, progress: nil,
                    isCancelled: { false }) {
                local.voiceKey = voiceHash
                local.voiceDuration = voice.duration
                local.voiceFileExtension = voice.fileExtension
                local.updatedAt = Date.nowMs
                if BearyEntrySyncStore.upsertEntry(accountId: bucket, entry: local) {
                    BearyEntrySync.shared.kickForCurrentUser()
                }
            }
        }
        if snapshot.publicationSong != nil || snapshot.diaryInstantMs != nil, !snapshot.deviceOnly, !snapshot.localBucket,
           snapshot.bookOwner == BearyBookmarkStore.currentOwner(),
           BearyLocalClearDurableState.acceptsLocalMutation(snapshot.songClearTicket) {
            BearyEntrySync.shared.kickForCurrentUser()
        }
        if !snapshot.deviceOnly, BearyWebDAV.trial {
            if let account = snapshot.accountId {
                BearyWebDAV.scheduleAutomatic(account)
            } else if snapshot.localBucket {
                BearyWebDAV.scheduleAutomatic(SessionManager.localAccountId)
            }
        }
        runningJob.job.onPublished?(entryId, runningJob.job.publishToken)
        // 两阶段上传：发布已成功，原图档的图在后台补传、换 key（静默）。
        // transport 路发布的原图同样补传，走 transport 换 key。
        startOriginalSwap(snapshot: snapshot, entryId: entryId, pendingOriginals: runningJob.pendingOriginals, publishedKeys: runningJob.imageKeys, liveVideos: runningJob.liveVideos, transport: runningJob.transport)
    }

    // MARK: - 两阶段上传：发布成功后后台补传原图、换 key（2026-11-29 Li 定）

    /// 暂存目录：succeed 的清稿会删原 .orig，补传前先把原图拷一份到这里；
    /// 换 key 成功／全部失败后删暂存；中途杀 App 的残留由下次发布起飞时清。
    private static var stagedOriginalsDirectory: URL {
        BearyPaths.temporary.appendingPathComponent("twostage-originals", isDirectory: true)
    }

    /// .orig 拷一份到暂存目录（新 UUID 名防串图）；失败返回 nil（只发压缩，不补传）。
    private static func stageOriginalFile(originalFile: String) -> URL? {
        guard let source = BearyDraftImageStore.fileURL(for: originalFile) else { return nil }
        let dir = stagedOriginalsDirectory
        try? FileManager.ensureDirectory(at: dir)
        let dest = dir.appendingPathComponent(UUID().uuidString + ".orig")
        do {
            try FileManager.default.copyItem(at: source, to: dest)
            return dest
        } catch {
            return nil
        }
    }

    /// 暂存原图＋压缩版缩略图（DNG 解不出 UIImage 缩略图，补传时
    /// 复用发布时已备好的 480 thumb，见 uploadStagedOriginal）。
    struct StagedOriginal {
        let url: URL
        let thumbData: Data
    }

    private static func deleteStagedOriginals(_ pending: [Int: StagedOriginal]) {
        for staged in pending.values {
            try? FileManager.default.removeItem(at: staged.url)
        }
    }

    /// 暂存目录里超过一天的残留（上次补传中途被杀 App 剩下的），起飞时顺手清。
    private static func sweepStaleStagedOriginals() {
        let dir = stagedOriginalsDirectory
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
        let cutoff = Date().addingTimeInterval(-24 * 3600)
        for name in names {
            let url = dir.appendingPathComponent(name)
            if let modified = FileManager.default.modificationDate(at: url),
               modified < cutoff {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    /// 发布成功后：后台补传暂存的原图，传完用 PUT 把对应下标的 key 换成原图。
    /// 全程静默：任一步失败都留压缩版，不 toast、不重试、不记失败。
    /// 只在原图档的图上有待补传时调用；调用方在 succeed 末尾（entryId 已定）。
    /// transport 非空时补传与换 key 都走 transport。
    private func startOriginalSwap(snapshot: PublishSnapshot, entryId: String, pendingOriginals: [Int: StagedOriginal], publishedKeys: [String], liveVideos: [String: String], transport: BearySyncTransport?) {
        guard !pendingOriginals.isEmpty else { return }
        let indices = pendingOriginals.keys.sorted()
        var swapped: [Int: String] = [:]
        // 串行补传：弱网下一次只走一路，不与时间线抢上行；下标顺序传。
        var step: ((Int) -> Void)!
        step = { [weak self] pos in
            guard let self = self else {
                Self.deleteStagedOriginals(pendingOriginals)
                return
            }
            guard pos < indices.count else {
                self.finishOriginalSwap(snapshot: snapshot, entryId: entryId, pendingOriginals: pendingOriginals, publishedKeys: publishedKeys, liveVideos: liveVideos, swapped: swapped, transport: transport)
                return
            }
            let index = indices[pos]
            guard let staged = pendingOriginals[index] else {
                step(pos + 1)
                return
            }
            self.uploadStagedOriginal(staged: staged, transport: transport) { key in
                if let key = key {
                    swapped[index] = key
                }
                step(pos + 1)
            }
        }
        step(0)
    }

    /// 暂存原图走一次 transport 原图上传（剥 GPS、按实测格式发，
    /// 含 DNG、不限大小，片5）；视频不重传（实况已随压缩版上过）。
    /// transport 缺失（本地待同步／只留本机／游客）时原图已在本地
    /// 组装时进条目（见 buildLocalOnlyEntry），此处不补传、回 nil，
    /// 绝不回落服务器。completion 在主线程回 key（失败回 nil）。
    private func uploadStagedOriginal(staged: StagedOriginal, transport: BearySyncTransport?, completion: @escaping (String?) -> Void) {
        ioQueue.async { [weak self] in
            guard let self = self else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            // 缩略图复用发布时备好的压缩版 thumb：DNG 原图 UIImage
            // 解不出／解出也慢，不在此现编（片5 DNG transport 路）。
            guard let rawData = try? Data(contentsOf: staged.url),
                  let stripped = BearyImagePrep.strippedGPSData(rawData),
                  let mime = BearyImagePrep.mimeType(of: stripped),
                  BearyImagePrep.originalUploadMimeTypes.contains(mime),
                  let size = BearyImagePrep.pixelSize(of: stripped),
                  size.width > 0, size.height > 0 else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            guard let transport = transport else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            transport.uploadMedia(data: stripped, mimeType: mime, width: size.width, height: size.height, thumbData: staged.thumbData, liveVideoData: nil, fingerprint: nil, progress: nil) { result in
                DispatchQueue.main.async {
                    switch result {
                    case .success(let resp):
                        completion(resp.key)
                    case .failure:
                        completion(nil)
                    }
                }
            }
        }
    }

    /// 全部补传 settled：有换成的才发一次 transport 更新（整组
    /// key 一次换完）；一张都没换成不发请求；成败都静默（失败
    /// 留压缩版）。暂存不论成败都删。
    /// 更新前先经 transport 拉一次单篇：发布后用户若已编辑过
    /// （updated_at 已置、或图片清单已变），放弃换 key，不覆盖
    /// 用户的编辑。transport 缺失直接放弃（片3：不回落服务器）。
    private func finishOriginalSwap(snapshot: PublishSnapshot, entryId: String, pendingOriginals: [Int: StagedOriginal], publishedKeys: [String], liveVideos: [String: String], swapped: [Int: String], transport: BearySyncTransport?) {
        defer { Self.deleteStagedOriginals(pendingOriginals) }
        guard !swapped.isEmpty else { return }
        // 切号后不换别人账号的日记。
        guard let expected = snapshot.originAccountId,
              BearyAPI.shared.authAccountId == expected else { return }
        guard let transport = transport else { return }
        let fetchCompletion: (Result<Entry, APIError>) -> Void = { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                guard case .success(let entry) = result,
                      entry.updatedAt == nil,
                      entry.images == publishedKeys else { return }
                var newKeys = publishedKeys
                for (index, key) in swapped where index < newKeys.count {
                    newKeys[index] = key
                }
                // 实况映射跟新 key 走：旧 key 不在 images 里会被服务端修剪，
                // 不 remap 会丢实况；无实况时不发本键（服务端原值不动）。
                var newLive: [String: String] = [:]
                for (oldKey, liveKey) in liveVideos {
                    if let idx = publishedKeys.firstIndex(of: oldKey), let nk = swapped[idx] {
                        newLive[nk] = liveKey
                    } else {
                        newLive[oldKey] = liveKey
                    }
                }
                let liveArg: [String: String]? = newLive.nilIfEmpty
                // 静默换图：后台自动换原图只换图片 key、不改 updated_at，刚发布的日记
                // 不凭空多出「编辑于」；编辑器保存是真编辑、不走本路。
                transport.updateEntry(
                    id: entryId, content: snapshot.content, images: newKeys,
                    weather: snapshot.weather, quoteId: snapshot.quoteId,
                    title: snapshot.title, mentionedUserId: nil,
                    clearMentioned: false,
                    locationName: snapshot.locationName, locationDistrict: snapshot.locationDistrict,
                    clearLocationName: false, clearLocationDistrict: false,
                    locationLatitude: snapshot.locationLatitude, locationLongitude: snapshot.locationLongitude,
                    clearLocationCoords: false,
                    locationCountry: snapshot.locationCountry, locationRegion: snapshot.locationRegion,
                    locationCity: snapshot.locationCity, locationStreet: snapshot.locationStreet,
                    clearLocationDetail: false,
                    temperature: snapshot.temperature, liveVideos: liveArg, tags: snapshot.tags,
                    baselineUpdatedAt: nil, force: false, silentImageSwap: true,
                    video: nil, clearVideo: false
                ) { _ in }
            }
        }
        transport.fetchEntry(id: entryId, completion: fetchCompletion)
    }

    /// 失败：停掉任务、草稿保留（交接前已落盘，不再重存）、拒绝震动＋拒绝音、
    /// 失败留档（内存记录＋草稿持久标记，见 recordFailure）。pill 是本任务的
    /// 才走 pill 显示失败文案；pill 已被新任务接管（或本任务无 pill）时改走
    /// 与 pill 无关的 toast 补一条（带重试入口），否则旧任务失败全程不可见；
    /// 401 另走登录入口（见 fail(error:)）。
    private func fail(_ runningJob: RunningJob, message: String) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !runningJob.finished else { return }
        runningJob.finished = true
        running.removeValue(forKey: runningJob.key)
        // 两阶段上传：本次发布失败，不再补传原图，暂存清掉。
        Self.deleteStagedOriginals(runningJob.pendingOriginals)
        // 拒绝反馈：震动＋拒绝音成对（成功侧 publishSuccess 震动＋回应音同款）；
        // 旧版只有震动没有音，失败与成功不对称。401 路径另见 fail(error:)，
        // 其反馈是登录入口本身，不另补音。
        BearyIconMotion.playDenyFeedback()
        recordFailure(runningJob, message: message)
        runningJob.job.onFailed?()
        if runningJob.openDraftOnFailure, let openDraft = runningJob.job.onOpenDraft,
           let container = terminalToastContainer(for: runningJob) {
            // 第 25 轮 18 项：实况视频上传失败——编辑器已退场、pill 不可点，
            // 故本次失败不走 pill，改以带“打开草稿”入口的 toast 呈现；
            // pill 与 toast 同落点，叠加会互挡，只留 toast。
            if runningJob.pill === currentPill {
                runningJob.pill?.dismiss()
                currentPill = nil
            }
            BearyToast.show(in: container, message: message, actionTitle: NSLocalizedString("publish.open_draft_action", comment: ""), action: openDraft)
            return
        }
        if let pill = runningJob.pill, pill === currentPill {
            pill.finishFailure(message: message)
            currentPill = nil
        } else {
            // pill 已被新任务接管时不把失败文案写进新 pill（旧注释亦如此），
            // 但不再静默：toast 2–4 秒自撤、只短暂盖住新 pill，进度不受影响，
            // 失败文案与重试入口仍有文字可查。
            showFailureToast(runningJob: runningJob, message: message)
            refreshPillTitle()
        }
    }

    /// 失败（带原始错误）：网络先尝试回落本地待同步篇（见
    /// fallbackToLocalPublish），回落不了才给离线文案留草稿；
    /// 401 走登录入口，其余走 message(forPublishError:)。
    private func fail(_ runningJob: RunningJob, error: APIError) {
        dispatchPrecondition(condition: .onQueue(.main))
        if case .network = error {
            if fallbackToLocalPublish(runningJob) { return }
            // 草稿交接前已确认落盘成功，故直接称已保存（旧口径按落盘成败分文案，
            // 本处落盘已是交接前提，不再分支）。
            fail(runningJob, message: NSLocalizedString("publish.offline_saved_draft", comment: ""))
            return
        }
        if case .unauthorized = error {
            // 401：pill 静默撤掉、直接走登录入口（旧口径无文案、只弹登录）。
            guard !runningJob.finished else { return }
            runningJob.finished = true
            running.removeValue(forKey: runningJob.key)
            // 两阶段上传：本次发布失败，不再补传原图，暂存清掉。
            Self.deleteStagedOriginals(runningJob.pendingOriginals)
            if runningJob.pill === currentPill {
                runningJob.pill?.dismiss()
                currentPill = nil
            }
            runningJob.job.onFailed?()
            runningJob.job.onRequireLogin?()
            return
        }
        fail(runningJob, message: Self.message(forPublishError: error))
    }

    /// 断网回落本地待同步篇（本地化批2支6）：配了同步路但
    /// 上传／发布撞 .network（断网、对端不可达、iCloud 不
    /// 可用）时，不再只留草稿——同一快照、同一 clientReq 改走
    /// publishLocalOnly 落本地篇（deviceOnly 不置位，同步路
    /// 恢复后由同步轮次带走，与无路待同步同口径）。草稿与
    /// 本地篇二选一：本地落盘成功走 succeed 删草稿；本地组装
    /// ／写盘失败走 fail 保留草稿且不留本地篇（upsert 失败
    /// 不假成功，见 publishLocalOnly）。已上传成功的图片 key
    /// 不进本地条目——buildLocalOnlyEntry 按本地文件进内容
    /// 缓存，旧 server key 排删，同无路待同步口径。
    /// 回 true = 已接管终态（本地任务已起跑）；回 false = 不
    /// 符合回落条件，调用方按旧失败口径留草稿。同一任务只
    /// 回落一次（didFallbackToLocal 防本地路再撞网络取字节
    /// 时循环回落）。
    private func fallbackToLocalPublish(_ runningJob: RunningJob) -> Bool {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !runningJob.finished, !runningJob.didFallbackToLocal else { return false }
        let snapshot = runningJob.job.snapshot
        guard BearyGuestPublishPolicy.shouldFallbackToLocalPublish(
            isNetworkError: true,
            deviceOnly: snapshot.deviceOnly,
            localBucket: snapshot.localBucket,
            hasTransport: runningJob.transport != nil,
            accountId: snapshot.accountId) else { return false }
        runningJob.didFallbackToLocal = true
        runningJob.finished = true
        running.removeValue(forKey: runningJob.key)
        // 两阶段上传暂存原图：本地组装直接读草稿 .orig 进内容
        // 缓存，暂存副本不再需要，清掉不留残留。
        Self.deleteStagedOriginals(runningJob.pendingOriginals)
        // 旧 pill 撤掉，本地任务起跑时挂自己的 pill（同 key
        // 任务已摘除，publishLocalOnly 不会被在途守卫拒收）。
        if runningJob.pill === currentPill {
            runningJob.pill?.dismiss()
            currentPill = nil
        }
        // onStarted 会再调一次（本地任务起跑口径）：速写器等
        // 交接方的发布中标记本就未摘，重复置位无副作用；终态
        // 仍只走 onPublished／onFailed 之一。
        return publishLocalOnly(job: runningJob.job)
    }

    // MARK: - 失败可见与一键重试

    /// 一键重试：用失败时保留的原任务重跑；原日记已公开时只重试新篇
    /// （服务端翻公开是幂等的，已公开不动），其余原样重跑
    /// （图片重传、同一 clientReq 幂等）。调用方在主线程调（后台线程调时自动 hop，
    /// 与 start() 同款）。
    /// B-P0-3：指纹比对的现盘读走 loadAllAsync，主线程不再同步解码整库；
    /// 判定结果经 completion 回主线程（调用方三处：草稿箱重试钮、失败 toast、
    /// 状态表）。无 draftId 的快照（老任务）仍不读盘、直接重跑。
    func retryPublish(draftId: String, localClearTicket: BearyLocalClearDurableState.LocalMutationTicket? = nil,
                      isStillAdmitted: @escaping () -> Bool = { true },
                      completion: @escaping (PublishRetryResult) -> Void) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.retryPublish(draftId: draftId, localClearTicket: localClearTicket,
                                  isStillAdmitted: isStillAdmitted, completion: completion)
            }
            return
        }
        guard isStillAdmitted() else { completion(.needsEditor); return }
        guard let failed = failedJobs[draftId] else { completion(.needsEditor); return }
        let key = failed.job.snapshot.draftId ?? failed.job.snapshot.clientReq
        guard running[key] == nil else { completion(.alreadyRunning); return }
        // 草稿指纹：失败后被改过（正文／标题／图片等任一动过）即不原样重跑，
        // 改走编辑器——编辑器读草稿持久标记后仍只发新篇。草稿已不在同样走编辑器。
        guard let draftIdValue = failed.job.snapshot.draftId else {
            guard isStillAdmitted() else { completion(.needsEditor); return }
            completion(startRetryJob(failed: failed, draftId: draftId, key: key))
            return
        }
        let failedAt = failed.failedAt
        let onLoaded: (Result<[BearyDraft], BearyDraftStore.LoadError>?) -> Void = { [weak self] result in
            guard let self = self else { return }
            guard isStillAdmitted(), let result else { completion(.needsEditor); return }
            // 回包时复核：记录已被新失败替换（failedAt 不同）或已有在途任务时，
            // 不用旧快照重跑，调用方按结果走编辑器／提示发布中。
            guard let current = self.failedJobs[draftId], current.failedAt == failedAt else {
                completion(.needsEditor)
                return
            }
            guard self.running[key] == nil else {
                completion(.alreadyRunning)
                return
            }
            guard case .success(let allDrafts) = result,
                  let draft = allDrafts.first(where: { $0.draftId == draftIdValue }),
                  failed.matches(draft: draft),
                  BearyDraftSongStore.matchesPublication(failed.job.snapshot.publicationSong, draftId: draftIdValue) else {
                completion(.needsEditor)
                return
            }
            guard isStillAdmitted() else { completion(.needsEditor); return }
            completion(self.startRetryJob(failed: failed, draftId: draftId, key: key))
        }
        if let localClearTicket {
            BearyDraftStore.loadAllAsync(forAccount: failed.job.snapshot.accountId,
                                         admittedTicket: localClearTicket, completion: onLoaded)
        } else {
            BearyDraftStore.loadAllAsync(forAccount: failed.job.snapshot.accountId) { onLoaded($0) }
        }
    }

    /// 重试尾段（指纹通过后）：按原任务重建 job 并起跑；start 拒收（同 key
    /// 已有在途）时回 .alreadyRunning。调用方须在主线程调。
    private func startRetryJob(failed: FailedPublish, draftId: String, key: String) -> PublishRetryResult {
        let retryJob = BearyPublishJob(
            snapshot: failed.job.snapshot,
            images: failed.job.images,
            publishToken: failed.job.publishToken,
            sourceAlreadyPublished: failed.sourcePublished || failed.job.sourceAlreadyPublished,
            hostView: failed.job.hostView ?? Self.keyWindowRootView(),
            onPublished: failed.job.onPublished,
            onRequireLogin: failed.job.onRequireLogin,
            onOpenDraft: failed.job.onOpenDraft,
            onFailed: failed.job.onFailed,
            onStarted: failed.job.onStarted)
        failedJobs.removeValue(forKey: draftId)
        clearPublishFailureMark(draftId: failed.job.snapshot.draftId, accountId: failed.job.snapshot.accountId)
        // 一键重试与交接同分流：只留本机／游客仍走本地；待同步
        // 失败重试走 start() 重新选路——同步路已可用则经
        // transport 发（同一 clientReq 幂等），仍无路则再次
        // 本地待同步（start() 内防御分流兜底）。
        let started = BearyGuestPublishPolicy.usesLocalPublish(deviceOnly: retryJob.snapshot.deviceOnly, localBucket: retryJob.snapshot.localBucket)
            ? publishLocalOnly(job: retryJob)
            : start(job: retryJob)
        guard started else { return .alreadyRunning }
        return .started
    }

    /// 失败留档：内存记录供 pill 状态表与一键重试；持久标记写草稿，
    /// 草稿箱据此出失败行与重试入口（重启后仍在）。写盘走 ioQueue 串行，
    /// 与清标记按调用顺序落盘。记录超 BearyRetryPolicy.publishFailureRecordLimit 条时丢最旧一条。
    private func recordFailure(_ runningJob: RunningJob, message: String) {
        let snapshot = runningJob.job.snapshot
        let sourcePublished = runningJob.sourcePublished
        // B-P0-3：失败记录先以 draft=nil 落袋（pill/toast 立即显示失败，不等读盘）；
        // 草稿快照随后在 ioQueue 上读回填——重试指纹只认回填后的快照，回填前重试
        // 按“草稿未知”走编辑器（matches 在 base 为 nil 时回 false，见 FailedPublish
        // 注释“草稿为 nil = 失败时草稿已不在”），不误判未改过。
        let record = FailedPublish(
            job: runningJob.job,
            message: message,
            sourcePublished: sourcePublished,
            failedAt: Date(),
            draft: nil
        )
        failedJobs[runningJob.key] = record
        if failedJobs.count > BearyRetryPolicy.publishFailureRecordLimit,
           let oldestKey = failedJobs.min(by: { $0.value.failedAt < $1.value.failedAt })?.key {
            failedJobs.removeValue(forKey: oldestKey)
        }
        guard let draftId = snapshot.draftId else { return }
        let accountId = snapshot.accountId
        let recordKey = runningJob.key
        // B-P0-3：失败时草稿快照异步回填（主线程不再同步解码整库）；读失败或
        // 记录已被新一轮发布清掉时不回填，重试仍按 draft=nil 走编辑器。
        BearyDraftStore.loadAllAsync(forAccount: accountId) { [weak self] result in
            guard let self = self,
                  case .success(let allDrafts) = result,
                  let draft = allDrafts.first(where: { $0.draftId == draftId }),
                  let existing = self.failedJobs[recordKey] else { return }
            // FailedPublish 是 struct：重建一条带快照的记录，其余字段原样保留。
            self.failedJobs[recordKey] = FailedPublish(
                job: existing.job,
                message: existing.message,
                sourcePublished: existing.sourcePublished,
                failedAt: existing.failedAt,
                draft: draft
            )
        }
        BearyDraftStore.ioQueue.async {
            guard var draft = BearyDraftStore.loadAll(forAccount: accountId).first(where: { $0.draftId == draftId }) else { return }
            draft.lastPublishFailure = message
            draft.sourcePublished = sourcePublished
            _ = BearyDraftStore.save(draft, forAccount: accountId)
        }
    }

    /// 新一轮发布开始即清旧失败标记（失败行与重试入口随之消失；本轮再失败
    /// 由 fail() 重写）。只在内存里有失败记录时调（见 start()／retryPublish），
    /// 不给首次发布多一次写盘；与记标记同走 ioQueue 串行，清与写按调用顺序落盘。
    private func clearPublishFailureMark(draftId: String?, accountId: Int?) {
        guard let draftId = draftId else { return }
        BearyDraftStore.ioQueue.async {
            guard var draft = BearyDraftStore.loadAll(forAccount: accountId).first(where: { $0.draftId == draftId }),
                  draft.lastPublishFailure != nil || draft.sourcePublished else { return }
            draft.lastPublishFailure = nil
            draft.sourcePublished = false
            _ = BearyDraftStore.save(draft, forAccount: accountId)
        }
    }

    /// 被接管任务的失败 toast：与 pill 无关的通道，带重试入口；容器优先用
    /// 本任务的 hostView（Chrome 视图），没有时退回 key window 根视图，
    /// 仍没有则不弹（不崩、不补假反馈）。重试走一键重试；中心无原任务时
    /// （如重启后）改提示从草稿箱打开再发布。
    private func showFailureToast(runningJob: RunningJob, message: String) {
        guard let container = runningJob.job.hostView ?? Self.keyWindowRootView() else { return }
        let retryTitle = runningJob.sourcePublished ? NSLocalizedString("publish.retry_new_only", comment: "") : NSLocalizedString("common.retry", comment: "")
        let key = runningJob.key
        BearyToast.show(in: container, message: message, actionTitle: retryTitle) { [weak self] in
            guard let self = self else { return }
            self.retryPublish(draftId: key) { [weak self] result in
                guard let self = self, result == .needsEditor,
                      let fallbackContainer = self.currentPill?.superview ?? Self.keyWindowRootView() else { return }
                BearyToast.show(in: fallbackContainer, message: NSLocalizedString("publish.open_from_draftbox", comment: ""))
            }
        }
    }

    /// 胶囊标题：单篇沿用「正在发布…」，多篇并行时报篇数；失败／成功后篇数
    /// 回落，剩一篇即回单篇文案。只写当前 pill（被接管的旧 pill 已不在容器里）。
    private func refreshPillTitle() {
        guard let pill = currentPill else { return }
        let count = running.count
        pill.setTitle(count > 1 ? NSString.localizedStringWithFormat(NSLocalizedString("publish.publishing_count", comment: "") as NSString, count) as String : NSLocalizedString("publish.publishing", comment: ""))
    }

    /// 胶囊点按：列出各篇状态（在途＋最近失败），失败项各带重试入口。
    /// 草稿已不在的失败记录先清掉，不列已删的篇。无在途也无失败记录时不弹。
    private func presentStatusSheet() {
        guard let container = currentPill?.superview ?? Self.keyWindowRootView(),
              let presenter = Self.topViewController(from: container) else { return }
        // B-P0-3：过期剪枝的整库读走 loadAllAsync（主线程不再同步解码整库）；
        // 读失败时不剪枝、直接列出现有记录（原注释口径不变）。
        BearyDraftStore.loadAllAsync { [weak self] result in
            guard let self = self else { return }
            // 展示时 presenter 已不在窗口时不弹（读盘间用户已切走），免得 alert 落在无窗口的 VC 上。
            guard presenter.viewIfLoaded?.window != nil else { return }
            // 草稿已不在的失败记录先清掉，不列已删的篇；只当记录账号就是当前
            // 账号时才按缺失判过期（切号后旧号草稿不在当前桶里，不算已删）。
            // 先算 key 再删，不在 filter 闭包里改字典（遍历中修改会 crash）。
            // 读库失败时不判过期：读失败不代表无草稿（见 loadAll 注释），
            // 此时直接列出现有记录，不删。
            if case .success(let allDrafts) = result {
                let draftIds = Set(allDrafts.map { $0.draftId })
                let currentAccountId = BearyDraftStore.currentAccountId
                let staleKeys = self.failedJobs.values
                    .filter { record in
                        guard let draftId = record.job.snapshot.draftId,
                              record.job.snapshot.accountId == currentAccountId else { return false }
                        return !draftIds.contains(draftId)
                    }
                    .map { $0.job.snapshot.draftId ?? $0.job.snapshot.clientReq }
                for key in staleKeys { self.failedJobs.removeValue(forKey: key) }
            }
            let failedList = self.failedJobs.values.sorted(by: { $0.failedAt > $1.failedAt })
            let runningList = self.running.values.sorted(by: { $0.startedAt < $1.startedAt })
            guard !runningList.isEmpty || !failedList.isEmpty else { return }
            var lines: [String] = []
            for job in runningList {
                lines.append(String(format: NSLocalizedString("publish.progress_line", comment: ""), Self.previewText(for: job.job.snapshot), Int((job.lastProgress * 100).rounded())))
            }
            for record in failedList {
                lines.append(String(format: NSLocalizedString("publish.failed_line", comment: ""), Self.previewText(for: record.job.snapshot), record.message))
            }
            // 发布状态走共享确认底 sheet（全仓其余确认弹窗同款入口）：
            // 重试标题与 retryPublish 回调原样传入，「关闭」走 cancel 样式；
            // presenter 与 keyWindowRootView 回落口径不变（后台／无窗口时仍回落）。
            var actions: [BearyConfirmSheet.Action] = []
            for record in failedList {
                let preview = Self.previewText(for: record.job.snapshot)
                let title = record.sourcePublished ? String(format: NSLocalizedString("publish.retry_new_only_named", comment: ""), preview) : String(format: NSLocalizedString("publish.retry_named", comment: ""), preview)
                let key = record.job.snapshot.draftId ?? record.job.snapshot.clientReq
                actions.append(BearyConfirmSheet.Action(title: title, style: .default) { [weak self] in
                    guard let self = self else { return }
                    self.retryPublish(draftId: key) { [weak self] result in
                        guard let self = self, result == .needsEditor,
                              let fallbackContainer = self.currentPill?.superview ?? Self.keyWindowRootView() else { return }
                        BearyToast.show(in: fallbackContainer, message: NSLocalizedString("publish.open_from_draftbox", comment: ""))
                    }
                })
            }
            actions.append(BearyConfirmSheet.Action(title: NSLocalizedString("publish.status_sheet.close", comment: ""), style: .cancel))
            BearyConfirmSheet.show(from: presenter, title: NSLocalizedString("publish.status_sheet.title", comment: ""), message: lines.joined(separator: "\n"), actions: actions)
        }
    }

    /// 状态表里的篇目短名：标题优先，无标题取正文前 10 字（去空白换行），再无取“这篇日记”。
    private static func previewText(for snapshot: PublishSnapshot) -> String {
        let title = (snapshot.title ?? "").trimmed
        if !title.isEmpty { return title.truncated(to: 12) }
        let body = snapshot.content.trimmed
        if body.isEmpty { return NSLocalizedString("trash.recheck.this_entry", comment: "") }
        return body.truncated(to: 10)
    }

    /// key window 根视图（toast／重试 pill 无 hostView 时的落点；后台／无窗口时 nil）。
    private static func keyWindowRootView() -> UIView? {
        BearyKeyWindow.rootView()
    }

    /// 容器所属 VC（响应链往上找），有 presented 时认顶层，供状态表 present 用。
    private static func topViewController(from view: UIView) -> UIViewController? {
        var responder: UIResponder? = view
        while let current = responder {
            if let vc = current as? UIViewController {
                var top = vc
                while let presented = top.presentedViewController { top = presented }
                return top
            }
            responder = current.next
        }
        return nil
    }

    // MARK: - 文案与进度口径

    /// 失败文案（从 BearyComposerViewController 原样移入）：服务端业务码
    /// 各分支原样，默认「发布失败，请重试」。共用三分支走
    /// BearyServerErrorMessages 共享码表，这里只留专属分支。
    static func message(forPublishError error: APIError) -> String {
        if case .server(let code, _) = error {
            if let shared = BearyServerErrorMessages.sharedMessage(forServerCode: code) {
                return shared
            }
            switch code {
            case "create_gap":
                return NSLocalizedString("publish.too_frequent", comment: "")
            case "create_day_limit":
                return NSLocalizedString("publish.daily_limit", comment: "")
            case "create_dup":
                return NSLocalizedString("publish.duplicate", comment: "")
            default:
                return NSLocalizedString("publish.failed_retry", comment: "")
            }
        }
        return NSLocalizedString("publish.failed_retry", comment: "")
    }

    /// 账号失配文案（编辑器 showPublishAccountMismatchAlert 原句）。
    private func accountMismatchMessage() -> String {
        return NSLocalizedString("account.changed_publish", comment: "")
    }

    private func reportProgress(_ runningJob: RunningJob, value: Double) {
        dispatchPrecondition(condition: .onQueue(.main))
        // 最新进度先记在任务上（pill 状态表读它；pill 本身只认当前任务）。
        runningJob.lastProgress = value
        guard runningJob.pill === currentPill else { return }
        // 展示封顶 0.95：上传字节发完、等服务端回包期间不先满格；
        // 成功瞬间才走满 1.0（见 finishSuccess）。
        runningJob.pill?.setProgress(min(value, 0.95), animated: false)
    }

    /// 第 25 轮 16／18 项：终态结果被接管时的 toast 落点——宿主容器优先
    /// （编辑器已退场也还在），没有宿主时退回当前 pill 的容器。
    private func terminalToastContainer(for runningJob: RunningJob) -> UIView? {
        runningJob.job.hostView ?? currentPill?.superview
    }

    /// 第 25 轮 17 项：发布前按全部图片＋POST 一次性立总预算（口径与各步
    /// 起传时的 setEstimate 一致：base64 体量＋固定开销；原图模式按原图
    /// 文件计，不按压缩 JPEG 计）。文件已缺失的步先不立预算（起传时按
    /// 失败处理，不虚增分母）；已有服务端 key 的图不上传，不占预算。
    /// 只读文件大小，不读文件内容；fileURL 用当前账号解析——起飞前账号
    /// 校验随后即拦失配，失配任务不展示进度，误算无害。
    /// transport 路（WebDAV／LAN／iCloud）按 raw 字节计，不做
    /// base64 膨胀（片3 起无服务器路；road 参数保留供调用方
    /// 语义，本地待同步不走本估算）。
    private func seedTotalEstimate(for job: BearyPublishJob, road: BearySyncTransportKind, into progress: BearyPublishProgress) {
        let stepBytes: (Int, Int) -> Int64 = { size, _ in Int64(size) }
        for (index, image) in job.images.enumerated() {
            if image.serverKey != nil { continue }
            guard let localFile = image.localFile else { continue }
            var bytes: Int64 = 0
            if image.uploadMode == .original,
               let originalFile = image.originalFile,
               let size = fileSize(BearyDraftImageStore.fileURL(for: originalFile)) {
                bytes += stepBytes(size, 23)
            } else if let size = fileSize(BearyDraftImageStore.fileURL(for: localFile)) {
                bytes += stepBytes(size, 23)
            } else {
                continue
            }
            if let thumbSize = fileSize(BearyDraftImageStore.fileURL(for: BearyDraftImageStore.thumbFileName(for: localFile))) {
                bytes += stepBytes(thumbSize, 23)
            }
            if let videoFile = image.liveVideoFile,
               let videoSize = fileSize(BearyDraftImageStore.fileURL(for: videoFile)) {
                bytes += stepBytes(videoSize, 27)
            } else if let videoData = image.liveVideoData {
                bytes += stepBytes(videoData.count, 27)
            }
            bytes += 100
            progress.setEstimate(step: index, bytes: bytes)
        }
        progress.setEstimate(step: job.images.count, bytes: Int64(job.snapshot.content.utf8.count + 1024))
    }

    private func fileSize(_ url: URL?) -> Int? {
        guard let url = url,
              let size = FileManager.default.fileSize(at: url) else { return nil }
        return Int(size)
    }

    /// 在途任务（强持有到终态；终态后从 running 摘除即释放）。
    /// 并行上传记账：uploadResults／uploadLiveResults 按原下标收结果，
    /// uploadStarted 是下一个待起传的下标，uploadInFlight 是当前在途
    /// 路数，uploadFinished 是已落袋张数（含已有 key 不用传的）；
    /// imageKeys／liveVideos 在全部落袋后按序组装（见 finishUploadsAndPost）。
    private final class RunningJob {
        let sproutReceipt = SproutReceipt()
        let job: BearyPublishJob
        let key: String
        /// 本轮的路（start 时选一次并冻结，整轮不变）。transport 路
        /// （WebDAV／LAN／iCloud）时 transport 非空、图片与视频走
        /// raw-byte 上传；本地路（只留本机／游客／待同步）为 .local
        /// 且 transport 为空，条目与媒体全落本地（片3：无 .cloud 回落）。
        let transportKind: BearySyncTransportKind
        let transport: BearySyncTransport?
        /// 发布中心上传视频日记后拿到的 key（runPost 的 transport
        /// 视频上传写入；publish 时替代 snapshot.video——新建态停
        /// 预上传后 snapshot.video 一般为 nil，旧 server key 在
        /// transport 路上对端也认不得）。
        var transportVideo: EntryVideo?
        var imageKeys: [String] = []
        var liveVideos: [String: String] = [:]
        var uploadResults: [Int: String] = [:]
        var uploadLiveResults: [Int: String] = [:]
        /// 入库 dims（补修组C）：下标 -> [宽, 高]，上传实测／已有
        /// key 量文件头；finishUploadsAndPost 按终态 key 组 imgDims。
        var uploadDims: [Int: [Int]] = [:]
        var imgDims: [String: [Int]] = [:]
        var uploadStarted = 0
        var uploadInFlight = 0
        var uploadFinished = 0
        var sourcePublished: Bool
        /// 第 25 轮 18 项：本次失败是否走“打开草稿重试”入口（实况回包缺
        /// live_key 时置位，见 uploadNext；fail() 据此改走带入口的 toast）。
        var openDraftOnFailure = false
        /// 是否已断网回落过本地待同步篇（本地化批2支6）：同一
        /// 任务只回落一次，防本地组装再撞网络取字节时循环。
        var didFallbackToLocal = false
        /// 两阶段上传：原图档的图在发布时先发了压缩版，暂存的原图文件按下标
        /// 记在这里；succeed 后后台补传、换 key（见 startOriginalSwap）。
        /// 失败终态时暂存由 fail() 清掉。
        var pendingOriginals: [Int: StagedOriginal] = [:]
        var progress = BearyPublishProgress()
        /// 最新上报进度（0...1，展示封顶前的值；pill 状态表读它）。
        var lastProgress: Double = 0
        /// 任务开始时刻（pill 状态表里在途任务按它排序）。
        let startedAt = Date()
        var pill: BearyPublishPillView?
        var finished = false
        var finishing = false
        let draftFingerprint: String?

        init(job: BearyPublishJob, selection: (kind: BearySyncTransportKind, transport: BearySyncTransport?)) {
            self.job = job
            if let draftId = job.snapshot.draftId {
                self.draftFingerprint = BearyDraftStore.loadAll(forAccount: job.snapshot.accountId).first(where: {
                    $0.draftId == draftId && $0.clientReq == job.snapshot.clientReq
                })?.publicationFingerprint
            } else {
                self.draftFingerprint = nil
            }
            self.key = job.snapshot.draftId ?? job.snapshot.clientReq
            self.transportKind = selection.kind
            self.transport = selection.transport
            // 原日记已公开只来自旧版两步流程留下的记录（一键重试沿用），
            // 新版发布不再单独设公开；后者起跑即为 true。
            self.sourcePublished = job.sourceAlreadyPublished
        }
    }

    /// 选路（start 时定一次）：WebDAV 配好且开着即走 WebDAV（顶替
    /// iCloud）；再看 iCloud 账号可用即走 iCloud；再看有已连接的
    /// peer 即走 LAN（发布是用户主动动作，不受首次同步确认门控，
    /// 门只拦静默自动全量同步）；都没有回 .local——片3 起本地
    /// 待同步发布，不再回落服务器（.cloud 永不选）。
    static func selectTransport(accountId: Int?) -> (kind: BearySyncTransportKind, transport: BearySyncTransport?) {
        if let accountId = accountId,
           let iCloud = BearySyncRouter.iCloudTransport(for: accountId),
           iCloud.isAvailable {
            return (.iCloud, iCloud)
        }
        if let accountId = accountId,
           let lan = BearySyncRouter.lanTransport(for: accountId),
           lan.isAvailable {
            return (.lan, lan)
        }
        return (.local, nil)
    }
}

// MARK: - 本地发布：只留本机／游客本地桶／无同步路待同步

extension BearyPublishCenter {

    /// 本地发布：三条同步路全跳过——媒体字节进内容寻址缓存、条目只写
    /// 本机日文件（id 沿用 clientReq）。三类调用方语义正交、靠快照
    /// 字段区分：只留本机（deviceOnly 置位、永不同步）、游客本地桶
    /// （localBucket、-1 桶、登录并入后可同步）、无同步路待同步
    /// （片3：deviceOnly 不置位、落发起账号桶，同步路可用后由同步
    /// 轮次带走）。返回值与 start() 同款（false = 同一草稿已有在途
    /// 任务）。失败（媒体进不了缓存／写盘失败）走 fail() 保留草稿，
    /// 不假成功、不丢内容。
    /// 验收（2026-12-11 13:54）：发布不走服务器，媒体须本地可读——
    /// 缓存命中即读本地，不挂转圈、不等服务器下载。
    func publishLocalOnly(job: BearyPublishJob) -> Bool {
        if !Thread.isMainThread {
            var result = false
            DispatchQueue.main.sync { result = publishLocalOnly(job: job) }
            return result
        }
        let key = job.snapshot.draftId ?? job.snapshot.clientReq
        guard running[key] == nil else { return false }
        // 本地路不选 transport（不为本地发布起 LAN 监听等副作用）。
        let runningJob = RunningJob(job: job, selection: (.local, nil))
        running[key] = runningJob
        // 与 start() 同款：起跑先置发布中，同步 fail() 的 onFailed 随后摘。
        job.onStarted?()
        // 待同步篇必须绑定发起账号：账号缺失时落 -1 桶会与游客篇
        // 混桶、将来可能被并入别的账号——停单保留草稿，不误绑。
        // （只留本机／游客桶不经本守卫：前者永不同步，后者本就 -1。）
        if !job.snapshot.deviceOnly, !job.snapshot.localBucket,
           job.snapshot.accountId == nil {
            fail(runningJob, message: accountMismatchMessage())
            return true
        }
        if failedJobs[key] != nil {
            failedJobs.removeValue(forKey: key)
            clearPublishFailureMark(draftId: job.snapshot.draftId, accountId: job.snapshot.accountId)
        }
        if let host = job.hostView {
            let pill = BearyPublishPill.show(in: host)
            currentPill = pill
            runningJob.pill = pill
            pill.setTapHandler { [weak self] in self?.presentStatusSheet() }
            refreshPillTitle()
        }
        // 游客（originAccountId 为 nil）不校验；登录态失配仍拦。
        if let expected = job.snapshot.originAccountId,
           BearyAPI.shared.authAccountId != expected {
            fail(runningJob, message: accountMismatchMessage())
            return true
        }
        if let receipt = committedReceipt(job.snapshot) {
            let accountId = job.snapshot.accountId ?? SessionManager.localAccountId
            let id = BearyLANIdMap.cloudId(forLanId: receipt.entryId, accountId: accountId) ?? receipt.entryId
            succeed(runningJob, entryId: id, retryReceipt: receipt)
            return true
        }
        // 媒体进缓存是磁盘 IO（视频可达 100MB），走后台队列；落盘完成
        // 后再 succeed——succeed 的 onPublished 会读本机日文件，落盘
        // 须先于它完成（故 succeed 排进 runDiaryDiskWrite 的 work 尾部）。
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            let snapshot = job.snapshot
            guard let built = self.buildLocalOnlyEntry(snapshot: snapshot, images: job.images) else {
                DispatchQueue.main.async {
                    self.fail(runningJob, message: NSLocalizedString("publish.failed_retry", comment: ""))
                }
                return
            }
            let diskAccountId = snapshot.accountId ?? SessionManager.localAccountId
            BearyEntrySync.shared.runDiaryDiskWrite(accountId: diskAccountId) {
                let entry = BearyClockClamp.entry(built.entry)
                let entryId = snapshot.clientReq
                let receipt = BearyPublishReceipt(entryId: entryId, clientReq: snapshot.clientReq,
                    accountId: diskAccountId, draftFingerprint: runningJob.draftFingerprint, expectedEntry: entry)
                let validAccount = snapshot.originAccountId.map { BearyAPI.shared.authAccountId == $0 } ?? true
                let safeToCreate = validAccount
                    && BearyEntrySyncStore.localPublicationIdIsUnused(accountId: diskAccountId, entryId: entryId)
                    && BearyTrashSyncStore.completeExportItems(accountId: diskAccountId).map { items in
                        !items.contains(where: { $0.id == entryId })
                    } == true
                    && BearyTombstoneStore.publicationTombstonesAreClear(
                        entryIds: [entryId], accountId: diskAccountId, allowRestored: false)
                // Persist the exact receipt before upsert, not after yielding to main.
                // A retry after the write uses only sidecars of this version. An old
                // unreceipted primary, or a missing primary with a receipt, is ambiguous.
                guard let draftId = snapshot.draftId,
                      snapshot.publicationSong == nil || (snapshot.bookOwner.accountId == diskAccountId &&
                        snapshot.bookOwner == BearyBookmarkStore.currentOwner() &&
                        BearyLocalClearDurableState.acceptsLocalMutation(snapshot.songClearTicket) &&
                        BearyDraftSongStore.matchesPublication(snapshot.publicationSong, draftId: draftId)),
                      receipt.permitsInitialLocalWrite(accountId: diskAccountId, clientReq: snapshot.clientReq,
                        draftFingerprint: runningJob.draftFingerprint, entry: entry, existingRemainderIsClear: safeToCreate),
                      BearyDraftStore.commitLocalPublicationIntent(draftId: draftId, receipt: receipt,
                        forAccount: diskAccountId, writePrimary: {
                            BearyEntrySyncStore.upsertEntry(accountId: diskAccountId, entry: entry)
                        }) else {
                    DispatchQueue.main.async {
                        self.fail(runningJob, message: NSLocalizedString("publish.failed_retry", comment: ""))
                    }
                    return
                }
                // 已进本地缓存的旧 server key 随后删除（fire-and-forget；
                // 本篇从未发过服务端，entryId 传 nil，不碰服务端条目）。
                // 游客无会话不调删除（必 401，key 留待登录并入）。
                if !built.keysToDelete.isEmpty,
                   BearyGuestPublishPolicy.shouldDeleteServerKeys(localBucket: snapshot.localBucket, hasSession: BearyAPI.shared.authAccountId != nil) {
                    BearyAPI.shared.deleteImages(keys: built.keysToDelete, entryId: nil) { _ in }
                }
                let publication = BearyPeoplePublicationFence.shared.committedRevisionFloor
                let created = entry.createdAt
                let readable = entry.isContentExposable
                DispatchQueue.main.async {
                    if safeToCreate, readable, let created {
                        runningJob.sproutReceipt.commit(entryId, time: created, owner: diskAccountId,
                                                      ticket: snapshot.songClearTicket, revision: publication)
                    }
                    self.succeed(runningJob, entryId: entryId, retryReceipt: receipt)
                }
            }
        }
        return true
    }

    /// 本地条目组装（后台队列）：图片/实况/视频本地文件流式进内容
    /// 缓存、按内容哈希引用；key-only 项（旧草稿/内联 GIF）从 CDN 取回
    /// 字节再进缓存。片3 全本地口径：本地文件在却进不了缓存、或
    /// 非游客 key-only 项取不到字节时返回 nil 整单失败保留草稿，
    /// 不写一篇仍引用 server key 的条目后删掉本地文件；内容哈希
    /// key 本就是本地引用，原样保留。游客 key-only 项不取字节、
    /// 原样保留 server key（登录并入时处理，旧口径不变）。
    /// 返回 nil 亦含条目解码失败（不应发生）。
    private func buildLocalOnlyEntry(snapshot: PublishSnapshot, images: [BearyPublishImage]) -> (entry: Entry, keysToDelete: [String])? {
        let accountId = snapshot.accountId
        // key-only 取字节整单预算 8 秒（本地化批3 E）：多张旧图
        // 离线时不逐张累加超时，预算耗尽直接保留 key 发布。
        let keyOnlyFetchDeadline = Date().addingTimeInterval(8)
        func keyOnlyFetchTimeout() -> TimeInterval {
            max(0, keyOnlyFetchDeadline.timeIntervalSinceNow)
        }
        var imageKeys: [String] = []
        var liveVideos: [String: String] = [:]
        var imgDims: [String: [Int]] = [:]
        var keysToDelete: [String] = []
        for img in images {
            var imageKey: String?
            // 原图档：本地／待同步／只留本机／游客篇直接以剥 GPS
            // 的原图字节（含 DNG、不限大小）进内容缓存作条目引用。
            // 原画质定版：原图不可用且无既有 server key 时整单
            // 失败、草稿暂存待重试，绝不回落压缩本地文件；已有
            // server key 的存量图走下方既有引用，不拿本地预览顶替。
            var originalStripped: Data?
            var originalPixelSize: (width: Int, height: Int)?
            if img.uploadMode == .original, let originalFile = img.originalFile,
               let rawData = BearyDraftImageStore.originalData(for: originalFile),
               let stripped = BearyImagePrep.strippedGPSData(rawData),
               let mime = BearyImagePrep.mimeType(of: stripped),
               BearyImagePrep.originalUploadMimeTypes.contains(mime),
               let pixelSize = BearyImagePrep.pixelSize(of: stripped),
               pixelSize.width > 0, pixelSize.height > 0 {
                originalStripped = stripped
                originalPixelSize = pixelSize
            }
            if img.uploadMode == .original, img.serverKey == nil, originalStripped == nil {
                return nil
            }
            if let stripped = originalStripped, let pixelSize = originalPixelSize,
               // 验落盘才接受哈希引用：cacheMediaData 无失败返回，
               // 写盘失败时整单失败暂存，不回落压缩、不排删旧 key。
               BearyCloudKitSync.localMediaFileURL(forKey: BearyCloudKitSync.cacheMediaData(stripped)) != nil {
                let hashKey = BearyCloudKitSync.cacheMediaData(stripped)
                if let oldKey = img.serverKey, !BearyCloudKitSync.isContentHash(oldKey) {
                    keysToDelete.append(oldKey)
                }
                imageKey = hashKey
                imgDims[hashKey] = [pixelSize.width, pixelSize.height]
            } else if img.uploadMode == .original, img.serverKey == nil {
                // 原图进不了内容缓存：整单失败暂存，不发压缩版。
                return nil
            } else if let localFile = img.localFile, !(img.uploadMode == .original && img.serverKey != nil) {
                // 本地文件在：必须进内容缓存才算全本地；进不了
                // （文件已丢／读盘失败）整单失败保留草稿，不拿
                // server key 兜底后删本地文件。
                guard let fileURL = BearyDraftImageStore.fileURL(for: localFile, accountId: accountId),
                      let size = Self.fileSize(of: fileURL),
                      let hashKey = try? BearyCloudKitSync.cacheMediaFile(at: fileURL, totalBytes: size, progress: nil, isCancelled: { false }) else {
                    return nil
                }
                if let oldKey = img.serverKey, !BearyCloudKitSync.isContentHash(oldKey) {
                    keysToDelete.append(oldKey)
                }
                imageKey = hashKey
                if let uiImage = BearyDraftImageStore.image(for: localFile, accountId: accountId) {
                    imgDims[hashKey] = [Int(uiImage.size.width), Int(uiImage.size.height)]
                }
            } else if let serverKey = img.serverKey, BearyCloudKitSync.isContentHash(serverKey) {
                // 内容哈希 key 本就是本地引用（transport 已传／缓存
                // 已有），原样进条目，不删、不取 CDN。
                imageKey = serverKey
            } else if let serverKey = img.serverKey,
                      BearyGuestPublishPolicy.shouldFetchKeyOnlyMedia(localBucket: snapshot.localBucket) {
                // key-only 旧图：先试从 CDN 取回字节进缓存（短超时，
                // 离线不卡满 60 秒）；取不到不作发布前置（本地化
                // 批3 E）——server key 原样保留进条目作占位引用，
                // 发布照常成功、草稿不丢，在线时图片加载器仍可
                // 取图，缺图时显占位。旧口径整单失败会把离线
                // 发布整单挡下，与游客 key-only 保留口径不一致。
                if let url = BearyImageURLs.imageURL(key: serverKey, thumb: false),
                   let data = Self.loadImageBytes(url: url, timeout: keyOnlyFetchTimeout()) {
                    let hashKey = BearyCloudKitSync.cacheMediaData(data)
                    imageKey = hashKey
                    if let uiImage = UIImage(data: data) {
                        imgDims[hashKey] = [Int(uiImage.size.width), Int(uiImage.size.height)]
                    }
                } else {
                    imageKey = serverKey
                }
            } else if let serverKey = img.serverKey {
                // 游客 key-only：不取字节，server key 原样保留进
                // 条目不丢图（登录并入时处理）。
                imageKey = serverKey
            }
            guard let imageKey = imageKey, !imageKey.isEmpty else { return nil }
            imageKeys.append(imageKey)
            // 实况：本地 mov/内存 mov 优先进缓存；只有 key 时按
            // 哈希（本地引用）／CDN 取回（非游客）／原样保留（游客）。
            if let liveData = img.liveVideoData, !liveData.isEmpty {
                liveVideos[imageKey] = BearyCloudKitSync.cacheMediaData(liveData)
            } else if let liveFile = img.liveVideoFile {
                guard let liveURL = BearyDraftImageStore.fileURL(for: liveFile, accountId: accountId),
                      let liveSize = Self.fileSize(of: liveURL),
                      let liveHash = try? BearyCloudKitSync.cacheMediaFile(at: liveURL, totalBytes: liveSize, progress: nil, isCancelled: { false }) else {
                    // 本地实况在却进不了缓存：整单失败保留草稿，
                    // 不静默降级为静态图、也不留 server 引用。
                    return nil
                }
                liveVideos[imageKey] = liveHash
                if let liveKey = img.liveVideoKey, !liveKey.isEmpty,
                   !BearyCloudKitSync.isContentHash(liveKey) {
                    keysToDelete.append(liveKey)
                }
            } else if let liveKey = img.liveVideoKey, !liveKey.isEmpty,
                      BearyCloudKitSync.isContentHash(liveKey) {
                liveVideos[imageKey] = liveKey
            } else if let liveKey = img.liveVideoKey, !liveKey.isEmpty,
                      BearyGuestPublishPolicy.shouldFetchKeyOnlyMedia(localBucket: snapshot.localBucket) {
                // 实况 key-only 同图片口径（本地化批3 E）：取不到
                // 字节保留 live key 作占位，不整单失败。
                if let liveURL = BearyImageURLs.liveVideoURL(liveKey: liveKey),
                   let liveData = Self.downloadData(from: liveURL, timeout: keyOnlyFetchTimeout()) {
                    liveVideos[imageKey] = BearyCloudKitSync.cacheMediaData(liveData)
                } else {
                    liveVideos[imageKey] = liveKey
                }
            } else if let liveKey = img.liveVideoKey, !liveKey.isEmpty {
                // 游客实况 key-only：原样保留，登录并入时处理。
                liveVideos[imageKey] = liveKey
            }
        }
        // 视频日记：本地文件进缓存按哈希引用（片3 全本地口径同
        // 图片：本地文件在却进不了缓存整单失败保留草稿，不拿旧
        // server key 兜底后删本地文件；封面同理）。
        var videoKey: String?
        var videoPosterKey: String?
        var videoDuration: Int?
        switch snapshot.checkedVideoIntent() {
        case .none:
            break
        case .unresolved:
            return nil
        case .uploadedReference(let key, let posterKey, let duration):
            videoKey = key
            videoPosterKey = posterKey
            videoDuration = duration
        case .localPair(let videoName, let posterName, let duration):
            guard let videoURL = BearyDraftImageStore.diaryVideoFileURL(for: videoName, accountId: accountId),
                  let posterURL = BearyDraftImageStore.diaryVideoFileURL(for: posterName, accountId: accountId),
                  let videoSize = Self.fileSize(of: videoURL), videoSize > 0,
                  let posterSize = Self.fileSize(of: posterURL), posterSize > 0,
                  let videoHash = try? BearyCloudKitSync.cacheMediaFile(at: videoURL, totalBytes: videoSize, progress: nil, isCancelled: { false }),
                  let posterHash = try? BearyCloudKitSync.cacheMediaFile(at: posterURL, totalBytes: posterSize, progress: nil, isCancelled: { false })
            else { return nil }
            if let prior = snapshot.video?.key, !BearyCloudKitSync.isContentHash(prior) { keysToDelete.append(prior) }
            if let prior = snapshot.video?.posterKey, !BearyCloudKitSync.isContentHash(prior) { keysToDelete.append(prior) }
            videoKey = videoHash
            videoPosterKey = posterHash
            videoDuration = duration
        }
        // 删草稿原文件前的最后一道校验：所有哈希引用须已有校验
        // 通过的持久副本（只有旧 Caches 副本的同步迁入再判）。
        // 缺一整单失败保留草稿——succeed 会删草稿图片／视频原
        // 文件，条目只剩哈希引用，字节不在持久目录即原图真丢。
        // 非哈希 key（游客 server key／内联 GIF）不经本判定。
        // 语音日记：音频文件进内容缓存按哈希引用（与视频同口径：
        // 有语音意图却进不了缓存整单失败保留草稿，不发没录音的篇）。
        var voiceKey: String?
        if let voice = snapshot.voice {
            guard let voiceURL = BearyVoiceStore.fileURL(
                    forVoiceId: voice.voiceId, fileExtension: voice.fileExtension,
                    accountId: accountId),
                  let voiceSize = Self.fileSize(of: voiceURL),
                  let voiceHash = try? BearyCloudKitSync.cacheMediaFile(
                    at: voiceURL, totalBytes: voiceSize, progress: nil,
                    isCancelled: { false }) else {
                return nil
            }
            voiceKey = voiceHash
        }
        var hashKeys = imageKeys + Array(liveVideos.values)
        if let videoKey { hashKeys.append(videoKey) }
        if let videoPosterKey { hashKeys.append(videoPosterKey) }
        if let voiceKey { hashKeys.append(voiceKey) }
        for key in hashKeys where BearyCloudKitSync.isContentHash(key) {
            guard BearyCloudKitSync.ensurePersistentMedia(forKey: key) else { return nil }
        }
        // 入库 dims 补齐（补修组C）：哈希 key 原样保留／原图带旧
        // key／本地文件解不出 UIImage 等分支上面没记 dims 的，落盘
        // 前按本机媒体文件头量一次；无本地字节的 server key 量不
        // 到、留空（首帧回落实测缓存／280）。
        for key in imageKeys where imgDims[key] == nil {
            if let url = BearyCloudKitSync.localMediaFileURL(forKey: key),
               let size = BearyImagePrep.pixelSize(ofFileAt: url),
               size.width > 0, size.height > 0 {
                imgDims[key] = [size.width, size.height]
            }
        }
        let createdAt = Self.localOnlyCreatedAtMs(snapshot: snapshot)
        var dict: [String: Any] = [
            "id": snapshot.clientReq, "content": snapshot.content, "images": imageKeys,
            "createdAt": createdAt, "updatedAt": snapshot.diaryInstantMs == nil ? createdAt : Date.nowMs,
        ]
        if let title = snapshot.title { dict["title"] = title }
        if let weather = snapshot.weather { dict["weather"] = weather }
        if snapshot.weather != nil, let temperature = snapshot.temperature { dict["temperatureC"] = temperature }
        if let locationName = snapshot.locationName { dict["locationName"] = locationName }
        if let locationDistrict = snapshot.locationDistrict { dict["locationDistrict"] = locationDistrict }
        if let locationLatitude = snapshot.locationLatitude { dict["locationLatitude"] = locationLatitude }
        if let locationLongitude = snapshot.locationLongitude { dict["locationLongitude"] = locationLongitude }
        if let locationCountry = snapshot.locationCountry { dict["locationCountry"] = locationCountry }
        if let locationRegion = snapshot.locationRegion { dict["locationRegion"] = locationRegion }
        if let locationCity = snapshot.locationCity { dict["locationCity"] = locationCity }
        if let locationStreet = snapshot.locationStreet { dict["locationStreet"] = locationStreet }
        if let quoteId = snapshot.quoteId { dict["quoteId"] = quoteId }
        // 可见性随快照落盘：待同步篇将来经同步轮次推到其他设备时
        // 不丢档位（旧本地条目缺失按私密兜底）。
        dict["visibility"] = snapshot.visibility
        dict["isPublic"] = snapshot.visibility == "public"
        if let tags = snapshot.tags, !tags.isEmpty { dict["tags"] = tags }
        if !liveVideos.isEmpty { dict["liveVideos"] = liveVideos }
        if let tzName = snapshot.tzName { dict["tzName"] = tzName }
        if let videoKey { dict["videoKey"] = videoKey }
        if let videoPosterKey { dict["videoPosterKey"] = videoPosterKey }
        if let videoDuration { dict["videoDuration"] = videoDuration }
        if let voiceKey {
            dict["voiceKey"] = voiceKey
            dict["voiceDuration"] = snapshot.voice?.duration
            dict["voiceFileExtension"] = snapshot.voice?.fileExtension
            if snapshot.voice?.transcriptSourceHash == voiceKey,
               let confirmedText = snapshot.voice?.transcriptText {
                dict["transcriptText"] = confirmedText
            }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              var entry = try? JSONDecoder().decode(Entry.self, from: data) else { return nil }
        // deviceOnly 只随用户开关写：游客篇回 nil 不误标只留
        // 本机；authorId 游客显式 -1 不留空。
        entry.deviceOnly = BearyGuestPublishPolicy.entryDeviceOnly(deviceOnly: snapshot.deviceOnly)
        // 本地独有标记：游客篇登录并入后、只留本机篇、待同步篇
        // 在同步收尾时都凭它保留不删；待同步篇 deviceOnly 不置
        // 位，同步轮次照常推它，远端拉回同 id 时清除本标记。
        entry.localOrigin = true
        entry.authorId = BearyGuestPublishPolicy.entryAuthorId(accountId: snapshot.accountId)
        entry.isMine = true
        if let user = SessionManager.shared.currentUser {
            entry.authorName = user.displayName
            entry.authorHandle = user.handle
        }
        if !imgDims.isEmpty { entry.imgDims = imgDims }
        return (entry, keysToDelete)
    }

    /// 本地-only 创建时间：写一笔日期正午（条目时区），否则现在。
    private static func localOnlyCreatedAtMs(snapshot: PublishSnapshot) -> Int {
        snapshot.diaryInstantMs ?? localOnlyCreatedAtMs(date: snapshot.date, tzName: snapshot.tzName)
    }

    static func localOnlyCreatedAtMs(date: String?, tzName: String?) -> Int {
        if let date {
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd"
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = BearyBeijingDay.timeZone(tzName: tzName)
            if let day = formatter.date(from: date) {
                return Int(day.timeIntervalSince1970 * 1000) + 12 * 60 * 60 * 1000
            }
        }
        return Date.nowMs
    }

    private static func fileSize(of url: URL) -> Int64? {
        FileManager.default.fileSize(at: url)
    }

    /// 图片加载器取字节（缓存优先、会话 cookie；后台队列上信号量等回包）。
    /// 超时 8 秒（本地化批3 E）：key-only 旧图取字节只是本地化
    /// 优化，取不到保留 key 发布，不让离线发布卡满 60 秒。
    private static func loadImageBytes(url: URL, timeout: TimeInterval = 8) -> Data? {
        guard timeout > 0 else { return nil }
        let box = BearySemaphoreBox<Data>()
        let sem = DispatchSemaphore(value: 0)
        BearyImageLoader.shared.loadImageData(url: url) { r in
            if case .success(let data) = r { box.complete(data) }
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + timeout)
        return box.sealAndTake()
    }

    /// URLSession 取字节（实况视频 ≤10MB；共享 cookie，8 秒超时，
    /// 同 loadImageBytes 口径：取不到保留 key，不挡发布）。
    private static func downloadData(from url: URL, timeout: TimeInterval = 8) -> Data? {
        guard timeout > 0 else { return nil }
        let box = BearySemaphoreBox<Data>()
        let sem = DispatchSemaphore(value: 0)
        let task = URLSession.shared.dataTask(with: url) { data, response, _ in
            if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) {
                box.complete(data)
            }
            sem.signal()
        }
        task.resume()
        if sem.wait(timeout: .now() + timeout) == .timedOut {
            task.cancel()
        }
        return box.sealAndTake()
    }
}
