import Foundation

/// 开发者模式预览态（2026-11-08 新增）：全部只放内存，不写 UserDefaults、不写本地库、不上云。
/// 本文件只依赖 Foundation，故同时注册 app target 与测试 target；
/// 被测试 target 编译的文件（BearyBeijingDay / BearyAPI / BearyDynamicType）
/// 只能读这里，不可引用 app-only 的 BearyDeveloperMode 单例。
/// 开关本身（isEnabled）持久化在 UserDefaults，见 BearyDeveloperMode；
/// 这里的模拟态一律内存，重启 App 即清、退出开发者模式即清。
enum BearyDevPreviewState {

    // MARK: - 时间旅行

    /// 假“今天”（年月日）；nil = 真实今天。
    /// 时间线 / 热力图读北京口径（BearyBeijingDay.todayComponents），
    /// 个人页那年今日 / 过去的自己读本地口径（fakeTodayDate），两者同取此处。
    static var fakeDay: (year: Int, month: Int, day: Int)?

    /// 假今天（本地日历 Date，正午，避开 DST 边界）；nil = 不旅行。
    static func fakeTodayDate() -> Date? {
        guard let fake = fakeDay else { return nil }
        var comps = DateComponents()
        comps.year = fake.year
        comps.month = fake.month
        comps.day = fake.day
        comps.hour = 12
        comps.minute = 0
        comps.second = 0
        return Calendar.current.date(from: comps)
    }

    /// 假时刻（毫秒）：假日北京午夜 + 真实北京钟点；nil = 不旅行。
    /// 本地通知排程与写操作一律不读这里（保持真实时间，见各调用点注释）。
    static func fakeNowMs() -> Int? {
        guard let fake = fakeDay,
              let midnight = BearyBeijingDay.date(year: fake.year, month: fake.month, day: fake.day) else { return nil }
        let nowMs = Date.nowMs
        // 真实北京钟点（毫秒，自北京午夜起；北京无夏令时，直接取模）。
        let beijingMsOfDay = (nowMs + 8 * 3600 * 1000) % 86400000
        return Int(midnight.timeIntervalSince1970 * 1000) + beijingMsOfDay
    }

    // MARK: - 字号

    /// 字号倍率（仅内存，1.0 = 不变）。只放大走 BearyDynamicType 入口的字号；
    /// 505 处裸 UIFont.systemFont 不受影响，固定容器仍截在 20pt。
    static var fontScale: Double = 1.0

    // MARK: - 网络模拟

    enum NetworkSimulation {
        case normal
        case offline
        case slow
        case serverError
    }

    /// 网络模拟（仅内存，重启 App 自动关）。只拦 BearyAPI 三个入口
    /// （request / requestVoid / requestWithToken）；登录验证码
    /// （sendCode / verify 直调 perform）与图片 / 天气 / 法务文本旁路不在模拟内。
    static var networkSimulation: NetworkSimulation = .normal

    /// 截图测试种子用户 /me 回包体（仅内存）：种子模式下 perform 的 offline
    /// 分支对 /api/account/me 直接回这份 200 体，使启动期 /me 走 refreshMe
    /// 成功分支立起会话、触发 onUserChanged、确认身份，各页才读种子缓存；
    /// 其余请求仍按离线失败。由 BearyScreenshotSeed 在
    /// -BearyScreenshotSeed 启动参数在位时填，平时 nil。
    static var screenshotSeedMeJSON: String?

    // MARK: - 假数据预览（只放内存）

    /// 那年今日假数据预览（仅内存）：无往年日记时也亮一张假卡。
    static var pastDayPreview = false

    /// 过去的自己模拟送达卡（仅内存）：在模块栈顶插一张假送达卡。
    static var pastSelfDeliveryPreview = false

    /// 模拟送达卡挂的原篇 id（渲染时记下，回复提交时凭此拦截写操作）。
    static var fakePastSelfChainId: String?

    /// 塞 1000 篇假日记（仅内存）：各列表取数成功后写内存模型，不写磁盘快照。
    static var fakeEntriesEnabled = false

    // MARK: - 空态 / 报错态预览

    enum ForcedState {
        case none
        case empty
        case error
        case loading
    }

    /// 时间线 / 回收站 / 搜索 / 地图强制态（仅内存，none = 真实）。
    static var forcedTimeline: ForcedState = .none
    static var forcedTrash: ForcedState = .none
    static var forcedSearch: ForcedState = .none
    static var forcedMap: ForcedState = .none

    // MARK: - 难触发状态预览（2026-12-15 Li 定：开发者模式加难触发开关）

    /// Plus 到期降级预览：全 App 按免费档判（见 BearyDeveloperMode.effectivePlus）；
    /// 回收站保留天数另有 fail-safe，不按免费档真删（见 BearyPlusGate）。
    static var plusDowngradePreview = false

    /// 同步失败预览：展示态强制失败（见 BearyEntrySync.displaySyncState）。
    static var syncFailedPreview = false

    /// 久未同步预览：展示态已同步、上次同步时间假成 10 天前。
    static var staleSyncPreview = false

    /// 未同步预览：数据状态页留话未同步计数假成 3 条（主线无红点）。
    static var unsyncedPreview = false

    /// 冲突副本预览：假冲突快照进列表与负一屏入口显隐。
    static var conflictPreview = false

    /// 回收站临到期预览：假条目（还剩 1 天／0 天）进回收站页，
    /// 不读桶、不跑到期清理；恢复／彻底删除只摘假行。
    static var trashExpiringPreview = false

    /// 临到期假条目里已被恢复／彻底删除摘掉的 id，重拉不回插。
    static var trashFakeRemovedIds: Set<String> = []

    /// 留灯回来卡预览：时间线表头假锚点（30 天前），不写已展示标记。
    static var welcomeBackPreview = false

    /// 定位被拒预览：选地点页强制被拒态，不发定位请求；进页即消费。
    static var locationDeniedPreview = false

    /// 草稿损坏预览：草稿箱强制损坏态，清除确认不删真实草稿库。
    static var draftCorruptPreview = false

    /// 积雪强制（仅内存）：nil 跟随季节，true 强制开，false 强制关。
    /// 只管积雪层，不动圣诞帽／图标／飘雪。
    static var snowCapForce: Bool?

    /// 年度报告入口强制开（仅内存）：不在 12 月至次年 1 月的季节内
    /// 也显示回顾页右上角胶囊，点按按当前选中年进报告，供随时测。
    /// 开发者模式关着时不生效，退出开发者模式／重启 App 即清。
    static var annualReportForcePreview = false

    // MARK: - 清理

    /// 清掉全部内存模拟态（退出开发者模式 / 关闭总开关时调）。
    /// 不碰 isEnabled 本身（那是 UserDefaults 持久开关）。
    static func resetAllSimulations() {
        fakeDay = nil
        fontScale = 1.0
        networkSimulation = .normal
        pastDayPreview = false
        pastSelfDeliveryPreview = false
        fakePastSelfChainId = nil
        fakeEntriesEnabled = false
        forcedTimeline = .none
        forcedTrash = .none
        forcedSearch = .none
        forcedMap = .none
        plusDowngradePreview = false
        syncFailedPreview = false
        staleSyncPreview = false
        unsyncedPreview = false
        conflictPreview = false
        trashExpiringPreview = false
        trashFakeRemovedIds = []
        welcomeBackPreview = false
        locationDeniedPreview = false
        draftCorruptPreview = false
        snowCapForce = nil
        annualReportForcePreview = false
    }
}
