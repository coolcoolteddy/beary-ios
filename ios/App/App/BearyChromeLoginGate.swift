import UIKit

// O-2 拆分：受限动作登录门（自 SceneDelegate.swift 纯搬移，零行为变化）

extension BearyChromeViewController {

    // MARK: - 受限动作登录门

    /// 受限动作统一入口：直走登录底 sheet（2026-11-02 起登录提示 Sheet 已删，
    /// 登录弹窗关闭即回原地，与“暂不”同效）。
    /// 原有 onRequireLogin 调用点一律改走本方法；顶栏登录钮（didTapLogin）
    /// 与登录页本身仍直走 presentLogin。
    func presentLoginGate() {
        presentLogin()
    }

    /// Toast 落点用：当前可见的底部 chrome（底栏）在 container
    /// 坐标系中的顶边；底栏不可见时返回 nil。可见性判据与
    /// setBarsVisible 的同步口径一致：isUserInteractionEnabled 在动画外
    /// 同步改，alpha 动画中读到的是目标态；动画中途（≤0.26s）读到的
    /// 是目标态而非飞行态，toast 至多一瞬偏高／偏低，不会被挡。
    /// 调用方（BearyToast）只在容器页是 Chrome 子页时调本方法；模态页
    /// 的 parent 链到不了 Chrome，走 -32 回落，不读这里。
    func toastObstructionTop(in container: UIView) -> CGFloat? {
        guard let chromeWindow = view.window, container.window === chromeWindow else { return nil }
        let barView: UIView? = bottomSegmented
        let candidates: [UIView?] = [barView, bottomBlurView]
        for candidate in candidates {
            guard let chromeView = candidate,
                  chromeView.isUserInteractionEnabled,
                  chromeView.alpha > 0,
                  chromeView.bounds.width > 0,
                  chromeView.bounds.height > 0 else { continue }
            return chromeView.convert(chromeView.bounds, to: container).minY
        }
        return nil
    }

    /// 发布 pill 的底锚：底栏顶沿的 layout 锚点（2026-11-14 盖底栏修；FAB 已取消，
    /// 只锚底栏）。锚点是 layout 位置，不受藏栏 transform 影响——栏藏起时锚点
    /// 仍在栏将回到的位置上，pill 永远悬在栏上方 12pt。底栏未建好时返回 nil，
    /// 调用方回落旧的安全区常数。
    func publishPillObstructionTopAnchor() -> NSLayoutYAxisAnchor? {
        return bottomSegmented?.topAnchor
    }

    func wireProfileVC(_ vc: BearyProfileViewController) {
        // 第七轮审计 01：卡片标签点按走容器统一标签路由（见 presentTagPage）——
        // 旧 openTagPage 的 nav push 在 modal 内会随 dismiss-then-detail 丢页、
        // 在根容器页是静默空操作，均已作废。
        vc.onOpenTag = { [weak self] tag in
            self?.presentTagPage(tag: tag)
        }
        // 热力图点某天 → 时间线该日：先切页（pageView 保底建时间线页），再选日。
        vc.onOpenTimelineDay = { [weak self] dayKey in
            self?.showPage(.timeline)
            self?.timelineVC?.openDay(key: dayKey)
        }
        // C2：齿轮不再弹菜单，直接开设置页；教程与外观改由设置页内入口承载
        // （设置页通用组：使用指南行走 onShowTutorial、主题三档行；外观 Popover
        // 已随 G3 删除，齿轮路径不再触发）。
        vc.onOpenAccountSettings = { [weak self] in self?.presentSettings() }
    }

    /// P11：编辑资料页（modal 全屏；保存/取消只关本页，保存后刷新我页与首页）。
    /// 封面初值（审计 N6 调用侧）：按网页口径由当前用户 id 与 coverVer 拼
    /// /beary/api/users/:id/cover?v=<coverVer> 并加 teddyhn.com 前缀；
    /// coverVer 为空或 0（或无 id）时仍传 nil，页内封面预览初始为空；
    /// 换封面/移除封面仍可走保存流程，保存只发改动字段。
    /// A7：账号 ID 一并传入；签名传 nil，页内按已知 ID 补查（编辑页自拉签名）。
    func presentEditProfile() {
        let user = SessionManager.shared.currentUser
        let coverUrl: String?
        if let id = user?.id, let ver = user?.coverVer, ver != 0 {
            coverUrl = BearyImageURLs.base + "/beary/api/users/\(id)/cover?v=\(ver)"
        } else {
            coverUrl = nil
        }
        let vc = BearyEditProfileViewController(displayName: user?.displayName, handle: user?.handle, avatarUrl: user?.avatar, coverUrl: coverUrl, userId: user?.id, signature: nil, birthdayYear: user?.birthdayYear, birthdayMonth: user?.birthdayMonth, birthdayDay: user?.birthdayDay, country: user?.country, region: user?.region, city: user?.city)
        vc.modalPresentationStyle = .fullScreen
        vc.onSaved = { [weak self, weak vc] in
            vc?.dismiss(animated: BearyMotion.animated(true)) {
                self?.profileVC?.reloadProfile()
            }
        }
        vc.onCancel = { [weak self, weak vc] in
            vc?.dismiss(animated: BearyMotion.animated(true))
        }
        vc.onRequireLogin = { [weak self] in self?.presentLoginGate() }
        // G1：边缘返回（Li 批准的原生返回口径）：进出动画为 EdgeDismiss 自带的
        // slide 右滑入；attach 须在 present 之前，调用方强持有防手势中途失效。
        let editProfileEdgeDismiss = BearyEdgeDismissController()
        editProfileEdgeDismiss.attach(to: vc)
        // 编辑资料三件套第 1 项：边缘右滑与关闭钮共用 VC 的统一退出判断
        // （requestExit）；有未保存改动或保存中时，手势 .began 即拦截并弹
        // 确认 / 提示，不先滑走、事后补确认；无改动时返回 true，手势照常驱动 dismiss。
        editProfileEdgeDismiss.shouldAllowInteractiveDismiss = { [weak vc] in
            vc?.requestExit(interactive: true) ?? true
        }
        vc.transitioningDelegate = editProfileEdgeDismiss
        self.editProfileEdgeDismiss = editProfileEdgeDismiss
        topmostViewController().present(vc, animated: BearyMotion.animated(true))
    }

    /// 设置页（modal 全屏，与编辑资料页同款呈现；2026-10-26：原独立账户页
    /// 已整体迁移为本页「账号与安全」分区，旧 BearyAccountViewController 已删除）。
    /// 未登录时页内走 onRequireLogin（容器弹登录页）；注销成功后容器清 cookie、
    /// 本地退出并关闭本页（服务端在注销发起时已清全部会话），再回首页。
    func presentSettings() {
        let vc = BearySettingsViewController()
        vc.modalPresentationStyle = .fullScreen
        // 设置页进场宽度三段变修：fadeRise 只定根视图帧 + 播淡入上移，不做
        // 内部布局；本页每次呈现新建，呈现前从未在最终帧布局过，首批内部
        // 布局（scrollView frameLayoutGuide → 内容列宽、821 上限开关）会落在
        // 0.26s 淡入窗口里分步完成，卡片宽度随之分段跳变。此处呈现前先在
        // 最终帧布局一次定帧，进场动画只剩淡入上移，卡片首帧即正常宽度；
        // 只布局不动数据（loadAll 照常由 viewDidLoad 触发）与过渡本身。
        vc.loadViewIfNeeded()
        let topView = topmostViewController().view
        vc.view.frame = topView?.window?.bounds ?? topView?.bounds ?? .zero
        vc.view.setNeedsLayout()
        vc.view.layoutIfNeeded()
        // G1：边缘返回（Li 批准的原生返回口径）：进出动画由 fadeRise 淡入上移
        // 换成 EdgeDismiss 自带的 slide 右滑入；呈现前定帧布局不动（首帧宽度仍靠它）。
        let settingsEdgeDismiss = BearyEdgeDismissController()
        settingsEdgeDismiss.attach(to: vc)
        vc.transitioningDelegate = settingsEdgeDismiss
        self.settingsEdgeDismiss = settingsEdgeDismiss
        vc.onClose = { [weak vc] in vc?.dismiss(animated: BearyMotion.animated(true)) }
        // 编辑资料入口已挪进设置页内（2026-12-07 头全撤）：行点按走容器 presentEditProfile。
        vc.onEditProfile = { [weak self] in self?.presentEditProfile() }
        vc.onRequireLogin = { [weak self] in self?.presentLoginGate() }
        // 退出登录后回首启登录页（可再先逛逛）：设置页退出成功后先关本页再弹登录页。
        vc.onLoggedOut = { [weak self, weak vc] in
            vc?.dismiss(animated: BearyMotion.animated(true)) {
                self?.presentLogin()
            }
        }
        // C2：设置页通用组内「使用指南」行 → 教程重播页（原齿轮菜单项迁移）。
        vc.onShowTutorial = { [weak self] in self?.presentOnboarding(mode: .replay) }
        vc.onAccountDeleted = { [weak self, weak vc] in
            SessionManager.shared.clearLocalCookies()
            SessionManager.shared.signOutLocally()
            vc?.dismiss(animated: BearyMotion.animated(true)) {
                self?.showPage(.timeline)
            }
        }
        // 115 设置页空白守卫（根因未证实）：全屏 modal 呈现完成时把
        // 设置页 view.frame 复位到窗口 bounds，排除转场中途打断留下
        // 的位移残留（呈现前定帧布局已做一次，这里是完成时的第二道
        // 保险；只复位 frame，不重建、不重播动效）。
        topmostViewController().present(vc, animated: BearyMotion.animated(true)) { [weak vc] in
            guard let vc = vc, let window = vc.view.window else { return }
            let bounds = window.bounds
            // 与设置子页 presentSettingsPage 同口径：先复位 transform 再写
            // frame——呈现完成时若用户已在拖动（transform 非单位阵），
            // 直接写 frame 会连 center 一起改掉，松手后整页偏左。
            if vc.view.frame != bounds || !vc.view.transform.isIdentity {
                vc.view.transform = .identity
                vc.view.frame = bounds
                vc.view.setNeedsLayout()
                vc.view.layoutIfNeeded()
            }
        }
    }

    /// 引导页弹出（v3 四页版）：引导 UI 在 BearyOnboardingViewController.swift
    /// 内定义；容器只负责全屏模态弹出与三个回调的接线。seen 标记归属（审计登录
    /// 杂项复核结论，2026-11-02）：闭包已设置时 VC 不写 seen、不 dismiss，全部由
    /// 容器负责——下方三个回调（compose / browse / login）与
    /// presentLoginOverOnboarding 的成功分支均已逐项核实写 seenKey，
    /// 不存在“回调只跳转不写 key”的分支；跳过由 VC 自己写 seen＋dismiss，
    /// 不经过这里。旧版预加载与旧版回调均已随 v3 删除，不再引用。
    /// 退出一律短暂淡出：crossDissolve 使弹出与所有退出（含 VC 自行 dismiss 的
    /// 跳过与兜底走完）均为淡入淡出，无需改 VC 文件；减动效时 animated:false
    /// 仍为瞬时切换。不闪白、不重播启动页、不加额外倒计时；数据未加载完用
    /// 现有加载态，不伪造进度、不加假加载步骤。
    func presentOnboarding(mode: BearyOnboardingViewController.Mode) {
        let vc = BearyOnboardingViewController(mode: mode)
        vc.modalPresentationStyle = .fullScreen
        vc.modalTransitionStyle = .crossDissolve
        // 登录：盖在引导页之上弹（见 presentLoginOverOnboarding）；取消只关登录页
        // 即露出引导页，不写 seen——用户仍在引导中，下次冷启动应再次出现。
        vc.onRequestLogin = { [weak self, weak vc] in
            guard let self = self, let vc = vc else { return }
            self.presentLoginOverOnboarding(vc, mode: mode)
        }
        // 写第一篇：写 seen，淡出引导层后再开编辑器（dismiss 完成回调里开，避免
        // 编辑器以引导页为 presenting 方、关闭层级错乱）。
        vc.onRequestCompose = { [weak self, weak vc] in
            guard let self = self, let vc = vc else { return }
            UserDefaults.standard.set(true, forKey: BearyOnboardingViewController.seenKey)
            vc.dismiss(animated: BearyMotion.animated(true)) { [weak self] in self?.presentComposer() }
        }
        // 先逛逛：写 seen，淡出引导层；已在时间线时不重复 showPage（showPage(.timeline)
        // 在已在时间线且在顶部时会触发刷新，首启不得多一次拉取），仅不在时间线时切过去
        // （重播场景：从设置页回时间线）。
        vc.onRequestBrowse = { [weak self, weak vc] in
            guard let self = self, let vc = vc else { return }
            UserDefaults.standard.set(true, forKey: BearyOnboardingViewController.seenKey)
            vc.dismiss(animated: BearyMotion.animated(true)) { [weak self] in
                guard let self = self, self.currentPage != .timeline else { return }
                self.showPage(.timeline)
            }
        }
        // 117 终态偏离兜底：引导重播页同样走全屏 modal，呈现完成时帧偏离就复位。
        topmostViewController().present(vc, animated: BearyMotion.animated(true)) { [weak vc] in
            guard let vc = vc, let window = vc.view.window else { return }
            let bounds = window.bounds
            if vc.view.frame != bounds || !vc.view.transform.isIdentity {
                vc.view.transform = .identity
                vc.view.frame = bounds
                vc.view.setNeedsLayout()
                vc.view.layoutIfNeeded()
            }
        }
    }

    /// 引导页内的登录：与 presentLogin 同款登录底 sheet，但以引导页为 presenting 方、
    /// 盖在引导页之上弹出（不用 topmostViewController，避免登录页落到别层；
    /// presentLogin 本体不动，其他调用点行为一字不变）。
    /// 取消：只关登录页（presentLogin 同款），露出引导页，不写 seen。
    /// 成功：写 seen，连关登录页＋引导页；firstLaunch 在 /me 确认登录后开编辑器
    /// （原目标操作＝开始记录），replay 仅回设置页（关引导层即露出）。
    /// 时序注意：登录页只发 onLoggedIn、不直接立 currentUser（容器随后 refreshMe
    /// 才立），故编辑器必须等 refreshMe 回包确认已登录再开，否则 presentComposer
    /// 的未登录守卫会把用户弹回登录页；/me 网络失败未证实登录时不开编辑器，
    /// 只落主页（onNetworkUnstable 已 toast，不伪造进度）。
    func presentLoginOverOnboarding(_ onboarding: BearyOnboardingViewController, mode: BearyOnboardingViewController.Mode) {
        guard !(onboarding.presentedViewController is BearyWelcomeViewController) else { return }
        let vc = BearyLoginSheet.make()
        vc.onCancelled = { [weak vc] in
            // 添加账号会话守卫：守卫只在添加/过期重登流程 arm，此处正常
            // 是空操作；补上是防迂回路径下守卫仍 armed 时，后续
            // 一次取消把新号恢复成旧号。
            BearyLoginFinish.cancel(loginVC: vc)
        }
        vc.onLoggedIn = { [weak self, weak vc, weak onboarding] referralText in
            // M9：dismiss 前先取新注册标志（dismiss 后登录页可能释放）。
            let isNewRegistration = vc?.loggedInIsNew ?? false
            // 登录页瞬时撤掉（不播滑下，避免成功路径上引导页闪现两次动效），
            // 随后引导层淡出；seen 写在登录成功时（与 /me 成败无关）。
            // 引导层立即淡出（不等 /me），避免 /me 等待期间用户在引导页上
            // 重复点登录；编辑器在 refreshMe 完成回调里按登录态决定开不开。
            vc?.dismiss(animated: false) { [weak self] in
                guard let self = self else { return }
                UserDefaults.standard.set(true, forKey: BearyOnboardingViewController.seenKey)
                onboarding?.dismiss(animated: BearyMotion.animated(true))
                // M9：这里注册的新号也走注册后资料页——先等 /me 回来再定身份
                //（登录刚成功时 currentUser 还是旧号），toast 暂存不立即弹。
                if isNewRegistration {
                    SessionManager.shared.refreshMe { [weak self] _ in
                        DispatchQueue.main.async { [weak self] in
                            guard let self = self, SessionManager.shared.isLoggedIn,
                                  let userId = SessionManager.shared.currentUser?.id,
                                  !Self.isProfileSetupSeen(userId: userId) else { return }
                            if let text = referralText, !text.isEmpty {
                                self.stashReferralToast(text, userId: userId)
                            }
                            Self.markProfileSetupPending(userId: userId)
                            self.presentProfileSetupAfterRegistration()
                        }
                    }
                    return
                }
                // 审计登录杂项：邀请绑定反馈落点——引导层淡出、露出主页时 toast
                // 一次基础文案（此时 refreshMe 尚未回包，Plus 到期日补全只在主
                // 登录路径做；firstLaunch 随后开编辑器时 toast 会被全屏编辑器盖住，
                // 属已知局限，replay 路径可完整看到）。
                if let text = referralText, !text.isEmpty {
                    self.showToast(message: text)
                }
                SessionManager.shared.refreshMe { [weak self] _ in
                    DispatchQueue.main.async { [weak self] in
                        guard let self = self, mode == .firstLaunch,
                              SessionManager.shared.isLoggedIn else { return }
                        self.presentComposer(silentDisabled: true)
                    }
                }
            }
        }
        onboarding.present(vc, animated: BearyMotion.animated(true))
    }
}
