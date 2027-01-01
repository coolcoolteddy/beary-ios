import UIKit
import ObjectiveC

// O-2 拆分：图片预热／图片视图扩展（自 BearyNativeCommon.swift 纯搬移，零行为变化）


// MARK: - 图片预热（秒开批：只预热缩略图）

/// 预热窗口口径（纯值类型，与 NWPathMonitor 解耦，便于按口径复核）：
/// Wi-Fi 积极、蜂窝收敛、受限/无网为零；未知网络先按蜂窝收敛算，
/// 绝不在 monitor 首报前按 Wi-Fi 放量。
/// 蜂窝按接口类型判定：常规蜂窝 isExpensive 为 true 仍走轻量档，不再
/// 因昂贵归零；低数据模式（isConstrained）保持零预算——受限 Wi-Fi
/// 不再拿 Wi-Fi 积极预算；三档数值本身不动。
struct BearyImagePrefetchBudget {
    let maxEntries: Int
    let maxThumbsPerEntry: Int
    let maxURLs: Int
    static let none = BearyImagePrefetchBudget(maxEntries: 0, maxThumbsPerEntry: 0, maxURLs: 0)
    static func forNetwork(isSatisfied: Bool, isConstrained: Bool, isWiFi: Bool, pathKnown: Bool) -> BearyImagePrefetchBudget {
        if !isSatisfied || isConstrained { return .none }
        if isWiFi { return BearyImagePrefetchBudget(maxEntries: 10, maxThumbsPerEntry: 2, maxURLs: 16) }
        // 蜂窝（含路径未知，pathKnown 仅作口径标注、预算同蜂窝档）：
        // 下一屏只取前 4 篇、每篇首图，合计不超过 4 张。
        _ = pathKnown
        return BearyImagePrefetchBudget(maxEntries: 4, maxThumbsPerEntry: 1, maxURLs: 4)
    }
}


/// 下一屏图片预热：沿用卡片原图 URL 和下采样宽度，只走
/// BearyImageLoader.loadDetailed，故内存/磁盘缓存、账号桶、在途合并、
/// 重定向守门、HTTP/MIME 校验与 200MB 磁盘上限全部复用现行口径，
/// 预热命中的图与 cell 按需加载走同一份磁盘数据。
/// 不抢首屏：只在滚动停稳（didEndDecelerating / 不减速的 didEndDragging）
/// 与切回本页时触发，逐张错峰 0.15s 起步（首张再等 0.25s），新滚动
/// 开始即 cancel（在途预热订阅摘除；若与可见 cell 合并在途，可见侧
/// 的下载不受影响）；预热失败静默丢弃，不 toast、不另行重试、不亮失败态。
/// 私密口径：只预热当前 viewer 可见的篇——已公开，或作者是本人；
/// 占位篇（placeholder）与他人私密篇一律跳过，不进任何缓存桶。
/// 账号隔离：窗口计算时快照当前账号桶，换号后旧桶的 warmed 与 pending
/// 集合双双清零，且 loadDetailed 发起时已固定 bucket，夹在请求与回包
/// 之间的切号不会把图写进新号桶（与 loader 的 S2 同口径）。
/// 排队与完成分开记：pending = 已排队未出结果（错峰待起或在途），
/// warmed = 已成功预热完成（键 → 成功完成时间）。建任务前只记 pending，
/// 成功回调才移入 warmed；取消或失败只清 pending，warmed 里的已完成项
/// 不受影响。warmed 带 24 小时过期与 500 条上限（见 warmedTTL／
/// warmedMaxEntries）：过期或超限淘汰后，下次触发重新排队，不再永久
/// “已预热”。因此取消/失败的 URL 下次触发可重新排队，而不再是永久
/// “已预热”；本进程内同一 URL 不重复排队靠 pending + warmed 两集合
/// 共同保证（warmed 的“已见过”以未过期为准）。
/// 卡片键对齐：预热传卡片同款下采样宽度（strip × scale，见
/// bearyStripWidth(forKey:dims:height:) 同口径），使预热
/// 解码图与卡片显示走同一内存键，不再全尺寸解码后仍命中不了。
final class BearyImagePrefetcher {
    static let shared = BearyImagePrefetcher()
    private let lock = NSLock()
    /// P0-3：monitor 已抽到 BearyReachability.shared（App 级唯一一份），
    /// 此处只订阅其变化广播、不再自起 monitor；token 由单例长期持有，
    /// 释放即停订（单例不释放）。
    private var reachabilityObserver: NSObjectProtocol?
    private var reachabilitySubscribed = false
    private var pathKnown = false
    // Each loader admission counts once, including synchronous cache hits
    // returning no task and completed requests. Reset only with generation.
    private var admitted: Set<String> = []
    private var generation = 0
    /// 首报未到时被跳过的那一次预取请求（entries＋锚点＋viewerId），
    /// 连同存入时代次一起记下；首报到达时重放一次，代次已变（滚动/
    /// 离页调过 cancel，或已有新触发）则丢弃。只存一份：新触发到
    /// 来时若仍跳过直接覆盖旧意图；已知路径下的零预算（断网/昂贵/
    /// 受限）不存——重放预算仍为零，存了也无意义。
    private var pendingIntent: (entries: [Entry], lastVisibleIndex: Int, viewerId: Int?, generation: Int)?
    private var inFlight: [URLSessionDataTask] = []
    private var pending: Set<String> = []
    /// 第十轮 04：warmed 是带过期与上限的近期成功记录，不是永久集合。
    /// TTL 与图片缓存本身的有效期同口径（BearyImageLoader.diskCacheMaxAge，
    /// 24 小时）：预热记录不比它跟踪的数据活得久——内存条目 expiresAt
    /// 与磁盘 mtime 校验都以 24 小时为准，过期即视为未预热，下次触发
    /// 重新排队。容量上限 500：单次触发最多 16 个 URL（见
    /// BearyImagePrefetchBudget），500 条覆盖数十屏的浏览量、同时给
    /// 无界增长封顶；键是短字符串＋时间戳，总量在几十 KB 级。超限时
    /// 先清过期、再按时间最旧淘汰。残留窗口：内存被系统逐出或磁盘
    /// 触顶淘汰仍可能早于 TTL 失效，代价只是错过一次提前预热，滑到
    /// 该屏时 cell 仍按需加载，不缺图。
    private static let warmedTTL: TimeInterval = BearyImageLoader.diskCacheMaxAge
    private static let warmedMaxEntries = 500
    private var warmed: [String: Date] = [:]
    private var warmedBucketKey: String?
    private let queue = DispatchQueue(label: "com.beary.image-prefetch", qos: .utility)

    /// 以下两处均要求调用方已持 lock（warmed 只在锁内读写）。
    /// 过期即视为未预热：命中时若已过期，顺手清掉、当未见过。
    private func isWarmed(_ key: String) -> Bool {
        guard let at = warmed[key] else { return false }
        if Date().timeIntervalSince(at) >= Self.warmedTTL {
            warmed.removeValue(forKey: key)
            return false
        }
        return true
    }

    /// 记一次成功预热：先清过期，再记入当前时间，超限时按时间最旧淘汰。
    private func noteWarmed(_ key: String) {
        let now = Date()
        warmed = warmed.filter { now.timeIntervalSince($0.value) < Self.warmedTTL }
        warmed[key] = now
        while warmed.count > Self.warmedMaxEntries {
            guard let oldest = warmed.min(by: { $0.value < $1.value })?.key else { break }
            warmed.removeValue(forKey: oldest)
        }
    }

    /// P0-3：接共享 reachability（抽取后 monitor 唯一归属 BearyReachability，
    /// 此处只读快照、不再自起 monitor）。订阅后立即按共享快照同步一次：
    /// monitor 可能已由 SceneDelegate 在启动时起好、首报已到，订阅后
    /// 再等变化会永远拿不到首报。
    private func ensureMonitor() {
        lock.lock()
        let subscribed = reachabilitySubscribed
        lock.unlock()
        if subscribed { return }
        BearyReachability.shared.start()
        let observer = NotificationCenter.default.addObserver(forName: .bearyReachabilityDidChange, object: BearyReachability.shared, queue: .main) { [weak self] _ in
            self?.syncSnapshotFromShared()
        }
        lock.lock()
        reachabilityObserver = observer
        reachabilitySubscribed = true
        lock.unlock()
        syncSnapshotFromShared()
    }

    /// 从共享 reachability 同步路径快照。首报前 BearyReachability.isOnline
    /// 恒为 true（不误报离线），预算口径须按“未知即不通”算：只有已知
    /// 且在线才算 satisfied，与抽取前 pathSatisfied 初值 false 一致。
    /// 首报到达（未知→已知）且此前有因首报未到被跳过的预取意图时，
    /// 按旧口径在主队列重放一次；代次已变说明意图已离屏或被新触发取代，
    /// 直接丢弃。
    private func syncSnapshotFromShared() {
        lock.lock()
        let wasKnown = pathKnown
        pathKnown = BearyReachability.shared.pathSnapshot.known
        let firstReport = !wasKnown && pathKnown
        let intent = firstReport ? pendingIntent : nil
        if firstReport { pendingIntent = nil }
        lock.unlock()
        if let intent = intent {
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.lock.lock()
                let stillCurrent = self.generation == intent.generation
                self.lock.unlock()
                guard stillCurrent else { return }
                self.prefetch(entries: intent.entries, lastVisibleIndex: intent.lastVisibleIndex, viewerId: intent.viewerId)
            }
        }
    }

    // Caller owns the prefetch lock. Reachability releases its own lock
    // before notifying observers, and never calls into this queue under it.
    private func currentBudget() -> BearyImagePrefetchBudget {
        let path = BearyReachability.shared.pathSnapshot
        return BearyImagePrefetchBudget.forNetwork(
            isSatisfied: path.known && path.online, isConstrained: path.constrained,
            isWiFi: path.wifi, pathKnown: path.known)
    }

    /// entries 为当前列表全量顺序；lastVisibleIndex 为最后可见行下标
    ///（无可见行时传 -1，即从头预热）；viewerId 为当前登录用户 id，
    ///游客传 nil（此时只预热公开篇）。
    func prefetch(entries: [Entry], lastVisibleIndex: Int, viewerId: Int?) {
        ensureMonitor()
        lock.lock()
        let budget = currentBudget()
        guard budget.maxURLs > 0 else {
            // 首报未到（monitor 刚 start、pathUpdateHandler 尚未回调）：
            // 此时预算恒为零，本次触发直接跳过会永久丢失——把请求存
            // 为待处理意图，首报到达且预算非零时重放一次。已知路径
            // 下的零预算不存；重放仍按当时实际预算执行，不因等待放量。
            if !pathKnown {
                pendingIntent = (entries: entries, lastVisibleIndex: lastVisibleIndex, viewerId: viewerId, generation: generation)
            }
            lock.unlock()
            return
        }
        let bucketKey = BearyImageLoader.shared.currentAccountId.map(String.init) ?? "local"
        if warmedBucketKey != bucketKey {
            warmed.removeAll()
            pending.removeAll()
            warmedBucketKey = bucketKey
        }
        let collectingGeneration = generation
        lock.unlock()
        // 本触发只收集、暂不记 pending：已完成（warmed）或已在途
        //（pending）的 URL 跳过；若收集为空则原触发原样保留、不取代。
        // Preserve positions before filtering. A URL skipped in a second
        // slot may still qualify later as a different entry's first image.
        var items: [(url: URL, downsampleToWidth: CGFloat, warmedKey: String, row: Int, slot: Int)] = []
        let start = lastVisibleIndex + 1
        guard start < entries.count else { return }
        for (row, entry) in entries[start..<min(entries.count, start + budget.maxEntries)].enumerated() {
            if items.count >= budget.maxURLs { break }
            guard !entry.isFaceLocked, entry.placeholder != true else { continue }
            let mine = entry.isMine == true || entry.authorId == SessionManager.localAccountId || (viewerId != nil && entry.authorId == viewerId)
            if entry.isPublic != true && !mine { continue }
            guard let keys = entry.images else { continue }
            for (slot, key) in keys.prefix(budget.maxThumbsPerEntry).enumerated() {
                if items.count >= budget.maxURLs { break }
                if key.isEmpty { continue }
                // 卡片糊同款：预热与卡片同口径的全尺寸图，缩略图 URL 预热了卡片也用不上。
                guard let url = BearyImageURLs.imageURL(key: key, thumb: false) else { continue }
                // 媒体迁移片6：未同步的内容哈希图本机无字节，预热
                // 只会空转一轮 notSynced，跳过等同步到达。
                if BearyImageLoader.shared.isUnsyncedLocalImage(url: url) { continue }
                let warmedKey = bucketKey + "|" + url.absoluteString
                lock.lock()
                let seen = isWarmed(warmedKey) || pending.contains(warmedKey)
                lock.unlock()
                if seen { continue }
                let strip = bearyStripWidth(forKey: key, dims: entry.imgDims, height: BearyImageStrip.height)
                items.append((url: url, downsampleToWidth: strip * UIScreen.main.scale, warmedKey: warmedKey, row: row, slot: slot))
            }
        }
        guard !items.isEmpty else { return }
        // 新触发取代旧触发：旧在途预热订阅全部摘除，错峰队列里的旧代次
        // 直接跳过；旧 pending 一并清除（旧回调因订阅摘除不会再到，
        // 不清则旧 URL 永久卡在排队态、再也排不进新触发）。
        lock.lock()
        guard generation == collectingGeneration, warmedBucketKey == bucketKey else {
            lock.unlock()
            return
        }
        generation += 1
        admitted.removeAll()
        let gen = generation
        let oldTasks = inFlight
        inFlight.removeAll()
        pending.removeAll()
        for item in items { pending.insert(item.warmedKey) }
        lock.unlock()
        for task in oldTasks { task.cancel() }
        let lastIndex = Dictionary(items.enumerated().map { ($0.element.warmedKey, $0.offset) },
                                   uniquingKeysWith: max)
        for (index, item) in items.enumerated() {
            let delay = 0.25 + 0.15 * Double(index)
            queue.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self = self else { return }
                self.lock.lock()
                guard self.generation == gen, !self.admitted.contains(item.warmedKey) else {
                    self.lock.unlock()
                    return
                }
                let limit = self.currentBudget()
                let currentBucket = BearyImageLoader.shared.currentAccountId.map(String.init) ?? "local"
                guard currentBucket == bucketKey, self.warmedBucketKey == bucketKey,
                      item.row < limit.maxEntries, item.slot < limit.maxThumbsPerEntry,
                      self.admitted.count < limit.maxURLs else {
                    if lastIndex[item.warmedKey] == index { self.pending.remove(item.warmedKey) }
                    self.lock.unlock()
                    return
                }
                self.admitted.insert(item.warmedKey)
                // 建任务与登记同锁内完成：cancel 漏不掉刚起的任务。
                // 下采样宽度传卡片同款，内存键与卡片显示一致。
                let task = BearyImageLoader.shared.loadDetailed(url: item.url, downsampleToWidth: item.downsampleToWidth) { [weak self] result in
                    guard let self = self else { return }
                    self.lock.lock()
                    guard self.generation == gen else {
                        self.lock.unlock()
                        return
                    }
                    self.pending.remove(item.warmedKey)
                    // 成功才记完成；失败（含取消）只清排队记录。
                    // 切号后到的旧桶回包不记入新桶（键含桶前缀，兼防串桶）。
                    if case .success = result, self.warmedBucketKey == bucketKey {
                        self.noteWarmed(item.warmedKey)
                    }
                    self.lock.unlock()
                    // 预热失败静默丢弃：不 toast、不另行重试；滑到该屏时 cell
                    // 仍按需加载，不会因预热失败而缺图。
                }
                if let task = task { self.inFlight.append(task) }
                self.lock.unlock()
            }
        }
    }

    /// 滚动开始 / 离页时调用：代次 +1 使错峰队列余项作废，已起任务取消订阅。
    /// 只清排队记录（pending）：已成功预热的 warmed 不动；取消的 URL
    /// 下次触发可重新排队，不再永久标记为“已经预热”。
    func cancel() {
        lock.lock()
        generation += 1
        admitted.removeAll()
        let tasks = inFlight
        inFlight.removeAll()
        pending.removeAll()
        pendingIntent = nil
        lock.unlock()
        for task in tasks { task.cancel() }
    }
}


private var bearyImageTaskKey: UInt8 = 0

private var bearyImageURLKey: UInt8 = 0

private var bearyImageRingKey: UInt8 = 0

private var bearyImageUnsyncedBlurKey: UInt8 = 0

private var bearyImageFullLoadedKey: UInt8 = 0

private var bearyImageRequestStartedAtKey: UInt8 = 0

private var bearyImageShownKindKey: UInt8 = 0

private var bearyImageLoadGenerationKey: UInt8 = 0

private var bearyPhotoRequestTokenKey: UInt8 = 0
private var bearyPhotoAwaitingTokenKey: UInt8 = 0

/// 已显示图是缩略图还是完整图（审计跳动第 1 项）：只凭 image != nil
/// 分不清“只有缩略图”与“完整图已到”，同图重配/重试会误判；由

/// bearySetImage / bearySetImageWithBlurUp 在每次赋值时同步维护。
private enum BearyShownImageKind: Int {
    case none = 0
    case thumbnail = 1
    case full = 2
}


extension UIView {
    /// 动画批 11 号离屏停播：递归停掉子树内全部 BearyEmoteView。cell 的
    /// prepareForReuse 只停心情位属性，回应流 chips 只有子树遍历能覆盖；
    /// 停播幂等，重复调用无害。
    func stopAllBearyEmotes() {
        if let emote = self as? BearyEmoteView {
            emote.stop()
        }
        for sub in subviews {
            sub.stopAllBearyEmotes()
        }
    }
}


extension UIImageView {
    /// cell 复用时取消上一个未完成的下载，避免图片串位。
    /// G23：调用前先记下本次目标 URL，回调时比对再设图——旧任务恰在
    /// 取消前完成时不再覆盖新图；url=nil 时清掉旧目标，旧回调一律丢弃。
    /// F10：onFailure 透传失败原因（网络失败/脏数据），供各页放重试 UI；
    /// 默认 nil，不传时行为与旧版完全一致（静默保留 placeholder）。
    /// 被取消的回调不触发 onFailure（复用/换图是正常路径）。
    /// S10：downsampleToWidth 透传给 BearyImageLoader.loadDetailed（bearySetImage
    /// 本来就走 loadDetailed 而非 load，onFailure 需 Result 区分取消与失败）；
    /// 它放在 onFailure 之前，使 onFailure 仍为末尾闭包参数，现有尾随闭包调用点不用改。
    /// 图片加载转圈（网页同款，不用下拉刷新 icon_refresh）：加载中在图框中央挂
    /// 18pt 网页圆环（BearyWebRingSpinnerView），图到/失败/取消/复用清图时摘掉；
    /// 失败态一字不动（仍走 onFailure 的重试 UI）。有占位图时不挂转圈——
    /// 占位图本身就是可见内容，网页环在图片之下、有图时也看不见。
    /// 图到时若转圈已亮过（加载 ≥0.15s），图片 normal 淡入；瞬时命中缓存时直设不闪。
    /// 减动效开启时直设不淡入（走 BearyMotion.animated 口径，不另起判断）。
    private func bearyAttachWebRingSpinner() {
        bearyRemoveWebRingSpinner()
        let ring = BearyWebRingSpinnerView()
        addSubview(ring)
        NSLayoutConstraint.activate([
            ring.centerXAnchor.constraint(equalTo: centerXAnchor),
            ring.centerYAnchor.constraint(equalTo: centerYAnchor),
            ring.widthAnchor.constraint(equalToConstant: 18),
            ring.heightAnchor.constraint(equalToConstant: 18),
        ])
        ring.startSpinning()
        objc_setAssociatedObject(self, &bearyImageRingKey, ring, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    /// 媒体迁移片6：未同步模糊占位——内容哈希图还没同步到本机时
    /// 盖一层毛玻璃（systemMaterial＋surface2 底），不转圈、不亮
    /// 重试；image 保持 nil，同步到达后同 URL 重配能重新加载
    /// （占位图若写进 image，同图守卫会把重配挡掉、永远等不到图）。
    func bearyShowUnsyncedBlurPlaceholder() {
        bearyHideUnsyncedBlurPlaceholder()
        backgroundColor = BearyColors.surface2
        let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
        blur.translatesAutoresizingMaskIntoConstraints = false
        blur.isUserInteractionEnabled = false
        addSubview(blur)
        NSLayoutConstraint.activate([
            blur.topAnchor.constraint(equalTo: topAnchor),
            blur.leadingAnchor.constraint(equalTo: leadingAnchor),
            blur.trailingAnchor.constraint(equalTo: trailingAnchor),
            blur.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        objc_setAssociatedObject(self, &bearyImageUnsyncedBlurKey, blur, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        bearyMarkAwaitingLocalPhoto()
    }

    func bearyHideUnsyncedBlurPlaceholder() {
        if let blur = objc_getAssociatedObject(self, &bearyImageUnsyncedBlurKey) as? UIVisualEffectView {
            blur.removeFromSuperview()
        }
        objc_setAssociatedObject(self, &bearyImageUnsyncedBlurKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        objc_setAssociatedObject(self, &bearyPhotoAwaitingTokenKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    private func bearyMarkAwaitingLocalPhoto() {
        if let token = objc_getAssociatedObject(self, &bearyPhotoRequestTokenKey) as? BearyImageLoader.LocalPhotoRetryToken,
           BearyImageLoader.shared.isLocalPhotoRetryCurrent(token) {
            objc_setAssociatedObject(self, &bearyPhotoAwaitingTokenKey, token, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
    }

    var bearyHasVerifiedLocalPhotoWaiting: Bool {
        guard let token = objc_getAssociatedObject(self, &bearyPhotoAwaitingTokenKey) as? BearyImageLoader.LocalPhotoRetryToken,
              let hash = BearyCloudKitSync.contentHashKey(forImageURL: token.url),
              (objc_getAssociatedObject(self, &bearyImageURLKey) as? URL) == token.url,
              !bearyImageFullLoaded, !bearyImageRequestInFlight else { return false }
        return BearyCloudKitSync.isRecoveredPhotoReady(key: hash)
            && BearyImageLoader.shared.isLocalPhotoRetryCurrent(token)
    }

    /// No observer or automatic unlock. Only an existing owner-authorized
    /// timeline refresh may invoke this for its exact failed visible slot.
    func bearyRetryRecoveredLocalPhoto(url: URL, width: CGFloat?,
                                       ownerIsCurrent: @escaping () -> Bool, eligible: @escaping () -> Bool) {
        guard let token = objc_getAssociatedObject(self, &bearyPhotoAwaitingTokenKey) as? BearyImageLoader.LocalPhotoRetryToken,
              token.url == url, let hash = BearyCloudKitSync.contentHashKey(forImageURL: url),
              BearyCloudKitSync.isRecoveredPhotoReady(key: hash),
              BearyImageLoader.shared.isLocalPhotoRetryCurrent(token),
              (objc_getAssociatedObject(self, &bearyImageURLKey) as? URL) == url,
              !bearyImageFullLoaded, !bearyImageRequestInFlight, ownerIsCurrent(), eligible() else { return }
        objc_setAssociatedObject(self, &bearyPhotoAwaitingTokenKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        bearyImageRequestStarted()
        let loadGeneration = bearyImageLoadGeneration + 1
        bearyImageLoadGeneration = loadGeneration
        let task = BearyImageLoader.shared.loadDetailed(url: url, downsampleToWidth: width) { [weak self] result in
            guard let self, self.bearyImageLoadGeneration == loadGeneration,
                  (objc_getAssociatedObject(self, &bearyImageURLKey) as? URL) == url else { return }
            self.bearyImageRequestFinished()
            let tokenCurrent = BearyImageLoader.shared.isLocalPhotoRetryCurrent(token)
            let ownerCurrent = ownerIsCurrent()
            switch BearyCloudKitSync.photoRetryDisposition(sameRequest: true, tokenCurrent: tokenCurrent,
                ownerCurrent: ownerCurrent, eligible: tokenCurrent && ownerCurrent && eligible()) {
            case .discard: return
            case .deferUntilVisible:
                // Same verified request, but it scrolled away or the prior
                // revision changed. No display and no new network attempt;
                // the next ordinary fresh homepage refresh may reconsider.
                objc_setAssociatedObject(self, &bearyPhotoAwaitingTokenKey, token, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
                return
            case .deliver: break
            }
            if case .success(let image) = result {
                self.bearyHideUnsyncedBlurPlaceholder()
                self.bearyImageFullLoaded = true
                self.bearyShownImageKind = .full
                self.image = image
                BearyStripDimsCache.record(key: hash, size: image.size)
            } else if case .failure(.notSynced) = result {
                self.bearyMarkAwaitingLocalPhoto()
            }
        }
        objc_setAssociatedObject(self, &bearyImageTaskKey, task, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    private func bearyRemoveWebRingSpinner() {
        if let ring = objc_getAssociatedObject(self, &bearyImageRingKey) as? BearyWebRingSpinnerView {
            ring.stopSpinning()
            ring.removeFromSuperview()
        }
        objc_setAssociatedObject(self, &bearyImageRingKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    /// 完整图是否已成功显示（与“只有缩略图”区分）：BlurUp 小图成功后
    /// image 已非空，但完整图未到；重试/重配时只凭 image != nil 会误判
    /// 为已加载完成而直接返回，导致完整图永远不再请求。
    private var bearyImageFullLoaded: Bool {
        get { (objc_getAssociatedObject(self, &bearyImageFullLoadedKey) as? Bool) ?? false }
        set { objc_setAssociatedObject(self, &bearyImageFullLoadedKey, newValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }

    /// 当前 URL 的请求是否仍有效（审计跳动第 1 项）：发起时记下时间，
    /// 回调终态（成功/非取消失败）时清掉；被取消的回调不碰它（新请求
    /// 已接管，旧回调的 current == url 守卫也会先拦住）。
    /// 任务槽不能用来判断在途——loadDetailed 返回的合并代理任务从不
    /// 改 state，内存命中时还直接返回 nil 任务、主线程异步交付。
    /// 任务槽非空（网络链路）：300 秒无交付视为已死（purge/逐出取消
    /// 订阅时不回调），放行重发；任务槽为空只发生在内存命中：发起后
    /// 5 秒内视为在途，超了就当作交付已被吞掉（切号/过期/逐出），可重发。
    private var bearyImageRequestInFlight: Bool {
        guard let startedAt = objc_getAssociatedObject(self, &bearyImageRequestStartedAtKey) as? Date else { return false }
        let age = Date().timeIntervalSince(startedAt)
        if objc_getAssociatedObject(self, &bearyImageTaskKey) is URLSessionDataTask {
            return age < 300
        }
        return age < 5
    }

    private func bearyImageRequestStarted() {
        objc_setAssociatedObject(self, &bearyImageRequestStartedAtKey, Date(), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    private func bearyImageRequestFinished() {
        objc_setAssociatedObject(self, &bearyImageRequestStartedAtKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    /// 当前显示的图是缩略图还是完整图（审计跳动第 1 项；重试分支共用）：
    /// 只在本扩展内给 image 赋值时同步改，外部不直接改这些 imageView。
    private var bearyShownImageKind: BearyShownImageKind {
        get { BearyShownImageKind(rawValue: (objc_getAssociatedObject(self, &bearyImageShownKindKey) as? NSNumber)?.intValue ?? 0) ?? .none }
        set { objc_setAssociatedObject(self, &bearyImageShownKindKey, NSNumber(value: newValue.rawValue), .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }

    /// 本 imageView 上发起的加载代次（缓存优先）：每次 bearySetImage /
    /// bearySetImageWithBlurUp 起新加载时 +1；取消终态只在代次仍是
    /// 本次加载时才摘圈／清在途标记——同 URL 重发后到的旧取消回调不得
    /// 摘掉新加载的圈。
    private var bearyImageLoadGeneration: Int {
        get { (objc_getAssociatedObject(self, &bearyImageLoadGenerationKey) as? NSNumber)?.intValue ?? 0 }
        set { objc_setAssociatedObject(self, &bearyImageLoadGenerationKey, NSNumber(value: newValue), .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }

    func bearySetImage(url: URL?, placeholder: UIImage? = nil, downsampleToWidth: CGFloat? = nil, onSuccess: ((UIImage) -> Void)? = nil, onFailure: ((BearyImageLoadError) -> Void)? = nil) {
        // HDR 上屏：iOS 17+ 的 UIImageView 默认按 SDR 渲染，须显式开 .high 才亮起来；
        // 非 HDR 内容开 .high 与不开视觉一致（WWDC 2023），故不按图 gating，全量开。
        // iOS 16 无此属性，带增益图的图自动按 HDR 渲染，不用管。
        if #available(iOS 17.0, *) { preferredImageDynamicRange = .high }
        // 同图重配：目标与当前一致时保留——在途请求继续跑，不取消；
        // 完整图或缩略图已显示，不重下；有占位图时同样保留（占位图
        // 本身就是可见内容）。只有 URL 变了、或上次已失败（无在途
        // 请求、无显示图、无占位图）才走下面的取消＋重加载。
        // 旧判断只看 image != nil：在途加载时 image 还是 nil，重配会
        // 取消旧请求再重发（审计跳动第 1 项）。
        if let url = url, url == (objc_getAssociatedObject(self, &bearyImageURLKey) as? URL),
           bearyImageRequestInFlight || bearyShownImageKind != .none || self.image != nil {
            return
        }
        // A real new configuration, including nil or an early missing
        // photo, invalidates any callback from an earlier equal URL.
        let loadGeneration = bearyImageLoadGeneration + 1
        bearyImageLoadGeneration = loadGeneration
        if let old = objc_getAssociatedObject(self, &bearyImageTaskKey) as? URLSessionDataTask {
            old.cancel()
        }
        bearyRemoveWebRingSpinner()
        bearyHideUnsyncedBlurPlaceholder()
        objc_setAssociatedObject(self, &bearyImageURLKey, url, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        objc_setAssociatedObject(self, &bearyPhotoRequestTokenKey,
            BearyImageLoader.shared.localPhotoRetryToken(url: url), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        // 缓存优先：同桶内存／磁盘里已有最新图时先同步画出来，不从空白＋
        // 转圈开始；仍走下面异步加载做后台刷新（命中内存即瞬时回包，不闪）。
        // 无缓存时行为与旧版一致（占位图／转圈）。
        let cachedImage = url.flatMap { BearyImageLoader.shared.cachedImageIncludingDisk(
            url: $0, downsampleToWidth: downsampleToWidth, nonBlockingOwnRegistry: true) }
        if let cachedImage = cachedImage {
            self.image = cachedImage
            bearyImageFullLoaded = true
            bearyShownImageKind = .full
        } else {
            self.image = placeholder
            bearyImageFullLoaded = false
            bearyShownImageKind = .none
        }
        guard let url = url else {
            objc_setAssociatedObject(self, &bearyImageTaskKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            bearyImageRequestFinished()
            return
        }
        // 媒体迁移片6：未同步直接模糊占位，不起加载、不转圈、
        // 不亮重试；同步到达后重配走正常本地读。
        if cachedImage == nil, BearyImageLoader.shared.isUnsyncedLocalImage(url: url) {
            objc_setAssociatedObject(self, &bearyImageTaskKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            bearyImageRequestFinished()
            bearyShowUnsyncedBlurPlaceholder()
            return
        }
        if placeholder == nil && cachedImage == nil {
            bearyAttachWebRingSpinner()
        }
        let startedAt = Date()
        bearyImageRequestStarted()
        let task = BearyImageLoader.shared.loadDetailed(url: url, downsampleToWidth: downsampleToWidth) { [weak self] result in
            guard let self = self else { return }
            let current = objc_getAssociatedObject(self, &bearyImageURLKey) as? URL
            guard current == url, self.bearyImageLoadGeneration == loadGeneration else { return }
            // 取消是终态：交付被守卫丢掉（切号／过期／逐出）时，本次加载
            // 仍是当前代次才摘圈、清在途标记，不当失败出重试 UI、不动已画的图；
            // 代次已变（同 URL 重发）时旧回调不碰新加载的圈。
            if case .failure(let err) = result, case .cancelled = err {
                if loadGeneration == self.bearyImageLoadGeneration {
                    self.bearyRemoveWebRingSpinner()
                    self.bearyImageRequestFinished()
                }
                return
            }
            self.bearyRemoveWebRingSpinner()
            self.bearyImageRequestFinished()
            switch result {
            case .success(let img):
                self.bearyHideUnsyncedBlurPlaceholder()
                self.bearyImageFullLoaded = true
                self.bearyShownImageKind = .full
                onSuccess?(img)
                let slowLoad = Date().timeIntervalSince(startedAt) >= 0.15
                if slowLoad && self.alpha == 1 && BearyMotion.animated(true) {
                    self.alpha = 0
                    self.image = img
                    UIView.animate(withDuration: BearyMotion.normal) { self.alpha = 1 }
                } else {
                    self.image = img
                }
            case .failure(let err):
                if case .notSynced = err {
                    // 已有图在屏（缓存图/占位图）时不盖毛玻璃——盖上去
                    // 是把清晰图二次模糊（2026-12-23 时间线糊图）。
                    if self.image == nil { self.bearyShowUnsyncedBlurPlaceholder() }
                    else { self.bearyMarkAwaitingLocalPhoto() }
                } else {
                    onFailure?(err)
                }
            }
        }
        objc_setAssociatedObject(self, &bearyImageTaskKey, task, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    /// 图片模糊到清晰（加载三件套第 2 项）：先用 32px 下采样小图当同色调
    /// 模糊占位（小图放大即模糊，不另起下载——与原图共用一份磁盘字节、
    /// 同一内存键族），原图到后从模糊变清晰，同时从 1.04 倍缩到 1 倍
    /// （transform + opacity，0.3s）；瞬时命中缓存时直设不闪。
    /// 容器尺寸由调用方预先固定（卡片图片条 216 高、宽按宽高比预留），
    /// 本方法不改布局、不跳动；小图失败不挡原图加载。
    func bearySetImageWithBlurUp(url: URL?, downsampleToWidth: CGFloat? = nil, onSuccess: ((UIImage) -> Void)? = nil, onFailure: ((BearyImageLoadError) -> Void)? = nil, forceRetry: Bool = false, search: BearySearchThumbnail.Binding? = nil) {
        // HDR 上屏：与 bearySetImage 同口径（iOS 17+ 开 .high，SDR 不受影响）。
        if #available(iOS 17.0, *) { preferredImageDynamicRange = .high }
        // 同图重配：目标与当前一致时保留——在途请求（小图或完整图）
        // 继续跑，不取消、不清 nil；完整图已显示，不重下。
        // 只有 URL 变了、或上次两路都已失败（无在途请求、无显示图）
        // 才走下面的取消＋重加载。
        // 旧判断只看 image != nil：小图未到时 image 还是 nil，重配会
        // 取消旧请求再重发（审计跳动第 1 项）。
        // 只有缩略图时不算加载完成（#1764）：重配要重新请求完整图；
        // forceRetry（重试按钮）绕过守卫，一定重新请求。
        if search == nil, !forceRetry, let url = url, url == (objc_getAssociatedObject(self, &bearyImageURLKey) as? URL),
           bearyImageRequestInFlight || (self.image != nil && bearyImageFullLoaded) {
            return
        }
        // A real new configuration, including nil or an early missing
        // photo, invalidates any callback from an earlier equal URL.
        let loadGeneration = bearyImageLoadGeneration + 1
        bearyImageLoadGeneration = loadGeneration
        if let old = objc_getAssociatedObject(self, &bearyImageTaskKey) as? URLSessionDataTask {
            old.cancel()
        }
        bearyRemoveWebRingSpinner()
        bearyHideUnsyncedBlurPlaceholder()
        objc_setAssociatedObject(self, &bearyImageURLKey, url, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        objc_setAssociatedObject(self, &bearyPhotoRequestTokenKey,
            BearyImageLoader.shared.localPhotoRetryToken(url: url), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        transform = .identity
        alpha = 1
        self.image = nil
        bearyImageFullLoaded = false
        bearyShownImageKind = .none
        guard let url = url, search?.isCurrent != false else {
            objc_setAssociatedObject(self, &bearyImageTaskKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            bearyImageRequestFinished()
            return
        }
        // 不挂转圈：小图未到之前只留固定尺寸空框，小图一到即为模糊占位
        //（2026-11-22：转圈与模糊占位同时出现，去掉转圈；头像仍走
        // bearySetImage 的圈，不动）。
        let startedAt = Date()
        bearyImageRequestStarted()
        // 缓存优先：内存里已有完整图时直接画，不再走 32px 小图；
        // 32px 小图也只同步读内存（首页卡修 2026-12-22：原走
        // cachedImageIncludingDisk，内存未命中时在主线程同步读原图
        // 全字节再解码，9 图行就是 9 次主线程读盘）；磁盘小图改走
        // 下面已有的异步 tinyTask 后台解，首帧留固定尺寸空框、
        // 小图毫秒级跟上，模糊到清晰的观感不变。
        if let full = BearyImageLoader.shared.cachedImage(url: url, downsampleToWidth: downsampleToWidth, searchThumbnail: search?.variant) {
            guard bearyAcceptThumbnail(search) else { return }
            self.image = full
            self.bearyImageFullLoaded = true
            self.bearyShownImageKind = .full
            onSuccess?(full)
            self.bearyLoadFullForBlurUp(url: url, downsampleToWidth: downsampleToWidth, startedAt: startedAt, loadGeneration: loadGeneration, search: search, onSuccess: onSuccess, onFailure: onFailure)
            return
        }
        if let tiny = BearyImageLoader.shared.cachedImage(url: url, downsampleToWidth: 32, searchThumbnail: search?.variant.preview) {
            guard bearyAcceptThumbnail(search) else { return }
            self.image = tiny
            self.bearyShownImageKind = .thumbnail
            onSuccess?(tiny)
            self.bearyLoadFullForBlurUp(url: url, downsampleToWidth: downsampleToWidth, startedAt: startedAt, loadGeneration: loadGeneration, search: search, onSuccess: onSuccess, onFailure: onFailure)
            return
        }
        // 媒体迁移片6：未同步直接模糊占位，不走小图→原图两路
        // 空转、不亮重试；同步到达后重配走正常本地读。排在内存缓存
        // 之后（2026-12-23）：本机清数据/媒体未到但内存里已有完整图
        // 或小图时先画已有的，不被未同步占位盖掉。
        if BearyImageLoader.shared.isUnsyncedLocalImage(url: url) {
            objc_setAssociatedObject(self, &bearyImageTaskKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            bearyImageRequestFinished()
            bearyShowUnsyncedBlurPlaceholder()
            return
        }
        // 哈希图能走到这里，缺图判断已经查过本地三处。实际字节仍由后台加载器校验。
        if BearyCloudKitSync.contentHashKey(forImageURL: url) != nil
            || BearyImageLoader.shared.hasLocalImageBytes(url: url) {
            self.bearyLoadFullForBlurUp(url: url, downsampleToWidth: downsampleToWidth, startedAt: startedAt, loadGeneration: loadGeneration, search: search, onSuccess: onSuccess, onFailure: onFailure)
            return
        }
        let tinyTask = BearyImageLoader.shared.loadDetailed(url: url, downsampleToWidth: 32, searchThumbnail: search?.variant.preview) { [weak self] result in
            guard let self = self else { return }
            let current = objc_getAssociatedObject(self, &bearyImageURLKey) as? URL
            guard current == url, self.bearyImageLoadGeneration == loadGeneration else { return }
            guard self.bearyAcceptThumbnail(search) else { return }
            // 取消是终态：交付被守卫丢掉（切号／过期／逐出）时，本次加载
            // 仍是当前代次才清在途标记，不亮失败态、不动已画的图；
            // 代次已变（同 URL 重发）时旧回调不碰新加载。
            if case .failure(let err) = result, case .cancelled = err {
                if let search {
                    search.invalidate()
                    self.bearySetImageWithBlurUp(url: nil)
                    return
                }
                if loadGeneration == self.bearyImageLoadGeneration {
                    self.bearyImageRequestFinished()
                }
                return
            }
            if case .success(let tiny) = result {
                self.image = tiny
                self.bearyShownImageKind = .thumbnail
                self.bearyRemoveWebRingSpinner()
                // 32px 小图与原图同宽高比：先按它纠一次槽宽，条带首帧即接近终宽，
                // 原图到后 onSuccess 再按精确尺寸复核一次（差值 ≤0.5pt 时不动）。
                onSuccess?(tiny)
            }
            self.bearyLoadFullForBlurUp(url: url, downsampleToWidth: downsampleToWidth, startedAt: startedAt, loadGeneration: loadGeneration, search: search, onSuccess: onSuccess, onFailure: onFailure)
        }
        objc_setAssociatedObject(self, &bearyImageTaskKey, tinyTask, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    private func bearyAcceptThumbnail(_ search: BearySearchThumbnail.Binding?) -> Bool {
        guard search?.isCurrent != false else {
            bearySetImageWithBlurUp(url: nil)
            return false
        }
        return true
    }

    private func bearyLoadFullForBlurUp(url: URL, downsampleToWidth: CGFloat?, startedAt: Date, loadGeneration: Int, search: BearySearchThumbnail.Binding?, onSuccess: ((UIImage) -> Void)? = nil, onFailure: ((BearyImageLoadError) -> Void)? = nil) {
        guard bearyAcceptThumbnail(search) else { return }
        let task = BearyImageLoader.shared.loadDetailed(url: url, downsampleToWidth: downsampleToWidth, searchThumbnail: search?.variant) { [weak self] result in
            guard let self = self else { return }
            let current = objc_getAssociatedObject(self, &bearyImageURLKey) as? URL
            guard current == url, self.bearyImageLoadGeneration == loadGeneration else { return }
            guard self.bearyAcceptThumbnail(search) else { return }
            // 取消是终态：交付被守卫丢掉（切号／过期／逐出）时，本次加载
            // 仍是当前代次才清在途标记，不亮失败态、不动已画的图；
            // 代次已变（同 URL 重发）时旧回调不碰新加载。
            if case .failure(let err) = result, case .cancelled = err {
                if let search {
                    search.invalidate()
                    self.bearySetImageWithBlurUp(url: nil)
                    return
                }
                if loadGeneration == self.bearyImageLoadGeneration {
                    self.bearyImageRequestFinished()
                }
                return
            }
            self.bearyRemoveWebRingSpinner()
            self.bearyImageRequestFinished()
            switch result {
            case .success(let img):
                self.bearyHideUnsyncedBlurPlaceholder()
                self.bearyImageFullLoaded = true
                self.bearyShownImageKind = .full
                onSuccess?(img)
                let slowLoad = Date().timeIntervalSince(startedAt) >= 0.15
                if slowLoad && self.alpha == 1 && BearyMotion.animated(true) {
                    self.image = img
                    self.alpha = 0
                    self.transform = CGAffineTransform(scaleX: 1.04, y: 1.04)
                    UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseOut, .allowUserInteraction], animations: {
                        self.alpha = 1
                        self.transform = .identity
                    })
                } else {
                    self.transform = .identity
                    self.image = img
                }
            case .failure(let err):
                if case .notSynced = err {
                    // 小图已在屏时保留小图、不盖毛玻璃二次模糊；等同步
                    // 到达后重配走本地读变清晰（2026-12-23 时间线糊图）。
                    if self.image == nil { self.bearyShowUnsyncedBlurPlaceholder() }
                    else { self.bearyMarkAwaitingLocalPhoto() }
                } else {
                    onFailure?(err)
                }
            }
        }
        objc_setAssociatedObject(self, &bearyImageTaskKey, task, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }
}
