import Foundation

extension Notification.Name {
    /// Plus 态翻转广播；userInfo["isPlus"] 为新值。refreshPlusStatus 在
    /// /me 回包派生值与旧值不同时发；各页按需订阅（本批三页仍按各自
    /// 出现／加载时机刷新，见 NOTES）。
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

    /// 注销待删除时间戳的 UserDefaults 键（全局键，不按账号分桶）。
    /// 写入：设置页提交注销后；清除：登录成功（注销取消）与切号时。
    static let pendingDeleteAtKey = "bearyPendingDeleteAt"

    /// 审计 C4：currentUser 跨线程读写锁——写仍收敛主线程（见下 runOnMain
    /// 注释），但 isCurrentAuthSession 等只读判断任意线程可调，后台读与
    /// 主线程写并发时会读到旧值（stale read；Swift ARC 下不野指针）。
    /// 读写同锁、每次访问各自加锁解锁；API 形状不变（仍 private(set)），
    /// 调用方一字不动。写法同 BearyImageLoader.currentAccountId（第七轮 #6）。
    private let currentUserLock = NSLock()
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
            _currentUser = newValue
        }
    }
    var isLoggedIn: Bool { currentUser != nil }
    /// Plus 态唯一真值：走统一门 BearyPlusGate.isRealPlus（Li 2026-11-30 定版
    /// 真实 Plus 口径：plus／plusFree／plusUntil 三字段派生，含 TF 24 小时
    /// 测试权益；开发者覆盖仍走 effectivePlus）。全仓 Plus 判定都应读这里，
    /// 不再各处拼 effectivePlus(currentUser?.plus == true)。
    var isPlus: Bool { BearyPlusGate.isRealPlus(user: currentUser) }
    /// 游客模式（只读）：用户在登录页点“先逛逛”进入的无账号浏览态，只能看公开日记。
    /// 持久化在 UserDefaults（bearyGuestMode）：重开 App 恢复游客态，FAB 继续隐藏；
    /// 登录成功与显式退出时清零（登录用户正常显示 FAB）。退出后重进游客走 enterGuestMode
    /// 重新置真，不靠旧标记残留。
    /// 游客态与未登录态的区别：未登录可能是会话过期等被动状态，游客是用户主动选的浏览态；
    /// 容器据此决定顶栏（只留登录）、FAB（隐藏）、受限动作（走登录提示 Sheet 而非直弹登录页）。
    var isGuestMode: Bool {
        get { UserDefaults.standard.bool(forKey: Self.guestModeDefaultsKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.guestModeDefaultsKey) }
    }
    /// 游客模式的 UserDefaults 键（见 isGuestMode）。
    private static let guestModeDefaultsKey = "bearyGuestMode"
    /// 添加账号守卫的落盘键（2026-11-28：守卫只活内存，杀 App 即丢；落盘份
    /// 只存 user id＋token＋过期时间，与内存抓拍同字段）。
    private static let pendingAccountAddDefaultsKey = "bearyPendingAccountAddSession"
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
    private(set) var authUnknown: Bool = false
    /// 账号隔离：最近一次 /me 是否已回包确认过身份。成功（含 success(nil)
    /// 的游客确认）与 authFailure（封禁/踢下线/过期，清态即确认未登录）
    /// 均算确认；网络/5xx/解析失败/业务码/取消不算，身份仍未知。
    /// 时间线/广场首帧凭它区分“已确认游客”与“身份未知”——后者绝不
    /// 渲染 lastKnownUserId 桶（冷启动登 demo 号却看到自己号数据的根因）。
    private(set) var identityResolved: Bool = false
    /// G26：网络失败时的回调（容器可接 toast；默认不弹登录页）。
    var onNetworkUnstable: (() -> Void)?

    private let api = BearyAPI.shared

    /// 账号隔离 3 号：登录代际。每次权威登录态变迁（显式退出、401 清态、
    /// refreshMe 成功且用户 id 变化）+1；refreshMe 回包与 BearyAPI 的 401
    /// 回调只认当前代际，过期回包一律丢弃，不得覆盖当前态。
    private var sessionGeneration = 0
    /// 会话代次只读口径：磁盘快照读取时校验——与账号 id 一起构成账号+会话
    /// 双重校验；代次推进（退出/401/换号）即旧会话快照失效。快照保存时记下
    /// 当时代次，读取时比对，不一致即弃用（r17 首屏快照；r17-C1 月历快照
    /// 见 BearyCalendarSnapshotStore.load；r17-C9 心愿墙快照见
    /// BearyWishWallCache.load）。各缓存自带的进程内静态
    /// generations 字典只能拦 purge 前的旧读写，拦不住跨会话的旧快照，
    /// 故读盘回包必须以此代次为准。
    var currentSessionGeneration: Int { sessionGeneration }
    /// 第 18 轮 ⑯：切号请求序号。每次 switchToAccount 发起预检时 +1；
    /// 回包提交时须与发起时拍的值一致——并发切号时先返回的旧请求不得
    /// 覆盖后发起的新请求（后发起者胜出）；结合会话代次守卫，退出/
    /// 重登后切回原账号的迟到预检同样作废。
    private var accountSwitchSeq = 0
    /// refreshMe 请求序号：每次调用 +1，回包只认最新一次，旧请求回包
    /// （含成功与 401 映射的 success(nil)）直接丢弃、不调 completion。
    /// 显式退出时同样 +1（见 signOutLocally），使退出时在途的旧 /me
    /// 成功回包被 seq 守卫丢弃，不得把旧用户写回。
    private var meSeq = 0
    /// 在途 /me 合并（r17-C8）：refreshMe 发起后未回包前再次调用时，
    /// 不再另发一次 /me（不推 meSeq、不作废在途请求），调用方以 waiter
    /// 身份订阅同一次回包；回包到达时全体 waiter 按序收到同一结果。
    /// 邀请页等“刚登录就打开”的场景靠它不再多发 /me；显式退出/切号
    /// 仍推 meSeq，旧回包按原口径丢弃，waiter 以 .cancelled 释放、不永久挂起。
    private var meInflight = false
    private var meWaiters: [(Result<MeUser?, APIError>) -> Void] = []
    /// 第 18 轮 ⑮：在途请求的会话代次（发起时拍的 meSeq）。切号/退出
    /// 推过 meSeq 后新到的 refreshMe 不再订阅旧请求——旧回包必被 seq
    /// 守卫丢弃，订阅它只会收到 .cancelled；新代次的订阅排进
    /// mePendingWaiters，在途请求落定后立即为新代次另发一次 /me。
    private var meInflightSeq = 0
    private var mePendingWaiters: [(Result<MeUser?, APIError>) -> Void] = []

    /// 账号隔离改造：会话状态写回统一到主线程。本类所有公开入口
    /// （refreshMe/switchToAccount/removeAccount/signOutLocally）只在主
    /// 线程执行：非主线程调用时整段重派到主线程再跑（主队列 FIFO 保序）；
    /// 所有网络回调（fetchMe、隔离预检、隔离登出、401 回调）先跳回主线
    /// 程再写 currentUser/authUnknown/sessionGeneration/meSeq/isGuestMode。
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
        api.onUnauthorized = { [weak self] in
            guard let self = self else { return }
            // 401 回调来自 BearyAPI 回包后台线程：先回主线程再清态，
            // 不得在后台直接写 currentUser/sessionGeneration。
            // r25-3：触发时先拍账号与代次——回主线程前登录态可能已变
            // （切号/退出/重登），主线程块里再核对一次，变了就丢弃
            // 本次清态，旧 401 不得清掉新账号的态。
            let triggerEpoch = self.api.authEpoch
            let triggerAccountId = self.api.authAccountId
            self.runOnMain {
                guard triggerEpoch == self.api.authEpoch,
                      triggerAccountId == self.api.authAccountId else { return }
                // 401 只清登录态/会话（2026-11-10 新口径）：本地日记快照与
                // 图片缓存不再物理删——服务端仍有数据，重登后可重同步；
                // 弱网/离线时本地副本继续可看。物理清理只保留在显式退出
                // （signOutLocally）与定向登出清理（purgeLocalState）路径。
                self.sessionGeneration += 1
                // r25-3：401 清态与显式退出（signOutLocally）同口径推进
                // meSeq 与 authEpoch——此前只加 sessionGeneration，在途旧
                // /me 成功回包会凭旧 seq 重新写回旧用户并重存旧 token；
                // 补上后 401 即完整的鉴权代次变更。此修也让 #957 注释
                // “401 也会推进 epoch”的假设成立。
                self.meSeq += 1
                self.api.bumpAuthEpoch()
                self.api.setAuthAccountId(nil)
                self.currentUser = nil
                self.authUnknown = false
                self.notifyUserChanged(nil)
                self.notifyUnauthorized()
            }
        }
    }

    private func notifyUserChanged(_ user: MeUser?) {
        DispatchQueue.main.async { [weak self] in self?.onUserChanged?(user) }
    }

    private func notifyUnauthorized() {
        DispatchQueue.main.async { [weak self] in self?.onUnauthorized?() }
    }

    private func notifyNetworkUnstable() {
        DispatchQueue.main.async { [weak self] in self?.onNetworkUnstable?() }
    }

    func refreshMe(completion: ((Result<MeUser?, APIError>) -> Void)? = nil) {
        // 主线程收敛：非主线程调用整段重派主线程，meSeq 递增与后续
        // 状态写回都在主线程发生；原有调用方全是 UI 线程，本分支只防
        // 将来后台调用方，不改现行时序。
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.refreshMe(completion: completion) }
            return
        }
        // r17-C8 在途合并：已有 /me 在途时订阅同一结果，不另发请求、
        // 不推 meSeq（在途请求不被作废，旧回包丢弃口径不受影响）。
        // 第 18 轮 ⑮：只在同代次才共享——切号/退出已推过 meSeq 时，
        // 在途请求属于旧代次，旧回包必被 seq 守卫丢弃；新代次的订阅
        // 排进 mePendingWaiters，在途请求落定后立即另发一次 /me，
        // 不再让新会话的刷新只收到 .cancelled 且无请求发出。
        if meInflight {
            if let completion = completion {
                if meSeq == meInflightSeq {
                    meWaiters.append(completion)
                } else {
                    mePendingWaiters.append(completion)
                }
            }
            return
        }
        if let completion = completion { meWaiters.append(completion) }
        startMeRequest()
    }

    /// 发起一次 /me 请求（refreshMe 的起飞段；排队的新代次订阅由此复用）。
    private func startMeRequest() {
        meInflight = true
        meSeq += 1
        meInflightSeq = meSeq
        let seq = meSeq
        let previousUserId = currentUser?.id
        api.fetchMe { [weak self] result in
            guard let self = self else { return }
            // 回包先回主线程再写状态：此前回调本体在后台线程直接写
            // currentUser/authUnknown/sessionGeneration，本处收掉。
            // 完成回调同样落主线程（原调用方或已回主线程、或自己再派
            // 主线程，主线程上再派一次无害）。
            DispatchQueue.main.async {
                // 账号隔离 3 号：旧 refreshMe 回包直接丢弃（新登录后的旧请求
                // 成功回包不得把旧用户写回，旧 401 映射的 nil 也不得清掉新态）。
                guard seq == self.meSeq else {
                    // r17-C8：旧请求被新会话取代（退出/切号推过 meSeq）时，
                    // waiter 以 .cancelled 释放，不永久挂起；调用方按当前会话重定。
                    self.meInflight = false
                    let waiters = self.meWaiters
                    self.meWaiters = []
                    for waiter in waiters { waiter(.failure(.cancelled)) }
                    self.startPendingMeRequestIfNeeded()
                    return
                }
                self.applyRefreshMeResult(result, previousUserId: previousUserId, completion: { drained in
                    // r17-C8：全体 waiter 共收同一次回包；先清在途旗，
                    // waiter 内再调 refreshMe 时可正常发起新请求。
                    self.meInflight = false
                    let waiters = self.meWaiters
                    self.meWaiters = []
                    for waiter in waiters { waiter(drained) }
                    self.startPendingMeRequestIfNeeded()
                })
            }
        }
    }

    /// 在途请求落定后，若有新代次的订阅在排队，立即为它另发一次 /me。
    /// 须守 meInflight：waiter 回调里再调 refreshMe 可能已起飞新请求，
    /// 此时排队订阅留给那次请求的落定点再起飞，不覆盖它的 waiter 表。
    private func startPendingMeRequestIfNeeded() {
        guard !meInflight, !mePendingWaiters.isEmpty else { return }
        meWaiters = mePendingWaiters
        mePendingWaiters = []
        startMeRequest()
    }

    /// 两页取态收口（Plus 状态判定共享入口）：走已有 refreshMe
    ///（在途合并，不另发 /me），回包按统一门 BearyPlusGate 真实 Plus 口径派生
    /// isPlus（plus／plusFree／plusUntil 三字段，Li 2026-11-30 定版）；值翻转时
    /// 广播 bearyPlusStatusChanged（userInfo["isPlus"] 为新值）。
    /// - effectivePlus 为 nil = 本次未取到（失败／取消／已登录但三字段未确认），
    ///   调用方按各自守卫处理：景深页保留旧值（fail-open），编辑资料页按旧口径
    ///   记 meFetchFailed。
    /// - user 原样透传：编辑资料页取 id；未登录（user 为 nil）时按非 Plus 计
    ///   （completion(false, nil)），与旧口径一致。
    func refreshPlusStatus(completion: @escaping (_ effectivePlus: Bool?, _ user: MeUser?) -> Void) {
        let previous = isPlus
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
                guard let plus = BearyPlusGate.realPlusState(user: user) else {
                    completion(nil, user)
                    return
                }
                if plus != previous {
                    NotificationCenter.default.post(name: .bearyPlusStatusChanged, object: nil, userInfo: ["isPlus": plus])
                }
                completion(plus, user)
            case .failure:
                completion(nil, nil)
            }
        }
    }

    /// refreshMe 回包的主线程应用体（原回调本体原样挪入，只补
    /// setAuthAccountId 两处：成功立账号、authFailure 清账号；其余
    /// 分流、meSeq/userId/epoch 守卫一字不动）。
    private func applyRefreshMeResult(_ result: Result<MeUser?, APIError>, previousUserId: Int?, completion: ((Result<MeUser?, APIError>) -> Void)?) {
        switch result {
        case .success(let user):
            self.authUnknown = false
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
                // 游客模式结束：登录成功即不再是游客（容器随后恢复完整 chrome）。
                if user != nil {
                    self.isGuestMode = false
                }
                // 多账号快照：每次 /me 成功都把当前 cookie token 与用户信息
                // 写进钥匙串保管库（按 userId 去重）。冷启动的老单账号由此
                // 自动进列表，无需迁移；添加账号时容器 refreshMe 同样走这里，
                // 设置页添加前再显式快照一次旧号即可（见 snapshotCurrentAccount）。
                if user != nil {
                    // /me 成功即证实了当前 cookie 属于该用户：带 confirmed
                    // 覆盖（登录成功换了新 token 时正在此处落盘）。
                    self.snapshotCurrentAccount(confirmed: true)
                }
                self.notifyUserChanged(user)
                completion?(.success(user))
            case .failure(let e):
                switch e {
                case .network:
                    // G26：网络失败≠未登录：标记未知并给提示路径，
                    // currentUser 保持旧值，不按游客处理。
                    self.authUnknown = true
                    self.notifyNetworkUnstable()
                case .unauthorized:
                    // fetchMe 已把无 reason 的 401 映射为 success(nil)，此处理论上到不了；
                    // 万一到达，按已证实的游客处理并清未知标记。
                    self.authUnknown = false
                    self.identityResolved = true
                case .authFailure:
                    // 审计 P1-7：封禁/踢下线/过期——与 success(nil) 同口径清用户态
                    // （id 变化即代际推进，防在途旧请求 401 回调误踢新号），
                    // 原因与文案经 completion 透传给容器分流提示（见 SceneDelegate 冷启动处）。
                    self.authUnknown = false
                    self.identityResolved = true
                    if previousUserId != nil {
                        self.sessionGeneration += 1
                        self.api.bumpAuthEpoch()
                    }
                    self.api.setAuthAccountId(nil)
                    self.currentUser = nil
                    self.notifyUserChanged(nil)
                case .cancelled:
                    break
                case .http(let status, _):
                    // 5-29：5xx 同网络失败口径——置未知并给轻提示（容器
                    // onNetworkUnstable 的 toast，不弹登录页）；4xx（/me
                    // 除 401 外的异常码）沿旧口径：不置未知、不提示，
                    // 只保持旧用户态不动。
                    if status >= 500 {
                        self.authUnknown = true
                        self.notifyNetworkUnstable()
                    }
                case .decoding:
                    // 5-29：解析失败同样未证实游客（体已到但解不出，不能
                    // 反推会话过期），与网络失败同口径给轻提示。
                    self.authUnknown = true
                    self.notifyNetworkUnstable()
                case .server(_, _), .notFound:
                    // 业务码 / 404 同样未证实游客：保持旧用户态不动，
                    // 不置未知、不弹登录页（沿旧口径）。
                    break
                }
                completion?(.failure(e))
            }
        }

    /// 编辑资料保存成功后统一更新当前用户快照（名字 / 用户名 / 头像）：
    /// 只覆盖调用方传入的已提交值（displayName / handle 传快照里的完整当前值，
    /// avatar 只在换图时传新 dataURL、未换图传 nil 保持原值），不碰 id /
    /// 邮箱 / Plus 等其他字段；无实际变化时不发通知。随后走现行 onUserChanged
    /// 通知（容器按 id 去重：id 未变不触发换号分支，只刷新顶栏与个人页；
    /// 信息流刷新仍由编辑页容器的 onSaved 接线负责）。保管库快照同步刷新，
    /// 使设置页账号列表里的名字 / 头像不滞后。封面不在 MeUser 字段里
    /// （只有 coverVer，且 PUT 回包不下发新 ver），故这里不碰封面——封面
    /// 改动时由 finishSavingSuccess 立即调 refreshMe 同步新 ver
    /// （第八轮审计 05），不再等下一次 refreshMe。
    func applyEditedProfile(displayName: String, handle: String, avatarDataURL: String?) {
        guard var user = currentUser else { return }
        var changed = false
        if user.displayName != displayName {
            user.displayName = displayName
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
    /// 不得把旧用户写回（登录/切号路径本就靠 refreshMe 调用递增，不动）。
    /// 审计 P2-22：退出/注销时清该账号服务端派生落盘（广场快照、时间线快照、
    /// 日记缓存、回收站缓存、图片缓存）；草稿桶刻意保留——草稿是用户未发布的本地作品，退出即删
    /// 属丢数据，且草稿按账号分桶、换号不可见，留存情况在设置页账号操作卡下明示。
    func signOutLocally() {
        // 主线程收敛：非主线程调用整段重派主线程再跑。
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.signOutLocally() }
            return
        }
        // 显式退出才清保管库：本函数只走显式登出路径（登录页 performLogout、
        // 容器登出、注销后清理），401 清态走 init 里的 onUnauthorized 内联
        // 分支、不调本函数，故 401 不删任何账号的 token，切回死会话时
        // 仍能走到“重新登录”而不是列表里直接消失。
        if let id = currentUser?.id {
            // r25-7：保管库删除失败不静默吞掉——标记该凭据不可恢复
            // （冷启动不再把它当有效账号），退出流程继续。
            if !BearyAccountVault.shared.remove(userId: id) {
                _ = BearyAccountVault.shared.markUnrecoverable(userId: id)
            }
            // 推送登记：登出即清该号的已上报标记（重登后必重报；
            // 只清本号，不碰其他账号）。
            BearyPushNotifications.shared.clearLastSentToken(userId: id)
        }
        purgeImageCacheForCurrentAccount()
        purgeLocalSnapshotsForCurrentAccount()
        if let id = currentUser?.id {
            // 盲盒次数串账号修法：显式退出删该号全部盲盒桶，退出后不残留；
            // 切号不走这里（旧号桶保留、切回可复用），切号隔离靠分桶本身。
            BlindBoxState.shared.clearAccount(accountId: id)
        }
        sessionGeneration += 1
        meSeq += 1
        api.bumpAuthEpoch()
        api.setAuthAccountId(nil)
        currentUser = nil
        authUnknown = false
        isGuestMode = false
        // 显式退出后落盘守卫不得复活：清落盘份（401 不走这里，不动它）。
        clearPendingAccountAddSessionFromDisk()
        notifyUserChanged(nil)
    }

    /// 第七轮审计 03：登出回包是否仍属于当前账号。两条登出入口（设置页
    /// logoutButtonTapped、容器 vc.onLogout）发起登出时捕获账号 ID＋authEpoch，
    /// 回包先调本方法：两者均与当前一致才返回 true；切号/退出/401 任一都会
    /// 推进 epoch，账号 ID 是第二道比对。false 时调用方不得清 cookie、不得调
    /// signOutLocally、不得走退出后 UI，改调 purgeLocalState(forAccountId:)
    /// 定向清发起账号。只读判断，任意线程可调（currentUser 读写经
    /// currentUserLock 保护，写仍收敛主线程；authEpoch 走串行队列读）。
    func isCurrentAuthSession(accountId: Int?, epoch: Int) -> Bool {
        guard let accountId = accountId, let currentId = currentUser?.id else { return false }
        return accountId == currentId && epoch == api.authEpoch
    }

    /// 第七轮审计 03：登出回包账号绑定——发起账号已切走时的定向清理。
    /// 只清发起账号自己的保管库项与落盘（图片/实况缓存、日记快照、盲盒桶），
    /// 不碰当前账号、不清共享 cookie、不翻转登录态、不 bump 代次；
    /// 冷启动桶提示（forgetUserId）也不清——当前账号仍在，提示仍有效。
    /// 服务端会话已由登出 POST 清掉，本地残留的死 token 若不删会留在账号
    /// 列表里，故仍按原账号定向删掉。须在主线程调用（两条登出入口的回调
    /// 本就先回主线程）；非主线程重派主线程再跑，与 signOutLocally 同口径。
    func purgeLocalState(forAccountId id: Int) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.purgeLocalState(forAccountId: id) }
            return
        }
        BearyAccountVault.shared.remove(userId: id)
        purgeImageCache(forAccountId: id)
        purgeLocalSnapshots(forAccountId: id)
        BlindBoxState.shared.clearAccount(accountId: id)
        // 推送登记：发起账号已登出，清其已上报标记（重登后必重报）。
        BearyPushNotifications.shared.clearLastSentToken(userId: id)
    }
    /// 登出回包共享骨架（第十九遍扫查第 2 条；容器 vc.onLogout 用）：发起时捕获账号 ID＋authEpoch → BearyAPI.logout →
    /// 回主线程 → isCurrentAuthSession 校验；已切号只定向清发起账号
    /// （purgeLocalState，不碰当前号、不清 cookie、不做退出后 UI）；否则把清态
    /// 动作（清 cookie＋本地退出）递给成功回调，由调用方决定何时执行——容器
    /// 放进淡出动画里执行；失败跑调用方的失败动作（容器是 toast「退出失败，请重试」）。
    /// 注意：设置页已改乐观退出（确认弹窗＋登出队列），不走本骨架。服务端登出本身的分路（当前号 logout vs
    /// 非当前号 logoutWithToken）是刻意分叉，不动；switchAccount／removeAccount
    /// 各走自己的单一入口，不走本骨架。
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


    /// 账号隔离 4 号：显式退出清态时清掉该账号的图片缓存（内存全清 +
    /// 该账号磁盘目录删除）。切换账号（不退出）不走这里，旧账号磁盘保留、
    /// 仅由容器 setAccount 切键 + 清内存，见 SceneDelegate onUserChanged。
    private func purgeImageCacheForCurrentAccount() {
        guard let id = currentUser?.id else {
            // 无当前账号时仍清共享 URLCache（旧行为）；账号定向缓存无账号可清。
            URLCache.shared.removeAllCachedResponses()
            return
        }
        purgeImageCache(forAccountId: id)
    }

    /// 账号定向的图片/实况缓存清理（第七轮审计 03：清理须明确指定原账号，
    /// 不得再按调用时刻的当前账号推断）。共享 URLCache 的清理与账号无关、
    /// 任何调用路径都做（见旧注释）；账号定向的两桶只清传入的账号。
    private func purgeImageCache(forAccountId id: Int) {
        // 秒开-网络层：先清共享 URLCache（与当前用户无关，任何调用路径都清）。
        // API 与图片会话现已 urlCache=nil，理论上不再向它写；但历史版本 /
        // 其他 .shared 调用仍可能留有私密体，退出时一并清掉，杜绝
        // 账号无关的共享缓存层在换号后命中旧图。
        URLCache.shared.removeAllCachedResponses()
        BearyImageLoader.shared.purgeAccount(id)
        // 审计-性能：实况磁盘桶与图片桶同口径，退出时一并清掉。
        BearyLivePhotoLoader.shared.purgeAccount(id)
    }

    /// 秒开-本地持久化：显式退出清态时清掉该账号的全部日记快照，
    /// 与图片缓存同口径；切换账号不走这里，旧账号磁盘保留、仅由
    /// 桶隔离，切回可复用（见 BearyFeedCache 说明）。
    /// 清单（缺一即私密内容留盘）：广场快照、时间线快照（含私密日记，
    /// 此前无 purge 入口是本批补的缺口）、日落盘、回收站落盘、月历快照
    /// （r17-C1：按账号+年月落盘，含私密计数），另加
    /// 冷启动桶提示（forgetUserId，避免下次冷启动先画旧号桶）。
    /// 2026-11-10 新口径：401 不再走这里（见 init 内 onUnauthorized，
    /// 只清登录态、本地快照保留、重登后可重同步）；物理清理只走显式
    /// 退出与定向登出清理。保管库 token 仍只在显式退出时删（见
    /// signOutLocally 注释），切回死会话仍能走“重新登录”。
    private func purgeLocalSnapshotsForCurrentAccount() {
        guard let id = currentUser?.id else { return }
        purgeLocalSnapshots(forAccountId: id)
        BearyFeedCache.forgetUserId()
    }

    /// 账号定向的日记快照清理（第七轮审计 03：清理须明确指定原账号）。
    /// 冷启动桶提示（forgetUserId）不在这里——只在当前账号显式退出时清，
    /// 发起账号已切走的定向清理不碰它（当前账号仍在，提示仍有效）。
    private func purgeLocalSnapshots(forAccountId id: Int) {
        // 退出清理代次：先令该账号排队写盘失效，再删文件——退出前已入队、
        // 退出后才执行的写盘在执行时复核代次后丢弃，不重建已清缓存。
        // 本函数是两条清理路径的唯一汇合点（显式退出、定向清理），
        // 在此递增即两路全覆盖；按账号分桶，定向清 A 不影响 B。
        BearyEntrySync.shared.bumpPurgeGeneration(forAccountId: id)
        BearyFeedCache.purge(bucket: "\(id)")
        // B1：正在关注段快照是独立桶，退出时同清，不留旧身份行。
        BearyFeedCache.purge(bucket: BearyFeedCache.followingBucket(userId: id))
        // 标签页按标签分桶的快照是独立桶，退出时同清，不留旧身份行。
        BearyFeedCache.purgeTagBuckets(userId: id)
        // C-P1-6：搜索首屏快照同桶同清，不留旧身份的上次搜索结果。
        BearySearchCache.purge(bucket: "\(id)")
        BearyTimelineCache.purge(bucket: "\(id)")
        // 审计-性能：通知页分键缓存同样在退出时清掉该账号槽位。
        BearyNotificationsViewController.purgeAccount(id)
        BearyProfileCache.purge(bucket: "\(id)")
        // 他人页分桶（"\(id)_t*"）退出时同清，不留旧观看者的他人页快照。
        BearyProfileCache.purgeViewerBuckets(viewerId: id)
        // r17-C7：个人页统计卡快照同样在退出时清掉该账号槽位。
        BearyProfileStatsCache.purge(bucket: "\(id)")
        // r17-C9：心愿墙首屏快照同样在退出时清掉该账号槽位。
        BearyWishWallCache.purge(bucket: "\(id)")
        // r17-C6：本人相册首屏照片索引快照同样在退出时清掉该账号槽位。
        BearyProfilePhotosCache.purge(bucket: "\(id)")
        BearyDMConversationsCache.purge(bucket: "\(id)")
        BearyFriendsListCache.purge(bucket: "\(id)")
        BearyDetailCache.purge(bucket: "\(id)")
        BearyEntrySyncStore.purgeAccount(accountId: id)
        BearyTrashSyncStore.purgeAccount(accountId: id)
        // r17-C1：月历快照同口径清该账号的桶（只清当前账号，其他账号不动）。
        BearyCalendarSnapshotStore.purge(accountId: id)
        // C3：地图共用入口的内存短缓存与在途表只活内存，退出时同口径清掉；
        // 盘上按日存档走上面的 BearyEntrySyncStore.purgeAccount。
        BearySharedEntryLoader.shared.invalidateAll()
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
    /// 选取顺序：① 本地有未过期会话 cookie 时，按 cookie token 在库里找
    /// 同一账号；② 无 cookie 时，按上次已知用户 id（BearyFeedCache 的冷启动
    /// 桶提示）在库里找；③ 再无则取库中最晚保存且 token 未过期的账号，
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
        let accounts = vault.loadAll()
        guard !accounts.isEmpty else { return nil }
        let nowMs = Date().timeIntervalSince1970 * 1000
        let tokenAlive = { (a: BearyStoredAccount) -> Bool in
            guard let exp = a.tokenExpiresAtMs else { return true }
            return exp > nowMs
        }
        var target: BearyStoredAccount?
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
            target = accounts.first { $0.token == cookie.value && !$0.unrecoverable }
            guard target != nil else { return nil }
        } else {
            if let lastId = BearyFeedCache.lastKnownUserId() {
                target = accounts.first { $0.userId == lastId && tokenAlive($0) && !$0.unrecoverable }
            }
            if target == nil {
                target = accounts.filter { tokenAlive($0) && !$0.unrecoverable }.max { $0.savedAtMs < $1.savedAtMs }
            }
            needsCookieInstall = true
        }
        guard let account = target else { return nil }
        if needsCookieInstall {
            installSessionCookie(token: account.token, expiresDate: account.tokenExpiresAtMs.map { Date(millisecondsSince1970: $0) })
        }
        let user = MeUser(id: account.userId, email: account.email, displayName: account.displayName, handle: account.handle, avatar: account.avatarURL, coverVer: nil, createdAt: nil, plus: nil, plusUntil: nil, plusFree: nil, isAdmin: nil, inviteCode: nil, referral: nil, serialId: nil)
        self.currentUser = user
        self.authUnknown = false
        self.api.setAuthAccountId(user.id)
        return user
    }

    // MARK: - 多账号切换（设置页账号分组，2026-10-31）

    /// 切换结果：调用方只按结果给 toast / 弹登录页，不另猜原因。
    /// expired 带 401 原因（reason / message，源自 fetchMeWithToken
    /// 的 .authFailure；无原因的 401 与 token 归属对不上时两值均为 nil）。
    enum AccountSwitchResult {
        case switched(MeUser)
        case alreadyCurrent
        case expired(reason: String?, message: String?)
        case network
        case failed
        case unavailable
    }

    /// 移除结果：removedAndSwitched 带切过去的账号；removedAndLoggedOut
    /// 表示已无账号可切，调用方走现有退出后路径（关设置页 + 弹登录页）。
    enum AccountRemoveResult {
        case removed
        case removedAndSwitched(MeUser)
        case removedAndLoggedOut
        /// 设备侧移除已完成、服务端登出失败：调用方不复活行（会话自行过期），只给轻提示。
        case removedServerLogoutFailed
        /// 本地删除本身失败（保管库删不掉）：什么都没删，调用方回滚乐观 UI 并报失败。
        case localDeleteFailed
        case failed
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
            HTTPCookieStorage.shared.setCookie(cookie)
        }
    }

    /// 快照当前账号进保管库：currentUser + 当前 cookie token 同时具备才写。
    /// 上限口径（2026-10-31 Li 定，上限 3 个）：库里已有 3 个且当前账号
    /// 不在库里时不写（不顶掉旧账号）；当前会话照常可用，腾出空位后
    /// 下次 refreshMe 成功时自动补进。调用方（设置页添加前）同样先调
    /// 本函数快照旧号，再弹登录页。
    /// 配对守卫（2026-11-28 切换过期修法）：共享 cookie 是单桶制，刚登
    /// 录的新号 token 会先落进共享桶、而 currentUser 仍是旧号——此时
    /// 盲目快照会把新号 token 写进旧号的保管库项，下次切回旧号预检
    /// 拿新号 token 调 /me、id 对不上即 .expired。库里已有该号且 token
    /// 不同时，只有 /me 成功证实的配对（confirmed）才覆盖；未证实
    /// 的盲目调用直接跳过并记日志（旧 token 在服务端仍有效——登录
    /// 从不杀旧会话，见诊断报告 §3；/me 成功后由证实路径重存新 token）。
    func snapshotCurrentAccount(confirmed: Bool = false) {
        guard let user = currentUser, let userId = user.id,
              let cookie = currentSessionCookie(), !cookie.value.isEmpty else {
            return
        }
        let vault = BearyAccountVault.shared
        if vault.load(userId: userId) == nil && vault.loadAll().count >= BearyAccountVault.maxAccounts {
            return
        }
        if !confirmed, let existing = vault.load(userId: userId), existing.token != cookie.value {
            // 未证实的 token 变更：不覆盖旧项（见上），只记日志供诊断。
            BearyAppLog.event("snapshot skip token mismatch userId=\(userId)")
            return
        }
        let expiresMs: Double? = cookie.expiresDate.map { $0.timeIntervalSince1970 * 1000 }
        _ = vault.save(user: user, token: cookie.value, tokenExpiresAtMs: expiresMs)
    }

    /// 添加账号会话守卫（2026-11-01：取消添加丢原号修法）。
    /// 根因：进添加账号登录页本身不碰会话，但登录页打开期间任何一路
    /// 在途请求回 401（设置页自己的 loadPlusDetail/loadSessions/fetchMe、
    /// 或其他页后台刷新）都会走全局 onUnauthorized 清掉 currentUser 并
    /// 清该号磁盘快照；验码成功换号还会直接覆盖共享桶里的原 cookie。
    /// 此前取消/返回/失败路径没有任何恢复原会话的代码，登录态一丢就
    /// 只能重输验证码——用户视角就是“没新增账号、返回后原号掉线”。
    /// 修法：进添加/过期重登登录页前抓拍原会话（用户 + token），取消时
    /// 若当前态已偏离抓拍就原样装回并通知界面；新号登录成功则只解 arm，
    /// 不恢复（当前态即新号）。守卫只活在内存里：App 重启即失效，
    /// 原号仍可凭保管库 token 切回；移除才真退出的口径不动。
    private struct PendingAccountAddSession {
        let user: MeUser
        let token: String
        let tokenExpiresAtMs: Double?
    }
    private var pendingAccountAddSession: PendingAccountAddSession?

    /// 进添加/过期重登登录页前调用：抓拍当前会话。已 arm 时不覆盖外层
    /// 抓拍（登录页内再弹登录页不重置恢复点）；无当前用户或既无共享
    /// cookie 又无保管库 token 时不 arm（本就无原会话可恢复）。
    func beginAccountAddSession() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.beginAccountAddSession() }
            return
        }
        guard pendingAccountAddSession == nil else { return }
        guard let user = currentUser, user.id != nil else { return }
        let userId = user.id!
        let live = currentSessionCookie()
        let token = (live?.value.isEmpty == false ? live?.value : nil)
            ?? BearyAccountVault.shared.load(userId: userId)?.token
        guard let tokenValue = token, !tokenValue.isEmpty else { return }
        let expiresMs = live?.expiresDate.map { $0.timeIntervalSince1970 * 1000 }
            ?? BearyAccountVault.shared.load(userId: userId)?.tokenExpiresAtMs
        pendingAccountAddSession = PendingAccountAddSession(user: user, token: tokenValue, tokenExpiresAtMs: expiresMs)
        savePendingAccountAddSessionToDisk(userId: userId, token: tokenValue, tokenExpiresAtMs: expiresMs)
    }

    /// 新号登录成功后调用：只解 arm，不恢复（当前态即新号；容器随后
    /// refreshMe 立新态并快照新号）。未 arm 时是空操作，故容器通用登录
    /// 路径（未登录直登）可直接调，不影响原有流程。
    func completeAccountAddSession() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.completeAccountAddSession() }
            return
        }
        pendingAccountAddSession = nil
        clearPendingAccountAddSessionFromDisk()
    }

    /// 取消/返回时调用：当前态与抓拍一致时只解 arm，不发多余通知；
    /// 偏离时（401 清态、cookie 被覆盖等）装回原 token 与原用户，推代际
    /// 与 epoch 使在途旧 401 回调失效，并通知界面重建（与切换提交同
    /// 口径：cookie 与 currentUser 同一主线程段落内一次提交）。
    func cancelAccountAddSession() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.cancelAccountAddSession() }
            return
        }
        guard let pending = pendingAccountAddSession else { return }
        pendingAccountAddSession = nil
        clearPendingAccountAddSessionFromDisk()
        let cookieValue = currentSessionCookie()?.value
        guard currentUser?.id != pending.user.id || cookieValue != pending.token else { return }
        installSessionCookie(token: pending.token, expiresDate: pending.tokenExpiresAtMs.map { Date(millisecondsSince1970: $0) })
        sessionGeneration += 1
        api.bumpAuthEpoch()
        api.setAuthAccountId(pending.user.id)
        currentUser = pending.user
        authUnknown = false
        notifyUserChanged(pending.user)
    }

    /// 落盘守卫的快照（只存 user id＋token＋过期时间，与内存抓拍同字段）。
    private struct PendingAccountAddDiskSnapshot {
        let userId: Int
        let token: String
        let tokenExpiresAtMs: Double?
    }

    /// 抓拍时同步写落盘份（与内存抓拍同字段；已 arm 时不覆盖外层抓拍，
    /// 调用点 beginAccountAddSession 的守卫在前）。
    private func savePendingAccountAddSessionToDisk(userId: Int, token: String, tokenExpiresAtMs: Double?) {
        var dict: [String: Any] = ["userId": userId, "token": token]
        if let expiresMs = tokenExpiresAtMs {
            dict["tokenExpiresAtMs"] = expiresMs
        }
        UserDefaults.standard.set(dict, forKey: Self.pendingAccountAddDefaultsKey)
    }

    private func loadPendingAccountAddSessionFromDisk() -> PendingAccountAddDiskSnapshot? {
        guard let dict = UserDefaults.standard.dictionary(forKey: Self.pendingAccountAddDefaultsKey),
              let userId = dict["userId"] as? Int,
              let token = dict["token"] as? String, !token.isEmpty else { return nil }
        return PendingAccountAddDiskSnapshot(userId: userId, token: token, tokenExpiresAtMs: dict["tokenExpiresAtMs"] as? Double)
    }

    private func clearPendingAccountAddSessionFromDisk() {
        UserDefaults.standard.removeObject(forKey: Self.pendingAccountAddDefaultsKey)
    }

    /// 冷启动恢复落盘的添加账号守卫（2026-11-28：App 死在添加账号登录页
    /// 期间，内存守卫已丢；落盘份存在时按抓拍恢复原会话，再清落盘份）。
    /// 只在冷启动调用（容器在 restoreCachedUserFromVault 之后调）：
    /// - 保管库已恢复出用户时不恢复（已有登录态，守卫已无意义），只清落盘份；
    /// - 游客态时不恢复（用户上次主动点了“先逛逛”，游客选择优先），只清落盘份；
    /// - token 已过期时不恢复，只清落盘份；
    /// - 其余情况按抓拍装回（cookie＋currentUser＋代次，与 cancelAccountAddSession
    ///   同口径；首帧翻转仍由后台 /me 回包驱动，这里不发 onUserChanged，
    ///   与 restoreCachedUserFromVault 同口径），再清落盘份。
    /// 返回恢复的用户，未恢复时返回 nil。
    @discardableResult
    func restorePendingAccountAddSessionIfNeeded() -> MeUser? {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in _ = self?.restorePendingAccountAddSessionIfNeeded() }
            return nil
        }
        guard let snapshot = loadPendingAccountAddSessionFromDisk() else { return nil }
        // 落盘份只消费一次：先清，再决定是否恢复。
        clearPendingAccountAddSessionFromDisk()
        guard currentUser == nil, !isGuestMode else { return nil }
        if let expiresMs = snapshot.tokenExpiresAtMs,
           expiresMs <= Date().timeIntervalSince1970 * 1000 {
            return nil
        }
        installSessionCookie(token: snapshot.token, expiresDate: snapshot.tokenExpiresAtMs.map { Date(timeIntervalSince1970: $0 / 1000) })
        sessionGeneration += 1
        api.bumpAuthEpoch()
        api.setAuthAccountId(snapshot.userId)
        let user: MeUser
        if let account = BearyAccountVault.shared.load(userId: snapshot.userId) {
            user = MeUser(id: account.userId, email: account.email, displayName: account.displayName, handle: account.handle, avatar: account.avatarURL, coverVer: nil, createdAt: nil, plus: nil, plusUntil: nil, plusFree: nil, isAdmin: nil, inviteCode: nil, referral: nil, serialId: nil)
        } else {
            user = MeUser(id: snapshot.userId, email: nil, displayName: nil, handle: nil, avatar: nil, coverVer: nil, createdAt: nil, plus: nil, plusUntil: nil, plusFree: nil, isAdmin: nil, inviteCode: nil, referral: nil, serialId: nil)
        }
        currentUser = user
        authUnknown = false
        return user
    }

    /// 当前会话 token（共享桶里的 teddy_session 值，供导出钉住凭据用；
    /// 导出与切换预检一律用隔离请求，不经本值以外的共享 cookie）。
    /// 主线程调用（设置页导出按钮在主线程）；后台调用方不得用它拼请求。
    func currentSessionToken() -> String? {
        let value = currentSessionCookie()?.value
        return (value?.isEmpty == false) ? value : nil
    }

    /// 切换账号：换 cookie，不注销旧账号。
    /// 账号隔离改造：预检不再先临时换共享 cookie 再验证。流程改为——
    /// 先快照旧号并把 meSeq +1（在途旧 /me 回包被 seq 守卫丢弃，不
    /// 得覆盖新态）；用目标 token 走隔离请求 fetchMeWithToken 预检
    /// （隔离会话不读不写共享桶，预检在途时后台正常请求仍按原账号
    /// cookie 发，不串号）；预检成功且 user.id 与目标一致、且预检期间
    /// 当前账号未变，才统一提交新态（共享 cookie 与 currentUser、
    /// 代际、epoch、账号身份一次提交，onUserChanged——容器据此切草
    /// 稿桶/图片桶/时间线缓存，与现行账号变化路径同一条）；预检失败
    /// 或身份对不上时，共享 cookie 与 currentUser 一字不动——没有回
    /// 滚可做，也就不存在回滚窗口里后台请求错用临时 cookie 的问题。
    /// 401 的原因（reason / message）随 .expired 带给调用方分流提示
    /// 与日志（2026-11-28 切换过期修法），不再折成裸过期。
    /// 磁盘缓存口径：切换不走 signOutLocally 的磁盘清除，旧账号磁盘
    /// 保留、切回可复用（现行注释口径）；内存态由容器 onUserChanged
    /// 切桶时清掉，不跨账号。
    func switchToAccount(userId: Int, completion: @escaping (AccountSwitchResult) -> Void) {
        // 主线程收敛：非主线程调用整段重派主线程。
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.switchToAccount(userId: userId, completion: completion) }
            return
        }
        let vault = BearyAccountVault.shared
        if currentUser?.id == userId {
            completion(.alreadyCurrent)
            return
        }
        guard let target = vault.load(userId: userId), !target.token.isEmpty else {
            completion(.unavailable)
            return
        }
        let startUserId = currentUser?.id
        let startGeneration = sessionGeneration
        accountSwitchSeq += 1
        let switchSeq = accountSwitchSeq
        snapshotCurrentAccount()
        meSeq += 1
        api.fetchMeWithToken(target.token) { [weak self] result in
            guard let self = self else { return }
            // 预检回包先回主线程再判定与提交；失败分支不碰任何状态。
            DispatchQueue.main.async {
                let finish: (AccountSwitchResult) -> Void = { outcome in
                    completion(outcome)
                }
                switch result {
                case .success(let user):
                    guard let user = user, user.id == userId else {
                        // 401 无原因回空（会话已死）或 token 归属对不上：
                        // 原账号原样不动（无回滚），只报过期。归属对不上
                        // 与无原因 401 是两种死法，日志里区分（id_mismatch），
                        // 结果里 reason 均为 nil（调用方一律按过期重登）。
                        let reason = user == nil ? nil : "id_mismatch"
                        BearyAppLog.event("account switch expired userId=\(userId) reason=\(reason ?? "none")")
                        finish(.expired(reason: nil, message: nil))
                        return
                    }
                    // 第 18 轮 ⑯：三重核对——当前账号仍是发起时账号、且
                    // 预检期间无更新的切号请求发起、无会话代次变迁（退出/
                    // 重登/401 清态/恢复原会话）。只比账号 ID 时，切出去
                    // 又切回原账号的迟到预检仍可覆盖当前会话。
                    guard self.currentUser?.id == startUserId,
                          switchSeq == self.accountSwitchSeq,
                          startGeneration == self.sessionGeneration else {
                        // 预检期间当前账号已被另一路切换/退出改掉：不覆盖
                        // 更新的态，本次切换作废（调用方 toast 失败口径）。
                        finish(.failed)
                        return
                    }
                    // 统一提交：共享 cookie 与 currentUser 同一主线程段落
                    // 内一次提交，中间没有后台请求能看到半提交态。
                    self.installSessionCookie(token: target.token, expiresDate: target.tokenExpiresAtMs.map { Date(millisecondsSince1970: $0) })
                    self.sessionGeneration += 1
                    self.api.bumpAuthEpoch()
                    self.api.setAuthAccountId(user.id)
                    self.currentUser = user
                    self.authUnknown = false
                    self.isGuestMode = false
                    // 第八轮审计 01：bearyPendingDeleteAt 是全局键（不按账号分桶），
                    // 切号时清掉，免得 A 的冷静期截止日留在 B 的会话里。切回 A 后
                    // 下次登录校验服务端会重报 pendingDelete/deleteAt；且该键
                    // 全仓无读取方，清除无功能损失。退出时不清理（冷静期截止日
                    // 要留到下次登录），登录成功取消注销时由登录页清除。
                    UserDefaults.standard.removeObject(forKey: SessionManager.pendingDeleteAtKey)
                    _ = vault.save(user: user, token: target.token, tokenExpiresAtMs: target.tokenExpiresAtMs)
                    self.notifyUserChanged(user)
                    finish(.switched(user))
                case .failure(let error):
                    switch error {
                    case .authFailure(let reason, let message):
                        // 带原因的 401 不再折成裸 .expired：原因随结果带给
                        // 调用方分流 toast，并记日志（expired / kicked /
                        // banned / 无 reason 是四种完全不同的死法）。
                        BearyAppLog.event("account switch expired userId=\(userId) reason=\(reason ?? "none")")
                        finish(.expired(reason: reason, message: message))
                    case .network, .cancelled, .http, .decoding:
                        // 网络/5xx/解析失败 = 未证实过期（G26 口径）：只
                        // 报告网络问题，不按游客处理、不清旧号、不动 cookie。
                        finish(.network)
                    default:
                        finish(.failed)
                    }
                }
            }
        }
    }

    /// 移除账号：该账号真退出（清它服务端会话 + 本地 token），其他账号不动。
    /// 账号隔离改造：非当前账号不再先装它的 token 调登出再装回——
    /// 用目标 token 走隔离请求 logoutWithToken，只清目标账号的服务端
    /// 会话；共享 cookie 与 currentUser 全程不动，成功时只删保管库项，
    /// 失败时保管库项与当前账号都原样保留。当前账号：登出成功后走
    /// signOutLocally（清该号磁盘缓存 + 保管库项），有下一账号时切
    /// 过去，无账号时报告 loggedOut（调用方走现有退出后路径）。
    /// 切号竞态修（第一轮第 ④ 项）：移除在途时用户切到另一账号，原代码
    /// 回包不复核当前账号就清态——删当前账号在途时切到 B，回包的
    /// clearLocalCookies 会删掉 B 刚装好的 cookie、signOutLocally 会按
    /// currentUser（已是 B）删掉 B 的保管库项与快照，等于误退出 B；
    /// 删非当前账号在途时切到该目标号，回包 vault.remove 也会删掉正
    /// 在用的当前号。修法取“发起时捕获目标身份、回包只作用于目标”：
    /// 两路回包成功时先复核当前账号仍是目标号，否则本次移除作废、
    /// 报 .failed（保管库与当前态一字不动；已发出的服务端登出无法
    /// 撤回，目标号若正好是当前号则其会话已死，下次请求 401 走登录
    /// 门重新登录——这是已发出请求的固有限制，不是本地清态错误）。
    /// 未取“移除期间禁切号”的串行化：切号本身无害，作废移除比锁 UI 更轻。
    func removeAccount(userId: Int, completion: @escaping (AccountRemoveResult) -> Void) {
        // 主线程收敛：非主线程调用整段重派主线程。
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.removeAccount(userId: userId, completion: completion) }
            return
        }
        let vault = BearyAccountVault.shared
        let isCurrent = currentUser?.id == userId
        if !isCurrent {
            guard let target = vault.load(userId: userId) else {
                completion(.removed)
                return
            }
            // 竞态复核（前移）：移除在途时切到了目标号（目标号已是当前号），
            // 此时删保管库项等于删正在用的当前号，本次移除作废。
            // 主线程同步段内无交错；UI 侧的审计 39 互斥（切号／移除互锁）
            // 使本分支正常走不到这里，是最后一道防线。
            guard currentUser?.id != userId else {
                completion(.failed)
                return
            }
            // 乐观移除：本地删除立即做，不等服务端登出往返——
            // 行已在调用方先消失，删不掉才回滚（见 .localDeleteFailed）。
            // r25-7：保管库删除失败不报“已移除”——标记不可恢复，
            // 账号留列表、报失败，调用方给 toast 与重试入口。
            guard vault.remove(userId: userId) else {
                _ = vault.markUnrecoverable(userId: userId)
                completion(.localDeleteFailed)
                return
            }
            // 推送登记：移除成功即清该号的已上报标记（重登后必重报）。
            BearyPushNotifications.shared.clearLastSentToken(userId: userId)
            // 落盘守卫：移除的正是抓拍的原账号时清落盘份，免得
            // 下次冷启动把它复活；移除的是别的号时落盘份不动。
            if self.loadPendingAccountAddSessionFromDisk()?.userId == userId {
                self.clearPendingAccountAddSessionFromDisk()
            }
            // 推送登记清理：移除前删目标号在本机的登记行——隔离请求＋目标号
            // 保管库 token（共享 cookie 属于当前号，删不掉目标号的行）。
            // fire-and-forget：失败不改移除结论；已上报标记已清，移除失败
            // 切回该号时可重新上报。
            BearyPushNotifications.shared.unregisterTokenForAccount(userId: userId, sessionToken: target.token)
            // 服务端登出放后台跑：撤掉与否不改移除结论——设备侧移除已是
            // 最终态，会话没撤掉也无害、自行过期；失败只回轻提示的信号。
            api.logoutWithToken(target.token) { result in
                DispatchQueue.main.async {
                    switch result {
                    case .success:
                        completion(.removed)
                    case .failure:
                        completion(.removedServerLogoutFailed)
                    }
                }
            }
            return
        }
        // 推送登记清理：登出请求发出前删本号在本机的登记行（session 与
        // cookie 仍在）；fire-and-forget，失败不改移除结论。
        BearyPushNotifications.shared.unregisterTokenForCurrentAccount()
        api.logout { [weak self] result in
            guard let self = self else { return }
            // 当前账号登出回包先回主线程：后续 clearLocalCookies +
            // signOutLocally（删保管库项）+ loadAll（取下一账号）+
            // switchToAccount 必须按序在主线程跑，否则 signOut 的主
            // 线程重派会跑在 loadAll 之后、下一账号会错取到刚移除的号。
            DispatchQueue.main.async {
                switch result {
                case .success:
                    // 竞态复核：移除在途时当前账号已被切走（例如切到 B），
                    // 此时 clearLocalCookies 会删 B 的 cookie、signOutLocally
                    // 会按 currentUser（已是 B）删 B 的保管库项与快照，
                    // 等于误退出 B；本次移除作废，B 与目标号的本地态都不动。
                    guard self.currentUser?.id == userId else {
                        completion(.failed)
                        return
                    }
                    // r25-7：先删保管库项——失败则本次移除作废（不调
                    // signOutLocally、不切号），账号留列表、报失败。
                    guard vault.remove(userId: userId) else {
                        _ = vault.markUnrecoverable(userId: userId)
                        completion(.localDeleteFailed)
                        return
                    }
                    self.clearLocalCookies()
                    self.signOutLocally()
                    let remaining = vault.loadAll()
                    if let next = remaining.first(where: { !$0.unrecoverable }) {
                        self.switchToAccount(userId: next.userId) { switchResult in
                            switch switchResult {
                            case .switched(let user):
                                completion(.removedAndSwitched(user))
                            default:
                                completion(.removedAndLoggedOut)
                            }
                        }
                    } else {
                        completion(.removedAndLoggedOut)
                    }
                case .failure:
                    // 服务端登出失败：本地什么都没动，但调用方乐观 UI 已切走，
                    // 按移除语义不切回去（用户重登恢复），只回轻提示的信号。
                    completion(.removedServerLogoutFailed)
                }
            }
        }
    }

    /// 清共享存储里的 beary cookie（显式退出用；401 过期不用它）。
    func clearLocalCookies() {
        let store = HTTPCookieStorage.shared
        for c in (store.cookies ?? []) where isBearyCookie(c) {
            store.deleteCookie(c)
        }
    }
}
