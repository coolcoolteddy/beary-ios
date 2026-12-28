import UIKit

// O-2 拆分：isCurrentAuxResponse＋布局守卫 helpers（自 BearySettingsViewController.swift 纯搬移，零行为变化）

extension BearySettingsViewController {

    /// 请求、缓存和展示共用同一归属。先撤销代次再取消，避免同步取消回调改写新页面。
    @discardableResult
    func reconcileAuxOwner() -> BearySettingsAuxOwner? {
        let current = BearySettingsAuxOwner.current
        guard current != auxOwner else { return current }
        auxOwner = current
        plusDetailGeneration += 1
        sessionsGeneration += 1
        plusDetailRequestedGeneration = -1
        sessionsRequestedGeneration = -1
        plusDetailLoad.invalidate()
        accountSessionsLoad.invalidateUnlessOwned(by: current)
        plusDetail = nil
        plusDetailFetchedAt = nil
        plusEntryLabel.text = "–"
        plusEntryRowButton?.accessibilityValue = plusEntryLabel.text
        accountSessions = []
        sessionsLoadFailed = false
        deviceCountLabel.text = nil
        return current
    }

    func isCurrentAuxResponse(generation: Int, currentGeneration: Int, owner: BearySettingsAuxOwner) -> Bool {
        generation == currentGeneration && owner == auxOwner && owner.isCurrent
    }

    /// 115 设置页空白守卫（根因未证实，针对两类未证实原因）：
    /// ① 呈现时 view 帧 / 安全区异常导致顶栏被顶到屏中部；
    /// ② 约束冲突时 solver 弃锚点导致 scrollView 可见高度归零。
    /// 只做帧复位 + 一次重布局，不整页重建、不重播动效、不改字号
    /// 跟随与 loadAll / 各分组 isHidden 口径。顶栏是 buildLayout 的
    /// 局部变量（BearyTopBar 直接加在 view 上），这里经 view 子视图
    /// 按类型取到，不新增存储属性。
    func applySettingsLayoutGuard() {
        guard !settingsFrameResetDone, let window = view.window else { return }
        let bounds = window.bounds
        guard bounds.width > 0, bounds.height > 0, view.bounds.width > 0 else { return }
        let topBar = view.subviews.first { $0 is BearyTopBar }
        let topBarMinY = topBar?.frame.minY ?? 0
        let safeTop = view.safeAreaInsets.top
        let viewFrameOff = abs(view.frame.origin.x) > 0.5 || abs(view.frame.origin.y) > 0.5
            || abs(view.frame.width - bounds.width) > 0.5 || abs(view.frame.height - bounds.height) > 0.5
        let topBarOff = topBar != nil && abs(topBarMinY - safeTop) > 20
        let scrollCollapsed = scrollView.frame.height <= 0
        guard viewFrameOff || topBarOff || scrollCollapsed else { return }
        // 跟手拖动中 transform 非单位阵：此时 frame.origin 含跟手位移，
        // 按 bounds 写 frame 会连 center 一起改掉——松手复位后整页停在
        // 左侧、右侧露出后方内容（右滑返回中途不松手左滑复现）。
        // 跳过本次、不消耗一次性守卫，等 transform 回到单位阵后的
        // 下一次布局再复位。
        if viewFrameOff, !view.transform.isIdentity {
            return
        }
        settingsFrameResetDone = true
        if viewFrameOff {
            view.frame = bounds
        }
        view.setNeedsLayout()
        view.layoutIfNeeded()
        logSettingsLayout(tag: "guard-reset")
    }

    /// 115 设置页空白诊断：进场与守卫触发时各记一行，进现有 NSLog
    /// "[Diag]" 诊断通道，不弹 toast、不改 UI。复现时凭此行一次定位
    /// （顶栏 frame.y 是否偏离安全区顶、scrollView 是否有可见高度）。
    func logSettingsLayout(tag: String) {
        guard !settingsLayoutLogged || tag == "guard-reset" else { return }
        if tag == "appear" { settingsLayoutLogged = true }
        let topBar = view.subviews.first { $0 is BearyTopBar }
        BearyLog.debug(tag: "Diag", "settings-layout tag=%@ view=%@ topBar=%@ scrollView=%@ safeArea=%@",
              tag, NSCoder.string(for: view.frame),
              topBar.map { NSCoder.string(for: $0.frame) } ?? "nil",
              NSCoder.string(for: scrollView.frame),
              NSCoder.string(for: view.safeAreaInsets))
    }


    /// 列宽唯一计算入口：仅 iPad 且宽 ≥821 锁 600（P2-1 同款），其余时
    /// 屏宽 -32 撑满（两侧各 16）。顶栏与正文列共用此值，600 上限不再以独立约束形式存在。
    func columnWidth(forViewWidth w: CGFloat) -> CGFloat {
        BearyDesktop.isWide(w) ? BearyDesktop.columnWidth : max(w - 32, 0)
    }

    /// 列宽只由 view.bounds 定（见 columnWidth(forViewWidth:)）；顶栏与正文列
    /// 在同一入口算出同一目标值、写入各自等值约束；bounds 为 0 时跳过不钉死；
    /// 值不变时不写，避免布局环。viewDidLayoutSubviews 每轮调用，故分屏 /
    /// 旋转改宽时顶栏与正文列同步跟进。
    func updateColumnWidth() {
        let w = view.bounds.width
        guard w > 0 else { return }
        let target = columnWidth(forViewWidth: w)
        if contentColumnWidth?.constant != target {
            contentColumnWidth?.constant = target
        }
        if topBarColumnWidth?.constant != target {
            topBarColumnWidth?.constant = target
        }
    }
}
