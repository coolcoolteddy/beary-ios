import UIKit
import UniformTypeIdentifiers

// O-2 拆分：震动／左滑／可见性／引用／折叠行高／游标翻页（自 BearyNativeCommon.swift 纯搬移，零行为变化）


// MARK: - 振动（Li 2026-10-26 批准三件套；2026-12-13 定设置加振动开关）
// 分档清单（2026-12-13 与 Muse 讨论定，22:26 Li 定再多来点不要太多）：
// selection 给多选勾选/底栏切段/负一屏交互落位/收藏切换/置顶与取消
// 置顶落地/小熊回应选定与取消/批量操作完成/应用锁解锁成功/主动下拉
// 同步真完成（2026-12-20 Li 批准补七处）；medium 给长按进多选（原直调
// 生成器绕过开关，本次收编门控，强度不变）；light 给按压确认/左滑删除/
// 菜单与批量删除确认落地（不用 success 档，批量删除在 finish 以 light
// 代 selection）；success 给保存发布等成功确认；warning 给拒绝/校验
// 失败/置顶达上限/批量操作失败；失败不另设 error 档。一动作一震不叠震：
// 自动同步完成/解锁失败/删除失败回滚不震；日历选日/标签与日记本切换/
// 弹窗出现/普通点按导航滚动不震。
// 开关默认开、关全关（prepare 一并门控）；系统触感关时系统自动不震；
// 不拿减动效门控（两者不是一回事）。
enum BearyHaptics {
    /// 设置页“振动”开关的 UserDefaults 键；默认开（无档位时读 true）。
    static let enabledDefaultsKey = "beary_haptics_enabled"
    static var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: enabledDefaultsKey, defaultValue: true)
    }
    static func setEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: enabledDefaultsKey)
        // 与音效同口径随设置同步（2026-12-21 Li 定）。
        BearySettingsSync.shared.noteLocalChange(key: enabledDefaultsKey)
    }
    private static var selectionGenerator: UISelectionFeedbackGenerator?
    private static func selectionGen() -> UISelectionFeedbackGenerator {
        if selectionGenerator == nil { selectionGenerator = UISelectionFeedbackGenerator() }
        return selectionGenerator!
    }
    /// 多选勾选/取消勾选、底栏切段、负一屏交互落位、收藏切换、置顶落地、
    /// 小熊回应、批量完成、解锁成功、主动下拉同步完成（最轻一档）。
    static func selection() {
        guard isEnabled else { return }
        selectionGen().selectionChanged()
    }
    static func stickerImpact(style: UIImpactFeedbackGenerator.FeedbackStyle, intensity: CGFloat) {
        guard isEnabled else { return }
        UIImpactFeedbackGenerator(style: style).impactOccurred(intensity: intensity)
    }
    private static var mediumGenerator: UIImpactFeedbackGenerator?
    private static func mediumGen() -> UIImpactFeedbackGenerator {
        if mediumGenerator == nil { mediumGenerator = UIImpactFeedbackGenerator(style: .medium) }
        return mediumGenerator!
    }
    /// 长按识别确认（进多选）：比勾选重一档，作模式进入的强确认；
    /// 后续勾选仍走 selection。读屏自定义操作进多选无长按，不震。
    static func medium() {
        guard isEnabled else { return }
        mediumGen().impactOccurred()
    }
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
    /// 通用按压轻震（80 包 W6 全量推广）：与点赞 tap 同款 .light，不自创档位；
    /// 菜单/批量删除确认落地同走此档（不用 success）。
    /// 不拿减动效门控（见本 enum 头注释：震动与减动效不是一回事）。
    static func press() {
        guard isEnabled else { return }
        light().impactOccurred()
    }
    /// 发布成功：服务端确认、成功反馈出现时。
    /// 通用成功确认，不只用于发布日记——详情可见性翻转、回复成功、
    /// 反馈邮件成功都在用；调用点一字未动。
    static func publishSuccess() {
        guard isEnabled else { return }
        notification().notificationOccurred(.success)
    }
    /// 拒绝：摇头 + toast 的主要拒绝路径上；置顶达上限、批量失败同档。
    static func rejectionWarning() {
        guard isEnabled else { return }
        notification().notificationOccurred(.warning)
    }
}


// MARK: - 左滑删除小工厂（Messages 通知行／会话行、DM 会话行三处同形骨架收一处）
// Notifications 变体（乐观删行＋失败回滚）与 Timeline 极简形（无震动／guard／a11y）各留，不收。
/// App 主动复制统一走本机剪贴板（localOnly）：MCP 密钥／诊断
/// 日志／反馈正文等不经通用剪贴板同步到其他设备（隐私优先，
/// 2026-12-19 Li 定）。系统文本选择复制不在此列。
enum BearyClipboard {
    static func copyLocalOnly(_ text: String) {
        UIPasteboard.general.setItems(
            [[UTType.utf8PlainText.identifier: text]],
            options: [.localOnly: true])
    }

    /// 完整密钥专用档（专家 G 组 28 MCP）：localOnly 之外设
    /// 120 秒过期，密钥不无限期滞留系统剪贴板、被之后在别的
    /// App 里误粘贴。普通文本复制仍走 copyLocalOnly 不过期。
    static let secretClipboardLifetime: TimeInterval = 120

    static func copySecretExpiring(_ text: String) {
        UIPasteboard.general.setItems(
            [[UTType.utf8PlainText.identifier: text]],
            options: [.localOnly: true,
                      .expirationDate: Date().addingTimeInterval(secretClipboardLifetime)])
    }

    /// 复制后回读核对（MCP 发送 pill 成功/失败判定用）：与直读
    /// UIPasteboard.general.string 逐字同义，收进本入口后全仓
    /// 只剩编辑器粘贴判定一处直读贴板（系统粘贴、非 App 复制）。
    static func copiedTextEquals(_ text: String) -> Bool {
        UIPasteboard.general.string == text
    }
}

/// 跳系统设置唯一入口：此前相机拒绝／大致位置／通知／定位引导
/// 四处各写一遍 openSettingsURLString 拼 URL 再 open。
enum BearySystemSettings {
    static func open() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}

/// 系统省电状态唯一判定：低电量模式开着，或 thermalState 到
/// serious/critical。此前天气覆盖层与上锁圆点微动各写一份同义
/// 判定（fair 及以下不算吃紧）；只认低电量的雪花/头像处口径
/// 不同，不走这里。只读系统现值、不自建监测。
enum BearyPowerState {
    static var isConstrained: Bool {
        if ProcessInfo.processInfo.isLowPowerModeEnabled { return true }
        switch ProcessInfo.processInfo.thermalState {
        case .serious, .critical:
            return true
        case .nominal, .fair:
            return false
        @unknown default:
            return false
        }
    }

    /// 省电状态变化通知名（低电量 + thermalState 各一）。
    static let changeNotificationNames: [Notification.Name] = [
        Notification.Name.NSProcessInfoPowerStateDidChange,
        ProcessInfo.thermalStateDidChangeNotification,
    ]
}

/// 当前 key window 唯一入口：此前主题落点／待处理 toast 各写
/// 一遍 connectedScenes 过滤，发布中心另有一份带回落的根视图版。
/// 通知点按找 chrome 容器、SceneDelegate 遍历全部场景口径不同，
/// 不走这里。
enum BearyKeyWindow {
    static func current() -> UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow }
    }

    /// key window 根视图；无 key window 时回落首个场景首个窗口
    /// 的根视图（发布中心 toast/pill 无 hostView 时的原口径，
    /// 后台／无窗口时 nil）。key window 存在但根视图为 nil 时
    /// 直接回 nil、不再回落，与原实现逐字同义。
    static func rootView() -> UIView? {
        if let window = current() {
            return window.rootViewController?.view
        }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first?.windows.first?.rootViewController?.view
    }
}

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


// MARK: - iCity 共享助手（可见性相对时间）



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
        let date = Date(millisecondsSince1970: ms)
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
        let date = Date(millisecondsSince1970: ms)
        return BearyLocalizedDate.slashDateString(from: date, timeZone: timeZone)
    }

    /// 气泡/会话时间口径：相对时间（刚刚/X 分钟前/X 小时前/X 天前；2026-11-11 定版带空格）。
    /// 新一轮 01：几秒内的时钟偏差仍算"刚刚"；明显未来（> 5 秒）不误报为刚发送，改走绝对时间显示。
    static func relativeTimeText(ms: Int?) -> String {
        guard let msValue = ms else { return "" }
        let date = Date(millisecondsSince1970: msValue)
        let diff = Date().timeIntervalSince(date)
        if diff < -5 { return BearyText.timeString(ms: msValue) }
        // 相对档位复用带空格共享实现（规范 §12）；共享实现无未来分支，故未来守卫放这里。
        return publishedRelativeString(publishedAtMs: msValue) ?? ""
    }
}


extension Notification.Name {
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
        if content.trimmed.isEmpty {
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
            return (NSLocalizedString("composer.quote.private_entry", comment: ""), NSLocalizedString("diary_card.quote_now_private", comment: ""))
        }
        if locked {
            return (NSLocalizedString("diary_card.quote_not_public", comment: ""), nil)
        }
        return (NSLocalizedString("composer.quote.private_entry", comment: ""), nil)
    }
}


// MARK: - 引用本地回填（2026-12-21）
// 纯本地后引用只存 quoteId：时间线／详情／卡片三处渲染共用本解析器
// 按 id 查本地桶回填，不再各判已删除／藏卡。查盘在后台队列，缓存与
// 回调都在主线程（调用方须在主线程调）。只缓存命中篇；未命中不缓存，
// 被引篇之后同步进来下次渲染还能查到。暗格／上锁篇回 .hidden，
// 调用方显已删除占位且不走服务器绕过滤镜（与卡片旧本地先行同口径）。
enum BearyQuoteLocalResolver {
    enum Result {
        case found(Entry)
        case locked
        case hidden
        case missing
    }

    // Keep only recently used positive hits. The existing main-thread owner
    // also owns recency; no new queue, expiry, or negative-cache policy.
    private struct PositiveCache {
        private static let capacity = 48
        private var entries: [String: Entry] = [:]
        private var recency: [String] = []

        mutating func entry(for id: String) -> Entry? {
            guard let entry = entries[id] else { return nil }
            touch(id)
            return entry
        }

        mutating func insert(_ entry: Entry, for id: String) {
            remove(id)
            if recency.count == Self.capacity {
                entries.removeValue(forKey: recency.removeFirst())
            }
            entries[id] = entry
            recency.append(id)
        }

        mutating func remove(_ id: String) {
            entries.removeValue(forKey: id)
            recency.removeAll { $0 == id }
        }

        private mutating func touch(_ id: String) {
            guard recency.last != id else { return }
            recency.removeAll { $0 == id }
            recency.append(id)
        }
    }

    private static var cache = PositiveCache()
    // A readable hit belongs to one live row snapshot and confirmed identity.
    // Invalidated or hidden sources never supply a body from the old cache.
    struct Authority {
        let owner: BearyBookmarkProjection.Owner
        let bucket: String
        let clear: BearyLocalClearDurableState.LocalMutationTicket
        let proof: BearyEntrySyncStore.RowSnapshot
        let rowOwner: UInt64

        static func capture() -> Self? {
            guard !BearyAppLockManager.shared.isLocked,
                  let bucket = BearyLocalBucket.confirmedBucket(),
                  let clear = BearyLocalClearDurableState.captureLocalMutation(),
                  let proof = BearyEntrySyncStore.RowSnapshot.capture() else { return nil }
            return Self(owner: BearyBookmarkStore.currentOwner(), bucket: bucket, clear: clear,
                        proof: proof, rowOwner: BearyPeoplePublicationFence.shared.rowOwnerGeneration)
        }

        func current() -> Bool {
            owner == BearyBookmarkStore.currentOwner()
                && bucket == BearyLocalBucket.confirmedBucket()
                && rowOwner == BearyPeoplePublicationFence.shared.rowOwnerGeneration
                && BearyLocalClearDurableState.acceptsLocalMutation(clear)
                && proof.current() && !BearyAppLockManager.shared.isLocked
        }
    }

    private struct Flight {
        let id = UUID()
        let authority: Authority
        var callbacks: [(Result) -> Void]
    }
    private static var cacheAuthority: Authority?
    private static var inFlight: [String: Flight] = [:]
    enum LegacyOutcome { case cached, locked, retryableFailure, retired }
    private typealias LegacyObserver = (LegacyOutcome) -> Void
    private static var legacyRequests: [String: UUID] = [:]
    private static var legacyRequestAuthorities: [String: Authority] = [:]
    private static var legacyRetirementCallbacks: [String: [LegacyObserver]] = [:]

    static func legacyRequestID(quoteId: String) -> UUID? { legacyRequests[quoteId] }

    static func observeLegacyRetirement(quoteId: String, request: UUID, completion: @escaping (LegacyOutcome) -> Void) {
        guard isLegacyRequestCurrent(quoteId: quoteId, request: request) else {
            DispatchQueue.main.async { completion(.retired) }
            return
        }
        legacyRetirementCallbacks[quoteId, default: []].append(completion)
    }

    private static func deliverLegacyCallbacks(_ callbacks: [LegacyObserver], outcome: LegacyOutcome = .retired,
                                               authority: Authority? = nil) {
        if !callbacks.isEmpty {
            DispatchQueue.main.async {
                callbacks.forEach { observer in
                    observer(authority?.current() == true ? outcome : .retired)
                }
            }
        }
    }

    static func beginLegacyRequest(quoteId: String) -> UUID {
        let id = UUID()
        let abandoned = legacyRetirementCallbacks.removeValue(forKey: quoteId) ?? []
        legacyRequests[quoteId] = id
        legacyRequestAuthorities[quoteId] = permissionAuthority.flatMap { $0.current() ? $0 : nil }
        deliverLegacyCallbacks(abandoned)
        return id
    }

    static func isLegacyRequestCurrent(quoteId: String, request: UUID) -> Bool {
        legacyRequests[quoteId] == request
    }

    static func legacyRequestAuthorityIsCurrent(quoteId: String, request: UUID) -> Bool {
        isLegacyRequestCurrent(quoteId: quoteId, request: request)
            && legacyRequestAuthorities[quoteId]?.current() == true
    }

    // An unobserved target is not permission to export its ID. Require a
    // current, positive-account, server-origin host with the exact stored
    // reference proved by the same strict primary census.
    static func legacyNetworkOwner(host: Entry, quoteId: String, request: UUID) -> BearyBookmarkProjection.Owner? {
        guard legacyRequestAuthorityIsCurrent(quoteId: quoteId, request: request),
              let authority = legacyRequestAuthorities[quoteId],
              authority.owner.accountId > 0, authority.owner.accountId == host.authorId,
              host.isMine != false, host.isContentVisible, !host.isSample, !host.isPlaceholder,
              !host.isFaceLocked, !host.isDeviceOnly, !host.isLocalOrigin,
              host.quote == nil, host.quoteId == quoteId, let hostId = host.id,
              localPrivacy(quoteId: quoteId) == .unobserved,
              permissionAuthority?.current() == true,
              permissions?.legacyReferenceByHost[hostId] == quoteId else { return nil }
        return authority.owner
    }

    static func finishLegacyRequest(quoteId: String, request: UUID, outcome: LegacyOutcome) {
        guard isLegacyRequestCurrent(quoteId: quoteId, request: request) else { return }
        legacyRequests[quoteId] = nil
        let authority = legacyRequestAuthorities.removeValue(forKey: quoteId)
        let callbacks = legacyRetirementCallbacks.removeValue(forKey: quoteId) ?? []
        deliverLegacyCallbacks(callbacks, outcome: outcome, authority: authority)
    }

    static func discardReadableCache(quoteId: String) { cache.remove(quoteId) }

    static func cachedEntry(for quoteId: String) -> Entry? {
        guard cacheAuthority?.current() == true, localPrivacy(quoteId: quoteId) == .ordinary else {
            cache = PositiveCache()
            cacheAuthority = nil
            return nil
        }
        return cache.entry(for: quoteId)
    }


    enum LocalPrivacy: Equatable { case pending, unobserved, ordinary, locked, hidden, retired }

    private struct PermissionRead {
        let id = UUID()
        let authority: Authority
        var callbacks: [(Bool) -> Void]
    }
    private static var permissionAuthority: Authority?
    private static var permissions: BearyEntrySyncStore.QuoteSourceIndex?
    private static var permissionRead: PermissionRead?
    private static var legacyCacheAuthority: Authority?

    static func localPrivacy(quoteId: String) -> LocalPrivacy {
        guard !quoteId.isEmpty else { return .hidden }
        guard permissionAuthority?.current() == true else {
            return Authority.capture() == nil ? .hidden : .pending
        }
        guard let permissions else { return .hidden }
        switch permissions.permission(for: quoteId) {
        case .some(.ordinary(day: _)): return .ordinary
        case .some(.locked): return .locked
        case .some(.hidden): return .hidden
        case .none: return .unobserved
        }
    }

    // Every visible request in the same authority epoch joins this one census,
    // without retaining the decoded library or doing file I/O on main.
    static func resolvePrivacy(quoteId: String, completion: @escaping (LocalPrivacy) -> Void) {
        let known = localPrivacy(quoteId: quoteId)
        guard known == .pending, let authority = Authority.capture() else {
            completion(known == .pending ? .hidden : known)
            return
        }
        let done: (Bool) -> Void = { accepted in
            guard accepted, authority.current() else { completion(.retired); return }
            let current = localPrivacy(quoteId: quoteId)
            completion(current == .pending ? .retired : current)
        }
        if let read = permissionRead, read.authority.current() {
            permissionRead?.callbacks.append(done)
            return
        }
        let abandoned = permissionRead?.callbacks ?? []
        let read = PermissionRead(authority: authority, callbacks: [done])
        permissionRead = read
        // Detach first. Callbacks can render again, but receipts of retired
        // requests never acquire the new census or return a readable body.
        if !abandoned.isEmpty { DispatchQueue.main.async { abandoned.forEach { $0(false) } } }
        DispatchQueue.global(qos: .userInitiated).async {
            let index = BearyEntrySyncStore.strictQuoteSourceIndex(accountId: authority.owner.accountId,
                                                                   source: authority.proof)
            DispatchQueue.main.async {
                guard permissionRead?.id == read.id else { return }
                let callbacks = permissionRead?.callbacks ?? []
                permissionRead = nil
                guard authority.current() else { callbacks.forEach { $0(false) }; return }
                permissionAuthority = authority
                permissions = index
                callbacks.forEach { $0(authority.current()) }
            }
        }
    }

    static func legacyCacheIsCurrent() -> Bool {
        legacyCacheAuthority?.current() == true
    }

    static func admitLegacyCacheWrite(quoteId: String) -> Bool {
        let privacy = localPrivacy(quoteId: quoteId)
        guard privacy == .ordinary || privacy == .unobserved,
              let authority = permissionAuthority, authority.current() else { return false }
        legacyCacheAuthority = authority
        return true
    }

    // Read only primary, no previous backup, embedded quote, or network.
    // The strict ID match rejects ambiguous copies and tombstoned sources.
    private static func primary(quoteId: String, authority: Authority) -> Entry? {
        guard authority.proof.current(),
              let rows = BearyEntrySyncStore.strictReceiptEntries(accountId: authority.owner.accountId,
                                                                matching: [quoteId]),
              rows.count == 1, let row = rows.first, row.id == quoteId,
              !row.isArchived, !row.isSample, !row.isPlaceholder,
              let blocked = BearyTombstoneStore.strictPeopleBlockedIds(accountId: authority.owner.accountId),
              !blocked.contains(quoteId),
              let trash = BearyTrashSyncStore.strictPeopleTrashIds(accountId: authority.owner.accountId,
                    expectedSequence: authority.proof.trash, expectedPublication: authority.proof.publication),
              !trash.contains(quoteId), authority.proof.current() else { return nil }
        return row
    }

    private static func owned(_ row: Entry, authority: Authority) -> Bool {
        guard row.isMine != false else { return false }
        if let author = row.authorId {
            return author == -1 || (author > 0 && author == authority.owner.accountId)
        }
        return row.isMine == true
    }

    /// Only the explicit lock action may obtain the locked row for the
    /// existing diary authentication gate. This is never a readable cache.
    static func resolveLockedForOpen(quoteId: String, completion: @escaping (Entry?, Authority?) -> Void) {
        guard let authority = Authority.capture() else { completion(nil, nil); return }
        DispatchQueue.global(qos: .userInitiated).async {
            let row = primary(quoteId: quoteId, authority: authority)
            DispatchQueue.main.async {
                guard authority.current(), let row, row.isFaceLocked, !row.isDeviceOnly,
                      owned(row, authority: authority) else { completion(nil, nil); return }
                completion(row, authority)
            }
        }
    }

    static func resolve(quoteId: String, completion: @escaping (Result) -> Void) {
        resolvePrivacy(quoteId: quoteId) { state in
            switch state {
            case .locked: completion(.locked); return
            case .hidden, .pending, .retired: completion(.hidden); return
            case .unobserved: completion(.missing); return
            case .ordinary: break
            }
            if let cached = cachedEntry(for: quoteId) {
                completion(.found(cached))
                return
            }
            guard let authority = permissionAuthority, authority.current(),
                  case .ordinary(let day)? = permissions?.permission(for: quoteId) else {
                completion(.hidden); return
            }
            if let flight = inFlight[quoteId], flight.authority.current() {
                inFlight[quoteId]?.callbacks.append(completion)
                return
            }
            let abandoned = inFlight[quoteId]?.callbacks ?? []
            let flight = Flight(authority: authority, callbacks: [completion])
            inFlight[quoteId] = flight
            if !abandoned.isEmpty { DispatchQueue.main.async { abandoned.forEach { $0(.hidden) } } }
            DispatchQueue.global(qos: .userInitiated).async {
                let local = BearyEntrySyncStore.strictQuotePrimaryEntry(
                    accountId: authority.owner.accountId, id: quoteId, day: day, source: authority.proof)
                DispatchQueue.main.async {
                    guard inFlight[quoteId]?.id == flight.id else { return }
                    let callbacks = inFlight.removeValue(forKey: quoteId)?.callbacks ?? []
                    guard authority.current(), let local else {
                        callbacks.forEach { $0(.hidden) }; return
                    }
                    if cacheAuthority?.current() != true {
                        cache = PositiveCache()
                        cacheAuthority = authority
                    }
                    cache.insert(local, for: quoteId)
                    callbacks.forEach { $0(authority.current() ? .found(local) : .hidden) }
                }
            }
        }
    }

    /// 被引篇删除／转非公开／编辑时定向失效（卡片引用缓存失效入口同调）。
    static func invalidate(quoteId: String) {
        cache.remove(quoteId)
        let bodyCallbacks = inFlight.removeValue(forKey: quoteId)?.callbacks ?? []
        legacyRequests.removeValue(forKey: quoteId)
        legacyRequestAuthorities.removeValue(forKey: quoteId)
        deliverLegacyCallbacks(legacyRetirementCallbacks.removeValue(forKey: quoteId) ?? [])
        permissionAuthority = nil
        permissions = nil
        let permissionCallbacks = permissionRead?.callbacks ?? []
        permissionRead = nil
        legacyCacheAuthority = nil
        if !bodyCallbacks.isEmpty || !permissionCallbacks.isEmpty {
            DispatchQueue.main.async {
                bodyCallbacks.forEach { $0(.hidden) }
                permissionCallbacks.forEach { $0(false) }
            }
        }
    }

    static func invalidateAll() {
        cache = PositiveCache()
        cacheAuthority = nil
        let bodyCallbacks = inFlight.values.flatMap { $0.callbacks }
        inFlight.removeAll()
        legacyRequests.removeAll()
        legacyRequestAuthorities.removeAll()
        let legacyCallbacks = legacyRetirementCallbacks.values.flatMap { $0 }
        legacyRetirementCallbacks.removeAll()
        deliverLegacyCallbacks(legacyCallbacks)
        permissionAuthority = nil
        permissions = nil
        let permissionCallbacks = permissionRead?.callbacks ?? []
        permissionRead = nil
        legacyCacheAuthority = nil
        if !bodyCallbacks.isEmpty || !permissionCallbacks.isEmpty {
            DispatchQueue.main.async {
                bodyCallbacks.forEach { $0(.hidden) }
                permissionCallbacks.forEach { $0(false) }
            }
        }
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
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        // 展开（或拿不到锚点）：行高与正文淡化/箭头同钟 normal；
        // 减动效无动画直达终值。
        guard collapsing, let buttonY = foldButtonContentY else {
            if reduceMotion {
                UIView.performWithoutAnimation {
                    performBatchUpdates(nil)
                    layoutIfNeeded()
                }
            } else {
                UIView.animate(withDuration: BearyMotion.normal, delay: 0,
                               options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]) {
                    self.performBatchUpdates(nil)
                }
            }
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
            if reduceMotion {
                UIView.performWithoutAnimation {
                    performBatchUpdates(nil)
                    layoutIfNeeded()
                }
            } else {
                UIView.animate(withDuration: BearyMotion.normal, delay: 0,
                               options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]) {
                    self.performBatchUpdates(nil)
                }
            }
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
        if reduceMotion {
            UIView.performWithoutAnimation {
                performBatchUpdates(nil)
                contentOffset = targetOffset
                layoutIfNeeded()
            }
            return
        }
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

/// 游标翻页两处（标签页 / 回收站）累积时的同款去重：返回 items 里 id 未见过的项，
/// id 为空（nil）的项照常返回；新 id 记进 seen。调用方按自己的口径把“空 id”折成 nil
/// （标签只把 nil 当空；回收站 id 非空）。
/// 游标推导与满页递归各留自己的——两处守卫刻意不同（回收站账号／鉴权代际、
/// 标签页去重过滤），不抽通用递归驱动。
enum BearyCursorPageLoad {
    /// 整表去重（2026-12-13 同类审计：首屏整表直赋不去重，服务端/缓存
    /// 快照一旦带重复就原样显示）：按 id 首个为准；无 id/空 id 保留
    /// （身份不明不误删，与 fresh 同口径）。
    static func dedupedById<Item>(_ items: [Item], id: (Item) -> String?) -> [Item] {
        var seen: Set<String> = []
        return fresh(items, id: { item in
            guard let itemId = id(item), !itemId.isEmpty else { return nil }
            return itemId
        }, seen: &seen)
    }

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

// MARK: - 约束优先级工具（原在 BearyOnboardingViewController.swift，随新手引导删除挪到共用文件）

extension NSLayoutConstraint {
    func withPriority(_ priority: UILayoutPriority) -> NSLayoutConstraint {
        self.priority = priority
        return self
    }
}
