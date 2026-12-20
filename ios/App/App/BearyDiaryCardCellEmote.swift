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
        // 2026-12-11 Li 定砍回应：入口与回应行不再渲染（样式代码已存档
        // tmp-checks/emote-response-archive，历史数据服务端保留）。
        for sub in emoteFlowView.subviews { sub.removeFromSuperview() }
        emoteFlowView.isHidden = true
        emoteRowHeightConstraint?.constant = 0
        return
        // 2026-12-06 本地优先收窄：回应留着给自己用——自己的日记也显示
        // 回应行（时间线卡片保持原来样式，只加回应行；自己给自己的日记贴熊脸）。
        let list = (currentEntry?.emotes ?? []).sorted(by: { ($0.count ?? 0) > ($1.count ?? 0) })
        let newSignature = BearyEmoteOrder.signature(list.filter { ($0.emote ?? "").isEmpty == false })
        if cellEmoteSignatureValid && newSignature == cellEmoteSignature {
            // 签名一致：chip 行内容无变化，跳过拆建。连续点按/回包对齐时
            // 第二次渲染若在 0.26s 位移动画中途拆掉在场 chip 再重建，
            // 第一个 chip 就会先消失再出现；此处只刷新互动启用态
            // （busy 等状态可能已变，内容未变），行高与 + 钮均不受影响。
            updateEmoteInteractivity()
            return
        }
        // 卡片重排位移（与详情页 #1415 同款）：记下本轮在场 chip 与 + 钮重排前的中心，
        // 重排落位后对位移者用 transform 平移回旧位再滑到新位（见下 animatedLayout 分支）。
        // 新 chip（本轮刚建）不在此列，入场关键帧自理；复用 chip 以对象为准。
        var reorderPreviousCenters: [ObjectIdentifier: CGPoint] = [:]
        for sub in emoteFlowView.subviews {
            reorderPreviousCenters[ObjectIdentifier(sub)] = sub.center
        }
        for sub in emoteFlowView.subviews {
            sub.removeFromSuperview()
        }
        currentEmoteList = list
        chipKeys = []
        var chipIndex = 0
        var seenKeys = Set<String>()
        for item in list {
            guard let key = item.emote, !key.isEmpty,
                  BearyEmoteKeys.bearFaceKeys.contains(key) else {
                // 个人主页原口径：空 key 不建 chip；首页原口径不设防，此处两页
                // 统一跳过空 key（空 key 的 BearyEmoteView 本就无图可播）。
                // 非熊脸兜底（与详情/回应墙同口径）：库里已清存量非熊脸行，
                // 卡片仍过滤一次，旧缓存里残留的非熊脸也不会再画出来。
                continue
            }
            // 同 key 只留首个：按 key 复用下同一节点不能同时占两个槽位，
            // 否则第二次上树会把第一次的位置挤掉；模型侧本就按 key 去重，
            // 此处只作防重复建 chip 的兜底（详情页同口径）。
            guard seenKeys.insert(key).inserted else { continue }
            let mine = item.mine ?? false
            let count = item.count ?? 0
            chipKeys.append(key)
            let chip: BearyEmoteChipView
            if let reused = emoteChipPoolByKey[key] {
                chip = reused
                // 圆角长方形根治：复用 chip 须先复位 transform（chip-out 残留 0.5
                // 会使 flow 设 frame 时 bounds 翻倍、圆角与内容同缩一半）；
                // alpha 同复位，防 chip-out 残留 0 的 chip 被无入场动画的
                // 渲染路径（计数/排序/服务端对齐）复用后一直不可见。
                // 后续若调用方播 playChipIn，会自行重设起态，不受此次复位影响。
                chip.transform = .identity
                chip.alpha = 1.0
                chip.render(key: key, count: count, mine: mine)
                chip.overlayButton.tag = chipIndex
            } else {
                let made = BearyEmoteChipView()
                made.render(key: key, count: count, mine: mine)
                made.overlayButton.tag = chipIndex
                made.overlayButton.addTarget(self, action: #selector(emoteChipTapped(_:)), for: .touchUpInside)
                made.overlayButton.bearyAddPressFeedback()
                emoteChipPoolByKey[key] = made
                chip = made
            }
            emoteFlowView.addSubview(chip)
            chipIndex += 1
        }
        // 就地同步判等用（个人主页模式）：本轮实际渲染的 chip 签名。
        cellEmoteSignature = newSignature
        cellEmoteSignatureValid = true
        var emoteHeightChanged = false
        if cardMode == .feed {
            let addButton: BearyDiaryCardDashedAddButton
            if let reused = feedAddButton {
                addButton = reused
            } else {
                let made = BearyDiaryCardDashedAddButton.makeEmoteAddButton()
                made.addTarget(self, action: #selector(emoteAddTapped), for: .touchUpInside)
                feedAddButton = made
                addButton = made
            }
            emoteFlowView.addSubview(addButton)
            emoteHeightChanged = updateEmoteRowHeight()
        } else {
            let addButton: BearyDiaryCardDashedAddButton
            if let reused = profileAddButton {
                addButton = reused
            } else {
                let made = BearyDiaryCardDashedAddButton.makeEmoteAddButton()
                made.addTarget(self, action: #selector(emoteAddTapped), for: .touchUpInside)
                profileAddButton = made
                addButton = made
            }
            emoteFlowView.addSubview(addButton)
            emoteHeightChanged = updateEmoteRowHeight()
        }
        updateEmoteInteractivity()
        // 卡片重排位移（与详情页 #1415 同款）：控制器接线后 cell 内原有 flow
        // 位移动画被 batch 回调取代，但 batch（performBatchUpdates(nil)）只动
        // 行高、同行重排时无物可动，且重建是先拆后建、chip 新帧落在动画块外，
        // 所以数量变化引起的重排一直直接跳位。改后：先把 flow 按新顺序落位
        // （行高变化先结算），再把位移的在场 chip／+ 钮用 transform 平移回旧位、
        // 0.26s（§6 normal）滑到新位；只走 transform，不重播已有 chip 的入场
        // 动效；新 chip 入场关键帧不动；减动效、行宽为 0 时直落终值。
        // 行高变化仍走控制器 batch 回调（折叠同款口径），与本位移动画各管一端，
        // 不叠加：落位已在 batch 前结算，batch 内 chip 帧不再变化。
        if animatedLayout, UIAccessibility.isReduceMotionEnabled == false, emoteFlowView.bounds.width > 0 {
            emoteFlowView.layoutIfNeeded()
            var sliding: [UIView] = []
            for sub in emoteFlowView.subviews {
                guard let oldCenter = reorderPreviousCenters[ObjectIdentifier(sub)],
                      sub.transform == .identity else { continue }
                let newCenter = sub.center
                if oldCenter != newCenter {
                    sub.transform = CGAffineTransform(translationX: oldCenter.x - newCenter.x, y: oldCenter.y - newCenter.y)
                    sliding.append(sub)
                }
            }
            if !sliding.isEmpty {
                UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
                    for view in sliding { view.transform = .identity }
                }
            }
            if let batchAnimation = onNeedsEmoteRowAnimation {
                batchAnimation()
            } else {
                emoteFlowView.setNeedsLayout()
                UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseOut]) {
                    self.emoteFlowView.layoutIfNeeded()
                }
            }
        } else if emoteHeightChanged, UIAccessibility.isReduceMotionEnabled == false,
                  let entryIdValue = cellEntryId,
                  let settledHeight = emoteRowHeightConstraint?.constant {
            // 非用户动作的渲染（服务端对齐、失败复原）也改了行高：表内缓存行高
            // 仍是旧值，下次批更新才纠正，页面随之无故滑动（位置变化后再点回应
            // 时下滑即此因）。此处异步通知一次，让表立即取新高；复核 entryId
            // 与高度，防复用／又变高后过期通知误触发（个人主页布局通知同款口径）。
            // 异步发：防 configure／reloadRows 的更新块内嵌套批更新。
            // 去重（与个人主页布局通知同款 lastEmoteHeightNotified）：同一
            // (entry, 高度) 只通知一次——离屏行 reloadRows → configure →
            // 复位 0 → 再报 0→H 变化 → 再通知 → 再 reloadRows 是无终止
            // 循环，行高缓存翻转会让内容抖动、顶栏反复滑入滑出（广场抽搐）。
            let key = (entryId: entryIdValue, height: settledHeight)
            if lastEmoteHeightNotified?.entryId != key.entryId || lastEmoteHeightNotified?.height != key.height {
                lastEmoteHeightNotified = key
                DispatchQueue.main.async { [weak self] in
                    guard let self = self, self.cellEntryId == entryIdValue,
                          self.emoteRowHeightConstraint?.constant == settledHeight else { return }
                    self.onNeedsEmoteRowAnimation?()
                }
            }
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
        if cardMode == .profile {
            // 纵深守卫：无 id 的行不转发（chip 不可贴时本已禁用，点按无事件）。
            if !canPostEmoteForCurrentEntry { return }
            let index = sender.tag
            guard index >= 0, index < chipKeys.count else { return }
            onEmoteTap?(chipKeys[index])
            return
        }
        if !canPostEmoteForCurrentEntry { return }
        let index = sender.tag
        if index < 0 || index >= chipKeys.count { return }
        let tappedKey = chipKeys[index]
        if tappedKey.isEmpty { return }
        chooseEmote(key: tappedKey)
    }

    @objc func emoteAddTapped() {
        if cardMode == .profile {
            // 2026-12-06 本地优先收窄：自己的私密日记也能贴回应，“公开后才能回应”
            // 的提示与 onEmoteAddNotPublic 回调一并删掉；可贴卡片原样走 onEmoteAdd。
            if !canPostEmoteForCurrentEntry { return }
            onEmoteAdd?()
            return
        }
        if !canPostEmoteForCurrentEntry { return }
        onEmoteAddRequested?()
    }

    /// Picker entry (feed mode): validate entry id (cell may be
    /// reused while the sheet is up); 140ms lock only drops a
    /// double-delivered same-key pick. No login gate: own diary
    /// responses are local first.
    func handleEmoteSheetPick(entryIdValue: String, key: String) {
        if cellEntryId != entryIdValue { return }
        if key.isEmpty { return }
        if emotePickLocked, emotePickLockedKey == key { return }
        emotePickLocked = true
        emotePickLockedKey = key
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) { [weak self] in
            guard let strongSelf = self else { return }
            if strongSelf.emotePickLockedKey == key {
                strongSelf.emotePickLocked = false
                strongSelf.emotePickLockedKey = nil
            }
            if strongSelf.cellEntryId != entryIdValue { return }
            strongSelf.chooseEmote(key: key)
        }
    }

    /// Single entry for add/remove (feed mode, chip and picker):
    /// tapping a mine key removes it, a new key adds without
    /// removing others. Local first: persist and render at once,
    /// server alignment queues behind it and never rolls back.
    func chooseEmote(key: String) {
        if key.isEmpty { return }
        guard let entryIdValue = cellEntryId, !entryIdValue.isEmpty else { return }
        if !canPostEmoteForCurrentEntry { return }
        var tappedMine = false
        for item in currentEntry?.emotes ?? [] {
            guard let itemKey = item.emote, !itemKey.isEmpty else { continue }
            if itemKey == key && item.mine == true {
                tappedMine = true
            }
        }
        // Exit animation still running: model still holds the
        // pre-removal value, so re-tapping the same key re-adds
        // it (target stays the current list, no count bump).
        let restagingSameKey = emoteStagedRemovals.contains(key)
        if restagingSameKey {
            tappedMine = false
            emoteStagedRemovals.remove(key)
        }
        // Local first: compute the target list, persist it to the
        // local bucket immediately and show it; server alignment
        // (logged in + cloud route only) queues in the offline
        // outbox and never rolls the local copy back. Guests and
        // non-cloud routes stay purely local, no login prompt.
        let target = restagingSameKey ? (currentEntry?.emotes ?? []) : BearyEmoteOrder.delta((currentEntry?.emotes ?? []), key: key, added: !tappedMine)
        if var updated = currentEntry {
            updated.emotes = target
            BearyBearResponse.persist(entry: updated)
            BearyBearResponse.queueServerSyncIfAllowed(entry: updated)
            // 小熊回应选定/取消 selection（时间线/详情同口径）：本地落地后震一次。
            BearyHaptics.selection()
        }
        if tappedMine {
            // Removal: play the exit animation first, then leave
            // the row; the local copy already holds the target.
            emoteStagedRemovals.insert(key)
            animateEmoteChipOut(key: key) { [weak self] in
                guard let strongSelf = self, strongSelf.cellEntryId == entryIdValue,
                      strongSelf.emoteStagedRemovals.contains(key) else { return }
                strongSelf.emoteStagedRemovalCompleted(entryIdValue: entryIdValue, key: key)
            }
        } else {
            currentEntry?.emotes = target
            renderEmotes(animatedLayout: true)
            playChipIn(forKey: key)
            onEmoteChanged?(entryIdValue, target)
        }
    }

    /// Removal exit animation finished: apply the persisted
    /// target list to the row (newer taps already persisted
    /// their own target; only apply if this key is still staged).
    func emoteStagedRemovalCompleted(entryIdValue: String, key: String) {
        emoteStagedRemovals.remove(key)
        // A newer tap on another key may have updated the model
        // meanwhile: remove only this key from the current list.
        let removal = BearyEmoteOrder.delta((currentEntry?.emotes ?? []), key: key, added: false)
        currentEntry?.emotes = removal
        renderEmotes(animatedLayout: true)
        onEmoteChanged?(entryIdValue, removal)
    }
}
