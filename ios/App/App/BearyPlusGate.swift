import Foundation
import UIKit

/// Plus 统一控制门（2026-11-24 Li 定，已写进日记规范 v29）：
/// 测试版与商店版都走真实 Plus 判断（2026-11-30 Li 定，TF 测内购
/// 走服务端 24 小时测试有效期，取代 2026-11-29 C5 的 TF 免费口径）。
/// 全 App 5 个 Plus 功能门（九宫格、原图上传、景深背景、编辑时限、许愿墙发起）
/// 一律调 `canUsePlusFeature` 判断，各调用方不用动。
///
/// 真实 Plus 口径（唯一）：与服务端 isPlusEffective 同口径
/// max(plus_until, plus_free_until) > now——/me 下发的 plus 为 true，
/// 或 plusUntil 未过期，或 plusFree 为 true（限免期内）。
///（许愿墙旧口径：永久阈值 4102444800000，即 2100-01-01；/me 的
/// plus_until 本身已是 max 后的有效值，plusFree 是限免期是否在期内的
/// 布尔值，并进来与服务端同口径。）
///
/// TF 测内购（2026-11-30 Li 定）：测试版购买／恢复／续订与正式版同走
/// 服务端验单；服务端对沙盒非白名单购买发 24 小时测试权益（到点自动
/// 收回，含永久档）。旧的 TF 本地 Plus 标记（beary_plus_local_testflight）
/// 已删除——本地标记永不过期，会架空 24 小时窗口。
///
/// 展示逻辑不走这扇门：个人页／日记卡作者／ID 卡皇冠、设置页 Plus 入口、Plus 页
/// 本身继续读真实 plus（见 `isRealPlus`），门按非 Plus 来时皇冠也不跟着亮。
enum BearyPlusGate {

    /// 测试版判定（fail-closed，2026-12-20 专家审计第 7 组
    /// ＋同日 TF 收据判定合并）：显式 beta（本地／模拟器／
    /// 侧载）即测试版；appstore 是 App Store 分发链路、同一
    /// 构建先经 ASC 上 TestFlight 再上商店（二进制不变），
    /// 光看渠道分不出 TF 与商店版——150 包因此把 TF 判成
    /// 商店版、开发者模式入口恒关（Li 真机反馈），故
    /// appstore 再看收据：sandboxReceipt 是 TF、receipt
    /// 是商店版。缺失／拼错／未展开一律商店版，漏注入的
    /// 商店包不带开发者模式与 Plus 本机解锁。渠道由构建
    /// 配置注入、不要手改 Info.plist；打包后
    /// tools/check-distribution-channel.py 断言产物渠道，
    /// 不符打包直接失败。判定本体在
    /// BearyDistributionChannel（进单测 target 钉口径）。
    static var isTestFlight: Bool {
        BearyDistributionChannel.isCurrentTestFlight
    }

    /// 真实 Plus（三态）：true 已确认是 Plus；false 已确认不是；
    /// nil 未确认——plus、plusUntil 与 plusFree 三个字段都缺失，
    /// 调用方不得直接判非 Plus。
    /// 永久 Plus 阈值（2100-01-01 毫秒）：plusUntil 达到即永久档，
    /// 不按到期收回。保管库快照恢复的到期判断共用本值。
    static let permanentPlusUntilMs = BearyPlusGateLogic.permanentPlusUntilMs

    static func realPlusState(user: MeUser?) -> Bool? {
        BearyPlusGateLogic.realPlusState(
            plus: user?.plus, plusFree: user?.plusFree, plusUntil: user?.plusUntil,
            nowMs: Date.nowMs)
    }

    /// 展示用真实 Plus（皇冠等）：未确认按 false 计；开发者模式覆盖仍走
    /// BearyDeveloperMode.effectivePlus，与旧口径一致。
    /// 真实 Plus 是两个发放来源的并集，任一为真即 Plus：
    /// ① RevenueCat plus 权益（App 内购买，webhook 未到时先认）；
    /// ② 服务端 /me 三字段（后台授予、限免、TF 测试权益只存在服务端，
    ///    RevenueCat 查不到——2026-12-13 实证：后台授予的 Plus 在
    ///    CustomerInfo 同步后被旧口径「已同步只认 RevenueCat」盖成
    ///    非 Plus，年度回顾仍弹开通引导）。
    /// 两边都不是才非 Plus；到期由各自的到期时间收回（plusUntil 过期、
    /// 权益 isActive 转 false），并集不延长任何一边的有效期。
    static func isRealPlus(user: MeUser?) -> Bool {
        // 未登录恒非 Plus（2026-12-16 Li 真机报登出后功能未禁用）：
        // RevenueCat 登出回匿名身份后，同一 Apple ID 的商店权益仍在
        // 匿名 CustomerInfo 上，并集口径会把游客误判 Plus。Plus 认
        // 账号，游客只保留开发者覆盖，商店权益登录后才计。
        guard user != nil else {
            return BearyDeveloperMode.effectivePlus(false)
        }
        let revenueCatPlus = BearyRevenueCat.shared.isActive(for: user?.id)
        let serverPlus = realPlusState(user: user) ?? false
        return BearyDeveloperMode.effectivePlus(revenueCatPlus || serverPlus)
    }

    /// 离线宽限期（本地化批3 G）：上次确认的 Plus 状态在 7 天内
    /// 可作宽限——断网冷启动／/me 未回时老 Plus 不被降级拦本地
    /// 功能（视频时长、第二本日记本、附件大小、标签数等）。
    /// 7 天足够覆盖出差断网，又不让已取消订阅长期白用；到期
    /// 判定仍以 plusUntil 为准，宽限只补「状态未确认」这一格。
    static let offlineGraceDays = BearyPlusGateLogic.offlineGraceDays

    /// 保管库快照是否在宽限内确认过 Plus：plusSavedAtMs 在宽限
    /// 期内，且快照本身为 Plus（plus／plusFree 为 true，或
    /// plusUntil 未过期／永久）。无保存时刻（旧记录）不宽限。
    static func snapshotWithinGrace(plus: Bool?, plusUntil: Int?, plusFree: Bool?,
                                    plusSavedAtMs: Double?, nowMs: Double) -> Bool {
        BearyPlusGateLogic.snapshotWithinGrace(
            plus: plus, plusUntil: plusUntil, plusFree: plusFree,
            plusSavedAtMs: plusSavedAtMs, nowMs: nowMs)
    }

    /// 当前会话是否落在宽限内：只给「会话未确认／断网」——
    /// 已登录但三字段未知，或未取到用户且 authUnknown（/me 网络
    /// 失败、身份未证实）。明确登出（保管库已清、无快照）与
    /// 401 确认游客（authUnknown 为 false）不宽限；Plus 跟账号
    /// 不跟 Apple ID、登出非 Plus 口径不变。
    static func withinOfflineGrace(user: MeUser?) -> Bool {
        if let user {
            guard realPlusState(user: user) == nil else { return false }
            guard let userId = user.id, let stored = BearyAccountVault.shared.load(userId: userId) else { return false }
            return snapshotWithinGrace(plus: stored.plus, plusUntil: stored.plusUntil,
                                       plusFree: stored.plusFree,
                                       plusSavedAtMs: stored.plusSavedAtMs,
                                       nowMs: Date().timeIntervalSince1970 * 1000)
        }
        guard SessionManager.shared.authUnknown,
              let stored = BearyAccountVault.shared.loadSingle(),
              !stored.unrecoverable else { return false }
        return snapshotWithinGrace(plus: stored.plus, plusUntil: stored.plusUntil,
                                   plusFree: stored.plusFree,
                                   plusSavedAtMs: stored.plusSavedAtMs,
                                   nowMs: Date().timeIntervalSince1970 * 1000)
    }

    /// 离线宽限剩余天数（向上取整、至少 1）：宽限截止与
    /// plusUntil 到期取早者，不在宽限内回 nil。Plus 页明示用，
    /// 不恒报 7 天高估权益期。
    static func offlineGraceRemainingDays(user: MeUser?) -> Int? {
        guard withinOfflineGrace(user: user) else { return nil }
        let stored: BearyStoredAccount?
        if let user, let userId = user.id {
            stored = BearyAccountVault.shared.load(userId: userId)
        } else {
            stored = BearyAccountVault.shared.loadSingle()
        }
        guard let stored, let savedAtMs = stored.plusSavedAtMs else { return nil }
        var deadlineMs = savedAtMs + Double(offlineGraceDays) * 24 * 3600 * 1000
        if let until = stored.plusUntil, until < Int(deadlineMs),
           until < permanentPlusUntilMs {
            deadlineMs = Double(until)
        }
        let remainingMs = deadlineMs - Date().timeIntervalSince1970 * 1000
        guard remainingMs > 0 else { return nil }
        return max(1, Int(ceil(remainingMs / (24 * 3600 * 1000))))
    }

    /// 功能门唯一入口：走真实 Plus 判断
    /// （2026-11-30 Li 定，TF 测内购用服务端 24 小时测试有效期；
    /// 上线期两死开关已删，2026-12-20 收口第 8 项）。
    /// 状态未确认（未取到 /me／三字段未知）时先走 7 天离线宽限，
    /// 宽限外按非 Plus 计；明确登出／过期不宽限（见
    /// withinOfflineGrace）。展示皇冠 isRealPlus 不走宽限。
    static func canUsePlusFeature(user: MeUser?) -> Bool {
        // 开发者模式强制关 Plus：离线宽限也不放行，免费态测得干净。
        // 上线期全开死开关已删，Logic 的 openAll 恒 false。
        if BearyDeveloperMode.isPlusForcedOff { return false }
        return BearyPlusGateLogic.canUsePlusFeature(
            openAll: false,
            isRealPlus: isRealPlus(user: user),
            withinOfflineGrace: withinOfflineGrace(user: user))
    }

    /// 限额登记（唯一数值出处，2026-12-20 收口第 8 项）：各模块只转调
    /// 本表、不各自写死数值；改限额只改这里（文案里的数字另同步）。
    /// 免费档（2026-12-11 Li 定版 12 项）：标签 10 个、日记本默认本外
    /// 1 本、单份附件 10MB、回收站 30 天（Plus 90 天）、置顶 3 篇、
    /// 视频 60 秒／100MB、年报免费预览 4 页。超额只冻结新增，
    /// 存量不删、不改（到期降级同口径）。
    /// 转录配额两档：免费月 30 分钟／单条 10 分钟，
    /// Plus 月 180 分钟／单条 60 分钟。
    static let freeTagLimit = BearyPlusGateLogic.freeTagLimit
    static let freeDiaryBookLimit = BearyPlusGateLogic.freeDiaryBookLimit
    static let freeAttachmentMaxBytes: Int64 = BearyPlusGateLogic.freeAttachmentMaxBytes
    static let freeTrashRetentionDays = BearyPlusGateLogic.freeTrashRetentionDays
    static let plusTrashRetentionDays = BearyPlusGateLogic.plusTrashRetentionDays
    static let freePinLimit = 3
    static let freeVideoMaxDurationSeconds = BearyPlusGateLogic.freeVideoMaxDurationSeconds
    static let freeVideoMaxBytes = BearyPlusGateLogic.freeVideoMaxBytes
    static let freeAnnualReportPageCount = 4
    static let freeTranscriptMonthlyMinutes = 30
    static let plusTranscriptMonthlyMinutes = 180
    static let freeTranscriptSingleMinutes = 10
    static let plusTranscriptSingleMinutes = 60

    /// 回收站保留天数（门控口径唯一出处）：Plus 90 天、免费（含游客）30 天。
    /// 倒计时显示、本地过期清理、删帖进桶的 daysLeft 快照、回收站到期
    /// 通知都走这里，不各自写死天数。
    /// fail-safe（本地化批1止血）：已登录但 Plus 态未知（三字段都缺失、
    /// RevenueCat 也无权益，如冷启动 /me 未回且保管库无 Plus 快照）按
    /// 90 天计，绝不按 30 天——本地过期清理是真删，未知态按免费档清
    /// 会把 Plus 用户 31–90 天的回收站条目删掉；多留到 /me 确认后再
    /// 按真实档位清，只晚清、不误删。游客（user 为 nil）与已确认免费
    /// 仍 30 天。
    static func trashRetentionDays(user: MeUser?) -> Int {
        // 开发者模式强制关 Plus 只改门控判定，绝不按免费档真删回收站：
        // 强制关期间保留天数恒按 Plus 档，31–90 天条目不被本地清理误删。
        return BearyPlusGateLogic.trashRetentionDays(
            canUsePlus: canUsePlusFeature(user: user),
            isLoggedIn: user != nil,
            realStateUnknown: user != nil && realPlusState(user: user) == nil,
            plusForcedOff: BearyDeveloperMode.isPlusForcedOff)
    }

    /// Display and reminder deadline for the existing local downgrade protection.
    /// This does not grant or change a retention period in the purge path.
    static func trashPresentationRetentionDays(item: TrashItem, retentionDays: Int,
                                               isLocalBucket: Bool, hasExpiredPlus: Bool) -> Int {
        guard retentionDays == freeTrashRetentionDays,
              isLocalBucket || item.isLocalOnly,
              hasExpiredPlus || (item.daysLeft ?? 0) > freeTrashRetentionDays else {
            return retentionDays
        }
        return plusTrashRetentionDays
    }

    /// Plus 已过期证据：服务端 plusUntil 是过去时刻（非永久档），且当前
    /// 已确认非 Plus。回收站降档保护据此区分「Plus 过期后 31–90 天
    /// 存量」与从未开通过的免费用户——前者进页先提示、不得静默真删，
    /// 后者仍按免费 30 天正常清理。plusUntil 缺失（从未开通／未知态）
    /// 不算过期证据，未知态保留天数已 fail-safe 90 天不真删。
    static func hasExpiredPlus(user: MeUser?) -> Bool {
        BearyPlusGateLogic.hasExpiredPlus(
            plusUntil: user?.plusUntil,
            nowMs: Date.nowMs,
            canUsePlus: canUsePlusFeature(user: user))
    }

    /// 呈现链顶：presenter 已有 modal 时改走链顶呈现，不静默吞点按（opt-B13）。
    static func topPresenter(from presenter: UIViewController) -> UIViewController {
        var top = presenter
        while let presented = top.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }

    /// 撞门直跳 Plus 页（2026-12-11 Li 定）：各门 fallback 统一走这里。
    static func presentPlusPage(from presenter: UIViewController) {
        let presenter = topPresenter(from: presenter)
        guard presenter.presentedViewController == nil else { return }
        let page = BearyPlusPageViewController(isPlus: isRealPlus(user: SessionManager.shared.currentUser), allowsCatalogOnDisplay: true)
        if page.configurePhoneSheet(from: presenter) {
            presenter.present(page, animated: BearyMotion.animated(true))
            return
        }
        if presenter.traitCollection.horizontalSizeClass == .compact {
            page.modalPresentationStyle = .fullScreen
            let edgeDismiss = BearyEdgeDismissController()
            edgeDismiss.attach(to: page)
            page.transitioningDelegate = edgeDismiss
            presenter.present(page, animated: BearyMotion.animated(true)) {
                // 过渡代理弱引用：呈现完成后由页面自身强持有，避免中途释放。
                page.plusGateEdgeDismiss = edgeDismiss
            }
            return
        }
        presenter.present(page, animated: BearyMotion.animated(true))
    }

    /// 被锁住的 Plus 功能点按反馈文案（2026-12-06 06:31 Li 定版）：
    /// 「小熊正在准备这个功能」。中文原文在 Localizable.xcstrings
    ///（key `plus_gate.coming_soon`），英文为 agent 译法、非 Li 定版；
    /// 各调用点一律走 `requirePlus`／`showComingSoon`，不要各自硬编码。
    static let comingSoonMessage = NSLocalizedString("plus_gate.coming_soon", comment: "")

    /// 被锁住的 Plus 功能被点按时的统一反馈：只弹 toast，不进 Plus 页、
    /// 不做其他事。仅供已在手边拿到门结果、没有 `MeUser` 可传的调用点
    /// （原图上传弹窗）复用同一份文案；其余调用点一律走 `requirePlus`。
    static func showComingSoon(in view: UIView) {
        BearyToast.show(in: view, message: comingSoonMessage)
    }

    /// Plus 门统一入口（2026-12-06 Li 定）：返回 true 表示可用，调用方放行；
    /// 返回 false 表示已锁住，调用方直接 return，不做其他事。
    /// 被锁住时的反馈：走调用方传入的 `fallback`
    /// （进 Plus 页或原拒绝文案），不用改调用点。
    /// 本函数只弹 toast、不震动：九宫格的拒绝震动留在各调用点的 fallback 里，
    /// 不得与 helper 叠加（见下方“Plus 门收口”注释）。
    @discardableResult
    static func requirePlus(user: MeUser?, in view: UIView, fallback: () -> Void) -> Bool {
        if canUsePlusFeature(user: user) { return true }
        fallback()
        return false
    }

    /// Plus 门收口：各门文案集中于此；拒绝反馈（拒绝震动＋toast）与
    /// 服务端 not_plus 回包的 toast 共用。查态本身走统一门 canUsePlusFeature／
    /// SessionManager.isPlus（同口径）。各门保留自己的查态、只共用文案与拒绝反馈
    /// 的原因：编辑资料页景深门控是两档值（选择页 fresh 值优先、fetchedPlus
    /// 兜底）；`requirePlus` 只做“放行判断＋coming-soon toast／fallback”，不包办震动。
    /// 拒绝反馈（调用方已判过态时用）：拒绝震动＋toast。
    static func deny(in view: UIView, message: String) {
        BearyHaptics.rejectionWarning()
        BearyToast.show(in: view, message: message)
    }
}
