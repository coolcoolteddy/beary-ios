import UIKit

// O-2 拆分：震动／左滑／可见性／举报拉黑／引用／折叠行高／游标翻页（自 BearyNativeCommon.swift 纯搬移，零行为变化）


// MARK: - 震动三件套（Li 2026-10-26 批准，只做点赞/发布成功/拒绝三处）
// UIKit 原生即跟随系统触感设置，不另设 App 内开关；不拿减动效门控（两者不是一回事）。
enum BearyHaptics {
    /// 审计动效组：生成器缓存复用——prepare() 只对同一实例有效，现建现扔
    /// 的旧写法使 prepare 永远落空（全仓 prepare() 为 0 处即源于此）。
    /// 全部调用方均为主线程 UI 调用，不另加锁。
    private static var lightGenerator: UIImpactFeedbackGenerator?
    private static var notificationGenerator: UINotificationFeedbackGenerator?
    private static func light() -> UIImpactFeedbackGenerator {
        if lightGenerator == nil { lightGenerator = UIImpactFeedbackGenerator(style: .light) }
        return lightGenerator!
    }
    private static func notification() -> UINotificationFeedbackGenerator {
        if notificationGenerator == nil { notificationGenerator = UINotificationFeedbackGenerator() }
        return notificationGenerator!
    }
    /// 高频触发点按下时调用：点赞确认、投票确认的轻震低延迟。
    static func prepareLike() { light().prepare() }
    /// 投票按下时调用：轻震与失败 warning 均先 prepare。
    static func prepareVote() { light().prepare(); notification().prepare() }
    /// 点赞 tap 瞬间（配描边先行画出的那一刻）；失败回滚时不调用。
    static func likeTap() {
        light().impactOccurred()
    }
    /// 通用按压轻震（80 包 W6 全量推广）：与点赞 tap 同款 .light，不自创档位；
    /// 不拿减动效门控（见本 enum 头注释：震动与减动效不是一回事）。
    static func press() {
        light().impactOccurred()
    }
    /// 发布成功：服务端确认、成功反馈出现时。
    /// 通用成功确认，不只用于发布日记——详情可见性翻转、留话／回复成功、
    /// 反馈邮件成功都在用；调用点一字未动。
    static func publishSuccess() {
        notification().notificationOccurred(.success)
    }
    /// 拒绝：摇头 + toast 的主要拒绝路径上。
    static func rejectionWarning() {
        notification().notificationOccurred(.warning)
    }
}


// MARK: - 左滑删除小工厂（Messages 通知行／会话行、DM 会话行三处同形骨架收一处）
// Notifications 变体（乐观删行＋失败回滚）与 Timeline 极简形（无震动／guard／a11y）各留，不收。
enum BearySwipeActions {
    /// 左滑删除：onDelete 回 false（宿主已释放）时 done(false)、不震动；
    /// 否则震动＋删动作＋done(true)。删动作本身由调用方给：
    /// 三处都是 main.async 延后一拍（等左滑收起再走后续动作；
    /// Messages 走快照 diff，DM 弹二次确认 sheet）。
    /// 与原地相比唯一时序差：震动与 done(true) 落在删动作发起之后（同一 tick 内）；
    /// Messages 的 dispatch 块仍在左滑收起后跑，语义不变。
    static func delete(accessibilityLabel: String, onDelete: @escaping () -> Bool) -> UIContextualAction {
        let action = UIContextualAction(style: .destructive, title: NSLocalizedString("dm.delete.confirm.delete", comment: "")) { _, _, done in
            guard onDelete() else { done(false); return }
            BearyHaptics.press()
            done(true)
        }
        action.accessibilityLabel = accessibilityLabel
        return action
    }
}


// MARK: - iCity 共享助手（可见性相对时间 / 已举报本地态 / 举报与拉黑流程）



/// 停留埋点共享 plumbing(第十三批第 8 项 App 部分)：计时＋上报收一处，门槛作参数。App 保持无门槛直报（minimumMs 默认 0），不要擅自统一门槛——网页 dwellBegin／dwellFlush 只报 ≥1000ms，与 App 已分叉。事件名 dwell／search_click／app_open 三枚两面共有，均走 BearyAPI.sendEvent 共享入口；网页无 app_open 事件，不补加。
enum BearyDwell {
    /// 计时：自 start 到 now 的毫秒数，负值钳 0。
    static func milliseconds(since start: Date, now: Date = Date()) -> Int {
        max(0, Int(now.timeIntervalSince(start) * 1000))
    }

    /// 上报：ms 未达 minimumMs 时不上报；达门槛即经共享入口 sendEvent 直报。
    /// 上报失败不得阻塞流程、不得弹 toast；游客 401 由 suppressUnauthorized 兜底。
    static func report(entryId: String, since start: Date, minimumMs: Int = 0, now: Date = Date()) {
        let ms = milliseconds(since: start, now: now)
        guard ms >= minimumMs else { return }
        BearyAPI.shared.sendEvent(eventType: "dwell", targetId: entryId, durationMs: ms, completion: nil)
    }
}


enum BearyVisibilityText {
    /// 2026-11-21 日期完全本地化：相对时间跟 App 语言（见 BearyLocalizedDate），
    /// 中文沿用既有词、输出与改前逐字节一致；非中文走 RelativeDateTimeFormatter
    /// （英文如 now／5 minutes ago／2 hours ago／yesterday／3 days ago，草稿待 Li 定稿）。
    /// 口径：7 天内相对、7 天外绝对（同年 M月d日 H:mm、跨年 yyyy年M月d日，规范 §12），
    /// 时区沿用既有口径。本函数现只供私信／通知等非日记时间用；日记时间走 diaryTimeString。
    static func publishedRelativeString(publishedAtMs: Int?) -> String? {
        publishedRelativeString(publishedAtMs: publishedAtMs, timeZone: nil)
    }
    /// timeZone：日记面传篇时区（entry.diaryTimeZone）；nil = 查看设备时区
    /// （私信/通知行，它们没有日记时区）。相对部分（刚刚/分钟前/小时前/天前）
    /// 是时长差，与时区无关；只有 7 天外绝对回落走时区。
    static func publishedRelativeString(publishedAtMs: Int?, timeZone: TimeZone?) -> String? {
        guard let ms = publishedAtMs, ms > 0 else { return nil }
        let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000.0)
        let now = Date()
        let diff = now.timeIntervalSince1970 - TimeInterval(ms) / 1000.0
        // 未来时间戳（> 5 秒）：不显示“刚刚”，改走绝对时间；5 秒内仍算时钟偏差、走“刚刚”。
        // 与私信／会话／通知行本地守卫同口径（BearyText.timeString：今天 H:mm、昨天“昨天 H:mm”、其余绝对日期）。
        if diff < -5 { return BearyText.timeString(ms: ms) }
        if diff < 60 { return BearyLocalizedDate.justNowString(date: date) }
        if diff < 3600 { return BearyLocalizedDate.minutesAgoString(Int(diff / 60)) }
        // 满 1 小时按日历日判定（2026-11-21 Li 定，F1＝A；P3 24–48 小时按日历日）：
        // 今天 → X 小时前；昨天 → 昨天；前天 → 前天；3–6 天前 → X 天前；
        // 7 天外回落绝对时间：同年 M月d日 H:mm、跨年 yyyy年M月d日（规范 §12）。
        // 判定走北京日历，与 timeString／absoluteDateString 同口径；截断放在
        // 共用工具里，所有调用点（详情、卡片、私信、通知、我的页）自动跟这条
        // 口径，不用各处另处理。例：23:50 写的日记，次日 00:10 看是“20 分钟前”，
        // 次日 01:00 看是“昨天”。
        let calendar = BearyBeijingDay.calendar
        let startOfDate = calendar.startOfDay(for: date)
        let startOfToday = calendar.startOfDay(for: now)
        let dayDiff = calendar.dateComponents([.day], from: startOfDate, to: startOfToday).day ?? 0
        if dayDiff <= 0 { return BearyLocalizedDate.hoursAgoString(Int(diff / 3600)) }
        if dayDiff == 1 { return BearyLocalizedDate.yesterdayWord(timeZone: calendar.timeZone) }
        if dayDiff == 2 { return NSLocalizedString("date.relative.dayBeforeYesterday", comment: "") }
        if dayDiff < 7 { return BearyLocalizedDate.daysAgoString(dayDiff) }
        return BearyText.absoluteDateString(from: date)
    }

    /// 日记时间（2026-11-25 Li 定，取代日记各处对 publishedRelativeString 的调用）：
    /// 7 天内相对时间（刚刚／X 分钟／X 小时／X 天，跟 App 语言；2026-11-25 Li 定去“前”／"ago"），7 天外“/”
    /// 绝对日期（同年只写月日、跨年带年，月日顺序跟地区走），不带时分（时分只在详情页
    /// 显示，见 BearyLocalizedDate.slashDateTimeString）。时区：传入日记时区，
    /// nil = 设备时区（日记时区由 #2094 接线，在此之前按设备时区显示，不再写死北京）。
    /// 相对时间部分与 publishedRelativeString 同口径；#2108 的昨天／前天口径落地后同步改这里。
    /// 2026-11-30 Li 定：本函数只供广场用；广场外日记时间一律绝对，见 diaryAbsoluteTimeString。
    static func diaryTimeString(publishedAtMs: Int?, timeZone: TimeZone? = nil) -> String? {
        guard let ms = publishedAtMs, ms > 0 else { return nil }
        let date = Date(millisecondsSince1970: ms)
        let diff = Date().timeIntervalSince1970 - TimeInterval(ms) / 1000.0
        if diff < 60 { return BearyLocalizedDate.justNowString(date: date) }
        if diff < 3600 { return BearyLocalizedDate.diaryMinutesString(Int(diff / 60)) }
        if diff < 24 * 3600 { return BearyLocalizedDate.diaryHoursString(Int(diff / 3600)) }
        if diff < 7 * 24 * 3600 { return BearyLocalizedDate.diaryDaysString(Int(diff / (24 * 3600))) }
        return BearyLocalizedDate.slashDateString(from: date, timeZone: timeZone)
    }

    /// 广场外日记时间（2026-11-30 Li 定，覆盖 11-25「时间线 7 天内相对时间」）：
    /// 一律“/”绝对日期（同年只写月日、跨年带年，月日顺序跟地区走），不带时分
    /// （时分只在详情页显示，见 BearyLocalizedDate.slashDateTimeString）。
    /// 适用：时间线、个人页、搜索、引用、盲盒、地图、回收站、许愿墙、
    /// 写日记页引用面板；广场仍走 diaryTimeString（相对时间）。
    /// 时区：传入日记时区，nil = 设备时区。
    static func diaryAbsoluteTimeString(publishedAtMs: Int?, timeZone: TimeZone? = nil) -> String? {
        guard let ms = publishedAtMs, ms > 0 else { return nil }
        let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000.0)
        return BearyLocalizedDate.slashDateString(from: date, timeZone: timeZone)
    }

    /// 气泡/会话时间口径：相对时间（刚刚/X 分钟前/X 小时前/X 天前；2026-11-11 定版带空格）。
    /// 新一轮 01：几秒内的时钟偏差仍算"刚刚"；明显未来（> 5 秒）不误报为刚发送，改走绝对时间显示。
    static func relativeTimeText(ms: Int?) -> String {
        guard let msValue = ms else { return "" }
        let date = Date(timeIntervalSince1970: TimeInterval(msValue) / 1000.0)
        let diff = Date().timeIntervalSince(date)
        if diff < -5 { return BearyText.timeString(ms: msValue) }
        // 相对档位复用带空格共享实现（规范 §12）；共享实现无未来分支，故未来守卫放这里。
        return publishedRelativeString(publishedAtMs: msValue) ?? ""
    }
}


/// 已举报日记 id 本地集（UserDefaults）：服务端“每人每篇一次”去重后，
/// 客户端据此在搜索结果与卡片菜单里显“已举报”置灰态。仅存 id，不存正文与理由。
/// 审计三轮第 6 项：按账号分桶。旧单键 beary.reportedEntryIds 混用全部账号，
/// A 举报后退出、B 登录同篇即被误判已举报；现键带账号后缀，内存同样按桶切换。
/// 旧单键无法归属到任一账号，故不迁移、不删除（残留即孤儿键，不再被读）；
/// 新桶由服务端确认后的首次举报重新播种，方向是放行而非误拦。
enum BearyReportedStore {
    private static let baseKey = "beary.reportedEntryIds"
    private static var cached: Set<String>?
    private static var cachedBucket: String?
    private static var accountChangeObserver: NSObjectProtocol?

    /// 当前桶：调用时现取 SessionManager.currentUser 的 id，不经调用点传 uid，
    /// 故旧调用点签名不动；无登录态（未登录/退出）走独立 local 桶，与任何登录
    /// 账号桶互不命中（uid 为数字串，local 不可能撞号）。
    private static func currentBucket() -> String {
        if let id = SessionManager.shared.currentUser?.id {
            return String(id)
        }
        return "local"
    }

    private static func key(for bucket: String) -> String {
        return baseKey + "." + bucket
    }

    /// 仅清内存（不碰 UserDefaults）：账号变化时与桶切换时复用；各桶落盘互不
    /// 干扰，绝不删其他账号的持久化记录。协调员如需在 SceneDelegate
    /// onUserChanged 里与 BearyDraftStore.setAccount / BearyImageLoader.shared.setAccount
    /// 并排显式调用，本方法已留作内部接口，但非必需（下行桶比对与通知观测已兜底）。
    static func clearMemory() {
        cached = nil
        cachedBucket = nil
    }

    /// 账号变化观测：bearyUserDidChange 由 SceneDelegate onUserChanged 在 id 真变
    /// 时才发（重复 /me 不误发）；收到即清内存，下次调用按新桶重读落盘。
    /// token 由静态变量持有，防 block 观察者随 token 释放而失效。
    private static func observeAccountChanges() {
        guard accountChangeObserver == nil else { return }
        accountChangeObserver = NotificationCenter.default.addObserver(forName: .bearyUserDidChange, object: nil, queue: .main) { _ in
            BearyReportedStore.clearMemory()
        }
    }

    /// 桶一致才复用内存：账号已变而内存仍是旧桶时直接丢弃旧集、按新桶重读，
    /// 换号后绝不沿用旧号结论；首次调用前尚未注册观测也不影响（此时内存为空）。
    private static func ensureLoaded() {
        observeAccountChanges()
        let bucket = currentBucket()
        if cached == nil || cachedBucket != bucket {
            cachedBucket = bucket
            cached = Set(UserDefaults.standard.stringArray(forKey: key(for: bucket)) ?? [])
        }
    }

    static func isReported(entryId: String) -> Bool {
        ensureLoaded()
        return cached?.contains(entryId) ?? false
    }

    static func markReported(entryId: String) {
        ensureLoaded()
        cached?.insert(entryId)
        if let bucket = cachedBucket {
            UserDefaults.standard.set(Array(cached ?? []), forKey: key(for: bucket))
        }
    }
}


/// 已举报用户 id 本地集（UserDefaults）：举报某用户后，其日记立刻从举报人
/// 眼前消失（列表／搜索／单篇／引用，与拉黑同口径：只查“我举报作者”，
/// 作者举报我不影响我看作者）。与 BearyReportedStore（按篇）同口径：
/// 按账号分桶、本地播种、无服务端拉取端点（服务端真相源是列表 SQL 过滤，
/// 见后端 diff；本集只用于即时隐藏与单点入口同步比对，点按路径不发网络）。
/// 旧单键不迁移、不删除；换号/退出靠桶切换防漏，local 桶永不命中（举报须登录）。
enum BearyReportedUserStore {
    private static let baseKey = "beary.reportedUserIds"
    private static var cached: Set<Int>?
    private static var cachedBucket: String?
    private static var accountChangeObserver: NSObjectProtocol?

    private static func currentBucket() -> String {
        if let id = SessionManager.shared.currentUser?.id {
            return String(id)
        }
        return "local"
    }

    private static func key(for bucket: String) -> String {
        return baseKey + "." + bucket
    }

    static func clearMemory() {
        cached = nil
        cachedBucket = nil
    }

    private static func observeAccountChanges() {
        guard accountChangeObserver == nil else { return }
        accountChangeObserver = NotificationCenter.default.addObserver(forName: .bearyUserDidChange, object: nil, queue: .main) { _ in
            BearyReportedUserStore.clearMemory()
        }
    }

    private static func ensureLoaded() {
        observeAccountChanges()
        let bucket = currentBucket()
        if cached == nil || cachedBucket != bucket {
            cachedBucket = bucket
            cached = Set(UserDefaults.standard.array(forKey: key(for: bucket)) as? [Int] ?? [])
        }
    }

    static func isReportedUser(_ userId: Int) -> Bool {
        ensureLoaded()
        return cached?.contains(userId) ?? false
    }

    static func markReportedUser(_ userId: Int) {
        ensureLoaded()
        cached?.insert(userId)
        if let bucket = cachedBucket {
            UserDefaults.standard.set(Array(cached ?? []), forKey: key(for: bucket))
        }
    }
}


/// 第六轮审计 02：写操作身份守卫（小机制，供举报/拉黑/解除拉黑等调用点复用）。
/// 发起时拍一张 (accountId, authEpoch)，回包时一行 stillValid 判断；
/// 任一变化（切号/退出/重登）即判定过期，旧回包不得再写本地状态、发广播、弹提示。
/// 只比对身份，不碰网络层、不做重试；不抽大一统 UIKit 异步框架。
/// 依据：authEpoch 只在权威登录态变迁时推进（SessionManager 登录/切号/退出/
/// 401 清态），日常 /me 成功不推进，故同一登录态内的正常回包不会被误判过期；
/// authAccountId 与 epoch 同步维护（见 BearyAPI.swift authEpoch 处注释）。
enum BearyIdentityGuard {
    struct Snapshot {
        let accountId: Int?
        let epoch: Int
    }

    static func capture() -> Snapshot {
        Snapshot(accountId: BearyAPI.shared.authAccountId, epoch: BearyAPI.shared.authEpoch)
    }

    static func stillValid(_ snapshot: Snapshot) -> Bool {
        snapshot.accountId == BearyAPI.shared.authAccountId
            && snapshot.epoch == BearyAPI.shared.authEpoch
    }
}


/// 审计三轮第 7 项：拉黑 id 按账号分桶缓存（UserDefaults 持久化 + 内存集）。
/// 服务端是拉黑真相源（列表/广场已由服务端过滤）；本缓存只用于详情/主页等
/// 单点入口的同步比对（点按路径不发网络）。登录时 refresh 拉全量，拉黑/解除
/// 成功时即时增删，退出/游客时 clear 只清内存（各桶落盘互不干扰，切回原号
/// 仍可复用；防漏靠桶切换而非删盘，与 BearyReportedStore 同口径）。
/// 旧单键 beary.blockedUserIds 无法归属到任一账号，故不迁移、不删除
/// （残留即孤儿键，不再被读）；新桶由登录后 refresh 重新播种。
/// 旧请求写回：refresh 发起时捕获发起桶 + 刷新代次，回包时桶或代次任一
/// 不匹配即丢弃——切号/退出夹在请求与回包之间时，旧号回包绝不写进新号
/// 桶；代次另防同号连续 refresh 时旧回包覆盖新回包。判断全在 NativeCommon
/// 内部自包含（现取 SessionManager.currentUser.id），不依赖 SceneDelegate
/// 调用点传参；单向语义不变：只查“我拉黑作者”，不查反向。
/// 第六轮审计 01：本地改动（markBlocked/removeBlocked）同样 bump refreshSeq，
/// 使在途旧刷新失效——本地改动本身就是比旧快照更新的真相，旧回包不得再把
/// 刚保存的新状态整表覆掉（内存和磁盘同时抹掉）；再拉一次服务端名单是可选
/// 加固，不是必需（服务端仍是真相源，下次登录重拉即对）。
/// R22-B7：补一次 refresh 向服务端对齐——服务端已确认本次操作，新回包必含
/// 它；补查询若被更晚的本地确认超前，同样由代次丢弃、由那次确认的补查询收尾。
enum BearyBlockedStore {
    private static let baseKey = "beary.blockedUserIds"
    private static var cached: Set<Int>?
    private static var cachedBucket: String?
    private static var refreshSeq = 0
    private static var accountChangeObserver: NSObjectProtocol?

    /// 当前桶：调用时现取 SessionManager.currentUser 的 id，不经调用点传 uid，
    /// 故旧调用点签名不动；无登录态（未登录/退出）走独立 local 桶，与任何登录
    /// 账号桶互不命中（uid 为数字串，local 不可能撞号）。
    private static func currentBucket() -> String {
        if let id = SessionManager.shared.currentUser?.id {
            return String(id)
        }
        return "local"
    }

    private static func key(for bucket: String) -> String {
        return baseKey + "." + bucket
    }

    /// 账号变化观测：bearyUserDidChange 由 SceneDelegate onUserChanged 在 id 真变
    /// 时才发（重复 /me 不误发）；收到即清内存，下次调用按新桶重读落盘。
    /// token 由静态变量持有，防 block 观察者随 token 释放而失效。非必需兜底：
    /// 即使广播未到，ensureLoaded 的桶比对与 refresh 的回包比对同样防漏。
    private static func observeAccountChanges() {
        guard accountChangeObserver == nil else { return }
        accountChangeObserver = NotificationCenter.default.addObserver(forName: .bearyUserDidChange, object: nil, queue: .main) { _ in
            BearyBlockedStore.clearMemory()
        }
    }

    /// 仅清内存（不碰 UserDefaults）：账号变化时与桶切换时复用；各桶落盘互不
    /// 干扰，绝不删其他账号的持久化记录。
    static func clearMemory() {
        cached = nil
        cachedBucket = nil
    }

    /// 桶一致才复用内存：账号已变而内存仍是旧桶时直接丢弃旧集、按新桶重读，
    /// 换号后绝不沿用旧号结论；首次调用前尚未注册观测也不影响（此时内存为空）。
    private static func ensureLoaded() {
        observeAccountChanges()
        let bucket = currentBucket()
        if cached == nil || cachedBucket != bucket {
            cachedBucket = bucket
            cached = Set(UserDefaults.standard.array(forKey: key(for: bucket)) as? [Int] ?? [])
        }
    }

    static func isBlocked(_ userId: Int) -> Bool {
        ensureLoaded()
        return cached?.contains(userId) ?? false
    }

    /// 缓存优先第 17 条：列出当前账号本地拉黑表的全部 id（排过序，
    /// 行序稳定）；已拉黑用户页进页先画这份本地表、再静默对齐服务端。
    static func allBlockedIds() -> [Int] {
        ensureLoaded()
        return (cached ?? []).sorted()
    }

    /// 共享拉黑作者判定（2026-11-22：详情／搜索／SceneDelegate 三处逐字相同实现合一处）。
    /// 口径：无作者 id 不命中、作者本人永不命中；其余查拉黑表。
    /// 举报用户同口径（#2043）：已举报作者同样命中——举报后其日记立刻从举报人眼前消失。
    static func isBlockedAuthor(userId: Int?) -> Bool {
        guard let userId = userId else { return false }
        if let viewerId = SessionManager.shared.currentUser?.id, viewerId == userId { return false }
        return isBlocked(userId) || BearyReportedUserStore.isReportedUser(userId)
    }

    /// Entry 版便利入口（与 userId 版同口径）。
    static func isBlockedAuthor(_ entry: Entry) -> Bool {
        isBlockedAuthor(userId: entry.authorId)
    }

    static func markBlocked(_ userId: Int) {
        ensureLoaded()
        cached?.insert(userId)
        if let bucket = cachedBucket {
            UserDefaults.standard.set(Array(cached ?? []), forKey: key(for: bucket))
        }
        // 第六轮审计 01：本地拉黑即最新真相，使在途旧刷新失效，旧回包不得
        // 再把刚保存的状态整表覆掉（refresh 回包凭 seq == refreshSeq 守门）。
        refreshSeq += 1
        // R22-B7：补一次 refresh 向服务端对齐（服务端已确认本次拉黑，新回包
        // 必含它；补查询若被更晚的本地确认超前，同样由代次丢弃）。
        refresh()
    }

    static func removeBlocked(_ userId: Int) {
        ensureLoaded()
        cached?.remove(userId)
        if let bucket = cachedBucket {
            UserDefaults.standard.set(Array(cached ?? []), forKey: key(for: bucket))
        }
        // 第六轮审计 01：同 markBlocked，本地解除即最新真相，旧刷新回包失效。
        refreshSeq += 1
        // R22-B7：同 markBlocked，补一次 refresh，刚解除的人不因旧名单迟到
        // 被放回来。
        refresh()
    }

    /// 退出/游客时清内存（SceneDelegate applyLoginState 调用点不动）：
    /// 内存一清，下次调用即按当前桶重读落盘，旧号结论绝不漏到新身份；
    /// 各桶落盘保留，切回原号时 refresh 重拉前仍有旧表可用（服务端为真相源，
    /// 登录后 refresh 随即刷新）。旧单键残留不再被读，不在此删除。
    static func clear() {
        clearMemory()
    }

    static func refresh() {
        // 本地优先：拉黑表只留本地（服务端 /blocks 已删），不再向服务端对齐。
    }
}


extension Notification.Name {
    /// 举报成功后广播（object = entryId）：各列表页据此把该日记从举报人被动表面移除。
    static let bearyDidReportEntry = Notification.Name("bearyDidReportEntry")
    /// 拉黑成功后广播（object = blockedUserId Int）：各列表页据此过滤该作者条目。
    static let bearyDidBlockUser = Notification.Name("bearyDidBlockUser")
    /// 按用户举报成功后广播（object = reportedUserId Int）：各列表页据此过滤该作者条目，与拉黑同口径。
    static let bearyDidReportUser = Notification.Name("bearyDidReportUser")
    /// 补缺 P3-38：账号真变广播（SceneDelegate onUserChanged 去重后发，无 object）：通知页据此复位 seen 水印。
    static let bearyUserDidChange = Notification.Name("bearyUserDidChange")
    /// 秒开-启动瘦身：首页首屏网络回包已终结（广场首拉成功，或空表/有缓存时的失败终结），
    /// 本 VC 生命周期内只发一次；容器据此再发启动期 /me，不与首屏请求挤同一窗口。
    /// 注意：有缓存时缓存渲染本身不发——等静默刷新首拉终结再发，/me 恒在首屏回包之后。
    static let bearyFeedFirstScreenDone = Notification.Name("bearyFeedFirstScreenDone")
    /// P0-3：App 级可达性变化广播（object = BearyReachability.shared，
    /// userInfo["isOnline"] 为 Bool；恒在主队列发出）：离线横幅、预取器
    /// 与联网重试均据此驱动，不再各起 monitor。
    static let bearyReachabilityDidChange = Notification.Name("BearyReachabilityDidChange")
}



/// 弹窗 present 统一守卫（审计 2026-11-02 弹窗组）：present 前须同时满足
/// presentedViewController == nil（无在途弹窗）与 view.window != nil（发起页
/// 仍在窗口内，异步回包时页已离线不得再弹）。调用方在 present 前调一次；
/// 异步路径（网络回包后才 present）在回包里再查一次，防期间状态变化。
enum BearyPresentGuard {
    static func canPresent(from vc: UIViewController) -> Bool {
        return vc.presentedViewController == nil && vc.view.window != nil
    }
}


/// 分享面板弹出接线（反馈／设置／个人页 ×2／标签页共用）：iPad popover 锚点＋
/// present 一次写好。锚点视图与矩形由调用方给——控件锚点传控件 bounds；
/// 无控件时传发起页 view＋中心零尺寸 rect、permittedArrowDirections = []（个人页
/// handleCellShare 口径，不一刀切）；completion 各留各的清理动作（清 zip／删临时文件／无）。
/// 详情／广场两处分享流程另有门控与组 items 整套，本 helper 只收锚点＋弹出，合流时锚点部分可走这里。
enum BearyShareSheet {
    static func present(
        _ activity: UIActivityViewController,
        from vc: UIViewController,
        sourceView: UIView,
        sourceRect: CGRect,
        permittedArrowDirections: UIPopoverArrowDirection = .any,
        completion: UIActivityViewController.CompletionWithItemsHandler? = nil
    ) {
        activity.completionWithItemsHandler = completion
        if let popover = activity.popoverPresentationController {
            popover.sourceView = sourceView
            popover.sourceRect = sourceRect
            popover.permittedArrowDirections = permittedArrowDirections
        }
        vc.present(activity, animated: BearyMotion.animated(true), completion: nil)
    }
}




// MARK: - 引用规则简化（2026-10-31 Li 定版，网页端+后端已部署，App 端本批落地）
// 来源作者判定：quote.is_mine 优先，其次 author_id 与当前用户 id 比对；身份不明时按他人
// 处理（fail-closed）。
enum BearyQuoteGate {

    static func sourceIsMine(isMine: Bool?, authorId: Int?) -> Bool {
        if let mine = isMine { return mine }
        if let aid = authorId, let uid = SessionManager.shared.currentUser?.id { return aid == uid }
        return false
    }

    static func sourceIsMine(quote: Quote?) -> Bool {
        guard let q = quote else { return false }
        return sourceIsMine(isMine: q.isMine, authorId: q.authorId)
    }

}


extension BearyQuoteGate {
    /// 引用卡可见性共享判定表（第十三批第 10 项；App 先用，网页侧按同一表收）。
    /// 判定顺序（与详情／卡片／时间线原口径逐项对过）：
    /// gone → 已删除；locked → 锁定占位；正文空（去空白后）→ 有效公开则已删除、否则锁定占位；
    /// 作者本人或当前有效公开 → 全文；其余 → 锁定占位。
    /// 与网页 quoteVisible（beary.html:1688–1696）同顺序、同终态，分叉处不硬合：
    /// 网页“无 author_id＋非公开＋有正文即显全文”是以后端裁剪为前提的形状推断，
    /// App 一律 fail-closed（作者身份只认 isMine／authorId，不凭正文反推）；
    /// 加载中／加载失败是 App 卡片异步拉取才有的态，不进本表；
    /// 展开态忘掉（BearyQuoteExpandState.forget）只发生在终态占位分支，调用方按态处理。
    enum Visibility: Equatable {
        case full
        case deleted
        case lockedPlaceholder(locked: Bool)
    }

    /// 共享判定表（Quote 体入口；作者身份走 sourceIsMine，isMine 优先）。
    static func quoteVisibility(quote: Quote) -> Visibility {
        quoteVisibility(
            gone: quote.gone,
            locked: quote.locked,
            content: quote.content ?? "",
            isEffectivelyPublic: quote.isEffectivelyPublic,
            viewerIsAuthor: sourceIsMine(quote: quote),
            visibility: quote.visibility
        )
    }

    /// 共享判定表（分解入参入口，供只有分解字段的调用方，如卡片 presentQuoteCard；
    /// 其 isPublic 入参调用方已折算为有效公开态，见该函数注释）。
    static func quoteVisibility(gone: Bool?, locked: Bool?, content: String, isEffectivelyPublic: Bool, viewerIsAuthor: Bool, visibility: String?) -> Visibility {
        if gone == true { return .deleted }
        if locked == true { return .lockedPlaceholder(locked: true) }
        if content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return isEffectivelyPublic ? .deleted : .lockedPlaceholder(locked: false)
        }
        if viewerIsAuthor || isEffectivelyPublic { return .full }
        return .lockedPlaceholder(locked: false)
    }

    /// 引用占位文案透传：visibility 参数只保留签名兼容，文案不再按可见档区分。
    static func placeholderTextForQuote(publishedAt: Int?, locked: Bool, visibility: String?) -> (main: String, detail: String?) {
        return placeholderText(publishedAt: publishedAt, locked: locked)
    }
    /// 引用占位文案（Li 最新决定：统一用“该日记已设为私密”，覆盖 2026-10-31 引用简化注释方向）：
    /// published_at 非 nil 即曾公开 → “该日记已设为私密”＋提醒句；
    /// locked 体且 published_at 为 nil 即从未公开 → “该日记未公开”（不谎称已转私密）；
    /// 非 locked 体且 published_at 缺失（旧形状/占位单篇回包）→ 曾公开与否未知，
    /// 只给主句“该日记已设为私密”、不加“已转”提醒句，绝不编造已转事实。
    static func placeholderText(publishedAt: Int?, locked: Bool) -> (main: String, detail: String?) {
        if publishedAt != nil {
            return ("该日记已设为私密", "原日记已转私密，引用内容已隐藏")
        }
        if locked {
            return ("该日记未公开", nil)
        }
        return ("该日记已设为私密", nil)
    }
}


// MARK: - 折叠行高批更新（收起锚定）

extension UITableView {

    /// 展开/收起行高批更新。展开时行高向下伸、行顶不动，走原口径。
    /// 收起时锚定折叠钮的屏幕位置：展开的 cell 可能比一屏高，用户为点「收起」
    /// 已滚进 cell 中部；行高骤缩后旧 offset 落在收起后的行之外，批更新会把
    /// 行顶贴到视口顶，日记被顶到上面。按新旧行高差同步回补 offset，与行高
    /// 伸缩同事务同 dur，钮在屏上不动、日记留在原地。
    /// - foldButtonContentY：折叠钮中心在表内容坐标系里的 Y（cell.foldButtonCenterY(in:)）。
    ///   拿不到、或行高没变矮时回落原口径。
    func performFoldHeightUpdate(collapsing: Bool, cell: UITableViewCell, at indexPath: IndexPath, foldButtonContentY: CGFloat?) {
        guard collapsing, let buttonY = foldButtonContentY else {
            performBatchUpdates(nil)
            return
        }
        let oldHeight = rectForRow(at: indexPath).height
        let newHeight = cell.systemLayoutSizeFitting(
            CGSize(width: bounds.width, height: 0),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        ).height
        let delta = newHeight - oldHeight
        guard delta < -0.5, newHeight > 0 else {
            performBatchUpdates(nil)
            return
        }
        // 钮在 cell 内的相对位置不变：行高缩 delta，钮的内容坐标同向移 delta；
        // offset 跟着移，钮的屏幕位置就不动。
        let oldOffsetY = contentOffset.y
        let buttonScreenY = buttonY - oldOffsetY
        let newButtonY = buttonY + delta
        let targetOffsetY = newButtonY - buttonScreenY
        let minOffsetY = -contentInset.top
        let maxOffsetY = contentSize.height + delta - bounds.height + contentInset.bottom
        let clampedTargetY = min(max(targetOffsetY, minOffsetY), max(maxOffsetY, minOffsetY))
        let targetOffset = CGPoint(x: 0, y: clampedTargetY)
        UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState], animations: {
            self.performBatchUpdates(nil, completion: { _ in
                // 兜底：若批更新内系统又动了 offset，这里一次复位（与目标一致时 no-op）。
                self.contentOffset = targetOffset
            })
            self.contentOffset = targetOffset
        })
    }

    /// 泛型出队：identifier 与 cell 类型一一对应，取不到同类型时新建一个同类型 cell 兜底，不崩。
    /// 审计 §一-4：五处 `as!` 强转收敛于此；注册点与类型当前一致，正常路径仍是复用池出队。
    func dequeueReusableCell<T: UITableViewCell>(ofType type: T.Type, withIdentifier identifier: String, for indexPath: IndexPath) -> T {
        if let cell = dequeueReusableCell(withIdentifier: identifier, for: indexPath) as? T {
            return cell
        }
        return T(style: .default, reuseIdentifier: identifier)
    }
}


// MARK: - 游标翻页累积去重（可复用资源第十六批第 8 项）

/// 游标翻页三处（标签页 / 回收站 / 盲盒池）累积时的同款去重：返回 items 里 id 未见过的项，
/// id 为空（nil）的项照常返回；新 id 记进 seen。调用方按自己的口径把“空 id”折成 nil
/// （盲盒把 "" 也当空；标签只把 nil 当空；回收站 id 非空）。
/// 游标推导与满页递归各留自己的——三处守卫刻意不同（回收站账号／鉴权代际、盲盒页数上限＋
/// 合格数目标、标签页去重过滤），不抽通用递归驱动。
enum BearyCursorPageLoad {
    static func fresh<Item>(_ items: [Item], id: (Item) -> String?, seen: inout Set<String>) -> [Item] {
        var out: [Item] = []
        out.reserveCapacity(items.count)
        for item in items {
            guard let itemId = id(item) else {
                out.append(item)
                continue
            }
            guard !seen.contains(itemId) else { continue }
            seen.insert(itemId)
            out.append(item)
        }
        return out
    }
}
