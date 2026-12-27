import UIKit

// O-2 拆分：回应行（自 BearyDiaryCardCell.swift 纯搬移，零行为变化）

extension BearyDiaryCardCell {


    // MARK: - 回应行（网页 .emote-row 口径；两页统一流式换行）

    /// 回应行高（首页模式）：flow 实测换行高；行宽取 flow 实测宽，落位前用正文列宽估算。
    /// fixall-cell 5-18（cell 侧）：行高约束只在变化超 0.5pt 时写（原判等保留并
    /// 收紧为 0.5pt 门限，与引用卡同款，防布局抖动反复写约束）。
    /// 注意：height(forWidth:) 与 BearyEmoteFlowView.layoutSubviews 的双份换行
    /// 算法抽取需改 BearyEmoteFlowView.swift，不在本批三个文件内，未动；
    /// 请协调人另派该文件（两处循环除设 frame 外完全一致，抽成同一
    /// layoutItems(forWidth:) 即可，cell 侧调用口径不变）。
    /// 返回本轮是否改写了行高约束（调用方据此决定是否通知控制器重算行高）。
    @discardableResult
    func updateEmoteRowHeight() -> Bool {
        let width = emoteFlowView.bounds.width > 0 ? emoteFlowView.bounds.width : bodyColumnWidthEstimate()
        let height = emoteFlowView.height(forWidth: width)
        if let current = emoteRowHeightConstraint?.constant, abs(current - height) > 0.5 {
            emoteRowHeightConstraint?.constant = height
            return true
        }
        return false
    }

    /// F7：回应 chip 按 count 降序（网页 emoteChipsHtml 同口径）。按 key 取 chip（动画用）。
    /// 查 chipKeys（已建 chip 的紧凑 key 表，与 overlay tag 对齐），不用 currentEmoteList
    /// （空 key 项不建 chip，两表下标会错位）。
    func chipView(forKey key: String) -> BearyEmoteChipView? {
        guard let index = chipKeys.firstIndex(where: { $0 == key }) else { return nil }
        for sub in emoteFlowView.subviews {
            guard let chip = sub as? BearyEmoteChipView, chip.overlayButton.tag == index else { continue }
            return chip
        }
        return nil
    }

    /// 贴上动效：chip-in 弹入 + 熊图 wiggle（详情页同款口径，网页 chipIn/emoteWiggle）；
    /// reduced-motion 时不动画。
    func playChipIn(forKey key: String, completion: (() -> Void)? = nil) {
        if UIAccessibility.isReduceMotionEnabled { completion?(); return }
        emoteFlowView.layoutIfNeeded()
        guard let chip = chipView(forKey: key) else { completion?(); return }
        chip.transform = CGAffineTransform(scaleX: 0.4, y: 0.4)
        chip.alpha = 0
        UIView.animateKeyframes(withDuration: BearyMotion.screen, delay: 0, options: [], animations: {
            UIView.addKeyframe(withRelativeStartTime: 0, relativeDuration: 0.6) {
                chip.transform = CGAffineTransform(scaleX: 1.12, y: 1.12)
                chip.alpha = 1
            }
            UIView.addKeyframe(withRelativeStartTime: 0.6, relativeDuration: 0.4) {
                chip.transform = .identity
                chip.alpha = 1
            }
        }, completion: { _ in completion?() })
        if let emoteView = chip.player {
            UIView.animateKeyframes(withDuration: BearyMotion.screen, delay: 0, options: [], animations: {
                UIView.addKeyframe(withRelativeStartTime: 0, relativeDuration: 0.3) {
                    emoteView.transform = CGAffineTransform(rotationAngle: -0.1745).scaledBy(x: 1.3, y: 1.3)
                }
                UIView.addKeyframe(withRelativeStartTime: 0.3, relativeDuration: 0.3) {
                    emoteView.transform = CGAffineTransform(rotationAngle: 0.1396).scaledBy(x: 1.15, y: 1.15)
                }
                UIView.addKeyframe(withRelativeStartTime: 0.6, relativeDuration: 0.4) {
                    emoteView.transform = .identity
                }
            }, completion: nil)
        }
    }

    /// 摘下动效：chip-out 缩没（网页 .chip-out .2s），只播动画、不重绘行；
    /// 离行与否由调用方在 completion 里决定（先行摘下：动画完再离行）。
    /// 减动效或 chip 已不在行时立即调 completion。
    func animateEmoteChipOut(key: String, completion: @escaping () -> Void) {
        if UIAccessibility.isReduceMotionEnabled {
            completion()
            return
        }
        guard let chip = chipView(forKey: key) else {
            completion()
            return
        }
        UIView.animate(withDuration: BearyMotion.micro, animations: {
            chip.transform = CGAffineTransform(scaleX: 0.5, y: 0.5)
            chip.alpha = 0
        }, completion: { _ in completion() })
    }

    /// 贴上动效外部入口（个人页控制器先行反馈用）：与 playChipIn 同款。
    func animateEmoteChipIn(key: String) {
        playChipIn(forKey: key)
    }

    /// 拒绝动效：摇指定 chip（找不到时摇 + 钮；失败回滚用）。
    func shakeEmoteChip(key: String) {
        if let chip = chipView(forKey: key) {
            playDenyShake(on: chip.overlayButton)
        } else {
            shakeEmoteAddButton()
        }
    }

    /// 拒绝动效：摇行末 + 钮（先行贴上失败回滚用）。
    func shakeEmoteAddButton() {
        for sub in emoteFlowView.subviews {
            if let button = sub as? BearyDiaryCardDashedAddButton {
                playDenyShake(on: button)
                return
            }
        }
    }

    /// 回应行统一渲染：count 降序（网页 emoteChipsHtml 同口径），mine 高亮，末尾常驻 + 按钮。
    /// 80 包 B4-1：chip 池化——只把 chip 从 flow 摘下留池，不销毁；本轮未复用
    /// 的池 chip 不再上树（仍留池供下轮）。
    /// 审计第 7 项（收窄后修）：池按表情 key 取，不再按位置下标取。排序变化时
    /// 同一 key 的原节点按新顺序重新上树（只移动位置，不换播放器、不重播开场）；
    /// 计数变化时复用 chip 的 render 只改文字与选中态（同 key 播放器守卫在
    /// BearyEmoteChipView.render 内：已在播不重建，停播才恢复播放）；只有本轮
    /// 新出现的 key 才新建 chip、建新播放器播放入场。tag 仍按本轮排序下标写，
    /// 与 chipKeys / 点选下标对齐（tag 不再等于池下标）。
    /// animatedLayout：用户动作（先行贴/摘、回滚）时 + 钮与已存 chip 随新布局平滑移位
    /// （flow 帧动画，只动位置，不重播已有 chip）；服务端对齐与初始渲染走瞬时。
    func renderEmotes(animatedLayout: Bool = false) {
        guard !isLockFoamActive else { return }
        // 单贴口径（2026-12-15 Li 定，与时间线卡／详情一致）：没贴只
        // 显示 +，贴好只显示熊脸 chip（无 +），点按开弹窗换一个或点
        // 已贴的取消。旧多 chip 渲染（2026-12-11 砍回应时入口 return
        // 后整段不可达）已删，日记本／标签等通用卡页面与时间线同行。
        for sub in emoteFlowView.subviews { sub.removeFromSuperview() }
        currentEmoteList = currentEntry?.emotes ?? []
        chipKeys = []
        if let entry = currentEntry, let key = BearyBearResponse.currentKey(entry: entry) {
            let chip = BearyEmoteChipView()
            chip.render(key: key, count: 1, mine: true)
            chip.overlayButton.tag = 0
            chip.overlayButton.addTarget(self, action: #selector(emoteChipTapped(_:)), for: .touchUpInside)
            chip.overlayButton.bearyAddPressFeedback()
            emoteFlowView.addSubview(chip)
            chipKeys = [key]
            if animatedLayout { BearyBearResponse.popIn(chip) }
        } else {
            let add = BearyDiaryCardDashedAddButton.makeEmoteAddButton()
            add.addTarget(self, action: #selector(emoteAddTapped), for: .touchUpInside)
            if cardMode == .feed { feedAddButton = add } else { profileAddButton = add }
            emoteFlowView.addSubview(add)
            if animatedLayout { BearyBearResponse.popIn(add) }
        }
        cellEmoteSignature = BearyEmoteOrder.signature(currentEmoteList.filter { ($0.emote ?? "").isEmpty == false })
        cellEmoteSignatureValid = true
        emoteFlowView.isHidden = false
        _ = updateEmoteRowHeight()
        updateEmoteInteractivity()
        if animatedLayout {
            // 行高可能变（+ 34 与 chip 高不同）：通知控制器重算该行，
            // 与旧渲染同口径走 onNeedsEmoteRowAnimation。
            onNeedsEmoteRowAnimation?()
        }
    }

    func updateEmoteInteractivity() {
        if cardMode == .profile {
            for sub in emoteFlowView.subviews {
                if let chip = sub as? BearyEmoteChipView {
                    chip.overlayButton.isEnabled = !profileDisabled
                    sub.alpha = 1.0
                } else if let button = sub as? UIButton {
                    button.isEnabled = !profileDisabled
                }
            }
            return
        }
        for sub in emoteFlowView.subviews {
            if let button = sub as? UIButton {
                // 回应在途不再禁用 + 钮（点按即意图，由串行提交器排队发送）。
                button.isEnabled = true
                button.alpha = 1.0
                continue
            }
            guard let chip = sub as? BearyEmoteChipView else { continue }
            let overlay = chip.overlayButton
            // 回应在途不再禁用 chip（点按即意图，由串行提交器排队发送）。
            overlay.isEnabled = true
            sub.alpha = 1.0
        }
    }

    @objc func emoteChipTapped(_ sender: UIButton) {
        guard canPostEmoteForCurrentEntry else { return }
        // 上锁未揭示先验锁，揭示后才开回应弹窗（时间线卡同口径）。
        guardLockAccessThen { [weak self] in
            guard let self = self else { return }
            if self.cardMode == .profile, let key = self.chipKeys.first {
                self.onEmoteTap?(key)
            } else {
                self.onEmoteAddRequested?()
            }
        }
    }

    @objc func emoteAddTapped() {
        guard canPostEmoteForCurrentEntry else { return }
        guardLockAccessThen { [weak self] in
            guard let self = self else { return }
            if self.cardMode == .profile {
                self.onEmoteAdd?()
            } else {
                self.onEmoteAddRequested?()
            }
        }
    }

    /// 弹窗选定入口（日记本／标签页开 BearyEmotePickerSheet 后回调用）：
    /// 复用换篇守卫（弹窗期间 cell 已复用到别篇则丢弃）。
    func handleEmoteSheetPick(entryIdValue: String, key: String) {
        guard cellEntryId == entryIdValue, !key.isEmpty else { return }
        chooseEmote(key: key)
    }

    /// 单贴选定（与详情 chooseEmote 同口径）：点新替换、点已贴的
    /// 同一个取消；先行渲染＋本地落盘，服务端切换后台串行发，
    /// 失败回滚到选之前。游客／只留本机篇只落本地（submit 内分流）。
    func chooseEmote(key: String) {
        guard !key.isEmpty, canPostEmoteForCurrentEntry,
              let previous = currentEntry, let entryIdValue = cellEntryId else { return }
        let updated = BearyBearResponse.applying(key: key, to: previous)
        currentEntry = updated
        renderEmotes(animatedLayout: true)
        BearyBearResponse.persist(entry: updated)
        // 小熊回应选定/取消 selection（时间线/详情同口径）：本地落地后震一次。
        BearyHaptics.selection()
        onEmoteChanged?(entryIdValue, updated.emotes)
        BearyBearResponse.submit(previous: previous, updated: updated) { [weak self] rollback in
            guard let self = self, let rollback = rollback,
                  self.cellEntryId == entryIdValue, !self.isLockFoamActive else { return }
            self.currentEntry?.emotes = rollback.emotes
            self.renderEmotes(animatedLayout: true)
            BearyBearResponse.persist(entry: rollback)
            self.onEmoteChanged?(entryIdValue, rollback.emotes)
            self.onEmoteFailed?()
        }
    }
}
