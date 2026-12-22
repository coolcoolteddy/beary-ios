import UIKit

// O-2 拆分：回应行渲染＋选表情＋提交（自 BearyDetailViewController.swift 纯搬移，零行为变化）

extension BearyDetailViewController {

    // MARK: - 回应行

    /// 回应行高结算：按当前正文栈宽算 flow 高并写回约束（宽为 0 时不写，
    /// 等布局落定后 viewDidLayoutSubviews 再算；已是正确值时不动，不成布局环）。
    func settleEmoteFlowHeight() {
        guard let heightConstraint = emoteFlowHeight else { return }
        let flowWidth = bodyStack.bounds.width
        guard flowWidth > 0 else { return }
        let newFlowHeight = emoteFlowView.height(forWidth: flowWidth)
        if heightConstraint.constant != newFlowHeight {
            heightConstraint.constant = newFlowHeight
        }
    }

    /// 审计三轮第三批 26：详情回应 chip 按 key 复用，不再全删全建。
    /// 旧实现每次先删全部 subviews 再逐个新建 chip：乐观先行、失败回滚与
    /// update 变化都会触发重建（成功路径虽有 signature 门控，乐观与失败
    /// 路径没有），chip 播放器从 0 帧重画、target 重挂。现改为：
    /// - 排序后签名（key:count:mine 串）与上次渲染一致时直接返回，什么都不动；
    /// - 已在场的 chip 按 key 复用，只调 render 更新计数与选中态（同 key 时
    ///   播放器不重播，只在停播时恢复），不重建、不重挂 target；
    /// - 新增 chip 从 transform 缩放＋opacity 淡入，删除 chip 先 transform
    ///   缩放＋opacity 淡出、动画结束再移出（减动效时直设终值／直删）；
    /// - 排序变化只调 subviews 顺序（依次置顶），不动 chip 本身；
    /// - 首渲染与旧实现一致即时出现，不播入场动画。
    /// 外观、排序（count 降序）、点按行为（tag 对齐 chipKeys）一律不变；
    /// 占位口径不动（占位时内容栈整藏，本函数不碰占位逻辑）。
    /// 2026-12-06 本地优先收窄：回应留着给自己用——作者本人也可贴／撤，
    /// 不再只读；+ 钮始终在行末，chip 点按一律走 emoteChipTapped。
    /// 2026-12-11 死 UI 二档：游客态藏 + 钮（点了只弹登录门，是死路）；
    /// 登录用户照常显示；已有回应 chip 照常显示，回应功能本身不动。
    func renderEmotes(animateChip: Bool = false) {
        // 单贴口径（2026-12-15 Li 定）：没贴只显示 +，贴好只显示熊脸
        // chip（无 +），点 chip 打开弹窗换一个或点已贴的取消。
        for sub in emoteFlowView.subviews { sub.removeFromSuperview() }
        chipKeys = []
        if let key = BearyBearResponse.currentKey(entry: entry) {
            let chip = BearyEmoteChipView()
            chip.render(key: key, count: 1, mine: true)
            chip.overlayButton.tag = 0
            chip.overlayButton.addTarget(self, action: #selector(emoteChipTapped(_:)), for: .touchUpInside)
            chip.overlayButton.bearyAddPressFeedback()
            emoteFlowView.addSubview(chip)
            if animateChip { BearyBearResponse.popIn(chip) }
            chipKeys = [key]
        } else {
            let add = BearyDiaryCardDashedAddButton.makeEmoteAddButton()
            add.addTarget(self, action: #selector(emoteAddTapped), for: .touchUpInside)
            emoteAddButton = add
            emoteFlowView.addSubview(add)
            if animateChip { BearyBearResponse.popIn(add) }
        }
        // 收藏标（2026-12-22 Li 定）：重建清掉了全部子视图，已收藏时
        // 重新挂回 +／chip 右侧；未收藏不挂不占位。
        refreshBookmarkButton()
        emoteFlowView.isHidden = false
        settleEmoteFlowHeight()
        view.setNeedsLayout()
    }

    /// 选回应：先行单贴渲染＋本地落盘，服务端切换在后台串行发，
    /// 失败回滚到选之前。游客/只留本机/本地独有篇只落本地。
    func chooseEmote(key: String) {
        let previous = entry
        let updated = BearyBearResponse.applying(key: key, to: entry)
        entry = updated
        renderEmotes(animateChip: true)
        BearyBearResponse.persist(entry: updated)
        // 小熊回应选定/取消 selection（时间线同口径）：本地落地后震，回滚不补震。
        BearyHaptics.selection()
        BearyBearResponse.submit(previous: previous, updated: updated) { [weak self] rollback in
            // rollback 非 nil 即本请求仍是最新选择且服务端没落定，
            // 回滚到服务端确认态（见 BearyBearResponse.submit）；
            // 已被新选择取代时回 nil，这里什么都不动。
            guard let self = self, let rollback = rollback else { return }
            self.entry.emotes = rollback.emotes
            self.renderEmotes(animateChip: true)
            BearyBearResponse.persist(entry: rollback)
            BearyToast.show(in: self.view, message: BearyRepeatedCopy.operationFailedRetry)
        }
    }

    func presentEmotePicker() {
        if presentedViewController != nil { return }
        let sheet = BearyEmotePickerSheetViewController()
        sheet.selectedKey = BearyBearResponse.currentKey(entry: entry)
        sheet.onPick = { [weak self] pickedKey in
            self?.dismiss(animated: BearyMotion.animated(true)) {
                self?.chooseEmote(key: pickedKey)
            }
        }
        BearySystemSheet.present(sheet, from: self)
    }
}
