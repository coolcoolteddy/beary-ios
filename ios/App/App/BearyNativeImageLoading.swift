import UIKit
import Darwin
import ObjectiveC
import ImageIO
import CoreImage

// O-2 拆分：标签 chip／图片地址／图片加载器（自 BearyNativeCommon.swift 纯搬移，零行为变化）


// MARK: - 日记展示标签 chip 小工厂（卡片、详情、搜索结果）

/// 标签 chip 基础样式：13pt、gray 字色、无底；
/// 圆角／内边距／标题后缀／动作为参数，按钮类型由调用方给。
/// 仅日记展示带井号，选择器、编辑器等独立入口保持净名。
enum BearyTagChip {
    static func make(
        tag: String,
        cornerRadius: CGFloat,
        contentInsets: UIEdgeInsets,
        titleSuffix: String = "",
        target: Any?,
        action: Selector,
        makeButton: () -> UIButton = { UIButton(type: .system) }
    ) -> UIButton {
        let chip = makeButton()
        chip.translatesAutoresizingMaskIntoConstraints = false
        chip.setTitle(tag.diaryTagDisplayTitle.map { $0 + titleSuffix }, for: .normal)
        // 可见改动 B 组：标签 chip 全站一副长相（surface2 底、灰字、
        // 全圆、统一内边距），调用方传入的圆角/内边距不再各行其是。
        _ = cornerRadius
        _ = contentInsets
        chip.titleLabel?.font = BearyDynamicType.secondaryFont()
        chip.titleLabel?.adjustsFontForContentSizeCategory = true
        chip.setTitleColor(BearyColors.gray, for: .normal)
        // 禁用态靠字色变淡区分，不整块降透明度（小字对比度保得住）。
        chip.setTitleColor(BearyColors.alpha(BearyColors.gray, 0.5), for: .disabled)
        chip.backgroundColor = BearyColors.surface2
        chip.layer.cornerRadius = 999
        chip.contentEdgeInsets = UIEdgeInsets(top: 5, left: BearySpace.chipInsets.left, bottom: 5, right: BearySpace.chipInsets.right) // beary-lint: allow（竖向 5 使默认字号 chip intrinsic 恰为定版 28，大字号随字长高不裁）
        chip.addTarget(target, action: action, for: .touchUpInside)
        return chip
    }
}


// MARK: - 图片地址

// MARK: - 乐观写点超时待定态（数据同步审阅 #2）
// 口径（Li 2026-11-28 定，取代 2026-10-28“先行期间不半透明”）：写请求
// 800ms 内无待定态——点按瞬间仍是最终态；超 800ms 未确认才把目标控件
// 轻微变淡（alpha 0.55），不加 spinner、不禁用按钮、不拦点按；确认后恢复。
// 引用计数：同一控件多路写点并发时只在全部结束时恢复。只在主线程调用。
// 恢复只碰自己变淡的态：期间被置成禁用态（alpha 0.4）等不恢复、不覆盖。
enum BearyPendingVisual {
    private final class State {
        var count = 0
        var workItem: DispatchWorkItem?
        deinit { workItem?.cancel() }
    }

    private static var stateKey: UInt8 = 0

    private static func state(for view: UIView) -> State {
        if let existing = objc_getAssociatedObject(view, &stateKey) as? State { return existing }
        let created = State()
        objc_setAssociatedObject(view, &stateKey, created, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return created
    }

    /// 开始一次待定：800ms 后仍未结束，把 view 变淡到 0.55。
    static func begin(for view: UIView) {
        let state = state(for: view)
        state.count += 1
        guard state.count == 1 else { return }
        let item = DispatchWorkItem { [weak view] in
            guard let view = view else { return }
            // 只在仍为全不透明时变淡；已是禁用态（0.4）等不覆盖。
            if view.alpha == 1.0 { view.alpha = 0.55 }
        }
        state.workItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: item)
    }

    /// 结束一次待定：计数归零时取消未触发的延迟，恢复 alpha。
    /// 结算与代次守卫丢弃两条路都要调；控件已释放时状态随之释放，无需调。
    static func end(for view: UIView) {
        guard let state = objc_getAssociatedObject(view, &stateKey) as? State else { return }
        state.count = max(0, state.count - 1)
        guard state.count == 0 else { return }
        state.workItem?.cancel()
        state.workItem = nil
        // 只恢复自己变淡的态；期间被置成禁用态（0.4）等不碰。
        if view.alpha == 0.55 { view.alpha = 1.0 }
    }
}


enum BearyImageURLs {
    static let base = "https://teddyhn.com"

    /// D4-App 头像/封面 URL 白名单（纵深防御；服务端现行只下发站内路径
    /// /beary/api/users/:id/avatar|cover，资料更新接口也只接受 data: 图片、
    /// 已拒绝外链 URL，本白名单不改变任何正常路径）。
    /// 放行口径 = teddyhn.com 系：主域 teddyhn.com（含头像/封面/日记图）
    /// 与全部 *.teddyhn.com 子域（含图片 CDN img.teddyhn.com、www）。
    /// 严格后缀匹配，绝不用 contains：evilteddyhn.com、teddyhn.com.evil.com、
    /// teddyhn.com@evil.com（URL.host 解析后为 evil.com）一律拒绝。
    /// host 比对前统一小写，URL.host 本身已做大小写规范化，此处再兜底一次。
    static func isAllowedImageHost(_ host: String?) -> Bool {
        guard let h = host?.lowercased(), !h.isEmpty else { return false }
        return h == "teddyhn.com" || h.hasSuffix(".teddyhn.com")
    }

    /// 数据驱动媒体 URL 共享白名单（16 主要3）：条目里的
    /// videoUrl/videoPosterUrl 是同步数据、不可信，此前卡片/
    /// 详情/导出直连任意 host 下载。只认 https＋本站 host，
    /// 与图片入口/重定向守门同口径；不合回 nil，调用方显
    /// 占位/跳过，不发请求。
    static func allowedMediaURL(_ string: String?) -> URL? {
        guard let string, let url = URL(string: string),
              url.scheme?.lowercased() == "https",
              isAllowedImageHost(url.host) else { return nil }
        return url
    }

    /// 日记图：key 是 R2 key（含 /）；thumb=true 取 key+'_t' 缩略图。
    static func imageURL(key: String, thumb: Bool) -> URL? {
        // 示例日记 bundle: 本地 key 不是 R2 key：不拼服务器地址
        // （拼出来恒 404、还亮失败重试）；渲染处走 bundledImage 直读，
        // 没接的面拿 nil 显占位，不发注定失败的请求。
        guard !key.hasPrefix(BearySampleDiaries.bundleImagePrefix) else { return nil }
        let full = thumb ? (key + "_t") : key
        let encoded = full.urlPathEscaped
        return URL(string: base + "/beary/api/images/" + encoded)
    }

    /// 头像/封面：服务端给的是 /beary/api/users/:id/avatar?v=N 这样的路径，拼域名；
    /// 已是完整 URL 时只放行白名单 https 地址，非白名单一律返回 nil，
    /// 调用方随即走占位（首字母/空图），不发起请求、不进缓存、不亮失败态。
    /// 其他 scheme（data:/javascript:/file:/blob: 等）一律拒绝：data: 头像
    /// 由上传接口处理，不走本函数；旧版把 data: 拼成站内 URL 的旁路就此堵住。
    /// 审计 A 批：入口只接受 https://，http:// 明文直接拒绝（ATS 兜底之外
    /// 再加代码层约束；站内相对路径与本域拼接路径不受影响）。
    static func avatarURL(_ path: String?) -> URL? {
        guard let p = path, !p.isEmpty else { return nil }
        let lower = p.lowercased()
        if lower.hasPrefix("https://") {
            guard let url = URL(string: p), isAllowedImageHost(url.host) else { return nil }
            return url
        }
        if let colon = p.firstIndex(of: ":") {
            let schemePart = p[..<colon]
            if !schemePart.contains("/") {
                return nil
            }
        }
        if p.hasPrefix("/") { return URL(string: base + p) }
        return URL(string: base + "/" + p)
    }
}


// MARK: - 图片加载（内存缓存 + 取消旧任务）

/// 图片加载失败原因（F10：透传给各页放重试 UI；.cancelled 是复用/换图
/// 时的正常取消，调用方不得当成失败出重试 UI）。
enum BearyImageLoadError: Error {
    case network(Error)
    case invalidData
    case cancelled
    /// 媒体迁移片6：内容哈希图本机无字节（还没同步到这台设备）。
    /// 不是失败——调用方显模糊占位、不转圈、不亮重试、不走服务器；
    /// 同步到达后重配即读本地。
    case notSynced
}


/// D4-App 图片重定向守门：BearyImageLoader 默认会话的 task delegate。
/// URLSession 默认自动跟随重定向，入口白名单（avatarURL）拦不住
/// teddyhn.com → 站外 的 302 跳转，故最终落地 host 也必须在白名单内。
/// 不跟随白名单外重定向时先 task.cancel() 再 completionHandler(nil)：
/// 只调 completionHandler(nil) 会把 3xx 响应当最终响应交付，调用方按
/// invalidData 亮重试；cancel 后走 .cancelled 分支，调用方按复用取消处理、
/// 静默保留占位图，与入口拒绝的占位行为一致。
/// 单独成类而不让 BearyImageLoader 自己当 delegate：init 内 self 尚未
/// 完成初始化，不能把 self 传给 URLSession；单例守门无状态，不改缓存与解码。
/// 注意：注入自定义 session 的 BearyImageLoader 不走本守门（仓内现无注入
/// 调用点，唯一入口是 shared 默认会话）。
final class BearyImageRedirectGuard: NSObject, URLSessionTaskDelegate {
    static let shared = BearyImageRedirectGuard()

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        // 审计 A 批：重定向守卫补 scheme 校验——落地必须是 https，白名单 host +
        // 明文 http 一律不跟随（host 白名单本身不动）。
        guard let url = request.url, url.scheme?.lowercased() == "https",
              let host = url.host, BearyImageURLs.isAllowedImageHost(host) else {
            task.cancel()
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}


/// 私密图片会话工厂（可复用第 10 项）：图片加载器（BearyImageLoader）与
/// 实况照片加载器（BearyLivePhotoLoader）共用的会话口径，两处原来各写一份。
/// 口径：URLSessionConfiguration.default + urlCache = nil + 重定向守门
/// BearyImageRedirectGuard.shared；只关 URLCache，不改 ephemeral——ephemeral
/// 会丢共享 cookie 存储，私密实况视频将 401。urlCache = nil 的原因：
/// URLCache 按 URL 裸键、不分账号，私密字节一旦进共享缓存，换号／退出后
/// 仍可能被直接命中而不走服务端可见性判定；两加载器自有按账号分桶的磁盘
/// 缓存，URLCache 层纯属多余且有跨账号漏读风险。
/// 每 host 并发数由调用方传（两处现行均为 6）。
/// BearyAPI 的专用会话（上传、dedicated）另有 cookie／delegate 配置，不走这里。
enum BearyPrivateImageSession {
    static func makeSession(maxConnectionsPerHost: Int) -> URLSession {
        let config = URLSessionConfiguration.default
        config.httpMaximumConnectionsPerHost = maxConnectionsPerHost
        config.urlCache = nil
        // delegateQueue = nil 走系统串行队列，不改 dataTask 完成回调语义。
        return URLSession(configuration: config, delegate: BearyImageRedirectGuard.shared, delegateQueue: nil)
    }
}


/// Only the two disposable local directories share this logical byte budget.
/// Account/session identity still belongs to each loader, never to the counter.
enum BearyDiskCacheBudget {
    static let totalCapBytes: Int64 = 200 * 1024 * 1024
    static let imageDirName = "BearyImageCache"
    static let liveDirName = "BearyLiveCache"

    /// 磁盘缓存 TTL 24 小时：图片桶与实况桶同款口径（与服务端公开图
    /// Cache-Control public, max-age=86400 同口径——转私密后旧缓存至多
    /// 再活 24 小时，之后强制走网络、服务端按最新可见性判定）。
    static let maxAge: TimeInterval = 24 * 3600

    static let bucket = "local"
    static let tracker = Tracker()

    final class Tracker {
        // Each loader keeps its own write/purge lock. Scans run off-main
        // outside both writers and take at most one writer lock at a time.
        fileprivate let sweepLock = NSLock()
        let imageWriteLock = NSLock()
        let liveWriteLock = NSLock()
        private let lock = NSLock()
        private var total: Int64?
        private var revision: UInt64 = 0
        fileprivate var stamp: UInt64 { lock.withLock { revision } }

        // Called under the corresponding writer lock, after atomic replacement.
        // Unknown includes first write, purge and incomplete enumeration.
        func noteWritten(writtenDelta: Int64) -> Bool {
            lock.withLock {
                revision &+= 1
                if let known = total { total = known + writtenDelta }
                return needsScan
            }
        }

        private var needsScan: Bool {
            guard let total else { return true }
            return total > totalCapBytes
        }

        func reset() {
            lock.withLock {
                revision &+= 1
                total = nil
            }
        }

        // Never wait for a sweep inside a writer or clear admission.
        func sweepIfNeeded(isCurrent: () -> Bool) {
            sweepLock.lock()
            defer { sweepLock.unlock() }
            let start = stamp
            guard isCurrent(), lock.withLock({ needsScan }) else { return }
            let swept = BearyDiskCacheBudget.sweep(bucket: bucket, cap: totalCapBytes, start: start)
            lock.withLock {
                guard revision == start else { return }
                total = swept.ok ? swept.imageTotal + swept.liveTotal : nil
            }
        }
    }

    private static func dirURL(name: String, bucket: String) -> URL? {
        BearyPaths.caches?
            .appendingPathComponent(name).appendingPathComponent(bucket)
    }

    private struct CacheEntry {
        let url: URL
        let size: Int64
        let mtime: Date
        /// 0 = 图片桶，1 = 实况桶。
        let dirIndex: Int
    }

    private static func enumerate(bucket: String) -> (entries: [CacheEntry], imageTotal: Int64, liveTotal: Int64, ok: Bool) {
        var entries: [CacheEntry] = []
        var totals: [Int64] = [0, 0]
        var ok = true
        for (index, name) in [imageDirName, liveDirName].enumerated() {
            guard let dir = dirURL(name: name, bucket: bucket) else { ok = false; continue }
            let names: [String]
            do {
                // Do not follow a replaced cache root or local directory into other storage.
                for folder in [dir.deletingLastPathComponent(), dir] {
                    let attrs = try FileManager.default.attributesOfItem(atPath: folder.path)
                    guard attrs[.type] as? FileAttributeType == .typeDirectory else {
                        return ([], 0, 0, false)
                    }
                }
                names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                continue
            } catch {
                ok = false
                continue
            }
            for fileName in names {
                let url = dir.appendingPathComponent(fileName)
                guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                      let type = attrs[.type] as? FileAttributeType else { ok = false; continue }
                guard type == .typeRegular else { continue }
                guard let size = (attrs[.size] as? NSNumber)?.int64Value,
                      let mtime = attrs[.modificationDate] as? Date else {
                    ok = false
                    continue
                }
                entries.append(CacheEntry(url: url, size: size, mtime: mtime, dirIndex: index))
                totals[index] += size
            }
        }
        return (entries, totals[0], totals[1], ok)
    }

    /// 两桶合计超限时删最旧文件直至回落；返回两桶各自淘汰后的真实总量。
    /// ok=false 表示某已存在目录枚举失败，总量不可信，调用方应保留越限累计值、下次写重试。
    static func enforceCombined(bucket: String) -> (imageTotal: Int64, liveTotal: Int64, ok: Bool) {
        tracker.sweepLock.withLock {
            sweep(bucket: bucket, cap: totalCapBytes, start: tracker.stamp)
        }
    }

    private static func sweep(bucket: String, cap: Int64, start: UInt64)
        -> (imageTotal: Int64, liveTotal: Int64, ok: Bool) {
        guard bucket == self.bucket else { return (0, 0, false) }
        let scanned = enumerate(bucket: bucket)
        guard scanned.ok else { return (scanned.imageTotal, scanned.liveTotal, false) }
        // A replacement may be between rename and noteWritten. Wait for
        // any such writer before trusting the unlocked directory snapshot.
        guard tracker.imageWriteLock.withLock({ tracker.stamp == start }),
              tracker.liveWriteLock.withLock({ tracker.stamp == start }) else { return (0, 0, false) }
        var total = scanned.imageTotal + scanned.liveTotal
        var imageTotal = scanned.imageTotal
        var liveTotal = scanned.liveTotal
        guard total > cap else { return (imageTotal, liveTotal, true) }
        let sorted = scanned.entries.sorted { $0.mtime < $1.mtime }
        for entry in sorted {
            if total <= cap { break }
            let writer = entry.dirIndex == 0 ? tracker.imageWriteLock : tracker.liveWriteLock
            writer.lock()
            defer { writer.unlock() }
            guard tracker.stamp == start else { return (0, 0, false) }
            do {
                // A cache clear outside these loaders can remove a candidate.
                // Never recursively remove a directory in its place.
                let attrs = try FileManager.default.attributesOfItem(atPath: entry.url.path)
                guard attrs[.type] as? FileAttributeType == .typeRegular,
                      (attrs[.size] as? NSNumber)?.int64Value == entry.size,
                      attrs[.modificationDate] as? Date == entry.mtime else { return (0, 0, false) }
                try FileManager.default.removeItem(at: entry.url)
                total -= entry.size
                if entry.dirIndex == 0 { imageTotal -= entry.size } else { liveTotal -= entry.size }
            } catch {
                // 删失败不扣账，累计值保持真实总量，下次越限再枚举重试。
            }
        }
        return (imageTotal, liveTotal, true)
    }
}



/// 本人历史媒体的账号持久库（本地化批4支17）：本人篇目的历史服务端图
/// 此前只躺在图片磁盘缓存（Caches＋24 小时 TTL），过期即重下、系统回收
/// 即没；现登记为本人媒体后迁入 Application Support 下按账号分桶的
/// 持久目录（与日记桶平行、不进日目录，整盘换盘不波及），读命中不再
/// 受 24 小时 TTL 约束。他人图不登记、不进本库，仍走 24 小时缓存口径
/// （转私密后旧缓存至多再活 24 小时的 fail-closed 不变）。转暗格／删除
/// 经 evictEntryImages 逐出本库文件与登记，切号逐出旧号整桶，注销经
/// purgeAccount 整桶删除。登记表只存媒体 key，不存字节与签名链接。
enum BearyOwnMediaStore {
    private static let lock = NSLock()
    private static var registryCache: [Int: Set<String>] = [:]
    private static var registryTicket: BearyLocalClearDurableState.LocalMutationTicket?
    private static var unsavedRevocations: [Int: Set<String>] = [:]
    private static var videoDownloadsInFlight: Set<String> = []

    // Registration still commits synchronously, but on the existing media
    // request's worker. Only admission and pending-key hints use this short
    // lock; a UI request must never take the registry's disk-write lock.
    private static let registrationQueue = DispatchQueue(label: "beary.own-media.registration", qos: .userInitiated)
    private static let receiptLock = NSLock()
    private static var retirement: UInt64 = 0
    private static var keyRetirements: [String: UInt64] = [:]
    private static var pendingKeys: [Int: [String: Int]] = [:]

    struct RenderReceipt {
        fileprivate let accountId: Int?
        fileprivate let session: Int
        fileprivate let auth: Int
        fileprivate let clear: BearyLocalClearDurableState.LocalMutationTicket
        fileprivate let privacy: BearyBookmarkStore.CardPrivacyProof?
        fileprivate let requiresPrivacyProof: Bool
        fileprivate let retirement: UInt64
        fileprivate let keys: [String: UInt64]
    }

    private static func mediaKeys(entry: Entry) -> Set<String> {
        Set(((entry.images ?? []) + [entry.videoPosterKey, entry.videoKey].compactMap { $0 }).filter { !$0.isEmpty })
    }

    private static func captureReceipt(accountId: Int?, keys: Set<String>,
                                       requiresPrivacyProof: Bool = true) -> RenderReceipt? {
        guard let clear = BearyLocalClearDurableState.captureLocalMutation(),
              BearyImageLoader.shared.currentAccountId == accountId else { return nil }
        let session = SessionManager.shared.currentSessionGeneration
        let auth = SessionManager.shared.currentAuthEpoch
        let privacy = accountId.flatMap { BearyBookmarkStore.CardPrivacyProof.current(accountId: $0) }
        receiptLock.lock()
        defer { receiptLock.unlock() }
        return RenderReceipt(accountId: accountId, session: session, auth: auth, clear: clear,
            privacy: privacy, requiresPrivacyProof: requiresPrivacyProof, retirement: retirement,
            keys: Dictionary(uniqueKeysWithValues: keys.map { ($0, keyRetirements[$0] ?? 0) }))
    }

    /// Original render admission may not be renewed by a delayed worker.
    /// A missing publication proof never authorizes a new durable registration.
    static func receiptCurrent(_ receipt: RenderReceipt, durable: Bool = false) -> Bool {
        guard BearyImageLoader.shared.currentAccountId == receipt.accountId,
              SessionManager.shared.currentSessionGeneration == receipt.session,
              SessionManager.shared.currentAuthEpoch == receipt.auth,
              BearyLocalClearDurableState.acceptsLocalMutation(receipt.clear),
              receipt.privacy?.isCurrent() != false,
              !durable || !receipt.requiresPrivacyProof || receipt.accountId == nil || receipt.privacy != nil else { return false }
        receiptLock.lock()
        defer { receiptLock.unlock() }
        return receipt.retirement == retirement && receipt.keys.allSatisfy {
            (keyRetirements[$0.key] ?? 0) == $0.value
        }
    }

    private static func retireKeys(_ keys: [String]) {
        receiptLock.lock()
        defer { receiptLock.unlock() }
        for key in keys { keyRetirements[key, default: 0] &+= 1 }
    }

    private static func retireBucket() {
        receiptLock.lock()
        defer { receiptLock.unlock() }
        retirement &+= 1
        keyRetirements.removeAll()
    }

    private static func changePending(accountId: Int, keys: Set<String>, by delta: Int) {
        // Caller holds receiptLock.
        for key in keys {
            let count = (pendingKeys[accountId]?[key] ?? 0) + delta
            if count <= 0 {
                pendingKeys[accountId]?[key] = nil
            } else {
                pendingKeys[accountId, default: [:]][key] = count
            }
        }
        if pendingKeys[accountId]?.isEmpty == true { pendingKeys[accountId] = nil }
    }

    /// Only the raw-data worker waits, never a UIKit renderer or its cache hint.
    static func awaitRenderingRegistration(for url: URL, accountId: Int?) {
        guard !Thread.isMainThread, let accountId, let parsed = imageKey(for: url) else { return }
        receiptLock.lock()
        let pending = pendingKeys[accountId]?[parsed.key] != nil
        receiptLock.unlock()
        if pending { registrationQueue.sync {} }
    }

    private static func prepareRegistryLocked(_ ticket: BearyLocalClearDurableState.LocalMutationTicket) {
        if registryTicket != ticket {
            registryTicket = ticket
            registryCache.removeAll()
            if !BearyLocalClearDurableState.hasUnresolved { unsavedRevocations.removeAll() }
        }
    }

    static func directory(accountId: Int) -> URL? {
        BearyPaths.appSupport?
            .appendingPathComponent("beary_own_media_-1", isDirectory: true)
    }

    private static func registryURL(accountId: Int) -> URL? {
        directory(accountId: accountId)?.appendingPathComponent("registry.json")
    }

    private static func fileURL(key: String, thumb: Bool, accountId: Int) -> URL? {
        directory(accountId: accountId)?
            .appendingPathComponent(BearyCrypto.sha256Hex("own-media|" + key + (thumb ? "|thumb" : "")))
    }

    /// 登记表读（须持 lock）：内存缓存优先，缺失时读盘；损坏按空表，
    /// 后续登记重写，不假报已登记。
    private static func registeredKeysLocked(accountId: Int) -> Set<String> {
        if let cached = registryCache[accountId] { return cached }
        var keys: Set<String> = []
        if let url = registryURL(accountId: accountId),
           let data = try? Data(contentsOf: url),
           let decoded = BearyStoreSchema.decodeArray(
               String.self, from: data, decoder: JSONDecoder())?.items {
            keys = Set(decoded)
        }
        keys.subtract(unsavedRevocations[accountId] ?? [])
        registryCache[accountId] = keys
        return keys
    }

    @discardableResult
    private static func saveRegistryLocked(accountId: Int, keys: Set<String>) -> Bool {
        guard let dir = directory(accountId: accountId),
              let url = registryURL(accountId: accountId),
              BearyStoreSchema.mayWrite(to: url),
              let data = BearyStoreSchema.encodeArray(keys.sorted(), encoder: JSONEncoder()) else { return false }
        do {
            try FileManager.ensureDirectory(at: dir)
            try data.writeAtomically(to: url)
            unsavedRevocations.removeValue(forKey: accountId)
            return true
        } catch { return false }
    }

    static func isRegistered(key: String, accountId: Int) -> Bool {
        guard let ticket = BearyLocalClearDurableState.captureLocalMutation() else { return false }
        lock.lock()
        defer { lock.unlock() }
        guard BearyLocalClearDurableState.acceptsLocalMutation(ticket) else { return false }
        prepareRegistryLocked(ticket)
        let contains = registeredKeysLocked(accountId: accountId).contains(key)
        return contains && BearyLocalClearDurableState.acceptsLocalMutation(ticket)
    }

    /// Geometry/quality hint, not authorization to read bytes. Unknown selects
    /// the one-pass background path, so a queued durable registration cannot
    /// block the UI or trigger a falsely missing/480px-only presentation.
    static func imagePresenceHint(forImageURL url: URL, accountId: Int?) -> Bool? {
        guard let accountId, let parsed = imageKey(for: url),
              let ticket = BearyLocalClearDurableState.captureLocalMutation() else { return false }
        guard lock.try() else { return nil }
        defer { lock.unlock() }
        guard registryTicket == ticket, let keys = registryCache[accountId] else { return nil }
        if !keys.contains(parsed.key) {
            receiptLock.lock()
            let pending = pendingKeys[accountId]?[parsed.key] != nil
            receiptLock.unlock()
            return pending ? nil : false
        }
        guard let file = fileURL(key: parsed.key, thumb: parsed.thumb, accountId: accountId) else { return false }
        return FileManager.default.fileExists(atPath: file.path)
    }

    /// 登记本人篇目媒体（图／封面／视频 key）：非本人篇不登记；已转
    /// 暗格的篇反向逐出（暗格内容不进明文持久库，查看走原缓存口径）。
    /// 登记时把图片磁盘缓存里已有的本人历史图字节迁入持久库（原图＋
    /// 缩略图两变体，迁后读命中不再看缓存 TTL）；缓存里没有的等网络
    /// 取回时由加载器落入本库。调用方在渲染本人篇时调，重复登记幂等。
    static func register(entry: Entry, accountId: Int?) {
        guard let accountId else { return }
        let keys = mediaKeys(entry: entry)
        guard !keys.isEmpty else { return }
        if entry.isArchived {
            evict(keys: Array(keys), accountId: accountId)
            return
        }
        // Explicit synchronous restore keeps its existing authorization;
        // only deferred rendering requires a captured publication proof.
        guard let receipt = captureReceipt(accountId: accountId, keys: keys,
                                           requiresPrivacyProof: false) else { return }
        performRegistration(entry: entry, keys: keys, receipt: receipt)
    }

    /// The old immediate revoke remains immediate. Ordinary rendering queues
    /// only its original admitted media keys; callback is on the worker.
    static func registerForRendering(entry: Entry, accountId: Int?,
                                     ready: ((RenderReceipt?) -> Void)? = nil) {
        let keys = mediaKeys(entry: entry)
        guard !keys.isEmpty || ready != nil else { return }
        if entry.isArchived, let accountId { evict(keys: Array(keys), accountId: accountId) }
        guard let receipt = captureReceipt(accountId: accountId, keys: keys) else {
            if let ready { registrationQueue.async { ready(nil) } }
            return
        }
        // Publish pending + enqueue under one short lock; the raw barrier
        // cannot observe a pending key whose worker was not enqueued yet.
        receiptLock.lock()
        if let accountId { changePending(accountId: accountId, keys: keys, by: 1) }
        registrationQueue.async {
            if !entry.isArchived { performRegistration(entry: entry, keys: keys, receipt: receipt) }
            receiptLock.lock()
            if let accountId { changePending(accountId: accountId, keys: keys, by: -1) }
            receiptLock.unlock()
            ready?(receiptCurrent(receipt) ? receipt : nil)
        }
        receiptLock.unlock()
    }

    private static func performRegistration(entry: Entry, keys: Set<String>, receipt: RenderReceipt) {
        guard let accountId = receipt.accountId, !keys.isEmpty,
              receiptCurrent(receipt, durable: true) else { return }
        let durable = BearyLocalClearDurableState.withLocalMutation(receipt.clear) { () -> Bool in
            lock.lock()
            defer { lock.unlock() }
            guard receiptCurrent(receipt, durable: true) else { return false }
            prepareRegistryLocked(receipt.clear)
            var registered = registeredKeysLocked(accountId: accountId)
            let before = registered.count
            registered.formUnion(keys)
            // Same file/format and atomic durability boundary. Publish nothing
            // new on a failed write or a stale source.
            if registered.count != before || unsavedRevocations[accountId] != nil {
                guard saveRegistryLocked(accountId: accountId, keys: registered) else { return false }
            }
            registryCache[accountId] = registered
            return true
        }
        guard durable == true else { return }
        migrateCachedImages(keys: (entry.images ?? []) + (entry.videoPosterKey.map { [$0] } ?? []),
                            accountId: accountId, receipt: receipt)
    }

    /// 存量迁移：图片磁盘缓存（Caches/BearyImageCache/<账号>）里已有
    /// 的本人图复制进持久库；目标已有不覆盖，源文件保留（逐出口径
    /// 两处一起删）。后台执行，不挡渲染。
    private static func migrateCachedImages(keys: [String], accountId: Int, receipt: RenderReceipt) {
        let keys = keys.filter { !$0.isEmpty }
        guard !keys.isEmpty else { return }
        DispatchQueue.global(qos: .utility).async {
            guard let caches = BearyPaths.caches else { return }
            let cacheDir = caches.appendingPathComponent("BearyImageCache").appendingPathComponent("\(accountId)")
            for key in keys {
                for thumb in [false, true] {
                    guard let url = BearyImageURLs.imageURL(key: key, thumb: thumb),
                          let dest = fileURL(key: key, thumb: thumb, accountId: accountId),
                          !FileManager.default.fileExists(atPath: dest.path) else { continue }
                    let source = cacheDir.appendingPathComponent(BearyCrypto.sha256Hex(url.absoluteString))
                    guard receiptCurrent(receipt, durable: true),
                          let data = try? Data(contentsOf: source), !data.isEmpty else { continue }
                    // Large bytes stage outside the registry lock; the
                    // original admitted clear ticket covers staging+install.
                    _ = BearyLocalClearDurableState.withLocalMutation(receipt.clear) {
                        let staging = dest.appendingPathExtension("tmp-\(UUID().uuidString)")
                        defer { try? FileManager.default.removeItem(at: staging) }
                        guard receiptCurrent(receipt, durable: true),
                              (try? data.writeAtomically(to: staging)) != nil else { return }
                        lock.lock()
                        defer { lock.unlock() }
                        guard receiptCurrent(receipt, durable: true),
                              registryCache[accountId]?.contains(key) == true,
                              !FileManager.default.fileExists(atPath: dest.path) else { return }
                        try? FileManager.replaceItemOrMove(at: staging, to: dest)
                    }
                }
            }
        }
    }

    /// 图片 URL 里的媒体 key 与变体：只认站内 /beary/api/images/<key>，
    /// key 含斜杠时整段保留；_t 后缀为缩略图变体。
    static func imageKey(for url: URL) -> (key: String, thumb: Bool)? {
        let parts = url.pathComponents
        guard parts.count >= 5, parts[1] == "beary", parts[2] == "api", parts[3] == "images" else { return nil }
        var key = parts[4...].joined(separator: "/").removingPercentEncoding ?? parts[4...].joined(separator: "/")
        var thumb = false
        if key.hasSuffix("_t") {
            thumb = true
            key = String(key.dropLast(2))
        }
        return key.isEmpty ? nil : (key, thumb)
    }

    /// 持久库读：已登记本人图才命中，无 TTL；未登记／无文件回 nil，
    /// 调用方继续走磁盘缓存／网络原口径。
    static func data(forImageURL url: URL, accountId: Int?) -> Data? {
        guard let accountId = accountId, let parsed = imageKey(for: url),
              isRegistered(key: parsed.key, accountId: accountId),
              let file = fileURL(key: parsed.key, thumb: parsed.thumb, accountId: accountId),
              let data = try? Data(contentsOf: file), !data.isEmpty else { return nil }
        return data
    }

    /// Presentation cache fast path may return nil while a durable writer
    /// is busy. The ordinary asynchronous loader still performs the checked
    /// read; share/export and other exact reads retain their old API.
    static func dataForPresentation(forImageURL url: URL, accountId: Int?) -> Data? {
        guard let accountId, let parsed = imageKey(for: url),
              let receipt = captureReceipt(accountId: accountId, keys: [parsed.key]),
              lock.try() else { return nil }
        let registered = registryTicket == receipt.clear
            && registryCache[accountId]?.contains(parsed.key) == true
            && receiptCurrent(receipt)
        lock.unlock()
        guard registered, receiptCurrent(receipt),
              let file = fileURL(key: parsed.key, thumb: parsed.thumb, accountId: accountId),
              let data = try? Data(contentsOf: file), !data.isEmpty,
              receiptCurrent(receipt) else { return nil }
        return data
    }

    static func hasImage(forImageURL url: URL, accountId: Int?) -> Bool {
        guard let accountId = accountId, let parsed = imageKey(for: url),
              isRegistered(key: parsed.key, accountId: accountId),
              let file = fileURL(key: parsed.key, thumb: parsed.thumb, accountId: accountId) else { return false }
        return FileManager.default.fileExists(atPath: file.path)
    }

    /// Capture on creation of the original raw request, not in its network
    /// completion. The same receipt governs any delayed own-media cache write.
    static func imageWriteReceipt(forImageURL url: URL, accountId: Int?) -> RenderReceipt? {
        guard accountId != nil, let parsed = imageKey(for: url) else { return nil }
        return captureReceipt(accountId: accountId, keys: [parsed.key])
    }

    /// 网络取回的本人图落入持久库：未登记（他人图）不落，口径不变。
    static func store(data: Data, forImageURL url: URL, accountId: Int?, receipt: RenderReceipt?) {
        guard let accountId, let parsed = imageKey(for: url),
              let receipt, receipt.accountId == accountId, receipt.keys[parsed.key] != nil,
              receiptCurrent(receipt, durable: true), isRegistered(key: parsed.key, accountId: accountId),
              let file = fileURL(key: parsed.key, thumb: parsed.thumb, accountId: accountId) else { return }
        // No new durable admission on a late callback. Stage the complete
        // bytes under the original clear receipt; final rename shares the
        // same registry lock as eviction and purge.
        _ = BearyLocalClearDurableState.withLocalMutation(receipt.clear) {
            let staging = file.appendingPathExtension("tmp-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: staging) }
            guard receiptCurrent(receipt, durable: true),
                  (try? data.writeAtomically(to: staging)) != nil else { return }
            lock.lock()
            defer { lock.unlock() }
            guard receiptCurrent(receipt, durable: true), registryTicket == receipt.clear,
                  registryCache[accountId]?.contains(parsed.key) == true else { return }
            try? FileManager.replaceItemOrMove(at: staging, to: file)
        }
    }

    /// 本人视频的持久文件（按 videoKey 定址）：已登记且文件在才回，
    /// 播放走本地文件、签名链接过期与否无关。
    static func videoFileURL(videoKey: String, accountId: Int?) -> URL? {
        guard let accountId = accountId, isRegistered(key: videoKey, accountId: accountId),
              let file = fileURL(key: videoKey, thumb: false, accountId: accountId),
              let size = FileManager.default.fileSize(at: file),
              size > 0 else { return nil }
        return file
    }

    /// 本人视频按 videoKey 落盘：签名链接只作本次下载地址、不落盘；
    /// 已落盘／在途不重复下；失败不留半截文件，下次渲染再试（签名
    /// 已过期时由播放失败路径重拉条目换新签名，见视频视图）。
    static func persistVideoFromRendering(videoKey: String, remoteURL: URL,
                                          accountId: Int?, receipt: RenderReceipt) {
        registrationQueue.async {
            persistVideo(videoKey: videoKey, remoteURL: remoteURL, accountId: accountId, receipt: receipt)
        }
    }

    private static func persistVideo(videoKey: String, remoteURL: URL, accountId: Int?, receipt: RenderReceipt) {
        // 中央门（16 主要3）：调用方漏检也下载不了站外地址。
        guard receipt.accountId == accountId, receipt.keys[videoKey] != nil, receiptCurrent(receipt, durable: true),
              BearyImageURLs.allowedMediaURL(remoteURL.absoluteString) != nil,
              let accountId = accountId, isRegistered(key: videoKey, accountId: accountId),
              videoFileURL(videoKey: videoKey, accountId: accountId) == nil,
              let dest = fileURL(key: videoKey, thumb: false, accountId: accountId) else { return }
        let flightKey = "\(accountId)|\(videoKey)"
        lock.lock()
        guard !videoDownloadsInFlight.contains(flightKey) else {
            lock.unlock()
            return
        }
        videoDownloadsInFlight.insert(flightKey)
        lock.unlock()
        // 私密视频与图片同口径：无 URLCache 会话＋重定向守门，
        // 不走共享会话（共享缓存按 URL 裸键，换号后仍可能命中）。
        let session = BearyPrivateImageSession.makeSession(maxConnectionsPerHost: 6)
        session.downloadTask(with: remoteURL) { tempURL, response, _ in
            session.finishTasksAndInvalidate()
            lock.lock()
            videoDownloadsInFlight.remove(flightKey)
            lock.unlock()
            guard let tempURL = tempURL,
                  let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  receiptCurrent(receipt, durable: true) else { return }
            _ = BearyLocalClearDurableState.withLocalMutation(receipt.clear) {
                let staging = dest.appendingPathExtension("tmp-\(UUID().uuidString)")
                defer { try? FileManager.default.removeItem(at: staging) }
                guard receiptCurrent(receipt, durable: true),
                      (try? FileManager.default.moveItem(at: tempURL, to: staging)) != nil else { return }
                lock.lock()
                defer { lock.unlock() }
                guard receiptCurrent(receipt, durable: true),
                      registryCache[accountId]?.contains(videoKey) == true else { return }
                try? FileManager.replaceItemOrMove(at: staging, to: dest)
            }
        }.resume()
    }

    /// 逐出指定媒体（转暗格／删除）：登记与文件（原图／缩略图／视频
    /// 同一定址）一起删；之后再渲染该篇会重新登记并按需取回。
    static func evict(keys: [String], accountId: Int) {
        let keys = keys.filter { !$0.isEmpty }
        guard !keys.isEmpty else { return }
        let ticket = BearyLocalClearDurableState.captureLocalMutation()
        lock.lock()
        defer { lock.unlock() }
        retireKeys(keys)
        // A retired old scope cannot install after this same-lock revoke.
        if let ticket {
            _ = BearyLocalClearDurableState.withLocalMutation(ticket) {
                prepareRegistryLocked(ticket)
                var registered = registeredKeysLocked(accountId: accountId)
                registered.subtract(keys)
                registryCache[accountId] = registered
                if !saveRegistryLocked(accountId: accountId, keys: registered) {
                    unsavedRevocations[accountId, default: []].formUnion(keys)
                }
            }
        }
        for key in keys {
            for thumb in [false, true] {
                if let file = fileURL(key: key, thumb: thumb, accountId: accountId) {
                    try? FileManager.default.removeItem(at: file)
                }
            }
        }
    }

    /// 整桶逐出（切号旧号／注销）：目录与登记缓存一起清。
    static func purge(accountId: Int) {
        lock.lock()
        defer { lock.unlock() }
        retireBucket()
        registryCache.removeAll()
        if let dir = directory(accountId: accountId) {
            do {
                try FileManager.default.removeItem(at: dir)
                unsavedRevocations.removeAll()
            } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
                unsavedRevocations.removeAll()
            } catch {
                // Preserve negative state if the original purge did not
                // remove the physical registry. No wider sweep is attempted.
            }
        }
    }
}

final class BearyImageLoader {
    static let shared = BearyImageLoader()

    /// 审计 22/23 项：内存条目（不只存图）。expiresAt 与 diskCacheMaxAge
    /// 同口径（24 小时，数值本身不动）：内存命中也要先验过期，过期即
    /// 视为未命中、不再像过去那样无时间戳直接返回。generation 为存入时
    /// 该账号桶的缓存代次：purge/evict 推进代次后，旧代次条目即使未被
    /// removeAllObjects 清掉（如写盘竞态中后落盘），命中时也被判失效。
    private final class MemoryImage {
        let image: UIImage
        let expiresAt: Date
        let generation: UInt64
        init(image: UIImage, expiresAt: Date, generation: UInt64) {
            self.image = image
            self.expiresAt = expiresAt
            self.generation = generation
        }
    }

    private let cache = NSCache<NSString, MemoryImage>()
    private let session: URLSession

    /// 审计 22/23 项：按账号桶的缓存代次。purgeAccount 与
    /// evictEntryImages（权限变化）推进对应桶代次；在途写入在落盘
    /// （内存 + 磁盘）前再次校验代次，代次已变即弃写不落盘。磁盘落盘的
    /// 校验与写入在 diskWriteLock 同一临界区内完成（见 writeDisk），
    /// purge 的代次推进与目录删除在同一锁内，两者互斥、窗口闭合。
    /// 换账号不推进代次（旧桶磁盘保留、重登原账号可复用，见 setAccount 注释）。
    private let generationLock = NSLock()
    private var generations: [String: UInt64] = [:]

    private func bucketName(_ bucket: Int?) -> String {
        "local" // 单桶：缓存不认账号
    }

    private func generation(for bucket: Int?) -> UInt64 {
        generationLock.lock()
        defer { generationLock.unlock() }
        return generations[bucketName(bucket)] ?? 0
    }

    private func bumpGeneration(for bucket: Int?) {
        generationLock.lock()
        generations[bucketName(bucket), default: 0] += 1
        generationLock.unlock()
    }

    /// 审计 r1-images 第 2 项：逐出戳（URL 前缀 → 逐出后桶代次）。
    /// evict 按 URL 前缀记、purge 按桶前缀记；交付时核对，戳代次晚于
    /// 加载发起时代次即判定本加载发起后该 URL 被逐出。桶级代次本身
    /// 不作交付门控（见 finishDelivery）。条目为尽力而为的防御层：
    /// 网络支已有实时订阅快照兜底；满 512 条清库重记（逐出为低频
    /// 动作，在途加载存活极短，旧戳本就无意义）。
    private let evictionStampLock = NSLock()
    private var evictionStamps: [String: UInt64] = [:]

    private func recordEvictionStamps(prefixes: [String], bucket: Int?) {
        guard !prefixes.isEmpty else { return }
        let stampGeneration = generation(for: bucket)
        evictionStampLock.lock()
        if evictionStamps.count >= 512 { evictionStamps.removeAll() }
        for prefix in prefixes { evictionStamps[prefix] = stampGeneration }
        evictionStampLock.unlock()
    }

    private func isSuppressedByEviction(key: NSString, capturedGeneration: UInt64) -> Bool {
        let keyString = key as String
        evictionStampLock.lock()
        defer { evictionStampLock.unlock() }
        for (prefix, stampGeneration) in evictionStamps {
            if stampGeneration > capturedGeneration && keyString.hasPrefix(prefix) { return true }
        }
        return false
    }

    /// 内存命中（带条目）：过期或代次已变均视为未命中（并摘除该条目），不再
    /// 直接返回。调用方随后走磁盘/网络，磁盘支同样有 24 小时 TTL。
    /// 返回整条目（A5）：内存快路交付前须复核条目自带的到期时间，
    /// 只返回图拿不到它。
    private func cachedMemoryEntry(forKey key: NSString, bucket: Int?) -> MemoryImage? {
        guard let entry = cache.object(forKey: key) else { return nil }
        guard Date() < entry.expiresAt, entry.generation == generation(for: bucket) else {
            cache.removeObject(forKey: key)
            return nil
        }
        return entry
    }

    /// 内存写盘：代次已变即弃写（调用方在写前也已校验，本处为
    /// 最后一道屏障）。cost 口径与原 setObject 调用处一致（按像素计）。
    /// expiresAt 由调用方按来源传入（A5）：磁盘支沿用磁盘文件剩余 TTL，
    /// 不再无条件从“现在”重起 24 小时；网络支是刚写盘的新文件，传
    /// 现在 + 24 小时，与磁盘口径一致。
    private func storeMemory(_ img: UIImage, forKey key: NSString, bucket: Int?, generation: UInt64, expiresAt: Date) {
        guard generation == self.generation(for: bucket) else { return }
        let scale = img.scale
        let cost = max(Int(img.size.width * scale) * Int(img.size.height * scale), 1)
        let entry = MemoryImage(image: img, expiresAt: expiresAt, generation: generation)
        cache.setObject(entry, forKey: key, cost: cost)
    }

    /// 账号隔离 4 号：当前账号（容器 onUserChanged 写入）。缓存键与磁盘
    /// 目录均含该维度，未登录为 nil 时走 local 桶，与任何账号桶互不命中。
    /// 第七轮 #6：NSLock 保护——loadDetailed 入口、后台预热与 setAccount
    /// 跨线程读写同一份账号 id，旧普通 var 在切号瞬间会读到新旧混杂值。
    private let accountLock = NSLock()
    private var _currentAccountId: Int?
    /// 本地化批4支17：退出到未登录时待逐出的旧号本人媒体持久库。
    /// 记录落 UserDefaults，退出后杀进程再登不同账号也能逐出；
    /// 重登原账号则清记录、整桶复用。服务端用户 id 恒为正数，
    /// 未登录哨兵 -1 与 nil 同按未登录处理（见 setAccount）。
    private static let pendingOwnMediaPurgeKey = "beary.ownMedia.pendingPurgeAccountId"
    var currentAccountId: Int? {
        get {
            accountLock.lock()
            defer { accountLock.unlock() }
            return _currentAccountId
        }
        set {
            accountLock.lock()
            defer { accountLock.unlock() }
            _currentAccountId = newValue
        }
    }

    /// 账号隔离 4 号：换账号桶。内存键与磁盘目录均含账号维度，
    /// 键一变旧账号条目即不可达（见 memoryKey），此处不再全清内存：
    /// 重登原账号时内存仍热、头像即画，不再每次换号都从头加载；
    /// 内存占用仍受 NSCache cost/count 上限约束。旧账号磁盘目录保留
    ///（重登可复用），退出时的磁盘删除走 purgeAccount(_:)
    ///（SessionManager 退出/401 路径，那里仍全清内存）。
    func setAccount(_ id: Int?) {
        // 第七轮 #6：读-改-写在同一把锁内完成。
        accountLock.lock()
        let previous = _currentAccountId
        let changed = previous != id
        if changed { _currentAccountId = id }
        accountLock.unlock()
        guard changed else { return }
        // 单桶（2026-12-15）：切号不逐出本人媒体，媒体随日记走。
        // 缓存优先：不清内存——旧桶条目切号后即不可达（键含桶），
        // 隔离仍由键保证；清掉只会让切回重走磁盘／网络。
    }

    /// 账号隔离 4 号：退出/会话失效时清掉该账号的全部缓存——内存全清
    ///（NSCache 不可按 key 枚举，故全清；重建成本低）+ 该账号磁盘目录删除。
    /// 审计 22 项：取消该桶旧订阅、清内存，再在锁内推进代次并删目录。
    /// 取消订阅使仍在途的网络任务在完成回调守卫处即被丢弃（不再分发、
    /// 不再落盘）。
    /// 第十轮 08：代次推进与目录删除须与写盘的“代次校验＋落盘”在同一把
    /// 锁（diskWriteLock）下原子完成——只在写盘点之前校验代次是不够的，
    /// 旧写入通过校验后、purge 删目录后才写盘，就会重建刚删除的目录；
    /// 此前注释所谓“代次屏障使旧写入被弃写”承诺大于代码保证。现写盘侧
    /// 在同一锁内先验代次再落盘，本方法在同一锁内先推进代次再删目录，
    /// 两者任一先行，最终状态都是目录已删、旧写入未落盘。
    func purgeAccount(_ id: Int) {
        // 审计 r1-images 第 2 项：整桶逐出戳，交付时核对（见 finishDelivery）。
        recordEvictionStamps(prefixes: ["\(bucketName(id))|"], bucket: id)
        cancelInFlight(forBucket: id)
        cache.removeAllObjects()
        let dir = BearyPaths.caches?
            .appendingPathComponent("BearyImageCache").appendingPathComponent(BearyDiskCacheBudget.bucket)
        // 代次推进与目录删除在 diskWriteLock 内原子完成（见本方法注释）；
        // 写盘侧的校验＋落盘在同一锁内，两者互斥，旧写入不再重建目录。
        diskWriteLock.lock()
        bumpGeneration(for: id)
        if let dir = dir {
            try? FileManager.default.removeItem(at: dir)
        }
        diskCacheTracker.reset()
        // 本地化批4支17：本人媒体持久库同桶整清（注销路径）。
        BearyOwnMediaStore.purge(accountId: id)
        diskWriteLock.unlock()
        // 待逐出记录若指本号一并清掉，不留已删账号的残留记录。
        if (UserDefaults.standard.object(forKey: Self.pendingOwnMediaPurgeKey) as? Int) == id {
            UserDefaults.standard.removeObject(forKey: Self.pendingOwnMediaPurgeKey)
        }
    }

    /// B3-3 显式并发上限：图片下载每 host 最多 6 并发（URLSession 层排队，
    /// 不改调用方取消语义：bearySetImage 的 old.cancel 与各页 generation/URL
    /// 校验均不动）。注入自定义 session 的调用点不受此限，当前仓内无注入调用点。
    private static let maxConcurrentDownloads = 6
    /// B1 后台解码队列：磁盘读 + ImageIO 解码只走这里，不占主线程。
    private static let diskAndDecodeQueue = DispatchQueue(label: "com.beary.image-disk-decode", qos: .userInitiated, attributes: .concurrent)
    /// S4：网络解码并发上限——解码进 diskAndDecodeQueue，信号量限 2 路并发，
    /// 大图并发解码不冲内存；串行回调队列只做必要检查、不等解码。
    private static let networkDecodeSemaphore = DispatchSemaphore(value: 2)

    init(session: URLSession = .shared) {
        if session === URLSession.shared {
            // 私密图片会话走共享工厂（见 BearyPrivateImageSession）：与实况
            // 加载器同口径；并发上限仍是 B3-3 的 6（见 maxConcurrentDownloads）。
            self.session = BearyPrivateImageSession.makeSession(maxConnectionsPerHost: Self.maxConcurrentDownloads)
        } else {
            self.session = session
        }
        // G23：缓存按像素计 cost 并设上限，避免无界增长。
        // 20_000_000 像素 ≈ 最坏 80MB（RGBA 4 字节/像素）；站内图以缩略图
        // 与头像为主，日常占用远低于此。
        // 审计-性能：再补 countLimit 作条数后备上限（cost 已是主约束）。
        cache.totalCostLimit = 20_000_000
        cache.countLimit = 1000
    }

    // S10 磁盘缓存：目录 = 系统 caches 目录下的 BearyImageCache/<账号> 子目录
    //（账号隔离 4 号：未登录为 local 桶；同 URL 在不同账号桶下键不同，
    // 绝不跨账号命中；旧版无子目录的缓存文件自然失效、不再被读到）。
    // 键 = URL 字符串的 SHA256 十六进制（CryptoKit，系统框架）；存的是网络
    // 返回的原始字节，与下采样参数无关，同一 URL 的完整图与下采样图共用
    // 一份磁盘数据、解码时再按需下采样。审计 B 批：每账号磁盘上限 200MB，
    // 与实况桶（BearyLiveCache）共用单账号总盘点（BearyDiskCacheBudget），
    // 写时合计超了删最旧文件直至回落（按两个 local 目录合计）。
    // 顺序：内存 NSCache → 磁盘 → 网络；网络成功后同时写内存与磁盘。
    // 内存 NSCache 的上限与行为保持原样（G23 的 totalCostLimit 不动）。
    /// S2：bucket 由调用方在请求发起时固定后传入，不在异步执行时再读
    /// currentAccountId——切号夹在请求与回包之间时不再写进新号桶。
    private func diskFileURL(for url: URL, bucket: Int?) -> URL? {
        guard let caches = BearyPaths.caches else { return nil }
        let bucket = BearyDiskCacheBudget.bucket
        let key = BearyCrypto.sha256Hex(url.absoluteString)
        return caches.appendingPathComponent("BearyImageCache").appendingPathComponent(bucket).appendingPathComponent(key)
    }

    /// 秒开-网络层：磁盘缓存 TTL 24 小时，与服务端公开图
    /// Cache-Control public, max-age=86400（2026-10-29 Li 定）同口径。
    /// 关键在“转私密后旧缓存不漏”：磁盘命中本来完全绕过网络，若无
    /// TTL，转私密的日记图会在本机磁盘里无限期可读；24 小时后强制
    /// 视为未命中、重新走网络，服务端此时按最新可见性 404，旧图即停。
    /// 私密图服务端给的是 private 1 年，但本加载器无法从 URL 区分
    /// 公开/私密（key 不含可见性），故统一 24 小时、向 fail-closed
    /// 取严；代价只是私密图 24 小时后多一次下载。预热记录的 TTL 复用
    /// 此值（BearyImagePrefetcher.warmedTTL），单源见 BearyDiskCacheBudget.maxAge。
    static let diskCacheMaxAge: TimeInterval = BearyDiskCacheBudget.maxAge

    /// 磁盘命中同时带回该文件的到期时间（写入时间 + 24 小时，A5）：
    /// 内存转存沿用它，不再从“现在”重起 24 小时——已缓存 23 小时的图
    /// 转入内存后只剩约 1 小时。mtime 读不到时沿旧口径只返回数据，
    /// 到期时间按现在 + 24 小时计。
    private func diskData(for url: URL, bucket: Int?) -> (data: Data, expiresAt: Date)? {
        guard let file = diskFileURL(for: url, bucket: bucket) else { return nil }
        // 审计 r1-images 第 4 项：逐出删除在途时视之为未命中（见 deletedDiskFiles）。
        diskCacheLock.lock()
        let pendingDelete = deletedDiskFiles.contains(file.path)
        diskCacheLock.unlock()
        guard !pendingDelete else { return nil }
        // TTL：以文件修改时间（即写入时间）为准；过期先删文件再判未命中，
        // 避免过期文件占着 200MB 桶；删文件失败也不影响未命中判定。
        if let values = try? file.resourceValues(forKeys: [.contentModificationDateKey]),
           let mtime = values.contentModificationDate {
            guard Date().timeIntervalSince(mtime) <= Self.diskCacheMaxAge else {
                try? FileManager.default.removeItem(at: file)
                return nil
            }
            guard let data = try? Data(contentsOf: file) else { return nil }
            return (data, mtime.addingTimeInterval(Self.diskCacheMaxAge))
        }
        guard let data = try? Data(contentsOf: file) else { return nil }
        return (data, Date().addingTimeInterval(Self.diskCacheMaxAge))
    }

    /// 秒开-网络层：作者把日记转私密成功后，立即逐出该篇图片的本机缓存。
    /// 磁盘按 URL 精确删（原图 + _t 缩略图两个变体）；内存 NSCache 无法
    /// 按前缀枚举（下采样宽度后缀使同一 URL 有多个内存键），故转私密时
    /// 全清内存——转私密是低频用户动作，内存图可从磁盘快速重建，不走网络。
    /// 审计 r1-images 第 4 项：磁盘删除改后台队列（deleteDiskFilesAsync），
    /// 删除窗口内 diskData 凭待删集合视之为未命中，调用方在转私密成功
    /// 回调里调本方法后，后续加载即走网络、服务端按新可见性判定，
    /// 不会再命中旧图。
    /// 审计 r1-images 第 3 项核实：桶代次＋内存全清维持现状——NSCache
    /// 不可按前缀枚举，逐 URL 代次需另起并行失效系统并改动全部缓存
    /// 读写点，回归风险大于收益；逐出低频、内存可从磁盘重建，故不为
    /// 缩小而改。
    /// 注意：本方法只清本机当前账号桶；他人设备上的旧缓存仍受服务端
    /// 公开图 1 天 max-age + 本方法同款 24 小时 TTL 约束，不会无限期可读。
    func evictEntryImages(keys: [String], videoKey: String? = nil, posterKey: String? = nil) {
        // 本地化批4支17：纯视频篇 images 为空，videoKey/posterKey 也须
        // 逐出持久库，三者全空才早退（只看 keys 会漏逐出视频与封面）。
        let imageKeys = keys.filter { !$0.isEmpty }
        let video = videoKey.flatMap { $0.isEmpty ? nil : $0 }
        let poster = posterKey.flatMap { $0.isEmpty ? nil : $0 }
        guard !imageKeys.isEmpty || video != nil || poster != nil else { return }
        let bucket = currentAccountId
        // 审计 22/23 项：转私密是权限变化——先推进该桶代次、取消该篇
        // 图片的旧订阅，再清内存、删磁盘文件。代次屏障使转私密前已在途、
        // 转私密后才到写盘点的旧写入被弃写，不再把刚逐出的私密图重新落盘。
        bumpGeneration(for: bucket)
        var urls: [URL] = []
        // 封面同为图片 key，一并逐出图片缓存两变体，纯视频篇封面
        // 不留在 24 小时缓存里；已在 keys 里的不重复。
        var urlKeys = imageKeys
        if let poster = poster, !urlKeys.contains(poster) { urlKeys.append(poster) }
        for key in urlKeys {
            for thumb in [false, true] {
                guard let url = BearyImageURLs.imageURL(key: key, thumb: thumb) else { continue }
                urls.append(url)
            }
        }
        // 审计 r1-images 第 2 项：记逐出戳，交付时核对（见 finishDelivery）。
        recordEvictionStamps(prefixes: urls.map { "\(bucketName(bucket))|\($0.absoluteString)" }, bucket: bucket)
        cancelInFlight(forURLs: urls, bucket: bucket)
        cache.removeAllObjects()
        deleteDiskFilesAsync(urls.compactMap { diskFileURL(for: $0, bucket: bucket) })
        // 本地化批4支17：转暗格／删除／转私密逐出本人媒体持久库
        //（图＋封面＋视频），持久字节不留明文副本。
        if let bucket = bucket {
            var ownKeys = imageKeys
            if let video = video { ownKeys.append(video) }
            if let poster = poster { ownKeys.append(poster) }
            BearyOwnMediaStore.evict(keys: ownKeys, accountId: bucket)
        }
    }

    /// 静态性能修复：按精确 URL 逐出本机图片缓存（头像替换用）。
    /// 与 evictEntryImages 同款代次屏障＋取消在途＋内存全清＋磁盘删文件；
    /// 区别只在输入是 URL 本身而非日记图片 key，故不展开 _t 缩略变体
    /// （头像 URL 无 _t 变体；磁盘文件按完整 URL 的 SHA256 定键，精确删即够；
    /// 内存键含下采样宽度后缀、不可枚举，故仍全清——与 evictEntryImages 同副作用）。
    /// 审计 r1-images 第 3/4 项：同 evictEntryImages——内存全清维持现状
    /// （见该方法注释），磁盘删除改后台队列（deleteDiskFilesAsync）。
    func evictURLs(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let bucket = currentAccountId
        bumpGeneration(for: bucket)
        // 审计 r1-images 第 2 项：记逐出戳，交付时核对（见 finishDelivery）。
        recordEvictionStamps(prefixes: urls.map { "\(bucketName(bucket))|\($0.absoluteString)" }, bucket: bucket)
        cancelInFlight(forURLs: urls, bucket: bucket)
        cache.removeAllObjects()
        deleteDiskFilesAsync(urls.compactMap { diskFileURL(for: $0, bucket: bucket) })
    }

    /// The documented disposable single-bucket image cache is distinct
    /// from the persistent own-media store and old numbered migration
    /// sources. Clearing it also removes nonreversible old URL aliases.
    func clearExplicitProfileImageCache() -> Int {
        guard BearyLocalClearDurableState.explicitClearDrained,
              let caches = BearyPaths.caches else { return 1 }
        let bucket = currentAccountId
        let dir = caches.appendingPathComponent(BearyDiskCacheBudget.imageDirName)
            .appendingPathComponent(BearyDiskCacheBudget.bucket, isDirectory: true)
        diskWriteLock.lock()
        bumpGeneration(for: bucket)
        var failures = 0
        if BearyEditorPreparedFile.safeRestorePath(dir),
           let stamp = BearyEditorPreparedFile.stamp(dir) {
            if stamp != .absent {
                if case .present(_, _, let mode, _, _, _, _, _) = stamp,
                   mode & UInt16(S_IFMT) == UInt16(S_IFDIR) {
                    do {
                        try FileManager.default.removeItem(at: dir)
                        if BearyEditorPreparedFile.stamp(dir) != .absent { failures += 1 }
                    } catch { failures += 1 }
                } else { failures += 1 }
            }
        } else { failures += 1 }
        diskCacheTracker.reset()
        diskWriteLock.unlock()
        recordEvictionStamps(prefixes: ["\(bucketName(bucket))|"], bucket: bucket)
        cancelInFlight(forBucket: bucket)
        cache.removeAllObjects()
        return failures
    }

    private let diskCacheLock = NSLock()
    private let diskCacheTracker = BearyDiskCacheBudget.tracker

    /// 审计 r1-images 第 4 项：待删磁盘文件路径集（由 diskCacheLock 守卫）。
    /// 逐出删除已改后台队列，删除完成前本集仍记该文件，diskData 视之为
    /// 未命中——否则逐出后立即重拉会在删除窗口内又把刚逐出的私密图读
    /// 出来；删除完成后条目清除，后续合法重写可正常命中。
    private var deletedDiskFiles: Set<String> = []

    /// 审计 r1-images 第 4 项：逐出文件删除走后台队列（diskAndDecodeQueue，
    /// 本就只做磁盘 I/O、不占主线程）。调用方在主线程调逐出时不再被
    /// 同步 unlink 挡住；删除窗口由 deletedDiskFiles 守住，不漏旧图。
    private func deleteDiskFilesAsync(_ files: [URL]) {
        guard !files.isEmpty else { return }
        let paths = files.map { $0.path }
        diskCacheLock.lock()
        for path in paths { deletedDiskFiles.insert(path) }
        diskCacheLock.unlock()
        Self.diskAndDecodeQueue.async { [weak self] in
            for file in files { try? FileManager.default.removeItem(at: file) }
            guard let self = self else { return }
            self.diskCacheLock.lock()
            for path in paths { self.deletedDiskFiles.remove(path) }
            self.diskCacheLock.unlock()
        }
    }

    private let diskWriteLock = BearyDiskCacheBudget.tracker.imageWriteLock

    private func writeDisk(data: Data, for url: URL, bucket: Int?, generation: UInt64) {
        guard let file = diskFileURL(for: url, bucket: bucket) else { return }
        // Keep generation check, replacement and accounting atomic with purge.
        let needsScan = diskWriteLock.withLock {
            guard generation == self.generation(for: bucket) else { return false }
            do {
                try FileManager.ensureDirectory(at: file.deletingLastPathComponent())
                let original = FileManager.default.fileSize(at: file) ?? 0
                try data.writeAtomically(to: file)
                return diskCacheTracker.noteWritten(writtenDelta: Int64(data.count) - original)
            } catch {
                return false
            }
        }
        if needsScan {
            diskCacheTracker.sweepIfNeeded { generation == self.generation(for: bucket) }
        }
    }

    /// 内存键：账号隔离 4 号——键首含账号维度（未登录为 local），同 URL
    /// 在不同账号下绝不互通；下采样时后缀下采样宽度，避免下采样图占用
    /// 完整图的内存键、后续完整请求误取缩略图。
    /// 第七轮 #6：bucket 由调用方传入——入口单次快照后整条链路用同一
    /// 个值，不再在键生成处重读当前账号（切号瞬间会读到新旧混杂值）。
    private func memoryKey(for url: URL, downsampleToWidth: CGFloat?, bucket: Int?) -> NSString {
        let bucket = "local"
        if let width = downsampleToWidth {
            return "\(bucket)|\(url.absoluteString)|downsample:\(width)" as NSString
        }
        return "\(bucket)|\(url.absoluteString)" as NSString
    }

    // PDF photos use the same read-only canonical store as private reports.
    // Never resolve URLs, write to the shared cache or repair missing media.
    func privatePDFImage(_ photo: BearyEntrySyncStore.PDFSource.Photo) -> UIImage? {
        guard !Thread.isMainThread, photo.current(),
              BearyCloudKitSync.isCanonicalPrivateMediaHash(photo.hash),
              let clear = BearyLocalClearDurableState.captureLocalMutation() else { return nil }
        let generation = self.generation(for: photo.account)
        func admit() -> Bool {
            !Task.isCancelled && BearyProfilePhotoProof.admitsPDFImage(
                account: photo.account, loaderAccount: currentAccountId, ticketCurrent: photo.current()
            )
                && self.generation(for: photo.account) == generation
                && BearyLocalClearDurableState.acceptsLocalMutation(clear) && photo.current()
        }
        var result: UIImage?
        _ = BearyLocalClearDurableState.withLocalMutation(clear) {
            guard admit(),
                  let bytes = BearyCloudKitSync.privateVerifiedLocalMediaData(rawHash: photo.hash, admit: admit),
                  admit(), BearyCrypto.sha256Hex(bytes) == photo.hash, admit(),
                  let image = Self.decodedImage(data: bytes, downsampleToWidth: 1440), admit() else { return }
            result = image
        }
        return admit() ? result : nil
    }

    /// S10 下采样解码：downsampleToWidth 非 nil 时走 ImageIO 缩略图路径
    ///（CGImageSourceCreateWithData + CGImageSourceCreateThumbnailAtIndex，
    /// 带方向变换），绝不整图全解码；该值是目标像素宽、不是最长边——
    /// 竖图须按宽高比换算最长边，否则高度被压到槽宽、屏上放大发糊，
    /// 选了原图也看不出原图（2026-12-21 Li 反馈）。长图最长边封顶
    /// 4096 防整图进内存，普通竖图高度远低于此、不受影响。
    /// 缩略图创建失败时直接返回 nil，不回退完整解码。
    /// 88 包 H2：为 nil 时同样走 ImageIO 原尺寸立即解码（缩略图最大边取原图
    /// 最长边 + 方向变换 + 立即缓存），不再直接返回懒解码的 UIImage(data:)——
    /// 否则回主线程首次渲染时仍会在主线程解压整图；属性读不到时回退旧行为。
    private static func decodedImage(data: Data, downsampleToWidth: CGFloat?) -> UIImage? {
        // 图片解码量测：全部解码的唯一漏斗，缓存命中不进这里，
        // 一次真解码一个区间；不带图标识与尺寸。
        let interval = BearyPerf.begin(BearyPerf.Name.imageDecode)
        defer { BearyPerf.end(interval) }
        // DNG 原图（2026-12-11 ProRAW/DNG 支持）：ImageIO 缩略图不保证解
        // DNG，走 CIRAWFilter 解 RAW 出预览（BearyRAWImage）；卡片走
        // _t 缩略图不进这里，详情/灯箱取 DNG 原图 key 时进这里。
        // DNG 无增益图，HDR 分支返 nil，顺序不冲突，DNG 分支放前面更清晰。
        if let raw = BearyRAWImage.decodedImage(data: data, downsampleToWidth: downsampleToWidth.map { Int($0) } ?? 1600) {
            return raw
        }
        // HDR 原图：ImageIO 缩略图 CGImage 带不上增益图，屏上永远 SDR；
        // 带增益图的数据改走 UIImage(data:) + preparingThumbnail（WWDC 2023 正路），
        // 屏上才真亮起来。SDR 数据 helper 返 nil，走下面旧路，一字不动。
        if let hdr = BearyHDRGainMap.decodedImage(data: data, downsampleToWidth: downsampleToWidth) {
            return hdr
        }
        if let width = downsampleToWidth {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            // 目标宽换算最长边：读原像素宽高，orientation 5–8 时显示
            // 宽高互换；读不到尺寸时回退旧口径（最长边=目标宽）。
            var maxPixelSize = Int(width)
            if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
               let pw = props[kCGImagePropertyPixelWidth] as? Int,
               let ph = props[kCGImagePropertyPixelHeight] as? Int, pw > 0, ph > 0 {
                let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
                let displayWidth = (5...8).contains(orientation) ? ph : pw
                let displayHeight = (5...8).contains(orientation) ? pw : ph
                let scaled = ceil(width * CGFloat(max(displayWidth, displayHeight)) / CGFloat(displayWidth))
                maxPixelSize = min(max(pw, ph), 4096, max(Int(width), Int(scaled)))
            }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                // 第十轮 07：下采样分支也显式立即解码，与完整图片分支同口径——
                // 像素在后台解完再交付，首帧绘制不回主线程解压。两处调用点
                //（网络回调、diskAndDecodeQueue）都不在主线程。
                kCGImageSourceShouldCacheImmediately: true,
            ]
            guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            return UIImage(cgImage: cgImage)
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return UIImage(data: data) }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let pw = props?[kCGImagePropertyPixelWidth] as? Int ?? 0
        let ph = props?[kCGImagePropertyPixelHeight] as? Int ?? 0
        let maxSize = max(pw, ph)
        guard maxSize > 0 else { return UIImage(data: data) }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSize,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return UIImage(data: data) }
        return UIImage(cgImage: cgImage)
    }

    @discardableResult
    func load(url: URL, downsampleToWidth: CGFloat? = nil, completion: @escaping (UIImage?) -> Void) -> URLSessionDataTask? {
        return loadDetailed(url: url, downsampleToWidth: downsampleToWidth) { result in
            switch result {
            case .success(let img):
                completion(img)
            case .failure(let err):
                // 取消不是失败（切号／复用取消）：不回调，调用方保留现行态，
                // 与旧口径（被取消的订阅者收不到回调）一致；nil 仍只代表真失败。
                if case .cancelled = err { return }
                completion(nil)
            }
        }
    }

    /// 离线保存用：取一张图的原始字节（不解码）。磁盘命中即复用、不重复下载；
    /// 未命中走一次网络下载，入库前验 HTTP 200–299 + image/* MIME + 可解码探针，
    /// 不符按脏数据失败、不写缓存（与 loadRawData 同口径）。
    /// 完成回调在后台队列执行，不回主线程；失败（网络错／非 2xx／非图片 MIME／
    /// 不可解码）回 nil，调用方按缺失记、不亮失败态。
    func fetchRawData(url: URL, completion: @escaping (Data?) -> Void) {
        let bucket = currentAccountId
        _ = loadRawData(for: url, bucket: bucket) { result in
            switch result {
            case .success(let pair):
                completion(pair.data)
            case .failure:
                completion(nil)
            }
        }
    }

    struct LocalPhotoRetryToken: Equatable {
        let url: URL
        let account: Int?
        let generation: UInt64
        let authEpoch: Int
    }

    func localPhotoRetryToken(url: URL?) -> LocalPhotoRetryToken? {
        guard let url, BearyCloudKitSync.contentHashKey(forImageURL: url) != nil else { return nil }
        let account = currentAccountId
        return LocalPhotoRetryToken(url: url, account: account, generation: generation(for: account),
                                    authEpoch: BearySyncRouter.epoch(for: .cloud))
    }

    func isLocalPhotoRetryCurrent(_ token: LocalPhotoRetryToken) -> Bool {
        token.account == currentAccountId && token.authEpoch == BearySyncRouter.epoch(for: .cloud)
            && generation(for: token.account) == token.generation
            && !isSuppressedByEviction(key: memoryKey(for: token.url, downsampleToWidth: nil, bucket: token.account),
                                       capturedGeneration: token.generation)
    }

    /// B5 灯箱回绕交接：同步读内存缓存（只读内存，不读磁盘、不发网络；
    /// 过期／代次已变视为未命中，与 cachedMemoryEntry 同口径）。
    /// 目标图已被相邻预取暖过缓存时，调用方直接用它交接，不等一次异步回包。
    func cachedImage(url: URL, downsampleToWidth: CGFloat? = nil, searchThumbnail: BearySearchThumbnail? = nil) -> UIImage? {
        // 第七轮 #6：与 loadDetailed 同口径——入口只读一次账号快照，
        // 键生成与内存读共用它（主线后加的 B5 调用方，分支基线时没有）。
        let accountSnapshot = currentAccountId
        let baseKey = memoryKey(for: url, downsampleToWidth: downsampleToWidth, bucket: accountSnapshot)
        let key = searchThumbnail?.memoryKey(base: baseKey) ?? baseKey
        return cachedMemoryEntry(forKey: key, bucket: accountSnapshot)?.image
    }

    /// 缓存优先：同步读当前桶内存／磁盘里最新的有效图（不走网络）。
    /// 只读调用时当前账号桶：内存键与磁盘目录均含桶维度，绝不跨桶命中；
    /// 过期（内存 expiresAt／磁盘 24 小时 TTL）或代次已变视为未命中。
    /// 磁盘命中时按请求尺寸解码并回填内存（与异步磁盘支同口径），
    /// 下次即走内存。主线程调用：头像等小图即时可画；大图同步解码
    /// 有成本，bearySetImageWithBlurUp 只用它读 32px 小图（完整图
    /// 只读内存，不同步解大图，见该方法注释）。
    func cachedImageIncludingDisk(url: URL, downsampleToWidth: CGFloat? = nil,
                                  nonBlockingOwnRegistry: Bool = false) -> UIImage? {
        // 与 loadDetailed 同口径：入口只读一次账号快照，键生成与
        // 内存／磁盘读共用它，切号瞬间不读到新旧混杂值。
        let accountSnapshot = currentAccountId
        let key = memoryKey(for: url, downsampleToWidth: downsampleToWidth, bucket: accountSnapshot)
        let capturedGeneration = generation(for: accountSnapshot)
        let capturedAuthEpoch = BearyAPI.shared.authEpoch // local-first: allow local auth epoch getter only, no network
        func stillCurrent() -> Bool {
            currentAccountId == accountSnapshot && BearyAPI.shared.authEpoch == capturedAuthEpoch // local-first: allow local auth epoch getter only, no network
                && generation(for: accountSnapshot) == capturedGeneration
                && !isSuppressedByEviction(key: key, capturedGeneration: capturedGeneration)
        }
        func deliver(_ image: UIImage, expiresAt: Date) -> UIImage? {
            guard stillCurrent(), expiresAt > Date() else { return nil }
            storeMemory(image, forKey: key, bucket: accountSnapshot, generation: capturedGeneration, expiresAt: expiresAt)
            return stillCurrent() ? image : nil
        }
        if let entry = cachedMemoryEntry(forKey: key, bucket: accountSnapshot) {
            return stillCurrent() ? entry.image : nil
        }
        // Content-hash photos must go through the verified raw read on a
        // worker. Never synchronously SHA/decode a cold original on main or
        // put a differently hashed but decodable image into the cache.
        if BearyCloudKitSync.contentHashKey(forImageURL: url) != nil, Thread.isMainThread { return nil }
        // 媒体迁移片6：本地媒体缓存也是「缓存」——分享成图／卡片同步
        // 首画此前只认图片磁盘缓存，本地图明明在机上却报缺图。
        if let local = BearyCloudKitSync.verifiedLocalMediaData(forImageURL: url),
           let img = Self.decodedImage(data: local, downsampleToWidth: downsampleToWidth) {
            return deliver(img, expiresAt: Date().addingTimeInterval(Self.diskCacheMaxAge))
        }
        // 本地化批4支17：本人历史图先查账号持久库（无 TTL）。
        let ownBytes = nonBlockingOwnRegistry
            ? BearyOwnMediaStore.dataForPresentation(forImageURL: url, accountId: accountSnapshot)
            : BearyOwnMediaStore.data(forImageURL: url, accountId: accountSnapshot)
        if let own = ownBytes,
           Self.matchesContentHash(own, for: url), let img = Self.decodedImage(data: own, downsampleToWidth: downsampleToWidth) {
            return deliver(img, expiresAt: Date().addingTimeInterval(Self.diskCacheMaxAge))
        }
        guard let disk = diskData(for: url, bucket: accountSnapshot),
              Self.matchesContentHash(disk.data, for: url), let img = Self.decodedImage(data: disk.data, downsampleToWidth: downsampleToWidth) else { return nil }
        return deliver(img, expiresAt: disk.expiresAt)
    }

    /// Strict report media: an exact canonical raw diary hash is the only
    /// acceptable proof of bytes. No URL alias, thumbnail suffix, shared
    /// mutable cache, registry, disk eviction, or network access.
    func privateLocalImage(_ read: BearyProfilePhotoSource.PrivateMediaRead,
                           downsampleToWidth: CGFloat, admitStage: () -> Bool = { true }) -> UIImage? {
        let hash = read.photo.imageKey
        guard !Thread.isMainThread, (1...1600).contains(downsampleToWidth),
              BearyCloudKitSync.isCanonicalPrivateMediaHash(hash), admitStage(), read.mayStartStage else { return nil }
        let account = read.accountId
        let capturedGeneration = generation(for: account)
        func admit() -> Bool {
            // A confirmed local read can precede the loader's first setAccount callback.
            // The annual read ticket proves the same authority as the PDF ticket;
            // do not normalize nil globally or grant it without the live ticket.
            admitStage() && read.mayStartStage && BearyProfilePhotoProof.admitsPDFImage(
                account: account, loaderAccount: currentAccountId, ticketCurrent: read.mayStartStage
            ) && self.generation(for: account) == capturedGeneration && read.mayStartStage && admitStage()
        }
        return read.withRead {
            guard admit(), let bytes = BearyCloudKitSync.privateVerifiedLocalMediaData(rawHash: hash, admit: admit),
                  admit(), BearyCrypto.sha256Hex(bytes) == hash, admit(),
                  let image = Self.decodedImage(data: bytes, downsampleToWidth: downsampleToWidth), admit() else { return nil }
            return image
        }
    }


    /// 媒体迁移片6：这张图是不是「内容哈希引用、但本机还没同步到」。
    /// 本地媒体缓存与图片磁盘缓存任一有字节即不算未同步；历史
    /// 服务端 key、头像封面等非内容哈希 URL 恒为 false。
    func isUnsyncedLocalImage(url: URL) -> Bool {
        guard let key = BearyCloudKitSync.contentHashKey(forImageURL: url) else { return false }
        if BearyCloudKitSync.localMediaFileURL(forKey: key) != nil { return false }
        if BearyOwnMediaStore.imagePresenceHint(forImageURL: url, accountId: currentAccountId) != false { return false }
        if let file = diskFileURL(for: url, bucket: currentAccountId),
           FileManager.default.fileExists(atPath: file.path) { return false }
        BearyCloudKitSync.notePhotoCacheMiss(key: key)
        return true
    }

    /// 本机是否已有这张图的字节（本地媒体缓存／本人持久库／图片磁盘缓存）：
    /// 有字节时模糊到清晰不用先取 32px 小图，直接解完整图（2026-12-23
    /// 时间线糊图：小图先到、完整图交付被竞态吞掉后永久停在模糊态）。
    func hasLocalImageBytes(url: URL) -> Bool {
        // Presence here only selects the one-pass full-size background
        // loader (not a proof that media is valid or synced).
        if let key = BearyCloudKitSync.contentHashKey(forImageURL: url),
           BearyCloudKitSync.localMediaFileURL(forKey: key) != nil { return true }
        if BearyOwnMediaStore.imagePresenceHint(forImageURL: url, accountId: currentAccountId) != false { return true }
        if let file = diskFileURL(for: url, bucket: currentAccountId),
           FileManager.default.fileExists(atPath: file.path) { return true }
        return false
    }

    /// 日记图是否只用 480px 缩略图（2026-12-21 首页糊根因）：
    /// 降档只为省流量——本机已有原图字节（本地内容哈希／本人
    /// 持久库／磁盘缓存）时不降，按槽宽下采样原图；蜂窝本身
    /// 不算弱网。只剩真要下载的旧图在低数据模式或离线时
    /// 才走缩略图（离线优先命中已缓存的缩略图，不白屏）。
    func shouldUseThumbnailOnly(forKey key: String) -> Bool {
        guard BearyConnectivity.isConstrained || BearyConnectivity.isOffline else { return false }
        guard let full = BearyImageURLs.imageURL(key: key, thumb: false) else { return true }
        if BearyCloudKitSync.contentHashKey(forImageURL: full) != nil { return false }
        if BearyOwnMediaStore.imagePresenceHint(forImageURL: full, accountId: currentAccountId) != false { return false }
        if let file = diskFileURL(for: full, bucket: currentAccountId),
           FileManager.default.fileExists(atPath: file.path) { return false }
        return true
    }

    /// 审计三轮 23 项：在途合并表。键 = memoryKey（已含账号桶与下采样宽度，
    /// 同 URL 不同桶/不同下采样宽度绝不合并）；一条在途记录只建一个网络任务、
    /// 只做一次磁盘读与写盘，结果分发给全部订阅者。订阅者表只在 inFlightLock
    /// 内读写；完成方先置 finishing 再校验/写盘，交付时在 finishDelivery 内
    /// 取实时订阅快照并摘表，再回主线程逐个回调，锁内绝不回调。
    /// B4：尺寸记录本身不再持有下载任务——磁盘读与下载改由原始字节层
    /// （inFlightRaw，键 = 账号桶 + 完整 URL）共享，同 URL 不同尺寸
    /// 共用一次读与一次下载；尺寸记录只持有原始订阅（rawKey/rawId），
    /// 取消时摘除它，原始任务只在最后一个尺寸订阅者取消时才取消。
    private let inFlightLock = NSLock()
    private var inFlight: [NSString: InFlightImageLoad] = [:]

    private final class InFlightImageLoad {
        /// B4：本尺寸在原始字节层的订阅（键 + id），取消时凭它摘除；
        /// 订阅返回后在 inFlightLock 内绑定，若已取消则锁外摘除。
        var rawKey: NSString?
        var rawId: UUID?
        var subscribers: [(id: UUID, completion: (Result<UIImage, BearyImageLoadError>) -> Void)] = []
        /// 审计 r1-images 第 1 项：完成态标记。原始字节回包先到者置位
        /// 并负责解码与交付；交付前加入的订阅者仍能赶上最终实时快照
        ///（见 finishDelivery）。
        var finishing = false
    }

    /// B4：原始字节在途表。键 = 账号桶 + 完整 URL（不含下采样宽度）——
    /// 同 URL 不同尺寸共用一次磁盘读与一次下载；解码仍按尺寸各做各的，
    /// 内存仍按尺寸键分别存。磁盘文件本身早已按 URL 共享（diskFileURL
    /// 键 = SHA256(URL)，与宽度无关），这里共享的是读操作与下载链。
    private let inFlightRawLock = NSLock()
    private var inFlightRaw: [NSString: InFlightRawLoad] = [:]

    private final class InFlightRawLoad {
        var task: URLSessionDataTask?
        var subscribers: [UUID: (Result<(data: Data, expiresAt: Date), BearyImageLoadError>) -> Void] = [:]
        /// 原始字节完成态标记：磁盘支或网络支任一先到者置位并负责交付，
        /// 另一支见此标记即退出，不双发。
        var finishing = false
    }

    private func rawKey(for url: URL, bucket: Int?) -> NSString {
        // A refreshed subscriber must not join a pre-expiry flight still held
        // by another view. Disk keys and sharing within one epoch are unchanged.
        "\(bucketName(bucket))|\(url.absoluteString)|auth:\(BearyAPI.shared.authEpoch)" as NSString
    }

    /// B4：原始字节入库前的轻量可解码探针（64px 缩略图）：只确认字节是
    /// 可解码的图片，避免损坏数据写盘后 24 小时内反复解码失败；各尺寸
    /// 的正式解码仍由调用方按需做（见 loadDetailed 原始回包处）。
    static func isDecodableImageData(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 64,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) != nil
    }

    // Historical conversion owns the only cache installation. A shared raw
    // subscription would independently enqueue three unscoped disk writes.
    func historicalImageBytes(url: URL, accountId: Int) -> Data? {
        guard accountId > 0, currentAccountId == accountId else { return nil }
        if let own = BearyOwnMediaStore.data(forImageURL: url, accountId: accountId),
           Self.isDecodableImageData(own) { return own }
        guard let disk = diskData(for: url, bucket: accountId),
              Self.isDecodableImageData(disk.data) else { return nil }
        return disk.data
    }

    /// B4：原始字节共享加载。同一账号桶 + 完整 URL 的多次调用合并为
    /// 一次磁盘读与一次下载：磁盘命中直接回 Data；未命中则一次下载，
    /// 入库前验 HTTP 200–299 + image/* MIME + 可解码探针，不符按脏数据
    /// 失败、不写缓存。磁盘数据探针失败视为未命中（走网络重取，与旧
    /// 磁盘支解码失败即 resume 的口径一致）。返回原始订阅（键 + id），
    /// 供取消时摘除；最后一个订阅者取消时底层任务取消。
    /// 完成回调在后台队列执行（磁盘队列或 URLSession 回调队列），调用方
    /// 在其中解码——绝不在主线程解码。
    private static func matchesContentHash(_ data: Data, for url: URL) -> Bool {
        guard let hash = BearyCloudKitSync.contentHashKey(forImageURL: url) else { return true }
        return BearyCrypto.sha256Hex(data) == hash.lowercased()
    }

    private func loadRawData(for url: URL, bucket: Int?, completion: @escaping (Result<(data: Data, expiresAt: Date), BearyImageLoadError>) -> Void) -> (key: NSString, id: UUID) {
        let key = rawKey(for: url, bucket: bucket)
        let id = UUID()
        let readGeneration = generation(for: bucket)
        let readAuthEpoch = SessionManager.shared.currentAuthEpoch
        guard let clearTicket = BearyLocalClearDurableState.captureLocalMutation() else {
            Self.diskAndDecodeQueue.async { completion(.failure(.cancelled)) }
            return (key, id)
        }
        let ownReceipt = BearyOwnMediaStore.imageWriteReceipt(forImageURL: url, accountId: bucket)
        inFlightRawLock.lock()
        if let existing = inFlightRaw[key] {
            existing.subscribers[id] = completion
            inFlightRawLock.unlock()
            return (key, id)
        }
        let raw = InFlightRawLoad()
        raw.subscribers[id] = completion
        inFlightRaw[key] = raw
        inFlightRawLock.unlock()
        let task = session.dataTask(with: url) { [weak self, weak raw] data, response, error in
            guard let self = self, let raw = raw else { return }
            self.inFlightRawLock.lock()
            guard self.inFlightRaw[key] === raw, !raw.subscribers.isEmpty, !raw.finishing else {
                self.inFlightRawLock.unlock()
                return
            }
            // 审计 r1-images 第 1 项：完成方先置位、不摘表——校验/写盘
            // 期间同键新加载挂到同一记录上，交付时一并分发。
            raw.finishing = true
            self.inFlightRawLock.unlock()
            if let e = error as NSError?, e.code == NSURLErrorCancelled {
                self.finishRawDelivery(raw: raw, key: key, result: .failure(.cancelled))
                return
            }
            if let e = error {
                self.finishRawDelivery(raw: raw, key: key, result: .failure(.network(e)))
                return
            }
            // S1：验 HTTP 状态与 MIME，不符走失败分支（错误页/HTML 误当图片不再入库）。
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let mime = http.mimeType, mime.hasPrefix("image/"),
                  let data = data, Self.isDecodableImageData(data) else {
                self.finishRawDelivery(raw: raw, key: key, result: .failure(.invalidData))
                return
            }
            // The response is bound to the admission at request start,
            // including the queued write and generic-media mirror.
            guard self.currentAccountId == bucket, self.generation(for: bucket) == readGeneration,
                  SessionManager.shared.currentAuthEpoch == readAuthEpoch,
                  BearyLocalClearDurableState.acceptsLocalMutation(clearTicket) else {
                self.finishRawDelivery(raw: raw, key: key, result: .failure(.cancelled))
                return
            }
            Self.diskAndDecodeQueue.async { [weak self] in
                guard let self else { return }
                _ = BearyLocalClearDurableState.withLocalMutation(clearTicket) {
                    guard self.currentAccountId == bucket, self.generation(for: bucket) == readGeneration,
                          SessionManager.shared.currentAuthEpoch == readAuthEpoch else { return }
                    self.writeDisk(data: data, for: url, bucket: bucket, generation: readGeneration)
                    if url.path.contains("/beary/api/images/") {
                        _ = BearyCloudKitSync.cacheMediaData(data, editorClearTicket: clearTicket)
                        BearyOwnMediaStore.store(data: data, forImageURL: url, accountId: bucket, receipt: ownReceipt)
                    }
                }
            }
            // A5: Delivery and the deferred disk write use the same original
            // request lifetime, not a newly admitted clear generation.
            guard self.currentAccountId == bucket, self.generation(for: bucket) == readGeneration,
                  SessionManager.shared.currentAuthEpoch == readAuthEpoch,
                  BearyLocalClearDurableState.acceptsLocalMutation(clearTicket) else {
                self.finishRawDelivery(raw: raw, key: key, result: .failure(.cancelled))
                return
            }
            self.finishRawDelivery(raw: raw, key: key, result: .success((data, Date().addingTimeInterval(Self.diskCacheMaxAge))))
        }
        raw.task = task
        // B1：磁盘读放后台线程，命中后直接交付 Data；未命中再 resume 网络任务。
        // 调用方在后台队列 resume 前已全部取消则不再 resume。
        Self.diskAndDecodeQueue.async { [weak self, weak raw] in
            guard let self = self, let raw = raw else { return }
            self.inFlightRawLock.lock()
            let alive = self.inFlightRaw[key] === raw && !raw.subscribers.isEmpty && !raw.finishing
            self.inFlightRawLock.unlock()
            guard alive, task.state != .canceling, task.state != .completed else { return }
            guard self.currentAccountId == bucket, self.generation(for: bucket) == readGeneration,
                  SessionManager.shared.currentAuthEpoch == readAuthEpoch,
                  BearyLocalClearDurableState.acceptsLocalMutation(clearTicket) else {
                self.finishRawDelivery(raw: raw, key: key, result: .failure(.cancelled))
                return
            }
            // iCloud：内容寻址键（64 位 hex）先查 iCloud 媒体缓存——
            // 本机已有的字节不走网络（见 BearyCloudKitSync.localMediaData(forImageURL:)）。
            if let local = BearyCloudKitSync.verifiedLocalMediaData(forImageURL: url),
               Self.isDecodableImageData(local),
               self.currentAccountId == bucket, self.generation(for: bucket) == readGeneration,
               BearyLocalClearDurableState.acceptsLocalMutation(clearTicket) {
                self.inFlightRawLock.lock()
                guard self.inFlightRaw[key] === raw, !raw.subscribers.isEmpty, !raw.finishing else {
                    self.inFlightRawLock.unlock()
                    return
                }
                raw.finishing = true
                self.inFlightRawLock.unlock()
                // A5 同款：iCloud 缓存支沿用磁盘 TTL 口径，随原始字节一起交付。
                self.finishRawDelivery(raw: raw, key: key, result: .success((local, Date().addingTimeInterval(Self.diskCacheMaxAge))))
                return
            }
            // Keep the complete durable registration before the first own
            // historical lookup. This barrier is on diskAndDecodeQueue.
            BearyOwnMediaStore.awaitRenderingRegistration(for: url, accountId: bucket)
            guard self.currentAccountId == bucket, self.generation(for: bucket) == readGeneration,
                  BearyAPI.shared.authEpoch == readAuthEpoch else {
                self.finishRawDelivery(raw: raw, key: key, result: .failure(.cancelled))
                return
            }
            // 本地化批4支17：本人历史图持久库命中直接交付（无 TTL、
            // 不走网络）；内存到期仍按 24 小时，过期后重读持久库。
            if let own = BearyOwnMediaStore.data(forImageURL: url, accountId: bucket),
               Self.matchesContentHash(own, for: url), Self.isDecodableImageData(own),
               self.currentAccountId == bucket, self.generation(for: bucket) == readGeneration,
               BearyLocalClearDurableState.acceptsLocalMutation(clearTicket) {
                self.inFlightRawLock.lock()
                guard self.inFlightRaw[key] === raw, !raw.subscribers.isEmpty, !raw.finishing else {
                    self.inFlightRawLock.unlock()
                    return
                }
                raw.finishing = true
                self.inFlightRawLock.unlock()
                self.finishRawDelivery(raw: raw, key: key, result: .success((own, Date().addingTimeInterval(Self.diskCacheMaxAge))))
                return
            }
            if let disk = self.diskData(for: url, bucket: bucket), Self.matchesContentHash(disk.data, for: url),
               Self.isDecodableImageData(disk.data), self.currentAccountId == bucket,
               self.generation(for: bucket) == readGeneration,
               BearyLocalClearDurableState.acceptsLocalMutation(clearTicket) {
                self.inFlightRawLock.lock()
                guard self.inFlightRaw[key] === raw, !raw.subscribers.isEmpty, !raw.finishing else {
                    self.inFlightRawLock.unlock()
                    return
                }
                raw.finishing = true
                self.inFlightRawLock.unlock()
                // A5：磁盘支沿用磁盘剩余 TTL，随原始字节一起交给调用方。
                self.finishRawDelivery(raw: raw, key: key, result: .success((disk.data, disk.expiresAt)))
                return
            }
            // 媒体迁移片6：内容哈希图本机无字节即未同步——绝不拿
            // 哈希 key 去服务器要图（服务器上没有、只会 404 亮失败），
            // 直接以 notSynced 交付，调用方显模糊占位等同步。
            // 旧 server key 图游客不回源（16 一般7）：游客桶无
            // 服务器会话，回源必 401 且泄露请求；显未同步占位。
            // 登录态旧 key 仍可回源补字节（存量唯一副本可能
            // 只在服务器），不整刀退役。
            if (bucket ?? -1) <= 0,
               url.path.contains("/beary/api/images/"),
               BearyCloudKitSync.contentHashKey(forImageURL: url) == nil {
                self.inFlightRawLock.lock()
                guard self.inFlightRaw[key] === raw, !raw.subscribers.isEmpty, !raw.finishing else {
                    self.inFlightRawLock.unlock()
                    return
                }
                raw.finishing = true
                self.inFlightRawLock.unlock()
                self.finishRawDelivery(raw: raw, key: key, result: .failure(.notSynced))
                return
            }
            if let hash = BearyCloudKitSync.contentHashKey(forImageURL: url) {
                guard self.currentAccountId == bucket, self.generation(for: bucket) == readGeneration else {
                    self.finishRawDelivery(raw: raw, key: key, result: .failure(.cancelled))
                    return
                }
                BearyCloudKitSync.notePhotoCacheMiss(key: hash)
                self.inFlightRawLock.lock()
                guard self.inFlightRaw[key] === raw, !raw.subscribers.isEmpty, !raw.finishing else {
                    self.inFlightRawLock.unlock()
                    return
                }
                raw.finishing = true
                self.inFlightRawLock.unlock()
                self.finishRawDelivery(raw: raw, key: key, result: .failure(.notSynced))
                return
            }
            self.inFlightRawLock.lock()
            let stillAlive = self.inFlightRaw[key] === raw && !raw.subscribers.isEmpty && !raw.finishing
            self.inFlightRawLock.unlock()
            guard stillAlive, task.state != .canceling, task.state != .completed else { return }
            guard self.currentAccountId == bucket, self.generation(for: bucket) == readGeneration,
                  SessionManager.shared.currentAuthEpoch == readAuthEpoch,
                  BearyLocalClearDurableState.acceptsLocalMutation(clearTicket) else {
                self.finishRawDelivery(raw: raw, key: key, result: .failure(.cancelled))
                return
            }
            task.resume()
        }
        return (key, id)
    }

    /// B4：原始字节统一交付口。交付时取实时订阅快照并摘表——校验/写盘
    /// 期间加入的订阅者一并分发；已取消的订阅者自然不在快照里。
    /// 调用方在后台队列解码，不回主线程。
    private func finishRawDelivery(raw: InFlightRawLoad, key: NSString, result: Result<(data: Data, expiresAt: Date), BearyImageLoadError>) {
        inFlightRawLock.lock()
        let liveSubs = Array(raw.subscribers.values)
        if inFlightRaw[key] === raw { inFlightRaw[key] = nil }
        inFlightRawLock.unlock()
        for sub in liveSubs { sub(result) }
    }

    /// B4：摘除一个原始订阅；最后一个订阅者取消时取消底层任务。
    private func cancelRawData(key: NSString, id: UUID) {
        inFlightRawLock.lock()
        guard let raw = inFlightRaw[key] else {
            inFlightRawLock.unlock()
            return
        }
        raw.subscribers.removeValue(forKey: id)
        guard raw.subscribers.isEmpty else {
            inFlightRawLock.unlock()
            return
        }
        inFlightRaw[key] = nil
        let task = raw.task
        inFlightRawLock.unlock()
        // 锁外取消：底层任务的完成回调到时按对象身份核对，已摘除的表项
        // 不再分发，恰在此时新建的同键原始记录也不会被旧回调误清。
        task?.cancel()
    }

    /// 审计三轮 23 项：每订阅者的取消句柄。调用方只用它调 cancel()（存取与
    /// 取消方式与旧返回任务完全一致，bearySetImage 的 old.cancel 不用改）；
    /// 它本身不承载下载，cancel() 只把本订阅者从在途表摘除——共享下载只在
    /// 最后一个订阅者取消时才被取消，列表里同头像多 cell 共存时，某个 cell
    /// 复用取消不会掐断其他仍可见 cell 的下载。resume() 调用方从不调用，
    /// 真正的 resume 只由后台队列对底层任务做一次。
    private final class CoalescedImageTask: URLSessionDataTask {
        private weak var loader: BearyImageLoader?
        private let key: NSString
        private let id: UUID
        init(loader: BearyImageLoader, key: NSString, id: UUID) {
            self.loader = loader
            self.key = key
            self.id = id
            super.init()
        }
        override func cancel() {
            loader?.cancelInFlight(key: key, id: id)
        }
    }

    /// 审计 22/23 项：批量取消订阅（purge 按桶、evict 按 URL 前缀）。
    /// 内存键形如 "<桶>|<URL>" 或 "<桶>|<URL>|downsample:<宽>"，故桶
    /// 取消用 "<桶>|" 前缀、URL 取消用 "<桶>|<URL>" 前缀，均能覆盖
    /// 下采样变体。匹配项的订阅全摘后即无订阅者，底层任务随即取消
    ///（与单条取消的“最后一个订阅者取消才取消任务”口径一致）；
    /// 取消在锁外执行，避免锁内回调。已通过完成回调守卫的在途写入
    /// 另由代次屏障弃写。
    private func cancelInFlight(matching prefix: (String) -> Bool) {
        inFlightLock.lock()
        // 先快照匹配键再删表：遍历中直接改字典会触发枚举期变异，
        // 故匹配与删除分两步。
        let matched = inFlight.keys.filter { prefix($0 as String) }
        var rawSubs: [(NSString, UUID)] = []
        for key in matched {
            guard let entry = inFlight[key] else { continue }
            entry.subscribers.removeAll()
            if let rawKey = entry.rawKey, let rawId = entry.rawId {
                rawSubs.append((rawKey, rawId))
            }
            inFlight[key] = nil
        }
        inFlightLock.unlock()
        // 锁外摘除原始订阅：某尺寸的最后一个订阅者取消时，若原始层
        // 仍有其他尺寸订阅者，下载继续；全部尺寸都无订阅者时才取消底层任务。
        for (rawKey, rawId) in rawSubs { cancelRawData(key: rawKey, id: rawId) }
    }

    private func cancelInFlight(forBucket bucket: Int?) {
        let prefix = "\(bucketName(bucket))|"
        cancelInFlight { $0.hasPrefix(prefix) }
    }

    private func cancelInFlight(forURLs urls: [URL], bucket: Int?) {
        guard !urls.isEmpty else { return }
        let prefixes = urls.map { "\(bucketName(bucket))|\($0.absoluteString)" }
        cancelInFlight { key in prefixes.contains { key.hasPrefix($0) } }
    }

    private func cancelInFlight(key: NSString, id: UUID) {
        inFlightLock.lock()
        guard let entry = inFlight[key] else {
            inFlightLock.unlock()
            return
        }
        entry.subscribers.removeAll { $0.id == id }
        guard entry.subscribers.isEmpty else {
            inFlightLock.unlock()
            return
        }
        inFlight[key] = nil
        let rawKey = entry.rawKey
        let rawId = entry.rawId
        inFlightLock.unlock()
        // 锁外摘除原始订阅：底层任务的完成回调到时按对象身份核对，已摘除
        // 的表项不再分发，恰在此时新建的同键在途记录也不会被旧回调误清；
        // 原始任务只在最后一个尺寸订阅者取消时才取消。
        if let rawKey = rawKey, let rawId = rawId {
            cancelRawData(key: rawKey, id: rawId)
        }
    }

    /// 审计 r1-images 第 1/2 项：统一交付口。交付时才取实时订阅快照并
    /// 摘表——校验/写盘期间加入的订阅者一并分发，不留合并窗口；
    /// 逐出/清理已取消的订阅者自然不在快照里，不再画旧图。
    /// 交付门控说明：桶级代次只拦写盘、不拦交付——同桶某 URL 被逐出
    /// 时，同桶其他未逐出 URL 的在途图仍应正常交付，否则一次转私密
    /// 会让整桶在途图集体画不出来；逐出 URL 本身另由逐出戳拦下：
    /// 逐出时按 URL 前缀记戳，主线程派发前再核一次，戳代次晚于本加载
    /// 发起时代次即本加载发起后该 URL 被逐出，跳过交付（与取消语义
    /// 一致：被取消的订阅者本来就收不到回调）。
    /// A5：主线程派发前再复核账号与到期——切号后旧桶结果不再交付，
    /// 所携到期时间已过也不再交付（expiresAt 为 nil 的失败结果不验到期）。
    private func finishDelivery(entry: InFlightImageLoad, key: NSString, bucket: Int?, capturedGeneration: UInt64, expiresAt: Date?, result: Result<UIImage, BearyImageLoadError>) {
        inFlightLock.lock()
        let liveSubs = entry.subscribers
        if inFlight[key] === entry { inFlight[key] = nil }
        inFlightLock.unlock()
        guard !liveSubs.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            // 缓存优先：守卫失败不再静默丢掉——给各订阅者一个取消终态，
            // 调用方据此摘圈／清在途标记，不再永久转圈（见 bearySetImage）。
            // 取消不是失败，调用方不得当成失败出重试 UI（见 BearyImageLoadError）。
            guard self.currentAccountId == bucket,
                  expiresAt.map({ Date() < $0 }) ?? true,
                  !self.isSuppressedByEviction(key: key, capturedGeneration: capturedGeneration) else {
                for sub in liveSubs { sub.completion(.failure(.cancelled)) }
                return
            }
            for sub in liveSubs { sub.completion(result) }
        }
    }

    /// 带失败原因的加载（F10 钩子的底层）：所有回调统一回主线程（内存命中、
    /// 磁盘命中、网络三支一致，不再有同步回调碰 UIKit）；磁盘读与解码走后台
    /// diskAndDecodeQueue；网络分支验 HTTP 200–299 + image/* MIME，不符按
    /// 脏数据失败，不写缓存；其余失败时不写缓存。
    /// 返回值：内存命中返回 nil；其余路径返回每订阅者独立的取消句柄
    /// （CoalescedImageTask，仍是 URLSessionDataTask 类型，调用方 cancel
    /// 方式不变）。同键在途时不再新建 dataTask、不再重复磁盘读与下载：
    /// 磁盘命中时底层任务永不 resume，磁盘未命中时由后台队列 resume 一次；
    /// 调用方在后台队列 resume 前已全部取消则不再 resume。
    /// B4：同 URL 不同尺寸亦不再各起下载链——磁盘读与下载按账号 + 完整
    /// 原始字节加载（GIF 用）：内存 → 磁盘 → 网络同桶同 TTL，只回原始字节
    /// 不解码；回调线程不保证主线程，调用方自行切主线程。
    func loadImageData(url: URL, completion: @escaping (Result<Data, BearyImageLoadError>) -> Void) {
        _ = subscribeImageData(url: url, bucket: currentAccountId, completion: completion)
    }

    /// Includes same-account sign-out/sign-in while a decode is pending.
    struct ImageAuthority: Equatable {
        let bucket: Int?
        let epoch: Int
        let ownerGeneration: UInt64
        let clear: BearyLocalClearDurableState.LocalMutationTicket

        func sameLocalOwner(as other: Self) -> Bool {
            bucket == other.bucket && ownerGeneration == other.ownerGeneration && clear == other.clear
        }

        static var didChange: Notification.Name { BearyAPI.authEpochDidChange }
    }

    var imageAuthority: ImageAuthority? {
        guard let clear = BearyLocalClearDurableState.captureLocalMutation() else { return nil }
        return ImageAuthority(bucket: currentAccountId, epoch: BearyAPI.shared.authEpoch,
                              ownerGeneration: BearyPeoplePublicationFence.shared.rowOwnerGeneration,
                              clear: clear)
    }

    /// Cancel only this subscriber, even if the same URL has since been requested again.
    func subscribeImageData(url: URL, bucket: Int?, completion: @escaping (Result<Data, BearyImageLoadError>) -> Void) -> () -> Void {
        let subscription = loadRawData(for: url, bucket: bucket) { result in
            switch result {
            case .success(let pair): completion(.success(pair.data))
            case .failure(let err): completion(.failure(err))
            }
        }
        return { [weak self] in
            self?.cancelRawData(key: subscription.key, id: subscription.id)
        }
    }

    /// URL 在原始字节层共享（见 loadRawData），各尺寸只各自解码、各自
    /// 按尺寸键存内存；磁盘文件本身早已按 URL 共享。
    /// 缩略图 URL 对应的原图 URL：本站日记图路径且末段带 _t 后缀、
    /// 且不是内容哈希引用（哈希图 thumb／原图都读同一份本地字节，
    /// 回退无意义）时剥掉 _t；其余 nil。
    private static func fullImageURLIfThumb(_ url: URL) -> URL? {
        guard url.path.contains("/beary/api/images/"),
              BearyCloudKitSync.contentHashKey(forImageURL: url) == nil else { return nil }
        let last = url.lastPathComponent
        guard last.hasSuffix("_t"), last.count > 2 else { return nil }
        return url.deletingLastPathComponent().appendingPathComponent(String(last.dropLast(2)))
    }

    @discardableResult
    func loadDetailed(url: URL, downsampleToWidth: CGFloat? = nil, searchThumbnail: BearySearchThumbnail? = nil, completion: @escaping (Result<UIImage, BearyImageLoadError>) -> Void) -> URLSessionDataTask? {
        // 第七轮 #6：入口只读一次账号快照，整条链路（键生成、内存读、
        // 磁盘读 / 网络写盘）都用它；后台预热与主线程 setAccount 交错
        // 时，一次加载内不再出现新旧两个桶。
        let accountSnapshot = currentAccountId
        let baseKey = memoryKey(for: url, downsampleToWidth: downsampleToWidth, bucket: accountSnapshot)
        let key = searchThumbnail?.memoryKey(base: baseKey) ?? baseKey
        // S2：请求发起时固定 bucket，整条链路（磁盘读 / 网络写盘）都用它；
        // 内存快路的交付复核同样认它。
        let bucket = accountSnapshot
        // 审计 22 项：发起时固定该桶代次，落盘前再次校验（见网络与
        // 磁盘两支的写盘点）；purge/evict 推进代次后，旧写入弃写不落盘。
        // A5：代次先于内存读固定——逐出夹在读与取代次之间时，戳代次
        // 晚于此处捕获的代次，交付复核才能拦住已派发的旧图。
        let capturedGeneration = generation(for: bucket)
        // 审计 23 项：内存命中先验过期与代次，过期或代次已变即视为
        // 未命中、继续走磁盘/网络，不再无时间戳直接返回。
        if let entry = cachedMemoryEntry(forKey: key, bucket: bucket) {
            // A5：内存快路不再派发即交付——主线程回调前再复核账号、
            // 到期与逐出戳；转私密/切号夹在命中与交付之间时旧图不再画出来。
            let img = entry.image
            let expiresAt = entry.expiresAt
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                // 缓存优先：守卫失败不再静默丢掉——给调用方一个取消终态，
                // 调用方据此摘圈／清在途标记，不再永久转圈（见 bearySetImage）。
                guard self.currentAccountId == bucket,
                      Date() < expiresAt,
                      !self.isSuppressedByEviction(key: key, capturedGeneration: capturedGeneration) else {
                    completion(.failure(.cancelled))
                    return
                }
                completion(.success(img))
            }
            return nil
        }
        let subscriberId = UUID()
        let proxy = CoalescedImageTask(loader: self, key: key, id: subscriberId)
        inFlightLock.lock()
        if let existing = inFlight[key] {
            existing.subscribers.append((id: subscriberId, completion: completion))
            inFlightLock.unlock()
            return proxy
        }
        inFlightLock.unlock()
        let entry = InFlightImageLoad()
        entry.subscribers.append((id: subscriberId, completion: completion))
        // B4：同 URL 不同尺寸共享原始字节，各尺寸分别解码和缓存。
        // 原始回包在后台队列执行，解码转 diskAndDecodeQueue 做，不占主线程。
        // 图片加载失败自动重试一次（静默重试，不改加载态、不 toast、
        // 不用三点）：首次失败（网络／脏数据／解码失败）后立即再发一次；
        // 取消不重试，第二次失败即按现有失败态交付——离线时两次失败即停。
        // 重试复用同一在途记录与订阅表，调用方只收到一次最终回调；
        // entry.finishing 在失败分支复位，否则重试回包会被 live 门拦住。
        func startRawLoad(attempt: Int, loadURL: URL? = nil) {
            if attempt == 1 {
                inFlightLock.lock()
                guard inFlight[key] === entry, !entry.subscribers.isEmpty else {
                    inFlightLock.unlock()
                    return
                }
                entry.finishing = false
                inFlightLock.unlock()
            }
            let (rawKey, rawId) = loadRawData(for: loadURL ?? url, bucket: bucket) { [weak self, weak entry] result in
                guard let self = self, let entry = entry else { return }
                self.inFlightLock.lock()
                let live = self.inFlight[key] === entry && !entry.subscribers.isEmpty && !entry.finishing
                self.inFlightLock.unlock()
                guard live else { return }
                // 审计 r1-images 第 1 项：完成方先置位、不摘表——解码/交付
                // 期间同键新加载挂到同一记录上，交付时一并分发。
                self.inFlightLock.lock()
                entry.finishing = true
                self.inFlightLock.unlock()
                switch result {
                case .failure(let err):
                    if attempt == 0 {
                        switch err {
                        case .cancelled, .notSynced:
                            // 未同步重试也不会有图，等同步到达后重配。
                            self.finishDelivery(entry: entry, key: key, bucket: bucket, capturedGeneration: capturedGeneration, expiresAt: nil, result: .failure(err))
                        default:
                            // 旧图修复：缩略图（_t）失败时静默重试改走
                            // 原图——历史服务端 key 的缩略图可能不存在
                            // （媒体迁移删副本／从未生成），照片墙／搜索
                            // 首图／年报等只认缩略图处会整格失败，时间线
                            // 走原图却正常。非缩略图仍同 URL 重试一次。
                            startRawLoad(attempt: 1, loadURL: Self.fullImageURLIfThumb(url) ?? url)
                        }
                    } else {
                        self.finishDelivery(entry: entry, key: key, bucket: bucket, capturedGeneration: capturedGeneration, expiresAt: nil, result: .failure(err))
                    }
                case .success(let raw):
                    // S4：解码进后台队列（与磁盘解码共用 diskAndDecodeQueue，信号量限 2 路
                    // 并发）；原始回包队列立即释放，一张图的解码不再拖住后续回包。
                    // entry.finishing 已在上面置位，解码期间同键新订阅仍挂同一记录、
                    // 交付时一并分发，不再因摘表过早另起加载链。
                    // S1 校验（HTTP/MIME）与写盘已在原始字节层（loadRawData）做过，
                    // 这里只解码、存内存、交付，不再重复校验与写盘。
                    Self.diskAndDecodeQueue.async { [weak self, weak entry] in
                        guard let self = self, let entry = entry else { return }
                        // Last subscriber can go away while queued or while ImageIO runs.
                        func stillRequested() -> Bool {
                            self.inFlightLock.lock()
                            defer { self.inFlightLock.unlock() }
                            return self.inFlight[key] === entry && !entry.subscribers.isEmpty
                        }
                        guard stillRequested() else { return }
                        let img: UIImage?
                        do {
                            Self.networkDecodeSemaphore.wait()
                            defer { Self.networkDecodeSemaphore.signal() }
                            guard stillRequested() else { return }
                            if let searchThumbnail {
                                img = autoreleasepool { searchThumbnail.decode(data: raw.data) }
                            } else {
                                img = BearyImageLoader.decodedImage(data: raw.data, downsampleToWidth: downsampleToWidth)
                            }
                        }
                        guard stillRequested() else { return }
                        if searchThumbnail != nil {
                            guard self.currentAccountId == bucket else {
                                self.finishDelivery(entry: entry, key: key, bucket: bucket, capturedGeneration: capturedGeneration,
                                                    expiresAt: nil, result: .failure(.cancelled))
                                return
                            }
                        }
                        guard let img = img else {
                            if attempt == 0 {
                                startRawLoad(attempt: 1)
                            } else {
                                self.finishDelivery(entry: entry, key: key, bucket: bucket, capturedGeneration: capturedGeneration, expiresAt: nil, result: .failure(.invalidData))
                            }
                            return
                        }
                        // 审计 22 项：写内存前验代次，代次已变即不写内存（磁盘
                        // 文件本身已被 purge/evict 删掉或即将删掉，读到的是删除前
                        // 已解码在手的旧字节，不得再留存）；交付走 finishDelivery，
                        // 其内另按逐出戳核对。
                        // A5：内存与交付共用原始字节的到期时间（磁盘支为磁盘剩余
                        // TTL、网络支为现在 + 24 小时），与 HEAD 的口径一致。
                        if capturedGeneration == self.generation(for: bucket) {
                            // 与末订阅取消串行提交，解码和交付均在锁外。
                            self.inFlightLock.lock()
                            defer { self.inFlightLock.unlock() }
                            guard self.inFlight[key] === entry, !entry.subscribers.isEmpty else { return }
                            self.storeMemory(img, forKey: key, bucket: bucket, generation: capturedGeneration, expiresAt: raw.expiresAt)
                        }
                        self.finishDelivery(entry: entry, key: key, bucket: bucket, capturedGeneration: capturedGeneration, expiresAt: raw.expiresAt, result: .success(img))
                    }
                }
            }
            // 订阅期间可能被取消，或首次回包已抢先绑定重试订阅。
            inFlightLock.lock()
            let active = inFlight[key] === entry && !entry.subscribers.isEmpty
            if active && (attempt == 1 || entry.rawId == nil) {
                entry.rawKey = rawKey
                entry.rawId = rawId
            }
            inFlightLock.unlock()
            if !active { cancelRawData(key: rawKey, id: rawId) }
        }
        // 先插表再订原始字节（2026-12-23 时间线糊图根因）：旧序先
        // startRawLoad 后插表，原始字节若在插表前回包（同 URL 其他尺寸
        // 已在途、本地读极快、主线程正忙于同步整表刷新时都可能），回包
        // 的 live 核对见 inFlight 里还没有本记录，直接丢弃交付；随后插进
        // 表的是一条永远等不到回包的死记录，之后同键加载全挂到它上面
        // 一起等，时间线停在 32px 模糊小图、详情换个下采样宽却正常。
        // 先插表后回包核对必过；插表与订原始字节之间被取消时 rawKey
        // 尚为 nil，订阅返回后复核并摘除自己的原始订阅。
        inFlightLock.lock()
        if let existing = inFlight[key] {
            existing.subscribers.append((id: subscriberId, completion: completion))
            inFlightLock.unlock()
            return proxy
        }
        inFlight[key] = entry
        inFlightLock.unlock()
        startRawLoad(attempt: 0)
        return proxy
    }
}
