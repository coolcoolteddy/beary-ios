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

    /// 1.0 上线总开关（2026-12-05 Li 定藏展示面）：只藏展示面，不再锁功能门。
    /// 开（true）时各展示面（皇冠、设置 Plus 入口、首页礼物钮、Plus 页入口、
    /// Plus 角标／文案、付费提示）在调用处读本开关隐藏。功能门是否放行另由
    /// `openAllFeaturesForLaunch` 定（见下）。
    static let hidePlusForLaunch = false

    /// 1.0 功能全开（2026-12-10 Li 定：先让大家用，不管 Plus；测试过的人
    /// 后续送会员）。开（true）时 `canUsePlusFeature` 一律回 true——原图
    /// 上传、原图视频、小组件内容等功能门全开。现行两开关均为 false：
    /// Plus 展示面已上线、功能门走真实 Plus 判断（2026-12-11 起）。
    /// 再开全开期时只改这一处为 true；关回 false 即恢复真实判断，
    /// 各调用点传入 `requirePlus` 的 fallback 自动生效，不用改调用点。
    static let openAllFeaturesForLaunch = false

    /// 测试版判定：渠道非 appstore（beta／缺失，本地／模拟器／侧载）即测试版；
    /// 渠道 appstore 是 App Store 分发链路、同一构建先经 ASC 上 TestFlight 再上
    /// 商店（二进制不变，2026-12-19 渠道断言口径），光看渠道分不出 TF 与商店版——
    /// 150 包因此把 TF 判成商店版、开发者模式入口恒关（2026-12-20 Li 真机反馈）。
    /// appstore 渠道再看收据：TF 的收据是 sandboxReceipt，商店版是 receipt。
    /// 渠道由构建配置注入、不要手改 Info.plist；打包后
    /// tools/check-distribution-channel.py 断言产物渠道，不符打包直接失败。
    static var isTestFlight: Bool {
        let channel = Bundle.main.object(forInfoDictionaryKey: "BearyDistributionChannel") as? String
        if channel != "appstore" { return true }
        return Bundle.main.appStoreReceiptURL?.lastPathComponent == "sandboxReceipt"
    }

    /// 真实 Plus（三态）：true 已确认是 Plus；false 已确认不是；
    /// nil 未确认——plus、plusUntil 与 plusFree 三个字段都缺失，
    /// 调用方不得直接判非 Plus。
    /// 永久 Plus 阈值（2100-01-01 毫秒）：plusUntil 达到即永久档，
    /// 不按到期收回。保管库快照恢复的到期判断共用本值。
    static let permanentPlusUntilMs = 4102444800000

    static func realPlusState(user: MeUser?) -> Bool? {
        if user?.plus == true { return true }
        if user?.plusFree == true { return true }
        if let until = user?.plusUntil {
            let now = Int(Date().timeIntervalSince1970 * 1000)
            return until >= permanentPlusUntilMs || until > now
        }
        if user?.plus == false { return false }
        return nil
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
        let revenueCatPlus = BearyRevenueCat.shared.hasSyncedEntitlement
            && BearyRevenueCat.shared.isPlusActive
        let serverPlus = realPlusState(user: user) ?? false
        return BearyDeveloperMode.effectivePlus(revenueCatPlus || serverPlus)
    }

    /// 离线宽限期（本地化批3 G）：上次确认的 Plus 状态在 7 天内
    /// 可作宽限——断网冷启动／/me 未回时老 Plus 不被降级拦本地
    /// 功能（视频时长、第二本日记本、附件大小、标签数等）。
    /// 7 天足够覆盖出差断网，又不让已取消订阅长期白用；到期
    /// 判定仍以 plusUntil 为准，宽限只补「状态未确认」这一格。
    static let offlineGraceDays = 7

    /// 保管库快照是否在宽限内确认过 Plus：plusSavedAtMs 在宽限
    /// 期内，且快照本身为 Plus（plus／plusFree 为 true，或
    /// plusUntil 未过期／永久）。无保存时刻（旧记录）不宽限。
    static func snapshotWithinGrace(plus: Bool?, plusUntil: Int?, plusFree: Bool?,
                                    plusSavedAtMs: Double?, nowMs: Double) -> Bool {
        // plusUntil 未过期／永久：到期时间本身就是确认，不看
        // 快照年龄（年付／终身用户断网超 7 天不误杀）。与
        // plus／plusFree 是或的关系（注释口径）：plusUntil 已过期
        // 但限免／授予仍在时不得短路成非 Plus，继续走下面的
        // 快照年龄判定（2026-12-19 专家待定第 4 条）。
        if let until = plusUntil,
           until >= permanentPlusUntilMs || Double(until) > nowMs {
            return true
        }
        guard let savedAt = plusSavedAtMs,
              nowMs - savedAt <= Double(offlineGraceDays) * 24 * 3600 * 1000,
              savedAt <= nowMs else { return false }
        return plus == true || plusFree == true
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

    /// 功能门唯一入口：`openAllFeaturesForLaunch` 开着时恒回 true、
    /// 人人能用；现行 false，走真实 Plus 判断
    /// （2026-11-30 Li 定，TF 测内购用服务端 24 小时测试有效期）。
    /// 状态未确认（未取到 /me／三字段未知）时先走 7 天离线宽限，
    /// 宽限外按非 Plus 计；明确登出／过期不宽限（见
    /// withinOfflineGrace）。展示皇冠 isRealPlus 不走宽限。
    static func canUsePlusFeature(user: MeUser?) -> Bool {
        // 开发者模式强制关 Plus：离线宽限也不放行，免费态测得干净。
        if BearyDeveloperMode.isPlusForcedOff { return false }
        if openAllFeaturesForLaunch { return true }
        if isRealPlus(user: user) { return true }
        return withinOfflineGrace(user: user)
    }

    /// 免费档上限（2026-12-11 Li 定版 12 项）：标签 10 个、日记本默认本外
    /// 1 本、单份附件 10MB、回收站 30 天（Plus 90 天）。超额只冻结新增，
    /// 存量不删、不改（到期降级同口径）。
    static let freeTagLimit = 10
    static let freeDiaryBookLimit = 1
    static let freeAttachmentMaxBytes: Int64 = 10 * 1024 * 1024
    static let freeTrashRetentionDays = 30
    static let plusTrashRetentionDays = 90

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
        if BearyDeveloperMode.isPlusForcedOff { return plusTrashRetentionDays }
        if canUsePlusFeature(user: user) { return plusTrashRetentionDays }
        if user != nil, realPlusState(user: user) == nil {
            return plusTrashRetentionDays
        }
        return freeTrashRetentionDays
    }

    /// Plus 已过期证据：服务端 plusUntil 是过去时刻（非永久档），且当前
    /// 已确认非 Plus。回收站降档保护据此区分「Plus 过期后 31–90 天
    /// 存量」与从未开通过的免费用户——前者进页先提示、不得静默真删，
    /// 后者仍按免费 30 天正常清理。plusUntil 缺失（从未开通／未知态）
    /// 不算过期证据，未知态保留天数已 fail-safe 90 天不真删。
    static func hasExpiredPlus(user: MeUser?) -> Bool {
        guard let user = user, let until = user.plusUntil,
              until < permanentPlusUntilMs else { return false }
        let now = Int(Date().timeIntervalSince1970 * 1000)
        return until <= now && canUsePlusFeature(user: user) == false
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
        let page = BearyPlusPageViewController(isPlus: isRealPlus(user: SessionManager.shared.currentUser))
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
    /// 被锁住时的反馈：`hidePlusForLaunch` 开着时只弹 toast「小熊正在
    /// 准备这个功能」；现行开关关闭（Plus 已上线），走调用方传入的
    /// `fallback`（进 Plus 页或原拒绝文案），不用改调用点。
    /// 本函数只弹 toast、不震动：九宫格的拒绝震动留在各调用点的 fallback 里，
    /// 不得与 helper 叠加（见下方“Plus 门收口”注释）。
    @discardableResult
    static func requirePlus(user: MeUser?, in view: UIView, fallback: () -> Void) -> Bool {
        if canUsePlusFeature(user: user) { return true }
        if hidePlusForLaunch {
            BearyToast.show(in: view, message: comingSoonMessage)
        } else {
            fallback()
        }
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
