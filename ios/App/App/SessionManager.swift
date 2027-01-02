import Foundation

extension Notification.Name {
    /// Plus 态翻转广播；userInfo["isPlus"] 为新值。/me 回包落定
    /// （applyRefreshMeResult）与 RevenueCat 权益缓存翻转时发；
    /// 各页按需订阅（回收站到期通知订阅后强制重排）。
    static let bearyPlusStatusChanged = Notification.Name("bearyPlusStatusChanged")
}

// ===== 会话管理（第一阶段；批一删网页同步）=====
// 原生侧独占 teddy_session（Domain=.teddyhn.com，30 天，HttpOnly），走共享 HTTPCookieStorage：
// 批一之前网页登录/退出还要与 WK 同步 cookie，批一 App 不再含网页视图，同步函数整段删掉，
// 只剩原生侧：refreshMe 恢复登录态、logout 清服务端会话与本地 cookie。
// 401 只清原生用户态，不动 cookie（避免误踢尚有效的登录态）。
// G26：refreshMe 网络失败时不按游客处理——置 authUnknown 并回调
// onNetworkUnstable（容器接“网络不稳定，请稍后再试”提示），currentUser 保持旧值。
// 5-29：5xx 与解析失败同此口径（同样未证实游客），4xx（除 401 外）与业务码沿旧口径。
// 回调一律回主线程发，界面层不用再 dispatch。

final class SessionManager {
    static let shared = SessionManager()

    /// 注销待清理标记（opt-B21）：旧版注销成功先落标记再清本地，
    /// 窗口内杀 App 后下次冷启动（本单例首次访问）补清，清完删标记。
    /// 单桶定版（2026-12-15）后新注销只删服务器、不再落此标记
    /// （见 BearySettingsViewControllerDelete.confirmDeleteAccount）；
    /// 本分支只为旧版升级兼容保留：旧标记一次性补清后自删，勿删。
    private static let pendingDeletionKey = "beary_pending_account_deletion_id"

    func markPendingAccountDeletion(accountId: Int) {
        UserDefaults.standard.set(accountId, forKey: Self.pendingDeletionKey)
    }

    func clearPendingAccountDeletion() {
        UserDefaults.standard.removeObject(forKey: Self.pendingDeletionKey)
    }

    /// 审计 C4：currentUser 跨线程读写锁——写仍收敛主线程（见下 runOnMain
    /// 注释），但 isCurrentAuthSession 等只读判断任意线程可调，后台读与
    /// 主线程写并发时会读到旧值（stale read；Swift ARC 下不野指针）。
    /// 读写同锁、每次访问各自加锁解锁；API 形状不变（仍 private(set)），
    /// 调用方一字不动。写法同 BearyImageLoader.currentAccountId（第七轮 #6）。
    private let currentUserLock = NSLock()
    // Cancellation only. It never grants Plus. Background MCP readers must
    // see a denial even if /me has already recovered in the same login.
    private var mcpRevision = UUID()
    var mcpSessionRevision: UUID { currentUserLock.withLock { mcpRevision } }
    // Nonwaiting last step of a suspended MCP ACK. A setter may be waiting
    // on the row fence while holding this lock, so contention must deny.
    func submitIfCurrentMCPRevision(_ revision: UUID, accountId: Int, _ start: () -> Bool) -> Bool {
        guard currentUserLock.try() else { return false }
        defer { currentUserLock.unlock() }
        guard mcpRevision == revision, _currentUser?.id == accountId,
              !_authUnknown, !_cloudSessionExpired, _identityResolved else { return false }
        return start()
    }
    private var _currentUser: MeUser?
    private(set) var currentUser: MeUser? {
        get {
            currentUserLock.lock()
            defer { currentUserLock.unlock() }
            return _currentUser
        }
        set {
            currentUserLock.lock()
            defer { currentUserLock.unlock() }
            if _currentUser?.id != newValue?.id {
                if _currentUser != nil,let root = BearyPaths.appSupport {
                    DAVStageOwner.switchingOwner(root)
                }
                BearyPeoplePublicationFence.shared.retirePreparedRow(ownerChanged: true)
            }
            if _currentUser?.id != newValue?.id || _currentUser?.plus != newValue?.plus
                || _currentUser?.plusFree != newValue?.plusFree || _currentUser?.plusUntil != newValue?.plusUntil {
                mcpRevision = UUID()
            }
            _currentUser = newValue
        }
    }
    var isLoggedIn: Bool { currentUser != nil }
    /// Plus 态唯一真值：走统一门 BearyPlusGate.isRealPlus（Li 2026-11-30 定版
    /// 真实 Plus 口径：plus／plusFree／plusUntil 三字段派生，含 TF 24 小时
    /// 测试权益；开发者覆盖仍走 effectivePlus）。全仓 Plus 判定都应读这里，
    /// 不再各处拼 effectivePlus(currentUser?.plus == true)。
    var isPlus: Bool { BearyPlusGate.isRealPlus(user: currentUser) }
    /// 本地免登（2026-12-07 Li 定）：未登录时本地分桶（草稿／图片等）用的账号 id。
    /// 服务端用户 id 恒为正数，-1 永不撞号；登录后 setAccount 迁移时把 -1 桶并入真号桶。
    static let localAccountId = BearyGuestLANIdentity.accountId
    /// 是否曾在本设备登录过（保管库非空）。显式退出会清库，401 不清。
    /// 未登录且从未登录过时，401 只是“无会话”，不是“会话丢了”，不弹登录门。
    var hasPriorSession: Bool { BearyAccountVault.shared.loadSingle() != nil }
    /// 确认纯本地游客共享判定（16 主要4/一般5/轻微10）：无当前
    /// 用户、保管库无会话、无有效 cookie——本机从未登录过，
    /// 身份无需发 /me 证实，导出/权益刷新等一律按游客本地走，
    /// 不吃 401、不弹登录门。各处不再各拼一份判定。
    var isConfirmedLocalGuest: Bool {
        currentUser == nil && !hasPriorSession && !hasCachedSession
    }
    /// 新的本机身份服务还要求会话不是未知或已失效。
    /// 不替代服务自身的 owner、撤销、发布、支付或权限证明。
    var isConfirmedLocalGuestForServices: Bool {
        isConfirmedLocalGuest && !authUnknown && !cloudSessionExpired
    }
    /// 64 包反馈修（第 17 项）：本地有效会话 cookie（teddy_session 且未过期）——
    /// 首帧缓存态依据，同步读存储、不发网络；后台 refreshMe 验出 401 才切游客态。
    /// 注意：只判断 cookie 存在与过期，不证明服务端会话仍有效，401 回来即纠正。
    var hasCachedSession: Bool {
        let store = HTTPCookieStorage.shared
        return (store.cookies ?? []).contains { cookie in
            cookie.name == "teddy_session" && self.isBearyCookie(cookie)
                && (cookie.expiresDate == nil || cookie.expiresDate! > Date())
        }
    }
    /// 401 时调用（界面层可接登录页；默认只清用户）。
    var onUnauthorized: (() -> Void)?
    /// 用户变化时调用（登录/退出/刷新后）。
    var onUserChanged: ((MeUser?) -> Void)?

    /// G26：最近一次 refreshMe 是否因“登录态未知”而未证实游客。
    /// 401 不走这里（401 由 api.onUnauthorized 清用户态、走游客路径）；
    /// 网络失败、5xx、解析失败置 true，成功或 401 后清零。顶栏/操作处
    /// 见到 authUnknown 为真时，须给“网络不稳定，请稍后再试”式提示，
    /// 不得直接按游客处理（接线归容器 lane，本文件只提供状态与回调；
    /// 失败时 currentUser 保持旧值不动，同样不得按游客渲染）。
    /// 5-29：5xx 与解析失败与网络失败同口径（同置未知、同调
    /// onNetworkUnstable），仍不按游客处理、不弹登录页。
    private var offlineCleanupRevision: UUID?
    private var _authUnknown = false
    private(set) var authUnknown: Bool {
        get { currentUserLock.withLock { _authUnknown } }
        set {
            currentUserLock.withLock {
                offlineCleanupRevision = nil
                _authUnknown = newValue
                if newValue { mcpRevision = UUID() }
            }
        }
    }
    /// 云端会话已过期（401/封禁）：只标云端失效待重登，本地用户态
    /// 与本地数据保留，不切游客桶、不自动弹登录（纯本地定版）。
    /// refreshMe 成功确认用户或显式退出时清零。
    private var _cloudSessionExpired = false
    private(set) var cloudSessionExpired: Bool {
        get { currentUserLock.withLock { _cloudSessionExpired } }
        set {
            currentUserLock.withLock {
                _cloudSessionExpired = newValue
                if newValue { mcpRevision = UUID() }
            }
        }
    }
    /// 账号隔离：最近一次 /me 是否已回包确认过身份。成功（含 success(nil)
    /// 的游客确认）与 authFailure（封禁/踢下线/过期，清态即确认未登录）
    /// 均算确认；网络/5xx/解析失败/业务码/取消不算，身份仍未知。
    /// 时间线/广场首帧凭它区分“已确认游客”与“身份未知”——后者绝不
    /// 渲染 lastKnownUserId 桶（冷启动登 demo 号却看到自己号数据的根因）。
    private var _identityResolved = false
    private(set) var identityResolved: Bool {
        get { currentUserLock.withLock { _identityResolved } }
        set {
            currentUserLock.withLock {
                _identityResolved = newValue
                if !newValue { mcpRevision = UUID() }
            }
        }
    }
    /// G26：网络失败时的回调（容器可接 toast；默认不弹登录页）。
    var onNetworkUnstable: (() -> Void)?

    private let api = BearyAPI.shared
    /// Read-only local authentication generation for asynchronous UI projections.
    var currentAuthEpoch: Int { api.authEpoch }

    /// TF 早期支持认领终局标记（按账号）：服务端回 granted／already／
    /// ineligible／claimed_by_other／closed 任一终局即落标记，本机
    /// 不再重复认领；网络失败／服务端未上线不落，下次启动再试。
    private static let testFlightClaimDoneKey = "beary_tf_lifetime_claim_done_user_ids"
    /// 本进程已尝试认领的账号，防 refreshMe 高频调用重复发请求。
    private var testFlightClaimAttempted: Set<Int> = []

    /// 账号隔离 3 号：登录代际。每次权威登录态变迁（显式退出、401 清态、
    /// refreshMe 成功且用户 id 变化）+1；refreshMe 回包与 BearyAPI 的 401
    /// 回调只认当前代际，过期回包一律丢弃，不得覆盖当前态。
    // Writers remain main-thread serialized; LAN/readers may sample on a
    // background queue. Keep every access to the generation synchronized.
    private let sessionGenerationLock = NSLock()
    private var _sessionGeneration = 0
    private var sessionGeneration: Int {
        get {
            sessionGenerationLock.lock()
            defer { sessionGenerationLock.unlock() }
            return _sessionGeneration
        }
        set {
            sessionGenerationLock.lock()
            defer { sessionGenerationLock.unlock() }
            BearyPeoplePublicationFence.shared.retirePreparedRow()
            _sessionGeneration = newValue
            // Recheck the live attempt on main after the mutation. A delayed
            // notification must never cancel a newer owner's device prompt.
            DispatchQueue.main.async { BearyAppLockManager.shared.retireStaleAuthentication() }
        }
    }
    /// 会话代次只读口径：磁盘快照读取时校验——与账号 id 一起构成账号+会话
    /// 双重校验；代次推进（退出/401/换号）即旧会话快照失效。快照保存时记下
    /// 当时代次，读取时比对，不一致即弃用（r17 首屏快照；r17-C1 月历快照
    /// 见 BearyCalendarSnapshotStore.load）。各缓存自带的进程内静态
    /// generations 字典只能拦 purge 前的旧读写，拦不住跨会话的旧快照，
    /// 故读盘回包必须以此代次为准。
    var currentSessionGeneration: Int { sessionGeneration }
    /// refreshMe 请求序号：每次调用 +1，回包只认最新一次，旧请求回包
    /// （含成功与 401 映射的 success(nil)）直接丢弃、不调 completion。
    /// 显式退出时同样 +1（见 signOutLocally），使退出时在途的旧 /me
    /// 成功回包被 seq 守卫丢弃，不得把旧用户写回。
    private var meSeq = 0
    /// Authority and waiters are owned by the exact isolated /me flight.
    private typealias MeWaiter = (Result<MeUser?, APIError>) -> Void
    private var meFlights = BearyMeFlightRegistry<MeWaiter>()
    private var meCredentialObservation = BearyMeCredentialObservation(token: nil)
    private var storedMeCredential: BearyMeConfirmedCredential?
    private var confirmedMeCredential: BearyMeConfirmedCredential? {
        get { currentUserLock.withLock { storedMeCredential } }
        set {
            currentUserLock.withLock {
                if storedMeCredential != newValue { mcpRevision = UUID() }
                storedMeCredential = newValue
            }
            BearyPaths.requestRestoreRetry()
        }
    }

    // Recheck the installed credential without exporting it into queued work.
    func confirmsCleanupOwner(_ id: Int, revision: UUID, scope: BearyTombstonePropagation.CleanupScope) -> Bool {
        let local = id == Self.localAccountId
        let cookie = currentSessionCookie()
        if local {
            guard cookie == nil, api.authAccountId == nil,
                  BearyAccountVault.shared.confirmsNoStoredOwner() else { return false }
        } else {
            guard let cookie, !cookie.value.isEmpty, cookie.expiresDate.map({ $0 > Date() }) ?? true,
                  api.authAccountId == id else { return false }
        }
        return currentUserLock.withLock {
            guard mcpRevision == revision, !_cloudSessionExpired else { return false }
            if local { return !_authUnknown && _currentUser == nil && storedMeCredential == nil && restoredBinding == nil }
            guard _currentUser?.id == id else { return false }
            return scope.accepts(id, installed: cookie?.value, confirmed: storedMeCredential,
                                 restored: restoredBinding, resolved: _identityResolved,
                                 unknown: _authUnknown, expired: _cloudSessionExpired,
                                 networkOnly: offlineCleanupRevision == revision)
        }
    }

    // One binding for local handoff and cleanup. Retire queued requests
    // under the same lock even if an A-B-A change restores identical bytes.
    private var restoredBinding: (accountId: Int, token: String)?
    private var restoredLocalProfileBinding: (accountId: Int, token: String)? {
        get { currentUserLock.withLock { restoredBinding } }
        set {
            currentUserLock.withLock {
                if restoredBinding?.accountId != newValue?.accountId || restoredBinding?.token != newValue?.token {
                    mcpRevision = UUID()
                }
                restoredBinding = newValue
            }
            BearyPaths.requestRestoreRetry()
        }
    }

    /// 账号隔离改造：会话状态写回统一到主线程。本类所有公开入口
    /// （refreshMe/signOutLocally）只在主
    /// 线程执行：非主线程调用时整段重派到主线程再跑（主队列 FIFO 保序）；
    /// 所有网络回调（fetchMe、隔离预检、隔离登出、401 回调）先跳回主线
    /// 程再写 currentUser/authUnknown/sessionGeneration/meSeq。
    /// 此前只有 notifyUserChanged 走了主线程，回调本体直接写状态——后台
    /// 线程与主线程双写是本改造要收掉的口。读方（各页读 currentUser）
    /// 不动；meSeq/userId/epoch 守卫全部保留，见各方法内注释。
    private func runOnMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }

    private init() {
        meCredentialObservation = BearyMeCredentialObservation(token: currentSessionToken())
        // 注销待清理补清（opt-B21）：标记在、说明上次注销窗口内杀了
        // App，冷启动先补清该账号本地数据，清完删标记。
        let pendingId = UserDefaults.standard.integer(forKey: Self.pendingDeletionKey)
        if pendingId > 0 {
            clearLocalDataForDeletedAccount(accountId: pendingId)
            UserDefaults.standard.removeObject(forKey: Self.pendingDeletionKey)
        }
        api.onUnauthorized = { [weak self] in
            guard let self = self else { return }
            // 401 回调来自 BearyAPI 回包后台线程：先回主线程再清态，
            // 不得在后台直接写 currentUser/sessionGeneration。
            // r25-3：触发时先拍账号与代次——回主线程前登录态可能已变
            // （退出/重登），主线程块里再核对一次，变了就丢弃
            // 本次清态，旧 401 不得清掉新账号的态。
            let triggerEpoch = self.api.authEpoch
            let triggerAccountId = self.api.authAccountId
            self.runOnMain {
                let liveToken = self.currentSessionToken()
                let triggerCurrent = triggerEpoch == self.api.authEpoch
                    && triggerAccountId == self.api.authAccountId
                let genuineLoss = BearyMeCredentialObservation.shouldExpireLostSession(
                    previousToken: self.meCredentialObservation.token, nextToken: liveToken,
                    requestAccountId: triggerAccountId, localAccountId: self.currentUser?.id,
                    triggerStillCurrent: triggerCurrent, unauthorized: true)
                // A replacement token is not the old account's expiry.
                // A genuinely missing token may expire its preserved owner;
                // observation already advanced authority, so do not twice.
                if self.observeMeCredential(liveToken) {
                    if genuineLoss {
                        self.expireCloudSession(token: nil, authorityAlreadyInvalidated: true, resolveExpiry: true)
                    }
                    return
                }
                guard triggerCurrent, self.currentUser != nil || self.hasPriorSession else { return }
                self.expireCloudSession(token: liveToken, authorityAlreadyInvalidated: false, resolveExpiry: false)
            }
        }
    }

    private func notifyUserChanged(_ user: MeUser?) {
        BearyPaths.requestRestoreRetry()
        DispatchQueue.main.async { [weak self] in self?.onUserChanged?(user) }
    }

    private func notifyUnauthorized(token: String?) {
        let epoch = api.authEpoch
        let generation = sessionGeneration
        DispatchQueue.main.async { [weak self] in
            guard let self, token == self.currentSessionToken(), epoch == self.api.authEpoch,
                  generation == self.sessionGeneration, self.cloudSessionExpired else { return }
            self.onUnauthorized?()
        }
    }

    private func notifyNetworkUnstable(token: String?) {
        let epoch = api.authEpoch
        let generation = sessionGeneration
        DispatchQueue.main.async { [weak self] in
            guard let self, token == self.currentSessionToken(), epoch == self.api.authEpoch,
                  generation == self.sessionGeneration else { return }
            self.onNetworkUnstable?()
        }
    }

    /// Main-thread credential observation. Preserve the local cached user
    /// and journal; do not present the old user as authority for a new token.
    @discardableResult
    private func observeMeCredential(_ token: String?) -> Bool {
        guard meCredentialObservation.update(token) else { return false }
        confirmedMeCredential = nil
        restoredLocalProfileBinding = nil
        identityResolved = false
        sessionGeneration &+= 1
        meSeq &+= 1
        api.bumpAuthEpoch()
        api.setAuthAccountId(nil)
        return true
    }

    /// Privileged settings can require a live, freshly confirmed /me
    /// credential, independently from a restored offline local profile.
    func hasCurrentConfirmedMeCredential(accountId: Int, epoch: Int) -> Bool {
        guard Thread.isMainThread, identityResolved, !cloudSessionExpired,
              currentUser?.id == accountId, api.authAccountId == accountId,
              api.authEpoch == epoch, let credential = confirmedMeCredential else { return false }
        return credential.matches(accountId: accountId, token: currentSessionToken())
    }

    /// Only an already confirmed legacy session may fetch an absent quote.
    /// Return its transient token for the existing isolated request path; never
    /// restore a cached login, use guest credentials or persist a new token.
    func confirmedLegacyQuoteToken(accountId: Int, epoch: Int) -> String? {
        guard Thread.isMainThread, accountId > 0, !authUnknown,
              let cookie = currentSessionCookie(), !cookie.value.isEmpty,
              cookie.expiresDate.map({ $0 > Date() }) ?? true,
              hasCurrentConfirmedMeCredential(accountId: accountId, epoch: epoch),
              confirmsMCPCredential(cookie.value, accountId: accountId, epoch: epoch) else { return nil }
        return cookie.value
    }

    /// Also bind the exact cookie observed by MCP, not a second jar read.
    func confirmsMCPCredential(_ token: String, accountId: Int, epoch: Int) -> Bool {
        hasCurrentConfirmedMeCredential(accountId: accountId, epoch: epoch)
            && confirmedMeCredential?.matches(accountId: accountId, token: token) == true
    }

    /// Handoff may use a locally restored profile only when the installed
    /// credential still matches its recorded owner. Never use an unbound
    /// cached user during a replacement credential's first /me.
    func handoffLocalOwner() -> Int? {
        guard Thread.isMainThread else { return nil }
        if isConfirmedLocalGuest { return Self.localAccountId }
        guard let id = currentUser?.id, let token = currentSessionToken() else { return nil }
        if confirmedMeCredential?.matches(accountId: id, token: token) == true { return id }
        if restoredLocalProfileBinding?.accountId == id,
           restoredLocalProfileBinding?.token == token { return id }
        return nil
    }

    // Presentation only. Never feed the nickname into the credential snapshot,
    // diary author metadata or a /me response.
    var localPresentationUser: MeUser? {
        BearyLocalDisplayName.presenting(currentUser, owner: handoffLocalOwner())
    }

    private func expireCloudSession(token: String?, authorityAlreadyInvalidated: Bool, resolveExpiry: Bool) {
        let wasExpired = cloudSessionExpired
        cloudSessionExpired = true
        authUnknown = false
        if resolveExpiry { identityResolved = true }
        if BearyMeCredentialObservation.shouldAdvanceEpochOnExpiry(
            wasExpired: wasExpired, authorityAlreadyInvalidated: authorityAlreadyInvalidated) {
            meSeq &+= 1
            api.bumpAuthEpoch()
        }
        if !wasExpired { notifyUnauthorized(token: token) }
    }

    private var usesMeScreenshotSeed: Bool {
        BearyDevPreviewState.networkSimulation == .offline
            && BearyDevPreviewState.screenshotSeedMeJSON != nil
    }

    private func currentMeScope(token: String?) -> BearyMeRequestScope {
        BearyMeRequestScope(token: token, epoch: api.authEpoch, generation: sessionGeneration,
                            sequence: meSeq, usesScreenshotSeed: usesMeScreenshotSeed)
    }

    func refreshMe(completion: ((Result<MeUser?, APIError>) -> Void)? = nil) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.refreshMe(completion: completion) }
            return
        }
        let cookie = currentSessionCookie()
        let token: String? = cookie.flatMap { $0.value.isEmpty ? nil : $0.value }
        observeMeCredential(token)
        if meFlights.append(completion, matching: currentMeScope(token: token)) { return }

        // The prior waiters belong to their own credential. A replacement
        // can start immediately; its waiters cannot be consumed by the old
        // flight's late response.
        let retired = meFlights.replace(with: nil)
        if token == nil, !usesMeScreenshotSeed, isConfirmedLocalGuest {
            authUnknown = false
            identityResolved = true
            completion?(.success(nil))
        } else {
            let expiresAtMs = cookie?.expiresDate.map { $0.timeIntervalSince1970 * 1000 }
            startMeRequest(token: token, expiresAtMs: expiresAtMs,
                           waiters: completion.map { [$0] } ?? [])
        }
        for waiter in retired { waiter(.failure(.cancelled)) }
    }

    private func startMeRequest(token: String?, expiresAtMs: Double?, waiters: [MeWaiter]) {
        meSeq &+= 1
        let scope = currentMeScope(token: token)
        meFlights.replace(with: .init(scope: scope, previousUserId: currentUser?.id,
                                      expiresAtMs: expiresAtMs, waiters: waiters))
        // Even nil means an explicitly anonymous isolated request; a
        // just-installed shared cookie cannot supply a different identity.
        api.fetchMeForAuthority(scope) { [weak self] result in
            DispatchQueue.main.async {
                guard let self, let active = self.meFlights.take(matching: scope) else { return }
                let liveToken = self.currentSessionToken()
                let wasCurrent = scope == self.currentMeScope(token: scope.token)
                    && self.api.authAccountId == active.previousUserId
                let unauthorized: Bool
                switch result {
                case .success(nil), .failure(.authFailure), .failure(.unauthorized): unauthorized = true
                default: unauthorized = false
                }
                let genuineLoss = BearyMeCredentialObservation.shouldExpireLostSession(
                    previousToken: scope.token, nextToken: liveToken, requestAccountId: active.previousUserId,
                    localAccountId: self.currentUser?.id, triggerStillCurrent: wasCurrent, unauthorized: unauthorized)
                let changed = self.observeMeCredential(liveToken)
                guard scope == self.currentMeScope(token: liveToken) else {
                    if changed, genuineLoss {
                        self.expireCloudSession(token: nil, authorityAlreadyInvalidated: true, resolveExpiry: true)
                    } else if changed, liveToken != nil { self.refreshMe() }
                    for waiter in active.waiters { waiter(.failure(.cancelled)) }
                    return
                }
                let verified: Result<MeUser?, APIError>
                if case .success(let user?) = result,
                   (user.id ?? 0) <= 0 || !scope.canResolveAuthenticatedUser {
                    // Anonymous/malformed replies cannot create authority.
                    verified = .failure(.decoding(NSError(domain: "BearyAPI", code: -1, userInfo: nil)))
                } else {
                    verified = result
                }
                self.applyRefreshMeResult(verified, previousUserId: active.previousUserId,
                                          scope: scope, expiresAtMs: active.expiresAtMs) { drained in
                    let deliveredEpoch = self.api.authEpoch
                    let deliveredGeneration = self.sessionGeneration
                    // A waiter can itself sign out or trigger a new refresh.
                    // Recheck the credential and authority for each delivery.
                    for waiter in active.waiters {
                        let finalToken = self.currentSessionToken()
                        let replaced = self.observeMeCredential(finalToken)
                        if replaced, finalToken != nil { self.refreshMe() }
                        let accepted = scope.token == finalToken
                            && scope.usesScreenshotSeed == self.usesMeScreenshotSeed
                            && deliveredEpoch == self.api.authEpoch
                            && deliveredGeneration == self.sessionGeneration
                        waiter(accepted ? drained : .failure(.cancelled))
                    }
                    // Even a background refresh with no waiters must retire
                    // authority if the cookie changed during application.
                    let finalToken = self.currentSessionToken()
                    if self.observeMeCredential(finalToken), finalToken != nil { self.refreshMe() }
                }
            }
        }
    }

    /// RevenueCat 身份同步（2026-12-11 全替）：登录态变迁后把 beary 账号 id
    /// 绑到 RevenueCat（游客回匿名）。幂等，id 不变不重复调。
    private func syncRevenueCatIdentity() {
        BearyRevenueCat.shared.syncIdentity(userId: currentUser?.id)
    }

    /// TF 早期支持永久 Plus 认领（2026-12-21 Li 定）：已登录且
    /// 来源还不是 testflight、本机未落终局标记时，交 AppTransaction
    /// JWS 给服务端验签判定（TF 期 environment=Sandbox；直升商店
    /// 版靠 originalPurchaseDate 早于认领截止）。资格由服务端定，
    /// App 不自报渠道。认领成功后刷一次 /me，Plus 态与来源文案
    /// 以服务端回包为准；失败静默，下次启动再试，不打扰用户。
    private func claimTestFlightLifetimeIfNeeded(user: MeUser) {
        guard let userId = user.id, user.plusSource != "testflight" else { return }
        let done = UserDefaults.standard.array(forKey: Self.testFlightClaimDoneKey) as? [Int] ?? []
        guard !done.contains(userId), !testFlightClaimAttempted.contains(userId) else { return }
        testFlightClaimAttempted.insert(userId)
        api.claimTestFlightLifetime { [weak self] resp in
            DispatchQueue.main.async {
                guard let self, let status = resp?.status else { return }
                let terminal = ["granted", "already", "ineligible", "claimed_by_other", "closed"]
                guard terminal.contains(status) else { return }
                var ids = UserDefaults.standard.array(forKey: Self.testFlightClaimDoneKey) as? [Int] ?? []
                if !ids.contains(userId) {
                    ids.append(userId)
                    UserDefaults.standard.set(ids, forKey: Self.testFlightClaimDoneKey)
                }
                if status == "granted" || status == "already" {
                    self.refreshMe()
                }
            }
        }
    }

    /// 两页取态收口（Plus 状态判定共享入口）：走已有 refreshMe
    ///（在途合并，不另发 /me），回包按统一门 BearyPlusGate 并集口径派生
    /// isPlus（RevenueCat 权益或服务端 plus／plusFree／plusUntil 三字段，
    /// 任一为真即 Plus）；值翻转时广播 bearyPlusStatusChanged
    /// （userInfo["isPlus"] 为新值）。
    /// - effectivePlus 为 nil = 本次未取到（失败／取消／已登录但三字段未确认
    ///   且 RevenueCat 也无权益），
    ///   调用方按各自守卫处理：景深页保留旧值（fail-open），编辑资料页按旧口径
    ///   记 meFetchFailed。
    /// - user 原样透传：编辑资料页取 id；未登录（user 为 nil）时按非 Plus 计
    ///   （completion(false, nil)），与旧口径一致。
    func refreshPlusStatus(completion: @escaping (_ effectivePlus: Bool?, _ user: MeUser?) -> Void) {
        // RevenueCat 权益与 /me 并行刷新：翻转广播统一由
        // applyRefreshMeResult（/me 落定）与 RevenueCat 缓存应用处发，
        // 本处不再重复广播。纯游客冷启动延后 configure，进 Plus/
        // 登录相关页走到这里时补配（幂等）。
        BearyRevenueCat.configure()
        BearyRevenueCat.shared.refreshEntitlement()
        refreshMe { [weak self] result in
            guard let self else { completion(nil, nil); return }
            switch result {
            case .success(let user):
                // 真实 Plus 口径走统一门；未登录（user 为 nil）按非 Plus 计；
                // 已登录但三字段都缺（未确认）按未取到计，调用方保留旧值。
                guard let user else {
                    completion(false, nil)
                    return
                }
                // 三字段未确认且 RevenueCat 无权益才算未取到；任一来源
                // 已确认 Plus 时直接回统一门并集结果，不等另一边。
                if BearyPlusGate.realPlusState(user: user) == nil
                    && !BearyPlusGate.isRealPlus(user: user) {
                    completion(nil, user)
                    return
                }
                let plus = BearyPlusGate.isRealPlus(user: user)
                completion(plus, user)
            case .failure:
                completion(nil, nil)
            }
        }
    }

    /// refreshMe 回包的主线程应用体（原回调本体原样挪入，只补
    /// setAuthAccountId 两处：成功立账号、authFailure 清账号；其余
    /// 分流、meSeq/userId/epoch 守卫一字不动）。
    private func applyRefreshMeResult(_ result: Result<MeUser?, APIError>, previousUserId: Int?,
                                      scope: BearyMeRequestScope, expiresAtMs: Double?,
                                      completion: ((Result<MeUser?, APIError>) -> Void)?) {
        // Read the local value at delivery, including edits during /me.
        let localResult = result.map { response in
            response.map { BearyLocalDisplayName.retainingLocalProfile($0, current: self.currentUser) }
        }
        switch localResult {
        case .success(let user) where user == nil && previousUserId != nil:
            // /me 401 被映射为 success(nil)：此前有用户时这是会话
            // 过期，不是游客确认——保留本地用户态，只标云端过期。
            self.expireCloudSession(token: scope.token, authorityAlreadyInvalidated: false, resolveExpiry: true)
            // Keep the existing offline profile result for its own token,
            // including a restored profile, without authorizing cloud use.
            let knownOwner = confirmedMeCredential?.matches(accountId: previousUserId, token: scope.token) == true
                || (restoredLocalProfileBinding?.accountId == previousUserId
                    && restoredLocalProfileBinding?.token == scope.token && scope.token != nil)
            completion?(.success(knownOwner ? self.currentUser : nil))
        case .success(let user):
            // Plus 翻转广播的旧值（本地化批1止血）：普通 refreshMe 此前
            // 不广播翻转，回收站到期通知等订阅方只能等 refreshPlusStatus
            // 或 RevenueCat 事件才重排；本处统一在 /me 落定后比对广播。
            let previousPlus = self.isPlus
            let revenueCatWasActive = BearyRevenueCat.shared.hasSyncedEntitlement
                && BearyRevenueCat.shared.isPlusActive
            self.authUnknown = false
            if user != nil { self.cloudSessionExpired = false }
            self.identityResolved = true
            // 用户 id 变化即权威登录态变迁：先应用新态，再推代际，
            // 使此前在途请求的 401 回调（BearyAPI 侧 epoch 校验）失效。
            if user?.id != previousUserId {
                self.currentUser = user
                self.sessionGeneration += 1
                self.api.bumpAuthEpoch()
                self.api.setAuthAccountId(user?.id)
            } else {
                self.currentUser = user
                self.api.setAuthAccountId(user?.id)
            }
                // 单账号快照使用原请求的已证明 token 与响应用户；
                // 不拿后来共享 cookie 替换它。
                if let user, let credential = scope.confirmedCredential(for: user.id),
                   self.currentSessionToken() == credential.token {
                    // The isolated request and its decoded response prove
                    // the pairing. Never re-read another cookie as the
                    // token to persist under this response owner.
                    self.confirmedMeCredential = credential
                    self.restoredLocalProfileBinding = nil
                    _ = BearyAccountVault.shared.save(user: user, token: credential.token,
                                                      tokenExpiresAtMs: expiresAtMs)
                } else {
                    self.confirmedMeCredential = nil
                    self.restoredLocalProfileBinding = nil
                }
                let notifiedEpoch = self.api.authEpoch
                let notifiedGeneration = self.sessionGeneration
                DispatchQueue.main.async { [weak self] in
                    guard let self, notifiedEpoch == self.api.authEpoch,
                          notifiedGeneration == self.sessionGeneration,
                          scope.token == self.currentSessionToken(),
                          scope.usesScreenshotSeed == self.usesMeScreenshotSeed else { return }
                    self.onUserChanged?(user)
                }
                if scope.token == self.currentSessionToken() { self.syncRevenueCatIdentity() }
                // 新态已确认（游客／三字段有结论／RevenueCat 有权益）且与
                // 旧值不同才广播；三字段未知且无权益时不广播假的非 Plus，
                // 等后续确认。切号清 RevenueCat 缓存时 syncIdentity 已
                // 广播过 false（revenueCatWasActive 且新态非 Plus），不重发。
                let newPlus = self.isPlus
                let plusStateKnown = user == nil
                    || BearyPlusGate.realPlusState(user: user) != nil
                    || newPlus
                if scope.token == self.currentSessionToken(), plusStateKnown, newPlus != previousPlus,
                   !(revenueCatWasActive && !newPlus) {
                    BearyBroadcast.post(name: .bearyPlusStatusChanged, object: nil, userInfo: ["isPlus": newPlus])
                }
                completion?(.success(user))
                if let user, scope.token == self.currentSessionToken(),
                   self.identityResolved, !self.cloudSessionExpired {
                    self.claimTestFlightLifetimeIfNeeded(user: user)
                }
            case .failure(let e):
                switch e {
                case .network:
                    // G26：网络失败≠未登录：标记未知并给提示路径，
                    // currentUser 保持旧值，不按游客处理。
                    currentUserLock.withLock {
                        let eligible = (!_authUnknown || offlineCleanupRevision == mcpRevision)
                            && !_cloudSessionExpired && _currentUser?.id == previousUserId
                            && BearyTombstonePropagation.CleanupScope.boundNetworkFailure(
                                e, owner: previousUserId, requestToken: scope.token,
                                confirmed: storedMeCredential, restored: restoredBinding)
                        _authUnknown = true
                        mcpRevision = UUID()
                        offlineCleanupRevision = eligible ? mcpRevision : nil
                    }
                    self.notifyNetworkUnstable(token: scope.token)
                case .unauthorized:
                    // fetchMe 已把无 reason 的 401 映射为 success(nil)，此处理论上到不了；
                    // 万一到达，按已证实的游客处理并清未知标记。
                    self.authUnknown = false
                    self.identityResolved = true
                case .authFailure:
                    // 封禁/踢下线只剥夺云端能力，本地数据与用户态
                    // 保留（纯本地定版）；原因经 completion 透传。
                    self.authUnknown = false
                    self.identityResolved = true
                    if previousUserId != nil {
                        self.expireCloudSession(token: scope.token, authorityAlreadyInvalidated: false, resolveExpiry: true)
                    }
                case .cancelled:
                    break
                case .http(let status, _):
                    // 5-29：5xx 同网络失败口径——置未知并给轻提示（容器
                    // onNetworkUnstable 的 toast，不弹登录页）；4xx（/me
                    // 除 401 外的异常码）沿旧口径：不置未知、不提示，
                    // 只保持旧用户态不动。
                    if status >= 500 {
                        self.authUnknown = true
                        self.notifyNetworkUnstable(token: scope.token)
                    }
                case .decoding:
                    // 5-29：解析失败同样未证实游客（体已到但解不出，不能
                    // 反推会话过期），与网络失败同口径给轻提示。
                    self.authUnknown = true
                    self.notifyNetworkUnstable(token: scope.token)
                case .server(_, _), .notFound:
                    // 业务码 / 404 同样未证实游客：保持旧用户态不动，
                    // 不置未知、不弹登录页（沿旧口径）。
                    break
                }
                completion?(.failure(e))
            }
        }

    /// An explicit local edit supersedes the legacy name. Do not duplicate
    /// it in the credential vault or publish it as diary author metadata.
    func applyEditedProfile(localNameChanged: Bool, handle: String, avatarDataURL: String?) {
        guard var user = currentUser else { return }
        var changed = false
        if localNameChanged {
            user.displayName = nil
            changed = true
        }
        if user.handle != handle {
            user.handle = handle
            changed = true
        }
        if let avatarValue = avatarDataURL, user.avatar != avatarValue {
            user.avatar = avatarValue
            changed = true
        }
        guard changed else { return }
        currentUser = user
        snapshotCurrentAccount()
        notifyUserChanged(user)
    }

    /// 显式退出：服务端会话已清后调（登出接口成功后），清本地用户态并通知界面。
    /// 同步递增 meSeq：在途旧 /me 成功回包到达时 seq 已变、被守卫丢弃，
    /// 不得把旧用户写回（登录路径本就靠 refreshMe 调用递增，不动）。
    /// 2026-12-10 Li 定：退出只清保管库凭据，本机日记、回收站、图片缓存、
    /// 快照缓存、草稿全部保留，重登同一账号即回；注销仍走删除流程，不走这里。
    func signOutLocally() {
        // 主线程收敛：非主线程调用整段重派主线程再跑。
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.signOutLocally() }
            return
        }
        // 显式退出才清保管库：本函数只走显式登出路径（登录页 performLogout、
        // 容器登出、注销后清理），401 清态走 init 里的 onUnauthorized 内联
        // 分支、不调本函数，故 401 不删保管库 token，重登时仍能用它恢复。
        if let id = currentUser?.id {
            // r25-7：保管库删除失败不静默吞掉——标记该凭据不可恢复
            // （冷启动不再把它当有效账号），退出流程继续。
            if !BearyAccountVault.shared.remove(userId: id) {
                _ = BearyAccountVault.shared.markUnrecoverable(userId: id)
            }
        }
        // 退出不清日记（2026-12-10 Li 定）：本机数据全留，只清凭据。
        // 冷启动桶提示仍清掉，避免下次冷启动先画旧号桶。
        BearyLocalBucket.forgetUserId()
        sessionGeneration += 1
        meSeq += 1
        api.bumpAuthEpoch()
        api.setAuthAccountId(nil)
        confirmedMeCredential = nil
        restoredLocalProfileBinding = nil
        meCredentialObservation = BearyMeCredentialObservation(token: currentSessionToken())
        let wasPlus = isPlus
        currentUser = nil
        authUnknown = false
        cloudSessionExpired = false
        notifyUserChanged(nil)
        syncRevenueCatIdentity()
        // 登出立即广播 Plus 失效：服务端授予的 Plus 不走 RevenueCat
        // 清缓存广播，只靠 onUserChanged 时已打开的页面可能留旧门态。
        if wasPlus != isPlus {
            BearyBroadcast.post(name: .bearyPlusStatusChanged, object: nil, userInfo: ["isPlus": isPlus])
        }
    }

    /// 注销成功后清本机该账号数据（流程断点审计 C8-5＋本地化
    /// 批4支14 逐项补齐）：日记桶（活盘/staging/.bak/同步状态）、
    /// 草稿与草稿图、日记本与封面、冲突快照、收藏标记、语音与
    /// 转录 sidecar（同在 beary_voice_<id>）、草稿／日记文件附件、
    /// 本人搜索 FTS 索引、模板、日历快照、统计／照片索引缓存、
    /// 编辑检查点、详情/搜索/个人页磁盘缓存（正文快照，走各自
    /// purge 的代次屏障，排队中的写不会把已清缓存写回来）、该
    /// 账号图片/实况磁盘缓存桶、小组件快照（归属该账号才擦）、
    /// 本地通知（归属该账号的待发送与已送达）。
    /// 共享媒体（icloud-media 内容寻址）按归属选择性清：只删该
    /// 账号引用且其他桶不再引用的哈希，不整清误伤游客／其他
    /// 账号的本地唯一字节；归属不明的孤儿字节保留。
    /// 只走注销路径；退出登录不清日记、不清缓存的口径不变
    /// （signOutLocally 不调本函数）。
    /// 用户自己 iCloud 里的数据不在此清，注销 toast 文案已按此收口，
    /// 不再说全部删除。
    func clearLocalDataForDeletedAccount(accountId: Int) {
        BearyLocalDisplayName.removeAccountName(accountId)
        // 单桶（2026-12-15）：注销只删服务器账号与登录态，本地日记
        // 不动（日记不认账号）。这里只清账号资产：转录同意/额度、
        // 小组件与本地通知归属、资料缓存、MCP key 元数据缓存与
        // 去重记录、旧按账号分桶的最近搜索残留键（单桶现行
        // 键随日记留本机）。清本机日记走设置里独立的
        // 「清除本机数据」（Face ID＋二次确认），与注销是两个动作。
        _ = SproutLocal.clear(owner: accountId)
        BearyWidgetSnapshotWriter.purgeForDeletedAccount(accountId: accountId)
        BearyLocalNotifications.shared.purgeForDeletedAccount(accountId: accountId)
        UserDefaults.standard.removeObject(forKey: "beary_transcript_consent_v1_\(accountId)")
        let remainingPrefix = "beary_transcript_remaining_\(accountId)_"
        for key in UserDefaults.standard.dictionaryRepresentation().keys where key.hasPrefix(remainingPrefix) {
            UserDefaults.standard.removeObject(forKey: key)
        }
        BearyProfileCache.purge(bucket: "\(accountId)")
        BearyProfileCache.purgeViewerBuckets(viewerId: accountId)
        // MCP 账号资产（第三轮审计第 15 项）：key 元数据缓存文件
        // （含用户起的 key 名）失效删除、去重记录整键删除；旧按
        // 账号分桶的最近搜索键精确删除（防 id 前缀误伤）。
        BearyMCPKeyMetadataCache.invalidate(accountId: accountId)
        BearyMCPCommandSync.clearExecutedForDeletedAccount(accountId: accountId)
        UserDefaults.standard.removeObject(forKey: "bearyRecentSearches_\(accountId)")
    }

    /// 注销共享媒体可删集：扫 Application Support 顶层条目里的
    /// JSON 文本抽 64 位内容哈希——顶层名带该账号 id 的算该账号
    /// 引用，其余（游客桶、其他账号桶、无账号维度文件）算保护
    /// 引用；可删 = 该账号引用 − 保护引用。媒体目录本身
    /// （icloud-media／media-rescue，文件名即哈希）与二进制桶
    /// （语音／附件／草稿图）不扫：前者扫了会把全部哈希算成
    /// 保护引用、一个都删不掉，后者不含哈希引用文本。单文件
    /// 超过上限跳过（宁可留孤儿，不卡注销主线程太久）。
    private static func deletedAccountMediaHashes(base: URL, accountId: Int) -> Set<String> {
        let fm = FileManager.default
        let topLevel = fm.fileNames(in: base)
        var owned: Set<String> = []
        var protectedHashes: Set<String> = []
        let idToken = "_\(accountId)"
        for name in topLevel {
            if name == "icloud-media" || name == "media-rescue" { continue }
            let url = base.appendingPathComponent(name)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            // 该账号条目：名中带 _<id> 且其后不是数字（防 id 前缀
            // 误伤更长 id 的桶，如注销 12 扫到 _123 的桶）。
            let isOwned = Self.nameBelongsToAccount(name, idToken: idToken)
            let scanned = Self.contentHashes(inJSONUnder: url, isDirectory: isDir.boolValue)
            if isOwned {
                owned.formUnion(scanned.hashes)
            } else {
                // 保护集扫不全（超限文件跳过）时宁可一个不删，
                // 不拿半截保护集去删其他桶仍引用的字节。
                guard scanned.complete else { return [] }
                protectedHashes.formUnion(scanned.hashes)
            }
        }
        return owned.subtracting(protectedHashes)
    }

    private static func nameBelongsToAccount(_ name: String, idToken: String) -> Bool {
        var searchStart = name.startIndex
        while let range = name.range(of: idToken, range: searchStart..<name.endIndex) {
            let after = range.upperBound
            if after == name.endIndex || !name[after].isNumber {
                return true
            }
            searchStart = range.upperBound
        }
        return false
    }

    /// 递归抽 JSON 文件文本里的 64 位小写十六进制串（内容哈希
    /// 引用形态）；只读 .json，非 JSON 与超限文件跳过。
    private static func contentHashes(inJSONUnder url: URL, isDirectory: Bool) -> (hashes: Set<String>, complete: Bool) {
        let fm = FileManager.default
        var files: [URL] = []
        if isDirectory {
            if let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) {
                for case let file as URL in enumerator where file.pathExtension == "json" {
                    files.append(file)
                }
            }
        } else if url.pathExtension == "json" {
            files.append(url)
        }
        var hashes: Set<String> = []
        var complete = true
        let maxBytes = 32 * 1024 * 1024
        for file in files {
            guard let size = fm.fileSize(at: file), size <= Int64(maxBytes),
                  let data = try? Data(contentsOf: file) else {
                complete = false
                continue
            }
            let text = String(decoding: data, as: UTF8.self)
            var run = ""
            for ch in text {
                if ch.isHexDigit && !ch.isUppercase {
                    run.append(ch)
                } else {
                    // 只认恰好 64 位的整串；更长的十六进制串不是
                    // 内容哈希引用，不从中间截 64 位误认。
                    if run.count == 64 { hashes.insert(run) }
                    run = ""
                }
            }
            if run.count == 64 { hashes.insert(run) }
        }
        return (hashes, complete)
    }

    /// 第七轮审计 03：登出回包是否仍属于当前账号。两条登出入口（设置页
    /// logoutButtonTapped、容器 vc.onLogout）发起登出时捕获账号 ID＋authEpoch，
    /// 回包先调本方法：两者均与当前一致才返回 true；退出/401 任一都会
    /// 推进 epoch，账号 ID 是第二道比对。false 时调用方不得清 cookie、不得调
    /// signOutLocally、不得走退出后 UI，改调 purgeLocalState(forAccountId:)
    /// 定向清发起账号。只读判断，任意线程可调（currentUser 读写经
    /// currentUserLock 保护，写仍收敛主线程；authEpoch 走串行队列读）。
    func isCurrentAuthSession(accountId: Int?, epoch: Int) -> Bool {
        guard let accountId = accountId, let currentId = currentUser?.id else { return false }
        return accountId == currentId && epoch == api.authEpoch
    }

    /// 第七轮审计 03：登出回包账号绑定——发起账号已切走时的定向清理。
    /// 只清发起账号自己的保管库项；本机日记、缓存一律保留
    /// （2026-12-10 Li 定：退出不清日记），不碰当前账号、不清共享 cookie、
    /// 不翻转登录态、不 bump 代次；冷启动桶提示（forgetUserId）也不清——
    /// 当前账号仍在，提示仍有效。
    /// 服务端会话已由登出 POST 清掉，本地残留的死 token 仍按原账号定向删掉。
    /// 须在主线程调用（两条登出入口的回调
    /// 本就先回主线程）；非主线程重派主线程再跑，与 signOutLocally 同口径。
    func purgeLocalState(forAccountId id: Int) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.purgeLocalState(forAccountId: id) }
            return
        }
        BearyAccountVault.shared.remove(userId: id)
    }
    /// 登出回包共享骨架（第十九遍扫查第 2 条；容器 vc.onLogout 用）：发起时捕获账号 ID＋authEpoch → BearyAPI.logout →
    /// 回主线程 → isCurrentAuthSession 校验；已不是发起账号只定向清发起账号
    /// （purgeLocalState，不碰当前号、不清 cookie、不做退出后 UI）；否则把清态
    /// 动作（清 cookie＋本地退出）递给成功回调，由调用方决定何时执行——容器
    /// 放进淡出动画里执行；失败跑调用方的失败动作（容器是 toast「退出失败，请重试」）。
    /// 注意：设置页已改乐观退出（确认弹窗＋登出队列），不走本骨架。
    /// 注意：调用方页面若已释放，成功／失败回调不跑，但清态（或定向清）仍执行——
    /// 服务端会话已登出，本地态不应因页面消失而残留（原两处页面释放即整段丢弃）。
    static func performLogoutResponse(
        onSuccess: @escaping (_ clearState: @escaping () -> Void) -> Void,
        onFailure: @escaping () -> Void
    ) {
        let accountId = SessionManager.shared.currentUser?.id
        let epoch = BearyAPI.shared.authEpoch
        BearyAPI.shared.logout { result in
            DispatchQueue.main.async {
                switch result {
                case .success:
                    guard SessionManager.shared.isCurrentAuthSession(accountId: accountId, epoch: epoch) else {
                        if let accountId = accountId {
                            SessionManager.shared.purgeLocalState(forAccountId: accountId)
                        }
                        return
                    }
                    let clearState = {
                        SessionManager.shared.clearLocalCookies()
                        SessionManager.shared.signOutLocally()
                    }
                    onSuccess(clearState)
                case .failure:
                    onFailure()
                }
            }
        }
    }

    private func isBearyCookie(_ cookie: HTTPCookie) -> Bool {
        // 严格匹配：去前导点、大小写规范化后，仅 == teddyhn.com 或以 .teddyhn.com 结尾。
        // contains 会误伤 evilteddyhn.com / teddyhn.com.evil.com；正常 Cookie 的
        // domain 正是 teddyhn.com 或 .teddyhn.com 两种形态，不会被误伤。
        var domain = cookie.domain.lowercased()
        while domain.hasPrefix(".") {
            domain.removeFirst()
        }
        return domain == "teddyhn.com" || domain.hasSuffix(".teddyhn.com")
    }

    /// 冷启动快照先行恢复（2026-11-04）：同步、无网络，供容器在首帧前调用。
    /// 背景：冷启动时 currentUser 为空，要等 /me 回包（首屏信号或 3 秒兜底 +
    /// 网络往返）才翻已登录，窗口期内点“我的”、点赞、发日记都会被拦住等它；
    /// 弱网/断网时 /me 回不来，窗口期更长，体感即“明明登录了却显示没登录”。
    /// 本方法用钥匙串保管库里的账号快照先把已登录态立起来，门控与首帧
    /// 立即按已登录走；后台 /me 仍按原口径校验，401 时走原有清态路径
    /// （快照是旧信息，纠正以服务端为准），网络失败时按 G26 口径保持旧态。
    /// 单账号（2026-12-07 多账号切换去掉）：库里恒一只，旧库若有多条由
    /// loadSingle 留最近一条、删其余。活 cookie 在手时只认 token 完全一致
    /// 的账号；无 cookie 时直接取库里唯一的账号（token 未过期才用），
    /// 并把它的 token 装回共享 cookie 桶（使后续请求与 /me 能用它）。
    /// 只设内存态 currentUser + 请求账号标识，不发 onUserChanged——首帧翻转
    /// 与数据刷新仍由后台 /me 回包走原口径，避免首帧双刷新；容器在调用点
    /// 另行藏登录钮、切草稿/图片桶。
    /// token 已过期的快照不选：过期会话 /me 必 401，选了也只会闪一下已登录
    /// 又掉回游客，不如直接走游客首帧等 /me。
    /// 必须在主线程调用（viewDidLoad 即主线程）；非主线程返回 nil，
    /// 调用方按原口径走游客首帧，/me 仍会校验。
    @discardableResult
    func restoreCachedUserFromVault() -> MeUser? {
        guard Thread.isMainThread else { return nil }
        if let current = currentUser { return current }
        let vault = BearyAccountVault.shared
        guard let account = vault.loadSingle() else { return nil }
        let nowMs = Date().timeIntervalSince1970 * 1000
        let tokenAlive: Bool = {
            guard let exp = account.tokenExpiresAtMs else { return true }
            return exp > nowMs
        }()
        var needsCookieInstall = false
        let liveCookie: HTTPCookie? = {
            guard let cookie = currentSessionCookie(), !cookie.value.isEmpty else { return nil }
            if let exp = cookie.expiresDate, exp <= Date() { return nil }
            return cookie
        }()
        if let cookie = liveCookie {
            // 活 cookie 在手时只认 token 完全一致的账号；库里没有也绝不
            // 拿别的账号 token 覆盖它（例如网页登录后 App 内尚无快照时，
            // 覆盖会把活会话换成错号；此时返回 nil 走原口径，/me 会用活
            // cookie 自己恢复并顺带快照）。
            guard account.token == cookie.value && !account.unrecoverable else { return nil }
        } else {
            guard tokenAlive && !account.unrecoverable else { return nil }
            needsCookieInstall = true
        }
        if needsCookieInstall {
            installSessionCookie(token: account.token, expiresDate: account.tokenExpiresAtMs.map { Date(millisecondsSince1970: $0) })
        }
        guard currentSessionToken() == account.token else { return nil }
        observeMeCredential(account.token)
        confirmedMeCredential = nil
        restoredLocalProfileBinding = (accountId: account.userId, token: account.token)
        // Plus 三字段从保管库快照回填（本地化批1止血）：冷启动 /me 回包前
        // Plus 态不再恒未知，回收站保留期／到期通知按真实档位走。到期以
        // plusUntil 为准：已过期（非永久阈值）时 plus／plusFree 一并按
        // false 回填，不拿过期快照冒充 Plus；旧记录无快照时三字段仍 nil
        // （未知），门控侧 fail-safe 按 90 天不真删，等 /me 确认。
        var restoredPlus = account.plus
        var restoredPlusFree = account.plusFree
        var restoredPlusUntil = account.plusUntil
        if let until = account.plusUntil, until < BearyPlusGate.permanentPlusUntilMs, Double(until) <= nowMs {
            restoredPlus = false
            restoredPlusFree = false
        }
        // 离线宽限界（本地化批3 G）：快照确认时刻超 7 天、且无
        // 未过期／永久 plusUntil 撑着时，三字段按未知回填——
        // 不拿陈旧 plus=true 无限期冒充 Plus。未知态回收站仍
        // 按 90 天 fail-safe 不真删，功能门宽限判定同样超期
        // 不放行，等 /me 确认后按真实档位走。
        let graceAlive = BearyPlusGate.snapshotWithinGrace(
            plus: account.plus, plusUntil: account.plusUntil,
            plusFree: account.plusFree, plusSavedAtMs: account.plusSavedAtMs,
            nowMs: nowMs)
        let untilAlive = account.plusUntil.map {
            $0 >= BearyPlusGate.permanentPlusUntilMs || Double($0) > nowMs
        } ?? false
        if (account.plus == true || account.plusFree == true) && !graceAlive && !untilAlive {
            restoredPlus = nil
            restoredPlusFree = nil
            restoredPlusUntil = nil
        }
        let user = MeUser(id: account.userId, email: account.email, displayName: account.displayName, handle: account.handle, avatar: account.avatarURL, coverVer: nil, createdAt: nil, plus: restoredPlus, plusUntil: restoredPlusUntil, plusFree: restoredPlusFree, plusSource: account.plusSource, isAdmin: nil, serialId: nil)
        self.currentUser = user
        self.authUnknown = false
        self.api.setAuthAccountId(user.id)
        return user
    }

    /// 当前会话 cookie（共享存储里唯一的 teddy_session）。
    private func currentSessionCookie() -> HTTPCookie? {
        let store = HTTPCookieStorage.shared
        return (store.cookies ?? []).first { cookie in
            cookie.name == "teddy_session" && isBearyCookie(cookie)
        }
    }

    /// 把一枚 token 写回共享 cookie 桶（先清旧 beary cookie，再建新 cookie；
    /// domain/path 与服务端 Set-Cookie 口径一致：.teddyhn.com / / / Secure）。
    private func installSessionCookie(token: String, expiresDate: Date?) {
        clearLocalCookies()
        var properties: [HTTPCookiePropertyKey: Any] = [
            .domain: ".teddyhn.com",
            .path: "/",
            .name: "teddy_session",
            .value: token,
            .secure: true,
        ]
        if let expiresDate = expiresDate {
            properties[.expires] = expiresDate
        }
        if let cookie = HTTPCookie(properties: properties) {
            BearyPeoplePublicationFence.shared.retirePreparedRow(ownerChanged: true)
            HTTPCookieStorage.shared.setCookie(cookie)
        }
    }

    /// Ordinary profile snapshots may update only a pairing already
    /// proven by an isolated /me; the restored profile remains local-only.
    func snapshotCurrentAccount() {
        guard let user = currentUser, let credential = confirmedMeCredential,
              let cookie = currentSessionCookie(),
              credential.matches(accountId: user.id, token: cookie.value) else { return }
        let expiresMs = cookie.expiresDate.map { $0.timeIntervalSince1970 * 1000 }
        _ = BearyAccountVault.shared.save(user: user, token: credential.token, tokenExpiresAtMs: expiresMs)
    }

    /// 当前会话 token（共享桶里的 teddy_session 值，供导出钉住凭据用；
    /// 导出一律用隔离请求，不经本值以外的共享 cookie）。
    /// 主线程调用（设置页导出按钮在主线程）；后台调用方不得用它拼请求。
    func currentSessionToken() -> String? {
        let value = currentSessionCookie()?.value
        return (value?.isEmpty == false) ? value : nil
    }

    /// 清共享存储里的 beary cookie（显式退出用；401 过期不用它）。
    func clearLocalCookies() {
        let store = HTTPCookieStorage.shared
        for c in (store.cookies ?? []) where isBearyCookie(c) {
            if c.name == "teddy_session" {
                BearyPeoplePublicationFence.shared.retirePreparedRow(ownerChanged: true)
            }
            store.deleteCookie(c)
        }
    }
}
