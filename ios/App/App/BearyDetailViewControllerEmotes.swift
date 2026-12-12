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
    func renderEmotes() {
        // 2026-12-11 Li 定砍回应：入口与回应行不再渲染（样式代码已存档
        // tmp-checks/emote-response-archive，历史数据服务端保留）。
        for sub in emoteFlowView.subviews { sub.removeFromSuperview() }
        emoteFlowView.isHidden = true
        emoteFlowHeight?.constant = 0
        return
        let showAddButton = SessionManager.shared.isLoggedIn
        // 批 B：只显示熊脸（小熊回应墙同款 BearyEmoteKeys.bearFaceKeys 过滤，
        // 仅显示层过滤、服务端模型不动）；空 key 不建 chip；同 key 只留首个
        // （模型侧 merged／BearyEmoteOrder.delta 已按 key 去重，防重复 key 建出双 chip）。
        var seenKeys = Set<String>()
        var list: [EmoteCount] = []
        for item in (entry.emotes ?? []).sorted(by: { ($0.count ?? 0) > ($1.count ?? 0) }) {
            guard let key = item.emote, !key.isEmpty, !seenKeys.contains(key),
                  BearyEmoteKeys.bearFaceKeys.contains(key) else { continue }
            seenKeys.insert(key)
            list.append(item)
        }
        let newSignature = BearyEmoteOrder.signature(list)
        if newSignature == renderedEmoteSignature {
            // 签名一致直接返回（+ 钮已在首渲染时挂进 flow，不在此重建）；
            // 只同步 + 钮与登录态：游客摘掉、登录补挂（防御不在场），
            // 显隐变化后强制下次布局重算行高；无 chip 且无 + 钮时整行藏。
            if showAddButton {
                if emoteAddButton == nil {
                    // 游客首渲染没建 + 钮、登录后签名未变走到这里：补建补挂。
                    let made = BearyDiaryCardDashedAddButton.makeEmoteAddButton()
                    made.addTarget(self, action: #selector(emoteAddTapped), for: .touchUpInside)
                    emoteAddButton = made
                }
                if let add = emoteAddButton, add.superview == nil {
                    emoteFlowView.addSubview(add)
                    view.setNeedsLayout()
                }
            } else if let add = emoteAddButton, add.superview != nil {
                add.removeFromSuperview()
                view.setNeedsLayout()
            }
            emoteFlowView.isHidden = list.isEmpty && !showAddButton
            // 签名一致也结算行高：+ 钮刚补挂时行高可能还停在旧值。
            settleEmoteFlowHeight()
            return
        }
        let isFirstRender = renderedEmoteSignature == nil
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        // 现存 chip：在场 chip 以播放器 key 为准（淡出中的 chip 已不在
        // chipKeys 里，仍凭播放器 key 认回、可复活）；播放器为空时回退
        // 旧 chipKeys＋tag 对齐。重复 key 只留首个，其余按孤 chip 处理。
        var allChips: [BearyEmoteChipView] = []
        var existing: [String: BearyEmoteChipView] = [:]
        for sub in emoteFlowView.subviews {
            guard let chip = sub as? BearyEmoteChipView else { continue }
            allChips.append(chip)
            if let key = chip.player?.emoteKey, !key.isEmpty {
                if existing[key] == nil { existing[key] = chip }
            } else if chip.overlayButton.tag >= 0, chip.overlayButton.tag < chipKeys.count {
                let key = chipKeys[chip.overlayButton.tag]
                if existing[key] == nil { existing[key] = chip }
            }
        }
        // 新增／复用：复用 chip 只更新计数与选中态，不重挂 target；新 chip
        // 建后先置 transform／opacity 起态再入场（首渲染与减动效直设终值）。
        var placed: [BearyEmoteChipView] = []
        for (index, item) in list.enumerated() {
            guard let key = item.emote, !key.isEmpty else { continue }
            if let chip = existing[key] {
                // 淡出中复活：先恢复可点按，再从当前态播回正态
                // （beginFromCurrentState 防跳变）；常态复用 transform／alpha
                // 已是终值，不播无用动画。
                chip.overlayButton.isEnabled = true
                if chip.transform != .identity || chip.alpha != 1.0 {
                    if reduceMotion {
                        chip.transform = .identity
                        chip.alpha = 1.0
                    } else {
                        UIView.animate(withDuration: BearyMotion.screen, delay: 0, options: [.beginFromCurrentState, .curveEaseOut]) {
                            chip.transform = .identity
                            chip.alpha = 1.0
                        }
                    }
                }
                chip.render(key: key, count: item.count ?? 0, mine: item.mine ?? false)
                chip.overlayButton.tag = index
                placed.append(chip)
            } else {
                let chip = BearyEmoteChipView()
                chip.render(key: key, count: item.count ?? 0, mine: item.mine ?? false)
                chip.overlayButton.tag = index
                // 点 chip 贴／撤回应（作者本人同款）。
                chip.overlayButton.addTarget(self, action: #selector(emoteChipTapped(_:)), for: .touchUpInside)
                chip.overlayButton.bearyAddPressFeedback()
                if isFirstRender || reduceMotion {
                    chip.transform = .identity
                    chip.alpha = 1.0
                } else {
                    chip.transform = CGAffineTransform(scaleX: 0.5, y: 0.5)
                    chip.alpha = 0
                }
                emoteFlowView.addSubview(chip)
                placed.append(chip)
                if !isFirstRender && !reduceMotion {
                    UIView.animateKeyframes(withDuration: BearyMotion.screen, delay: 0, options: [], animations: {
                        UIView.addKeyframe(withRelativeStartTime: 0, relativeDuration: 0.6) {
                            chip.transform = CGAffineTransform(scaleX: 1.12, y: 1.12)
                            chip.alpha = 1.0
                        }
                        UIView.addKeyframe(withRelativeStartTime: 0.6, relativeDuration: 0.4) {
                            chip.transform = .identity
                            chip.alpha = 1.0
                        }
                    }, completion: nil)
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
            }
        }
        // 位置移动（重排位移）：记下本轮复用 chip 与复用 + 钮重排前的中心，
        // 重排后对位移者用 transform 平移回旧位再滑到新位（见下）。
        // 新 chip（本轮刚建、frame 仍为 .zero）不在此列，入场关键帧自理；
        // allChips 是本轮开始前就在场的 chip，复用判定以它为准。
        var reorderPreviousCenters: [ObjectIdentifier: CGPoint] = [:]
        for chip in allChips where placed.contains(where: { $0 === chip }) {
            reorderPreviousCenters[ObjectIdentifier(chip)] = chip.center
        }
        if let previousAdd = emoteAddButton, previousAdd.superview != nil {
            reorderPreviousCenters[ObjectIdentifier(previousAdd)] = previousAdd.center
        }
        // 排序：只调 subviews 顺序，不动 chip 本身（依次置顶即得新顺序）。
        for chip in placed {
            emoteFlowView.bringSubviewToFront(chip)
        }
        // 行末 + 钮：首页 feedAddButton 同款（34 虚线圆、16 + 号、灰色），
        // 复用一个实例；必须在 chip 置顶后再置顶一次——flow 按 subviews 顺序
        // 换行布局，chip 置顶会把先挂的 + 钮挤到行首，不补这一步 + 钮就跑到
        // chip 前面去了（本批实测逻辑点，见 PR 说明）。
        // 游客态不挂 + 钮（已挂的摘掉，实例留着登录后复用）。
        if showAddButton {
            let addButton: BearyDiaryCardDashedAddButton
            if let reused = emoteAddButton {
                addButton = reused
            } else {
                let made = BearyDiaryCardDashedAddButton.makeEmoteAddButton()
                made.addTarget(self, action: #selector(emoteAddTapped), for: .touchUpInside)
                emoteAddButton = made
                addButton = made
            }
            if addButton.superview == nil {
                emoteFlowView.addSubview(addButton)
            }
            emoteFlowView.bringSubviewToFront(addButton)
        } else if let add = emoteAddButton, add.superview != nil {
            add.removeFromSuperview()
        }
        // 重排位移：新顺序已定（chip 与 + 钮均已置顶），先把 flow 按新顺序
        // 落位（行高变化先结算，防动画中途布局重算把 chip 帧位重置），再把
        // 位移的在场 chip／+ 钮用 transform 平移回旧位、0.26s 滑到新位。
        // 只走 transform（§6 页面内位移 normal 0.26s），不重播已有 chip 的
        // 入场动效；新 chip 入场关键帧不动；首渲染、减动效、行宽为 0 时直落终值。
        if !isFirstRender, !reduceMotion, emoteFlowView.bounds.width > 0 {
            let flowWidth = bodyStack.bounds.width
            if flowWidth > 0, let heightConstraint = emoteFlowHeight {
                let newFlowHeight = emoteFlowView.height(forWidth: flowWidth)
                if heightConstraint.constant != newFlowHeight {
                    heightConstraint.constant = newFlowHeight
                    view.layoutIfNeeded()
                }
            }
            emoteFlowView.layoutIfNeeded()
            var sliding: [UIView] = []
            for chip in placed {
                guard let oldCenter = reorderPreviousCenters[ObjectIdentifier(chip)],
                      chip.transform == .identity else { continue }
                let newCenter = chip.center
                if oldCenter != newCenter {
                    chip.transform = CGAffineTransform(translationX: oldCenter.x - newCenter.x, y: oldCenter.y - newCenter.y)
                    sliding.append(chip)
                }
            }
            if let add = emoteAddButton, add.transform == .identity,
               let oldCenter = reorderPreviousCenters[ObjectIdentifier(add)] {
                let newCenter = add.center
                if oldCenter != newCenter {
                    add.transform = CGAffineTransform(translationX: oldCenter.x - newCenter.x, y: oldCenter.y - newCenter.y)
                    sliding.append(add)
                }
            }
            if !sliding.isEmpty {
                UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
                    for view in sliding { view.transform = .identity }
                }
            }
        }
        // 首渲染也结算行高：首渲染跳过上面重排那支，渲染时按当前正文栈宽
        // 直接结算一次，34pt 加号不溢出压评论区。
        settleEmoteFlowHeight()
        chipKeys = list.map { $0.emote ?? "" }
        renderedEmoteSignature = newSignature
        // 删除：未被本轮留用的现存 chip（含孤 chip）走 transform／opacity
        // 淡出，结束再移出；淡出期间先禁点按，防旧 tag 错指新 chipKeys。
        // 移出时若该 key 已复活（chipKeys 又含它）则不动。减动效直删。
        // 批 B：flow 恒显（含 + 钮），chip 全空时也不藏行（旧实现
        // list 为空即藏行，+ 钮入口随之消失；现由 + 钮兜底回应入口）。
        // 例外：游客态没有 + 钮，chip 也全空时整行藏（不留空行）；
        // 退场 chip 动画期间先不藏，动画结束再按此口径结算。
        let departing = allChips.filter { chip in
            !placed.contains(where: { $0 === chip })
        }
        emoteFlowView.isHidden = list.isEmpty && !showAddButton && departing.isEmpty
        if departing.isEmpty {
            // 无 departing 时上面一行已定显，无需再动。
        } else if reduceMotion {
            for chip in departing { chip.removeFromSuperview() }
            emoteFlowView.isHidden = list.isEmpty && !showAddButton
        } else {
            for chip in departing {
                chip.overlayButton.isEnabled = false
                UIView.animate(withDuration: BearyMotion.micro, delay: 0, options: [.beginFromCurrentState, .curveEaseIn], animations: {
                    chip.transform = CGAffineTransform(scaleX: 0.5, y: 0.5)
                    chip.alpha = 0
                }, completion: { [weak self] _ in
                    guard let self = self else { return }
                    // 动画期内复活过的 chip 不动（chipKeys 已含该 key 即复活）。
                    if let key = chip.player?.emoteKey, !key.isEmpty, self.chipKeys.contains(key) {
                        return
                    }
                    chip.removeFromSuperview()
                    // 游客态 chip 退完且无 + 钮：整行藏，不留空行。
                    if self.chipKeys.isEmpty && !SessionManager.shared.isLoggedIn {
                        self.emoteFlowView.isHidden = true
                    }
                    // 移出改变行高：下次布局 viewDidLayoutSubviews 重新结算。
                    self.view.setNeedsLayout()
                })
            }
        }
        view.setNeedsLayout()
    }

    /// 选回应（chip 点按取下／picker 选定贴上共用）：先行增量 → POST → 成功对齐服务端值，
    /// 失败回滚＋拒绝动效；未登录走登录提示（先行态复原）。
    /// 串行提交：写请求一次只发一个，每次点按都立即按本次点按后的态渲染，
    /// 在途点按只记最新意图，回包后按意图补发；过期回包丢弃。
    func chooseEmote(key: String) {
        // opt-A15：只留本机篇回应不走服务端（回应入口已砍、此为防御守卫，
        // 防入口恢复时静默上云违隐私承诺）。
        guard !entry.isDeviceOnly, let entryId = entry.id, !entryId.isEmpty else { return }
        if !SessionManager.shared.isLoggedIn {
            onRequireLogin?()
            return
        }
        let mine = (entry.emotes ?? []).first(where: { $0.emote == key })?.mine ?? false
        let optimistic = BearyEmoteOrder.delta(entry.emotes ?? [], key: key, added: !mine)
        entry.emotes = optimistic
        renderEmotes()
        switch emoteSubmitter.tap(key: key, displayedMine: mine) {
        case .send(let seq, let sendKey, _):
            submitEmote(entryId: entryId, key: sendKey, seq: seq)
        case .settled:
            // 意图与确认态已一致（两次点按互相抵消）：显示即确认态，无需发请求。
            break
        case .pending, .failed, .stale:
            break
        }
    }

    /// 发一次回应切换请求（串行：调用前须确认无在途请求）。回包后若期间有
    /// 更新的点按意图，按最新意图再发一次；意图与已确认态相同（两次点按
    /// 互相抵消）时不发，只把界面刷回已确认态。对齐只在收敛时做——
    /// BearyEmoteOrder.merged 会丢掉不在服务端列表里的 key，未发送的先行
    /// 意图绝不能在中途被一次对齐抹掉。
    func submitEmote(entryId: String, key: String, seq: Int) {
        BearyAPI.shared.postEmote(id: entryId, emote: key) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch self.emoteSubmitter.response(seq: seq, key: key, result: result.map { $0.emotes }) {
                case .send(let nextSeq, let nextKey, _):
                    self.submitEmote(entryId: entryId, key: nextKey, seq: nextSeq)
                case .settled:
                    let merged = BearyEmoteOrder.merged(previous: self.entry.emotes, server: self.emoteSubmitter.baseline)
                    if BearyEmoteOrder.signature(merged) != BearyEmoteOrder.signature(self.entry.emotes) {
                        self.entry.emotes = merged
                        self.renderEmotes()
                    }
                case .failed(let unauthorized):
                    // 失败只丢弃本次请求的意图：后来的点按意图仍保留，先行态
                    // 按期望重放（一次渲染），再按最新意图补发。
                    let restored = self.emoteSubmitter.rollbackList(displayed: self.entry.emotes ?? [])
                    let desired = BearyEmoteOrder.merged(previous: restored, server: self.emoteSubmitter.desiredList())
                    self.entry.emotes = desired
                    self.renderEmotes()
                    if unauthorized {
                        self.onRequireLogin?()
                    } else {
                        // 批 B：旧回应钮已删，拒绝动效落在行末 + 钮；无 + 钮时不另找落点（toast 仍给反馈）。
                        if let add = self.emoteAddButton {
                            self.playDenyShake(on: add)
                        }
                        BearyToast.show(in: self.view, message: BearyRepeatedCopy.operationFailedRetry)
                    }
                    // 未登录不补发（补发必再 401）；保留的意图随下一次点按发出。
                    if !unauthorized {
                        switch self.emoteSubmitter.startNextSend() {
                        case .send(let nextSeq, let nextKey, _):
                            self.submitEmote(entryId: entryId, key: nextKey, seq: nextSeq)
                        case .settled, .pending, .failed, .stale:
                            break
                        }
                    }
                case .pending, .stale:
                    break
                }
            }
        }
    }

    func presentEmotePicker() {
        if presentedViewController != nil { return }
        let sheet = BearyEmotePickerSheetViewController()
        sheet.onPick = { [weak self] pickedKey in
            self?.dismiss(animated: BearyMotion.animated(true)) {
                self?.chooseEmote(key: pickedKey)
            }
        }
        BearySystemSheet.present(sheet, from: self)
    }
}
