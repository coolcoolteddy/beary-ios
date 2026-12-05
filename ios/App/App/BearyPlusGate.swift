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
/// 本身继续读真实 plus（见 `isRealPlus`），统一门全开时皇冠也不跟着亮。
enum BearyPlusGate {

    /// 1.0 上线总开关（2026-12-05 Li 定）：藏 Plus 展示面、功能门强制全开。
    /// 开（true）时：canUsePlusFeature 一律回 true（九宫格／原图上传／景深背景／
    /// 编辑时限／许愿墙发起／视频日记／小组件锁态全放开）；各展示面（皇冠、设置 Plus
    /// 入口、首页礼物钮、Plus 页入口、Plus 角标／文案、付费提示）另在调用处读本开关隐藏。
    /// 恢复方法：Plus 上线时只改这一处为 false，展示面放回、门恢复真实 Plus 判断，
    /// 不用重写功能逻辑。
    static let hidePlusForLaunch = true

    /// 测试版判定：与 beta 徽标同款口径（SceneDelegate.shouldShowBetaBadge）——
    /// Info.plist 的 BearyDistributionChannel 为 "appstore" 即商店版，其余
    /// （beta／缺失）即测试版（TF）。商店版打包时把该值改成 "appstore"。
    static var isTestFlight: Bool {
        (Bundle.main.object(forInfoDictionaryKey: "BearyDistributionChannel") as? String) != "appstore"
    }

    /// 真实 Plus（三态）：true 已确认是 Plus；false 已确认不是；
    /// nil 未确认——plus、plusUntil 与 plusFree 三个字段都缺失，
    /// 调用方不得直接判非 Plus。
    static func realPlusState(user: MeUser?) -> Bool? {
        if user?.plus == true { return true }
        if user?.plusFree == true { return true }
        if let until = user?.plusUntil {
            let now = Int(Date().timeIntervalSince1970 * 1000)
            return until >= 4102444800000 || until > now
        }
        if user?.plus == false { return false }
        return nil
    }

    /// 展示用真实 Plus（皇冠等）：未确认按 false 计；开发者模式覆盖仍走
    /// BearyDeveloperMode.effectivePlus，与旧口径一致。
    static func isRealPlus(user: MeUser?) -> Bool {
        return BearyDeveloperMode.effectivePlus(realPlusState(user: user) ?? false)
    }

    /// 功能门唯一入口：测试版与商店版都走真实 Plus 判断（2026-11-30 Li 定，
    /// TF 测内购用服务端 24 小时测试有效期）。
    static func canUsePlusFeature(user: MeUser?) -> Bool {
        if hidePlusForLaunch { return true }
        return isRealPlus(user: user)
    }

    /// Plus 门收口：三处"仅 Plus…"文案集中于此；拒绝反馈（拒绝震动＋toast）与
    /// 服务端 not_plus 回包的 toast 共用。查态本身走统一门 canUsePlusFeature／
    /// SessionManager.isPlus（同口径）。未收成一句话 requirePlus 的原因：
    /// 九宫格拒绝含摇头＋拒绝音（自有 playDenyShake，与 helper 的震动重复不得
    /// 叠加），编辑资料页景深门控是两档值（选择页 fresh 值优先、fetchedPlus
    /// 兜底），故各门保留自己的查态，只共用文案与拒绝反馈。
    /// 仅 Plus 会员可使用九宫格版式
    static let nineGridMessage = NSLocalizedString("plus_gate.nine_grid_message", comment: "")
    /// 仅 Plus 会员可使用景深背景
    static let depthBackgroundMessage = NSLocalizedString("plus_gate.depth_background_message", comment: "")
    /// 仅 Plus 会员可发起许愿
    static let wishMessage = NSLocalizedString("wish.create.not_plus", comment: "")

    /// 拒绝反馈（调用方已判过态时用）：拒绝震动＋toast。
    static func deny(in view: UIView, message: String) {
        BearyHaptics.rejectionWarning()
        BearyToast.show(in: view, message: message)
    }

    /// 服务端 not_plus 回包：只 toast，不震动。
    static func showServerNotPlusToast(in view: UIView, message: String) {
        BearyToast.show(in: view, message: message)
    }
}
