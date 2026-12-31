import UIKit

// ===== App 公告栏（2026-11-08）：App 端公告单独一批，不与网页横幅共用 =====
// 后端 GET /beary/api/app-announcements（公开，不用登录）：只返回 site='app'
// 且当前有效的公告（event 在时间窗内；after-update 带 target_build）。
// 纯游客零外联（第 13 项）：未登录且从未登录时冷启动不拉公告、
// 不拉远程 config、不弹更新提示（checkOnLaunch／fetchList 直接短路，
// 连无 cookie 的公开请求也不发）；已登录／曾登录才走无 cookie 隔离
// 会话（requestPublic）拉公告，已读只记本机、不回传。登录后下一次
// checkOnLaunch（回主界面 viewDidAppear）自然补拉，不等 TTL。
// 触发只做两种：更新后（构建号变了且跨过目标构建号）、特殊活动（时间窗内）。
// “有更新了”（发现新版本）不做：无版本比较、无更新提示。
// 每条公告只弹一次（已展示 id 记 UserDefaults）；拉取失败静默，不拦启动。
// 部署目标 iOS 15.0、Swift 5.0——只用闭包回调，不用 async/await。

extension Notification.Name {
    /// 公告列表拉到（首拉或重拉）：轮播公告页据此重建。
    static let bearyAnnouncementListDidChange = Notification.Name("bearyAnnouncementListDidChange")
}

struct BearyAnnouncement: Codable {
    let id: Int
    let title: String
    let content: String
    let kind: String
    let startsAt: Int?
    let endsAt: Int?
    let targetBuild: Int?
    let createdAt: Int
    // 可选第二按钮（D28）：action 取 update/faq/feedback/link，
    // action_url 仅 link 必填、update 可选覆盖默认更新链接，
    // action_label 可选覆盖默认按钮文案；缺失/非法一律只显「知道了」。
    let action: String? = nil
    let actionUrl: String? = nil
    let actionLabel: String? = nil

    // 不写显式 CodingKeys：BearyAPI 的 decoder 用 convertFromSnakeCase，
    // 会把服务端 starts_at/ends_at/target_build/created_at 转成这些 camelCase
    // 名再匹配；写 snake_case rawValue 会与策略叠加后匹配失败，必填的
    // createdAt 缺键会使整个非空列表解码失败（见 BearyAPI.swift 的同款注释）。

    var isAfterUpdate: Bool { kind == "after-update" }

    /// 校验后的 action：未知值、link 缺合法 https 链接时为 nil，
    /// 弹窗只显「知道了」，不给点了没反应的死按钮。
    var validAction: String? {
        guard let action = action,
              ["update", "faq", "feedback", "link"].contains(action) else { return nil }
        if action == "link" {
            guard let actionUrl = actionUrl,
                  BearyForceUpdateCenter.validatedUpdateURL(actionUrl) != nil else { return nil }
        }
        return action
    }
}

private struct BearyAnnouncementListResponse: Decodable {
    let ok: Bool
    let list: [BearyAnnouncement]
    // 强制更新 / 柔性提醒 / 远程开关（2026-11-19）：后端同响应带 config 对象，
    // 缺失时为 nil，中心不动旧存值；全空（0/空数组）时完全无行为。
    let config: BearyAppConfig?
}

/// 公告列表落盘快照：列表与拉取时刻同文件同写（.atomic），
/// 冷启动先载入呈现、后台再刷新，断网也不丢公告与更新说明。
private struct BearyAnnouncementPersistedCache: Codable {
    let list: [BearyAnnouncement]
    let cachedAt: TimeInterval
}

final class BearyAnnouncementCenter {
    static let shared = BearyAnnouncementCenter()

    private let lastBuildKey = "beary_announcement_last_build"
    private let lastRunBuildKey = "beary_announcement_last_run_build"
    private let shownIdsKey = "beary_announcement_shown_ids"

    private var fetchInFlight = false
    var hasPendingFetch: Bool { fetchInFlight }
    private var fetchWaiters: [([BearyAnnouncement]?) -> Void] = []
    private var cachedList: [BearyAnnouncement]?
    /// B18：缓存时效——整进程不刷新会让新公告与强制更新配置
    /// 永远拉不到；缓存超过 6 小时在下次 checkOnLaunch／fetchList
    /// 时重拉（config 随重拉更新），失败后 15 分钟内不重试防打转。
    private var cachedAt: Date?
    private var lastFetchAttemptAt: Date?
    /// 本进程是否已后台刷新过：落盘缓存再新，冷启动也后台拉一次
    /// （新强制更新 config 不等 6 小时 TTL），一进程只拉这一次。
    private var didBackgroundRefreshThisProcess = false
    /// 纯游客期间拉到的 config 被丢弃（不存不用）；本进程内随后登录／
    /// 恢复会话时，靠它强制补拉一次把 config 补上，不等 6 小时 TTL。
    private var configPendingAccountFetch = false
    /// 纯游客：未登录且从未在本设备登录过（保管库为空）。
    /// 已登录／曾登录（会话过期未清库）不算游客，config 照常存用。
    private var isPureGuest: Bool {
        !SessionManager.shared.isLoggedIn && !SessionManager.shared.hasPriorSession
    }
    private var cacheIsStale: Bool {
        guard let cachedAt = cachedAt else { return true }
        return Date().timeIntervalSince(cachedAt) > 6 * 60 * 60
    }
    private var canRetryFetch: Bool {
        guard let last = lastFetchAttemptAt else { return true }
        return Date().timeIntervalSince(last) > 15 * 60
    }

    private let cacheFileName = "beary_announcement_cache.json"
    private let cacheIOQueue = DispatchQueue(label: "beary.announcementCache.io", qos: .utility)

    private init() {
        loadPersistedCache()
    }

    private func cacheFileURL() -> URL? {
        guard let base = BearyPaths.appSupport else { return nil }
        return base.appendingPathComponent(cacheFileName)
    }

    /// 冷启动载入上次拉到的列表：文件小（公告数条）同步读即可，
    /// 呈现不等网络；过期活动公告载入时即剔除（时间窗复核），
    /// cachedAt 原样恢复，6 小时时效判断照旧走。
    private func loadPersistedCache() {
        guard let url = cacheFileURL(),
              let data = try? Data(contentsOf: url) else { return }
        let decoder = BearyJSON.decoder
        guard let snapshot = try? decoder.decode(BearyAnnouncementPersistedCache.self, from: data) else { return }
        cachedList = droppingExpired(snapshot.list)
        cachedAt = Date(timeIntervalSince1970: snapshot.cachedAt)
    }

    /// 列表与 cachedAt 打包同一 JSON 原子落盘（写临时文件再换名），
    /// 不会出现列表新、时刻旧（或反之）的撕裂状态；写盘走 IO 队列，
    /// 调用方不等。串行队列保证后拉到的不被先排队的旧写盖掉。
    private func persistCache(list: [BearyAnnouncement], at date: Date) {
        guard let url = cacheFileURL() else { return }
        let snapshot = BearyAnnouncementPersistedCache(list: list, cachedAt: date.timeIntervalSince1970)
        cacheIOQueue.async {
            let encoder = BearyJSON.encoder
            guard let data = try? encoder.encode(snapshot) else { return }
            try? FileManager.ensureDirectory(at: url.deletingLastPathComponent())
            try? data.writeAtomically(to: url)
        }
    }

    /// 时间窗复核（过期侧）：服务端已按时间窗过滤，但落盘列表会
    /// 跨进程活过 endsAt，载入／呈现／轮播取用前再剔一次过期活动
    /// 公告；未到 startsAt 的留着（呈现候选判断会拦，到了时刻
    /// 下次 checkOnLaunch 还能弹），更新后公告无时间窗、不剔。
    private func droppingExpired(_ list: [BearyAnnouncement]) -> [BearyAnnouncement] {
        let nowMs = Date.nowMs
        return list.filter { ann in
            // N95：标题与正文皆空白的公告不弹、不进轮播。
            if ann.title.nonBlank == nil, ann.content.nonBlank == nil { return false }
            if ann.isAfterUpdate { return true }
            if let end = ann.endsAt, nowMs > end { return false }
            return true
        }
    }

    /// 轮播公告页用：缓存里的最新一条有效公告（服务端已按时间窗过滤、按 created_at 倒序）。
    /// 未拉取过时返回 nil（调用方不建公告页，由 fetchList 补拉后重建）。
    func latestAnnouncement() -> BearyAnnouncement? {
        // 时间窗复核：进程活过 endsAt／未到 startsAt 的活动公告
        // 不上轮播（落盘载入时已剔过期，这里再挡进程内过期）。
        let nowMs = Date.nowMs
        return cachedList?.first { ann in
            if ann.isAfterUpdate { return true }
            if let start = ann.startsAt, nowMs < start { return false }
            if let end = ann.endsAt, nowMs > end { return false }
            return true
        }
    }

    /// 拉取公告列表（只填缓存，不弹 sheet）：轮播重建时用；失败静默。
    /// 拉到后发 .bearyAnnouncementListDidChange；回调一律主线程。
    /// 在途去重：多次调用只发一条请求，回包分发给所有等在途者。
    func fetchList(completion: (([BearyAnnouncement]?) -> Void)? = nil) {
        fetchList(forceRefresh: false, completion: completion)
    }

    /// forceRefresh=true 跳过 6 小时 TTL 真发请求（冷启动后台刷新用）；
    /// 在途去重、失败回旧缓存、15 分钟失败节流由调用方条件守着。
    private func fetchList(forceRefresh: Bool, completion: (([BearyAnnouncement]?) -> Void)?) {
        // 纯游客零外联：不发请求，只回本机缓存（旧缓存呈现仍由
        // checkOnLaunch 短路拦住，游客态不弹公告／更新）。
        if isPureGuest {
            if let completion = completion {
                let effective = cachedList.map { droppingExpired($0) }
                DispatchQueue.main.async { completion(effective) }
            }
            return
        }
        // 无缓存时失败也节流：上次尝试后 15 分钟内不重发，回 nil
        // （调用方走离线 config 判断），免得每次 viewDidAppear 都
        // 打一遍注定失败的请求。forceRefresh（每进程一次的冷启动
        // 后台刷新）不受此限，口径不变，调用方已守 canRetryFetch。
        if !forceRefresh, !canRetryFetch {
            if let completion = completion {
                let effective = cachedList.map { droppingExpired($0) }
                DispatchQueue.main.async { completion(effective) }
            }
            return
        }
        if !forceRefresh, let list = cachedList, !cacheIsStale {
            if let completion = completion {
                let effective = droppingExpired(list)
                DispatchQueue.main.async { completion(effective) }
            }
            return
        }
        if fetchInFlight {
            if let completion = completion {
                fetchWaiters.append(completion)
            }
            return
        }
        fetchInFlight = true
        lastFetchAttemptAt = Date()
        if let completion = completion {
            fetchWaiters.append(completion)
        }
        // 公开公告走无 cookie 隔离会话：已登录也不带账号 cookie，
        // 服务端无从把这次拉取关联到账号；无设备标识、无已读回传。
        BearyAPI.shared.requestPublic("/beary/api/app-announcements") { [weak self] (result: Result<BearyAnnouncementListResponse, APIError>) in
            guard let self = self else { return }
            // BearyAPI 回调不在主线程：缓存读写统一走主线程，免得与主线程
            // 的调用抢 cachedList/fetchInFlight。
            DispatchQueue.main.async {
                self.fetchInFlight = false
                let waiting = self.fetchWaiters
                self.fetchWaiters = []
                switch result {
                case .success(let response):
                    guard response.ok else {
                        let effective = self.cachedList.map { self.droppingExpired($0) }
                        waiting.forEach { $0(effective) }
                        return
                    }
                    // 纯游客只取公告：config 不存不用（更新提示与远程
                    // 开关不进游客态）；登录后靠 pending 标记补拉。
                    // 回包时已登录／曾登录则照常存（拉取途中登录也算）；
                    // 非游客成功拉到即清 pending，哪怕本回包没带 config，
                    // 免得标记残留让每次回主界面都补拉。
                    if self.isPureGuest {
                        if response.config != nil {
                            self.configPendingAccountFetch = true
                        }
                    } else {
                        if let config = response.config {
                            BearyForceUpdateCenter.shared.store(config: config)
                        }
                        self.configPendingAccountFetch = false
                    }
                    let effective = self.droppingExpired(response.list)
                    let fetchedAt = Date()
                    self.cachedList = effective
                    self.cachedAt = fetchedAt
                    self.persistCache(list: effective, at: fetchedAt)
                    BearyBroadcast.post(name: .bearyAnnouncementListDidChange, object: nil)
                    waiting.forEach { $0(effective) }
                case .failure:
                    // 弱网/失败静默：有旧缓存先回旧缓存（公告不丢、
                    // config 不动），没有才回 nil，下次再拉。
                    let effective = self.cachedList.map { self.droppingExpired($0) }
                    waiting.forEach { $0(effective) }
                }
            }
        }
    }

    /// 开发者模式重弹：清已读与构建结算基线后立即重拉重弹。
    /// 只在开发者模式页调用；无公告时静默（与启动口径一致）。
    func devReplay(from presenter: UIViewController) {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: shownIdsKey)
        let current = currentBuild()
        if current > 1 {
            defaults.set(current - 1, forKey: lastBuildKey)
            defaults.set(current - 1, forKey: lastRunBuildKey)
        }
        fetchList(forceRefresh: true) { [weak self, weak presenter] list in
            guard let self = self, let presenter = presenter,
                  let list = list else { return }
            self.tryPresent(list: list, from: presenter)
        }
    }

    /// 启动时调用（chrome viewDidAppear veil 已去时、veil 揭开完成时各一处；
    /// 拉取每进程只发一次，重复调用直接用缓存再试呈现）。
    /// 拉取失败静默，不弹、不记状态，下次启动再拉。
    func checkOnLaunch(from presenter: UIViewController) {
        // 主界面出现后才调用（veil 揭开／viewDidAppear，见调用方），
        // 拉取全程异步、失败静默，不挡启动。纯游客零外联直接短路
        // （见下）；已登录／曾登录照常，远程配置只做提示、
        // 不锁本地读写。
        if isPureGuest {
            // 纯游客零外联：清旧 config 后直接返回——不拉公告、不拉
            // 远程 config、不弹公告／更新提示。登录后下一次
            // checkOnLaunch 再补拉（configPendingAccountFetch 不再需要
            // 游客期标记，登录态本身即补拉条件）。
            BearyForceUpdateCenter.shared.clearStoredConfig()
            return
        }
        if let list = cachedList {
            // 有缓存（含冷启动刚从盘上载入的）先按缓存呈现、不等网络：
            // 强制/柔性更新优先，弹了更新就不弹公告。
            presentUpdateOrAnnouncement(list: droppingExpired(list), from: presenter)
            // 后台刷新（缓存过期、或本进程冷启动首刷）：拉到新 config/新公告后
            // 再试呈现一次（更新仍优先）；已有 modal 在上时两边
            // 守卫都会拦下，不叠弹。失败回旧缓存同样再试——首试
            // 被冷启动锁/modal 挡下时这是第二次机会。
            if canRetryFetch && (cacheIsStale || !didBackgroundRefreshThisProcess
                || (configPendingAccountFetch && !isPureGuest)) {
                didBackgroundRefreshThisProcess = true
                fetchList(forceRefresh: true) { [weak self, weak presenter] refreshed in
                    guard let self = self, let presenter = presenter,
                          let refreshed = refreshed else { return }
                    self.presentUpdateOrAnnouncement(list: refreshed, from: presenter)
                }
            }
            return
        }
        fetchList { [weak self, weak presenter] list in
            guard let self = self, let presenter = presenter else { return }
            guard let list = list else {
                // 弱网/失败静默：公告不弹、不记状态，下次启动再拉；但强制/柔性
                // 更新按上次拉到的 config 离线判断（从没拉到过则放行）。
                // 纯游客不吃 config，失败即静默结束，连离线更新提示也不弹。
                if !self.isPureGuest {
                    BearyForceUpdateCenter.shared.tryPresentUpdate(from: presenter, announcements: self.cachedList ?? [])
                }
                return
            }
            // 在线拉到（含刚存下的新 config）：先试强制/柔性更新，
            // 弹了更新就不弹公告——此前成功分支只弹公告，config
            // 存了却从不呈现，强制更新在线永远弹不出来。
            self.presentUpdateOrAnnouncement(list: list, from: presenter)
        }
    }

    /// 呈现优先级统一入口：强制/柔性更新 > 公告。tryPresentUpdate
    /// 返回 true（已弹出更新 UI）时不再弹公告；被冷启动锁/modal
    /// 挡下返回 false 时公告侧守卫同样会拦，不记状态、下次再试。
    /// 纯游客跳过更新提示、只弹公告（config 本就不存，离线旧值
    /// 也不许在游客态生效——如退出登录并清库后回到纯游客）。
    private func presentUpdateOrAnnouncement(list: [BearyAnnouncement], from presenter: UIViewController) {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self, weak presenter] in
                guard let self = self, let presenter = presenter else { return }
                self.presentUpdateOrAnnouncement(list: list, from: presenter)
            }
            return
        }
        if !isPureGuest,
           BearyForceUpdateCenter.shared.tryPresentUpdate(from: presenter, announcements: list) {
            return
        }
        tryPresent(list: list, from: presenter)
    }

    private func currentBuild() -> Int {
        let raw = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        return Int(raw) ?? 0
    }

    private func shownIds() -> Set<Int> {
        Set(UserDefaults.standard.array(forKey: shownIdsKey) as? [Int] ?? [])
    }

    private func tryPresent(list: [BearyAnnouncement], from presenter: UIViewController) {
        // BearyAPI 回调不在主线程，呈现一律回主线程。
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self, weak presenter] in
                guard let self = self, let presenter = presenter else { return }
                self.tryPresent(list: list, from: presenter)
            }
            return
        }
        // 冷启动锁还挂着、或已有 modal 在上时不弹：不记状态，下次启动
        // （或下次 viewDidAppear）再试，避免公告被锁屏/引导盖住后直接丢触发。
        guard !BearyAppLockManager.shared.isColdLocked,
              presenter.presentedViewController == nil else { return }
        let current = currentBuild()
        // R13-3/4：构建号结算拆成两本账——
        // · lastRunBuildKey：上次实际运行的构建号，每次走到这里都记当前构建号；
        // · lastBuildKey：更新跨越的结算基线，只在更新后公告展示、或无候选但列表
        //   已有本构建号目标时才推进到当前构建号。
        // 旧口径只用 lastBuildKey、缺失时回落 current：旧版启动时列表为空就从不
        // 记旧构建号，升级后基线回落成当前构建号，目标为新构建号的更新公告永不弹；
        // 且活动公告一弹就把 lastBuildKey 写成当前构建号，同版更新公告随即被烧掉。
        // 新口径：首次检测到升级（上次运行构建号 < 当前）时，把升级起点记进
        // lastBuildKey 并保留到结算为止——公告晚发布时下次启动仍按起点判断；
        // 全新安装（从无上次运行构建号）时基线仍是当前构建号，更新后公告不弹。
        let previousRunBuild = UserDefaults.standard.object(forKey: lastRunBuildKey) as? Int
        if UserDefaults.standard.object(forKey: lastBuildKey) == nil,
           let previous = previousRunBuild, previous < current {
            UserDefaults.standard.set(previous, forKey: lastBuildKey)
        }
        let lastBuild = UserDefaults.standard.object(forKey: lastBuildKey) as? Int ?? current
        UserDefaults.standard.set(current, forKey: lastRunBuildKey)
        let nowMs = Date.nowMs
        let shown = shownIds()
        let candidate = list.first { ann in
            guard !shown.contains(ann.id) else { return false }
            if ann.isAfterUpdate {
                // 更新后：本地有过上一构建号、本次跨过目标构建号才弹；
                // target_build 为空时退化为“构建号变了就弹”。
                // 全新安装（无上一构建号）时 lastBuild 即当前构建号，
                // 跨越条件天然不成立，更新后公告不弹。
                guard lastBuild != current else { return false }
                if let target = ann.targetBuild {
                    return lastBuild < target && current >= target
                }
                return true
            }
            // 特殊活动：服务端已按时间窗过滤，客户端再按本地时钟复核一次。
            if let start = ann.startsAt, nowMs < start { return false }
            if let end = ann.endsAt, nowMs > end { return false }
            return true
        }
        // 无待弹公告：只有列表里已有一条本构建号的更新后公告时才结算；
        // 公告还没发布（装包后、发布前启动过一次）时不结算，留着等公告
        // 发布后再弹——否则本次构建号会被提前记为已结算，该包公告永不弹
        // （130 包实证：公告晚于装包发布，首启即烧掉了本次跨越）。
        guard let ann = candidate else {
            let hasCurrentTarget = list.contains { $0.isAfterUpdate && ($0.targetBuild ?? Int.max) == current }
            if hasCurrentTarget {
                UserDefaults.standard.set(current, forKey: lastBuildKey)
            }
            return
        }
        // B18：先弹、确认 present 真发起了再记已展示——呈现守卫
        // 吞掉时不记，下次 viewDidAppear 还能再试，不烧公告。
        guard BearyAnnouncementSheet.show(from: presenter, announcement: ann) else { return }
        var nextShown = shown
        nextShown.insert(ann.id)
        UserDefaults.standard.set(Array(nextShown), forKey: shownIdsKey)
        // R13-4：只有更新后公告才结算构建号跨越；活动公告只记自己的展示 id，
        // 不动 lastBuildKey——否则同版更新公告会被先弹的活动公告烧掉。
        if ann.isAfterUpdate {
            UserDefaults.standard.set(current, forKey: lastBuildKey)
        }
    }
}
