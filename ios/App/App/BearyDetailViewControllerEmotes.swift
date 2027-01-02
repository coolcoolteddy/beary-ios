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

    /// 单贴回应：已有回应时仅显示一个 chip；未贴时显示添加入口。
    func renderEmotes(animateChip: Bool = false) {
        // 单贴口径（2026-12-15 Li 定）：没贴只显示 +，贴好只显示熊脸
        // chip（无 +），点 chip 打开弹窗换一个或点已贴的取消。
        for sub in emoteFlowView.subviews { sub.removeFromSuperview() }
        if let key = BearyBearResponse.currentKey(entry: entry) {
            let chip = BearyEmoteChipView()
            chip.render(key: key, mine: true)
            chip.overlayButton.addTarget(self, action: #selector(emoteChipTapped(_:)), for: .touchUpInside)
            chip.overlayButton.bearyAddPressFeedback()
            emoteFlowView.addSubview(chip)
            if animateChip { BearyBearResponse.popIn(chip) }
        } else {
            let add = BearyDiaryCardDashedAddButton.makeEmoteAddButton()
            add.addTarget(self, action: #selector(emoteAddTapped), for: .touchUpInside)
            emoteAddButton = add
            emoteFlowView.addSubview(add)
            if animateChip { BearyBearResponse.popIn(add) }
        }
        emoteFlowView.isHidden = false
        settleEmoteFlowHeight()
        view.setNeedsLayout()
    }

    func presentEmotePicker() {
        guard presentedViewController == nil, let intent = responsePicker.begin(entry, vault: responseVaultAccess)
        else { return }
        BearyDiaryLock.requestAccessIfLocked(entry: intent.entry, allowRevealed: true,
                                            verifiedLockState: intent.entry.isFaceLocked && !intent.entry.isArchived) { [weak self] granted in
            guard let self, granted else { return }
            self.responsePicker.present(intent, from: self, matches: { [weak self] in
                guard let self else { return false }
                return intent.matches(self.entry)
            }, apply: { [weak self] saved in
                self?.entry = saved
                self?.renderEmotes(animateChip: true)
            })
        }
    }
}
