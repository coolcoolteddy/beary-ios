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

    /// Toast 落点用：当前可见的底部 chrome（底栏胶囊）在 container
    /// 坐标系中的顶边；底栏不可见时返回 nil。定位一律按胶囊算、
    /// 栏框只作容器（BearyChromeMetrics.bottomBarCapsuleInset）：
    /// 框顶比胶囊顶高一个内缩，按框算 toast 会比发布 pill 高 11pt。
    /// 可见性判据与
    /// setBarsVisible 的同步口径一致：isUserInteractionEnabled 在动画外
    /// 同步改，alpha 动画中读到的是目标态；动画中途（≤0.26s）读到的
    /// 是目标态而非飞行态，toast 至多一瞬偏高／偏低，不会被挡。
    /// 调用方（BearyToast）只在容器页是 Chrome 子页时调本方法；模态页
    /// 的 parent 链到不了 Chrome，走 -32 回落，不读这里。
    /// includingHiddenBar 只给发布 pill 保留栏位：栏藏起（alpha 0＋
    /// 下移 transform）时按栏的 layout 顶沿算（center／bounds 不受
    /// transform 影响），pill 悬在栏将回到的位置上方；toast／撤销条
    /// 传 false，栏不可见即回 nil 落 -32，与旧行为一致。
    func toastObstructionTop(in container: UIView, includingHiddenBar: Bool = false) -> CGFloat? {
        guard let chromeWindow = view.window, container.window === chromeWindow,
              let bar = bottomTabBar, let barSuperview = bar.superview,
              bar.bounds.width > 0, bar.bounds.height > 0 else { return nil }
        if includingHiddenBar {
            let layoutTop = CGPoint(x: 0, y: bar.center.y - bar.bounds.height / 2)
            return container.convert(layoutTop, from: barSuperview).y
                + BearyChromeMetrics.bottomBarCapsuleInset
        }
        guard bar.isUserInteractionEnabled, bar.alpha > 0 else { return nil }
        return bar.convert(bar.bounds, to: container).minY
            + BearyChromeMetrics.bottomBarCapsuleInset
    }

    /// 发布 pill 保留栏位的几何回落：栏在但几何暂不可得（无
    /// window／未布局）时按栏指标算落点——胶囊底距安全区
    /// tightGap、胶囊高为框高减两倍内缩、pill 底在胶囊顶上 12，
    /// 与旧固定常数同值，底栏几何变时自动跟。栏未建回 nil，
    /// 调用方落 -32，与旧存在性判断回落一致。
    func floatingReserveBottomConstant() -> CGFloat? {
        guard bottomTabBar != nil else { return nil }
        let capsuleHeight = BearyChromeMetrics.bottomBarHeight
            - BearyChromeMetrics.bottomBarCapsuleInset * 2
        return -(BearySpace.tightGap + capsuleHeight + 12)
    }

    /// Toast 右端避让右下 ＋钮用：＋钮可见时回 container 右缘到
    /// 钮左缘再留 BearySpace.sm 的内缩（长文案右端不压钮）；
    /// 钮不可见、或内缩不超过 toast 常规两侧留白 20（桌面列／
    /// 分栏态钮不在屏右）时回 nil，调用方按常规 20 处理。
    func toastFabTrailingInset(in container: UIView) -> CGFloat? {
        guard let chromeWindow = view.window, container.window === chromeWindow,
              let fab = composeFabButton,
              fab.isUserInteractionEnabled, fab.alpha > 0,
              fab.bounds.width > 0, fab.bounds.height > 0 else { return nil }
        let fabFrame = fab.convert(fab.bounds, to: container)
        // 钮不在 container 右半（分栏态挂 Chrome 全宽视图时钮在左栏）
        // 不避让：居中 toast 本就不贴钮，硬避会把短文案挤去左栏。
        guard fabFrame.minX > container.bounds.width / 2 else { return nil }
        let inset = container.bounds.width - fabFrame.minX + BearySpace.sm
        return inset > 20 ? inset : nil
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
        // 2026-12-10：回顾页齿轮已撤，设置只从抽屉进；本处不再给回顾页接设置回调。
    }

    /// P11：编辑资料页（modal 全屏；保存/取消只关本页，保存后刷新我页与首页）。
    /// （2026-12-09 Li 定：景深封面功能下掉，编辑页不再传封面初值。）
    /// A7：账号 ID 一并传入；签名传 nil，页内按已知 ID 补查（编辑页自拉签名）。
    func presentEditProfile() {
        let user = SessionManager.shared.currentUser
        let vc = BearyEditProfileViewController(displayName: user?.displayName, handle: user?.handle, avatarUrl: user?.avatar, userId: user?.id, signature: nil)
        // 游客只开头像入口（-1 本地桶）；昵称无游客本地逻辑，不开口。
        vc.isGuestProfile = user == nil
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
        // 防连点双 present：构建窗口里设置行还露在外面，连点只认
        // 第一下；标记在 present 完成时清（见 presentSettingsNow 尾），
        // 被系统丢弃的 present 有兜底清。
        guard !settingsPresentInFlight else { return }
        settingsPresentInFlight = true
        // 负一屏进设置编排（Li 2026-12-20 纠正：看着卡、不是真卡）：
        // 旧口径抽屉关闭弹簧（首页左移 320＋内容缩放模糊）、设置页
        // 右滑入、底层 44pt 视差三套运动同段抢画面。现只留一段可见
        // 运动：抽屉与首页冻结在打开态，设置页 0.23s 右滑入盖满
        // （freezeUnderlying 连视差与压暗一并关），盖满后在不透明
        // 设置页下无动画关抽屉；返回只滑出设置页，落已复位的首页，
        // 进出同轴反向。构建挪下一 runloop 只为让点按高亮先上屏，
        // 抽屉全程不动。抽屉未开（截图路由等）同步路径不变。
        let fromDrawer = timelineDrawerNeedsClose
        guard fromDrawer else {
            presentSettingsNow(fromDrawer: false)
            return
        }
        DispatchQueue.main.async { [weak self] in
            self?.presentSettingsNow(fromDrawer: true)
        }
    }

    /// 设置页构建＋present 本体。fromDrawer 时冻结底层（见
    /// presentSettings 编排注释），present 完成、设置页盖满后才在
    /// 盖下无动画关抽屉。
    private func presentSettingsNow(fromDrawer: Bool) {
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
        // 从负一屏进：进场／返回／边缘拖动底层全程冻结，不加视差
        // 位移与压暗，画面上只有设置页一段运动。
        settingsEdgeDismiss.freezeUnderlying = fromDrawer
        settingsEdgeDismiss.attach(to: vc)
        vc.transitioningDelegate = settingsEdgeDismiss
        self.settingsEdgeDismiss = settingsEdgeDismiss
        vc.onClose = { [weak vc] in vc?.dismiss(animated: BearyMotion.animated(true)) }
        // 编辑资料入口已挪进设置页内（2026-12-07 头全撤）：行点按走容器 presentEditProfile。
        vc.onEditProfile = { [weak self] in self?.presentEditProfile() }
        vc.onRequireLogin = { [weak self] in self?.presentLoginGate() }
        // 退出登录后回游客时间线（本地免登，审计 C8-4）：退出不清
        // 本机日记，落时间线可直接继续用；想登录走顶栏登录钮。
        // 与注销后落点（下方 onAccountDeleted）同口径。
        vc.onLoggedOut = { [weak self, weak vc] in
            vc?.dismiss(animated: BearyMotion.animated(true)) {
                self?.showPage(.timeline)
            }
        }
        vc.onAccountDeleted = { [weak self, weak vc] in
            // 注销清本机该账号数据（审计 C8-5）：须在 signOutLocally
            // 清掉 currentUser 之前拿到账号 id。
            if let accountId = SessionManager.shared.currentUser?.id {
                SessionManager.shared.clearLocalDataForDeletedAccount(accountId: accountId)
            }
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
        // 在途标记兜底清：present 若被系统丢弃（顶层正转场等）完成
        // 回调可能不跑，标记卡住会把设置入口永久堵死；正常路径完成
        // 回调先清，兜底晚清时设置页已盖住抽屉行、无害。
        DispatchQueue.main.asyncAfter(deadline: .now() + BearyMotion.screen) { [weak self] in
            self?.settingsPresentInFlight = false
        }
        topmostViewController().present(vc, animated: BearyMotion.animated(true)) { [weak self, weak vc] in
            self?.settingsPresentInFlight = false
            // 设置页已盖满（根视图不透明全屏）：此刻在盖下无动画关
            // 抽屉，用户看不到第二段运动，返回直接落复位的首页。
            // present 被丢弃时完成回调不跑、抽屉保持打开，正是原状；
            // 已在退场中途不关，防滑出途中底层跳变。
            if fromDrawer, let vc = vc, vc.presentingViewController != nil, !vc.isBeingDismissed {
                self?.timelineDrawerVC?.close(animated: false)
            }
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

    /// 同步页直达（游客备份卡「开启 iCloud 同步」）：与设置页同款
    /// 全屏 EdgeDismiss 呈现，不用登录 Beary 账号即可开 iCloud；
    /// 子页返回钮自带 dismiss。已有 modal 在场时不叠呈现。
    func presentSyncSettings() {
        guard topmostViewController().presentedViewController == nil else { return }
        let vc = BearySyncSettingsViewController()
        vc.modalPresentationStyle = .fullScreen
        vc.loadViewIfNeeded()
        let topView = topmostViewController().view
        vc.view.frame = topView?.window?.bounds ?? topView?.bounds ?? .zero
        vc.view.setNeedsLayout()
        vc.view.layoutIfNeeded()
        let syncEdgeDismiss = BearyEdgeDismissController()
        syncEdgeDismiss.attach(to: vc)
        vc.transitioningDelegate = syncEdgeDismiss
        self.settingsEdgeDismiss = syncEdgeDismiss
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

}
