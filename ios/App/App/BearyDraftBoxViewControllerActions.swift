import UIKit

// O-2 拆分：退场守卫与退场＋撤销（自 BearyDraftBoxViewController.swift 纯搬移，零行为变化）

extension BearyDraftBoxViewController {

    // MARK: - 退场守卫与退场（入场面板动画走系统 sheet，卡片入场见 tryPlayEntrance）

    /// 三路统一离场守卫：新建、点开、重试共用（系统 sheet 的下滑／点遮罩
    /// 关闭另走 UIAdaptivePresentationControllerDelegate，见文件末尾）。
    /// 撤销只活在箱内 pendingUndos 内存（deinit 即清计时器与队列），故 6 秒窗内
    /// 任一路离箱都会丢撤销：有可撤销笔时一律先弹确认，确认才执行该路的离场
    /// 动作，取消则保留箱内状态与撤销队列；无待撤销笔时各路关闭路径一字不动。
    /// 关闭路的提示文案与确认钮文案保持原样，新建／点开路复用同一条提示文案，
    /// 确认钮为“仍要继续”。
    private func exitWithUndoGuard(confirmTitle: String, confirmedExit: @escaping () -> Void) {
        // 守卫原先只认 UIAlertController；确认改走底 sheet 后，有在途弹窗
        // 即 presentedViewController 非 nil，一律不再叠弹（原意不变）。
        if presentedViewController != nil { return }
        if !pendingUndos.isEmpty {
            // 原 alert 无标题，底 sheet 标题传空（只显说明＋按钮，不另起文案）。
            // 说明走 catalog（draftbox.undo_exit_message），与系统关闭守卫共用同一 key。
            BearyConfirmSheet.show(from: self, title: "", message: NSLocalizedString("draftbox.undo_exit_message", comment: ""), actions: [
                BearyConfirmSheet.Action(title: confirmTitle, style: .destructive) {
                    confirmedExit()
                },
            ], onDismissWithoutAction: { [weak self] in
                // 取消关闭时焦点回面板标题（面板本就在原位，系统 sheet 无拖动态可复位）。
                guard let strongSelf = self else { return }
                UIAccessibility.post(notification: .layoutChanged, argument: strongSelf.titleLabel)
            })
            return
        }
        confirmedExit()
    }

    /// 弹窗审计 E1-18 统一退场完成回调：关闭、打开、新建三路共用同一
    /// 退场（退场动画走系统 sheet，减动效直 dismiss；本函数只调 dismiss，
    /// 不再手动播——同一关闭只播一次退场动画），dismiss 完成后
    /// 才调 completion（即原 onNew/onOpen 回调）。
    /// 退场在途时再点按一律忽略：不重复播动画，也不让“关闭后又打开”
    /// 的回调在关闭完成后再执行；先到的一路为准。
    func dismissWithExitAnimation(completion: (() -> Void)?) {
        guard !isDismissing else { return }
        isDismissing = true
        // 无障碍：纯关闭（completion 为 nil）时，dismiss 完成后把焦点还给
        // 打开方传入的触发入口；新建／打开草稿带回调时新界面接管焦点，
        // 这里不发。触发入口已隐藏或离线时不发。
        let focusReturnElement = accessibilityFocusReturnElement
        // 包裹闭包只活到 dismiss 完成，强持有触发入口一小段无害，不用 weak
        //（weak 捕获可选值会在闭包内变成双层可选，反而容易写错）。
        let wrappedCompletion: (() -> Void)? = {
            completion?()
            if completion == nil, let element = focusReturnElement,
               !element.isHidden, element.window != nil {
                UIAccessibility.post(notification: .layoutChanged, argument: element)
            }
        }
        if UIAccessibility.isReduceMotionEnabled {
            dismiss(animated: false, completion: wrappedCompletion)
            return
        }
        dismiss(animated: BearyMotion.animated(true), completion: wrappedCompletion)
    }

    @objc func newDraftTapped() {
        // 与点开路共用 exitWithUndoGuard：6 秒窗内有可撤销笔时先弹确认，
        // 取消保留箱内撤销，确认才退场并调原 onNew 回调。
        exitWithUndoGuard(confirmTitle: NSLocalizedString("draftbox.exit_confirm_title", comment: "")) { [weak self] in
            self?.dismissWithExitAnimation { [weak self] in
                self?.onNewHandler()
            }
        }
    }

    /// G7：箱内轻提示：委托统一 BearyToast。“新 toast 先清旧 toast”
    /// 由统一组件内部承接（同容器旧 toast 先移除）。草稿箱是系统 sheet
    /// 模态，盖住 Chrome，落点由组件回落安全区 -32。
    /// 调用签名与文案、触发时机不变。
    func showDraftToast(message: String) {
        BearyToast.show(in: view, message: message)
    }

    /// M20：撤销条淡入/滑入（减动效直接显示）。
    /// 审计第 8 轮第 6 项：条在滚动栈内占位，显隐只动画条本身会让列表
    /// 瞬间错位——显隐与布局（layoutIfNeeded）走同一段动画，并按首个
    /// 可见卡片锚点恢复偏移，正在看的卡片不动。
    private func showUndoAnimated() {
        undoWrap.isHidden = false
        undoWrap.alpha = 1
        undoWrap.transform = .identity
        if UIAccessibility.isReduceMotionEnabled {
            return
        }
        let anchor = firstVisibleCardAnchor()
        undoWrap.alpha = 0
        undoWrap.transform = CGAffineTransform(translationX: 0, y: 8)
        if BearyMotion.animated(true) && !sheetScrollView.isDragging && !sheetScrollView.isDecelerating {
            UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: .curveEaseOut, animations: {
                self.undoWrap.alpha = 1
                self.undoWrap.transform = .identity
                self.view.layoutIfNeeded()
                if let targetY = self.anchorContentOffsetY(for: anchor) {
                    self.sheetScrollView.contentOffset.y = targetY
                }
            })
        } else {
            undoWrap.alpha = 1
            undoWrap.transform = .identity
            view.layoutIfNeeded()
            if let targetY = anchorContentOffsetY(for: anchor) {
                sheetScrollView.contentOffset.y = targetY
            }
        }
    }

    /// 审计第 8 轮第 6 项：撤销条到期隐藏与显示同口径——淡出＋布局收起
    /// 走同一段动画，并按首个可见卡片锚点恢复偏移；最后一条过期时眼前
    /// 的卡片不再往上跳。减动效／拖动中直接落定（拖动时只直设偏移，
    /// 不与手势抢动画）。
    private func hideUndoAnimated() {
        guard !undoWrap.isHidden else { return }
        undoGIFOverlay.clear()
        if UIAccessibility.isReduceMotionEnabled {
            undoWrap.isHidden = true
            undoWrap.alpha = 1
            undoWrap.transform = .identity
            return
        }
        let anchor = firstVisibleCardAnchor()
        if BearyMotion.animated(true) && !sheetScrollView.isDragging && !sheetScrollView.isDecelerating {
            UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: .curveEaseOut, animations: {
                self.undoWrap.alpha = 0
                self.undoWrap.isHidden = true
                self.view.layoutIfNeeded()
                if let targetY = self.anchorContentOffsetY(for: anchor) {
                    self.sheetScrollView.contentOffset.y = targetY
                }
            }, completion: { [weak self] _ in
                guard let self else { return }
                // 隐藏动画期内又有新删笔时条已重新出现，不复位它的初态。
                if self.pendingUndos.isEmpty {
                    self.undoWrap.alpha = 1
                    self.undoWrap.transform = .identity
                }
            })
        } else {
            undoWrap.isHidden = true
            undoWrap.alpha = 1
            undoWrap.transform = .identity
            view.layoutIfNeeded()
            if let targetY = anchorContentOffsetY(for: anchor) {
                sheetScrollView.contentOffset.y = targetY
            }
        }
    }

    @objc func cardTapped(_ sender: UIButton) {
        for entry in cardEntries {
            if entry.button === sender {
                guard let scope = displayedDraftActionScope(card: sender, draftId: entry.draftValue.draftId) else { return }
                // v3：发布失败行整行重试（红字行已写明），不再另设重试钮；
                // 重试判定 needsEditor 时仍会打开编辑器，不丢编辑入口。
                if entry.draftValue.lastPublishFailure != nil {
                    retryPublishTapped(sender)
                    return
                }
                // E1-18：整卡打开先走统一退场，dismiss 后再调原 onOpen 回调；
                // 与关闭／新建路共用 exitWithUndoGuard：6 秒窗内有可撤销笔时
                // 先弹确认，取消保留箱内撤销，确认才退场。
                exitWithUndoGuard(confirmTitle: NSLocalizedString("draftbox.exit_confirm_title", comment: "")) { [weak self] in
                    guard let self, self.isCurrentDisplayedDraftAction(scope) else { return }
                    self.dismissWithExitAnimation { [weak self] in
                        guard let self, self.isCurrentDisplayedDraftAction(scope) else { return }
                        self.onOpenHandler(entry.draftValue)
                    }
                }
                return
            }
        }
    }

    /// 发布失败重试（草稿箱入口）：中心有失败原任务且草稿未被改过时一键
    /// 重跑（原日记已公开即只重试新篇），随后退箱、进度看 Chrome 上的胶囊；
    /// 中心无原任务（如重启后）或草稿已改过时改走正常打开编辑器再点发布——
    /// 编辑器读草稿持久标记后只发新篇。
    @objc func retryPublishTapped(_ sender: UIButton) {
        guard let draftValue = retryEntries.value(for: sender),
              let scope = displayedDraftActionScope(card: sender, draftId: draftValue.draftId) else { return }
        if BearyPublishCenter.shared.isPublishing(draftId: draftValue.draftId) {
            showDraftToast(message: BearyRepeatedCopy.publishing)
            return
        }
        // B-P0-3：重试判定走异步指纹读盘，结果经 completion 回主线程再分流。
        BearyPublishCenter.shared.retryPublish(draftId: draftValue.draftId, localClearTicket: scope.ticket,
                                                 isStillAdmitted: { [weak self] in
            self?.isCurrentDisplayedDraftAction(scope) == true
        }) { [weak self] result in
            guard let self, self.isCurrentDisplayedDraftAction(scope) else { return }
            switch result {
            case .started:
                // 重试已接管，退箱看胶囊（toast 会随箱一起退场，不另弹）。
                self.exitWithUndoGuard(confirmTitle: NSLocalizedString("draftbox.exit_confirm_title", comment: "")) { [weak self] in
                    guard let self, self.isCurrentDisplayedDraftAction(scope) else { return }
                    self.dismissWithExitAnimation { }
                }
            case .alreadyRunning:
                self.showDraftToast(message: BearyRepeatedCopy.publishing)
            case .needsEditor:
                self.exitWithUndoGuard(confirmTitle: NSLocalizedString("draftbox.exit_confirm_title", comment: "")) { [weak self] in
                    guard let self, self.isCurrentDisplayedDraftAction(scope) else { return }
                    self.dismissWithExitAnimation { [weak self] in
                        guard let self, self.isCurrentDisplayedDraftAction(scope) else { return }
                        self.onOpenHandler(draftValue)
                    }
                }
            }
        }
    }

    /// 长按菜单（2026-12-17 Li 定删除键不常显）：打开（发布失败行即重试，
    /// 与整卡点按同路）＋删除，取消垫底；不加新功能。菜单走站内确认
    /// sheet，删除项挂官方 icon_trash。
    @objc func draftCardLongPressed(_ sender: UILongPressGestureRecognizer) {
        guard sender.state == .began,
              let card = sender.view as? UIButton,
              let menuTicket = draftsClearTicket, BearyLocalClearDurableState.acceptsLocalMutation(menuTicket),
              let draftValue = cardEntries.first(where: { $0.button === card })?.draftValue else { return }
        let openTitle = draftValue.lastPublishFailure != nil
            ? NSLocalizedString("common.retry", comment: "")
            : NSLocalizedString("draftbox.open", comment: "")
        // 菜单标题只取摘要首行前段，长正文不撑高 sheet。
        let menuTitle = String(summaryText(for: draftValue).split(separator: "\n").first ?? "").truncated(to: 30)
        BearyConfirmSheet.show(from: self, title: menuTitle, message: nil, actions: [
            BearyConfirmSheet.Action(title: openTitle) { [weak self] in
                guard let strongSelf = self, BearyLocalClearDurableState.acceptsLocalMutation(menuTicket),
                      strongSelf.cardEntries.contains(where: { $0.button === card }) else { return }
                strongSelf.cardTapped(card)
            },
            BearyConfirmSheet.Action(title: NSLocalizedString("draftbox.delete", comment: ""), style: .destructive, handler: { [weak self] in
                guard let strongSelf = self, BearyLocalClearDurableState.acceptsLocalMutation(menuTicket),
                      let target = strongSelf.cardEntries.first(where: { $0.button === card })?.draftValue else { return }
                strongSelf.deleteDraft(target)
            }, iconName: "icon_trash"),
            BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel),
        ])
    }

    /// 本地删卡：从列表移除并只删该篇 v3 草稿；图片文件不动（撤销期内可原样恢复，
    /// 超时后由编辑器侧的孤文件清理承接，不在此处改存储结构）。
    /// 入口三路共用：左滑过阈值、长按菜单删除、读屏自定义动作。
    func deleteDraft(_ draftValue: BearyDraft) {
        guard displayedDraftScopeIsCurrent, let ticket = draftsClearTicket,
              restoringUndoIDs[draftValue.draftId] == nil else { return }
        // 发布后台化：发布中的草稿不许从草稿箱删——只删记录不删文件，
        // 失败后重发即丢正文。拦在动画与 pendingUndos 之前，卡片不动。
        if BearyPublishCenter.shared.isPublishing(draftId: draftValue.draftId) {
            // A2：左滑拒删也要回原位——拖动 transform 若不复位，卡片就停
            // 在半路（按钮路径卡片本就在原位，复位是无视觉变化的空操作）。
            // 拒绝反馈（震动＋音效＋toast），摇头等弹簧归位完成后再抖，
            // 免得与归位动画抢 transform。
            if let cardView = cardEntries.first(where: { $0.draftValue.draftId == draftValue.draftId })?.button {
                BearyIconMotion.playDenyFeedback()
                resetDraftDragCard(cardView) { [weak self] in
                    guard let strongSelf = self else { return }
                    BearyIconMotion.denyShake(on: cardView, key: "bearyDenyShake")
                }
            }
            showDraftToast(message: BearyRepeatedCopy.publishing)
            return
        }
        // G17：按 draftId 查找下标，不再依赖删除钮数组与草稿数组的下标对齐。
        guard let draftIndex = drafts.firstIndex(where: { $0.draftId == draftValue.draftId }) else { return }
        // 连点／拖动＋按钮重复进删只算一笔：在途笔未清前不再追加。
        guard !pendingUndos.contains(where: { $0.draft.draftId == draftValue.draftId }) else { return }
        // 审计 P1-8：多笔队列——新删只追加本笔，不再使上一笔过期。
        let pending = PendingUndo(id: UUID(), draft: draftValue, index: draftIndex, ticket: ticket,
                                  sessionGeneration: SessionManager.shared.currentSessionGeneration,
                                  authEpoch: SessionManager.shared.currentAuthEpoch, timer: nil)
        pendingUndos.append(pending)
        // R21-A1：入队即刷新撤销条——条上显示的永远是队列最后一笔，
        // 不再等删盘回调才刷新，否则 B 的退场／删盘未完成时条仍显示 A，
        // 点撤销却取到 B，与显示不一致。
        refreshUndoBar()
        // A3：删盘先行——删盘成功后才收起移除；失败卡片原地不动（见 finishDelete）。
        // 先禁用卡片，免得删盘在途时重复进删或点开该卡。
        cardEntries.first(where: { $0.draftValue.draftId == draftValue.draftId })?.button.isUserInteractionEnabled = false
        finishDelete(pending: pending)
    }

    /// 删除收尾：先后台删盘，成功后才收起卡片、从内存列表移除并出撤销条；
    /// 失败时卡片原地不动（只摇头＋toast），不让它先消失再回来。
    /// G7：删盘走带 Bool 回传的 deleteAsyncReporting（老 deleteAsync
    /// 保留给编辑器两处调用作兼容）。
    private func finishDelete(pending: PendingUndo) {
        let draftValue = pending.draft
        let feedbackAccountId = SessionManager.shared.currentUser?.id
        let feedbackAuthEpoch = SessionManager.shared.currentAuthEpoch
        BearyDraftStore.deleteAsyncReporting(draftId: draftValue.draftId, forAccount: BearyDraftStore.currentAccountId,
                                             ticket: pending.ticket) { [weak self] ok in
            guard let strongSelf = self else { return }
            // r28-3：删盘在途时点了撤销 → 恢复写盘已排在删盘之后入队，串行
            // ioQueue 下先删后存确定发生，磁盘上的草稿仍在，故回调里直接
            // 跳过（不移除、不出条、不计时）；恢复成败由撤销自己的 save 回调汇报。
            // （旧流程删盘排在收起动画之后，撤销的存先于删入队，会把刚恢复的
            // 草稿静默删掉，才须在入队前拦下；删盘先行后该窗口已不存在。）
            guard pending.isCurrent, strongSelf.pendingUndos.contains(where: { $0.id == pending.id }) else { return }
            if !ok {
                // 失败：只清本笔的暂存与计时器（撤销条尚未出），不动队列里其余笔；
                // 内存与卡片都没动过，只需解禁卡片、摇头＋toast。
                if let idx = strongSelf.pendingUndos.firstIndex(where: { $0.id == pending.id }) {
                    strongSelf.pendingUndos[idx].timer?.invalidate()
                    strongSelf.pendingUndos.remove(at: idx)
                    strongSelf.refreshUndoBar()
                }
                if let cardView = strongSelf.cardEntries.first(where: { $0.draftValue.draftId == draftValue.draftId })?.button {
                    cardView.isUserInteractionEnabled = true
                    BearyIconMotion.playDenyFeedback()
                    // 删盘失败：卡片可能带着左滑位移进来（拖动进删不先复位），
                    // 不复位就停在半偏移位；先弹簧归位、摇头等归位完成后再抖
                    //（与发布中拒删分支同口径，免得摇头与归位抢 transform）。
                    strongSelf.resetDraftDragCard(cardView) { [weak self] in
                        guard let strongSelf = self else { return }
                        BearyIconMotion.denyShake(on: cardView, key: "bearyDenyShake")
                    }
                }
                strongSelf.showDraftToast(message: BearyRepeatedCopy.deleteFailedRetry)
                return
            }
            // 2026-11-14 点仍要关闭后已删草稿复活修：删盘成功即通知编辑器，
            // 不再只认开箱时拍的 currentDraftId 快照——恢复可能还没落地，
            // 盒子那时根本不知道这篇就是正在写的那篇；编辑器收到后自行
            // 判断（只认当前握着的那篇），并把该 id 记进已删集合，拦住
            // 随后落地的恢复。6 秒内点撤销会把草稿插回箱里，编辑器侧
            // 已清的槽位由 onUndoCurrentDraft 接回。
            // 注意：通知放这里（删盘成功回调）而不是收起完成处——收起
            // 动画 0.26s 内盒子若被关掉，收起完成回调拿不到 self，通知
            // 就永远发不出去，编辑器侧的恢复仍会把已删草稿填回来。
            // Feedback only for the confirmed persisted delete on the same
            // visible session, never a swipe threshold, undo or a stale page.
            if !strongSelf.isDismissing, strongSelf.viewIfLoaded?.window != nil,
               SessionManager.shared.currentUser?.id == feedbackAccountId,
               SessionManager.shared.currentAuthEpoch == feedbackAuthEpoch {
                BearySoundPlayer.play(.deleteSwoosh)
                BearyHaptics.press()
            }
            strongSelf.onDeleteCurrentDraft?(draftValue.draftId)
            strongSelf.collapseDeletedCardAndRemove(pending: pending)
        }
    }

    /// 删盘成功后的收起与移除：卡片先淡出、收至 0 高，再从内存列表移除
    /// 并出撤销条、起 6 秒计时。收起动画期内点了撤销（撤销条来自队列
    /// 里其余笔）→ 该笔已不在 pendingUndos，收起完成也不再移除，
    /// 撤销重建的卡片不受影响。
    private func collapseDeletedCardAndRemove(pending: PendingUndo) {
        let draftValue = pending.draft
        // M3：删卡先高度收起动画再移除，其余卡在栈内原地补位；减动效直接移除。
        // 2026-10-28 Li 定：高度收到 0 允许改约束，算例外——能走 transform 的走 transform，高度必须收到 0 的例外。
        guard !UIAccessibility.isReduceMotionEnabled,
              let cardView = cardEntries.first(where: { $0.draftValue.draftId == draftValue.draftId })?.button,
              cardView.bounds.height > 0 else {
            removeDeletedDraftFromList(pending: pending)
            return
        }
        let heightConstraint = cardView.heightAnchor.constraint(equalToConstant: cardView.bounds.height)
        heightConstraint.isActive = true
        view.layoutIfNeeded()
        UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: .curveEaseOut, animations: {
            cardView.alpha = 0
            // 拖动进删的卡片带着左移 transform 进来，收起时一并滑回原位，
            // 免得它偏着收起。
            cardView.transform = .identity
            heightConstraint.constant = 0
            self.view.layoutIfNeeded()
        }, completion: { [weak self] _ in
            guard let strongSelf = self else { return }
            // 收起期内已点撤销 → 该笔已恢复，不再移除。
            guard pending.isCurrent, strongSelf.pendingUndos.contains(where: { $0.id == pending.id }) else { return }
            strongSelf.removeDeletedDraftFromList(pending: pending)
        })
    }

    /// 删盘成功且收起完成（减动效直接）后的内存移除与撤销条：
    /// 从内存列表移除，空箱走全量渲染出空态，否则只摘被删卡片；
    /// 本笔计时未起时出条并起 6 秒计时。编辑器通知在 finishDelete
    /// 的删盘成功回调里发，不在这里（见该处注释）。
    private func removeDeletedDraftFromList(pending: PendingUndo) {
        let draftValue = pending.draft
        guard pending.isCurrent, pendingUndos.contains(where: { $0.id == pending.id }) else { return }
        if let currentIndex = drafts.firstIndex(where: { $0.draftId == draftValue.draftId }) {
            drafts.remove(at: currentIndex)
        }
        if drafts.isEmpty {
            // 删到空时无剩余卡片可保留，走原有全量渲染出空态。
            renderDrafts()
        } else {
            // 88 包 M16：只摘被删卡片与各处按钮登记，不重建剩余卡片。
            // （删卡自身已在 collapseDeletedCardAndRemove 里收起为 0 高，摘除无视觉跳变。）
            if let cardEntry = cardEntries.first(where: { $0.draftValue.draftId == draftValue.draftId }) {
                listStack.removeArrangedSubview(cardEntry.button)
                cardEntry.button.removeFromSuperview()
            }
            cardEntries.removeAll { $0.draftValue.draftId == draftValue.draftId }
            deleteEntries.removeAll(id: draftValue.draftId)
            lostEntries.removeAll(id: draftValue.draftId)
            retryEntries.removeAll(id: draftValue.draftId)
            updateDraftCountLabel()
            refreshLastDivider()
        }
        // 本笔在队列里且计时未起时出条并起 6 秒计时；其余笔的计时互不干扰。
        if let idx = pendingUndos.firstIndex(where: { $0.id == pending.id }),
           pendingUndos[idx].timer == nil {
            refreshUndoBar()
            pendingUndos[idx].timer = Timer.scheduledTimer(withTimeInterval: 6, repeats: false) { [weak self] _ in
                self?.expireUndo(operationId: pending.id)
            }
        }
    }

    /// 6 秒撤销：把暂存草稿插回原位并写回 v3 多槽文件（仅恢复该篇，同 draftId 覆盖）。
    /// 审计 P1-8：撤销恢复最近一笔（LIFO）；余笔仍在队列里时条不消失，只改份数。
    @objc func undoDeleteTapped() {
        guard let last = pendingUndos.last else {
            refreshUndoBar()
            return
        }
        guard last.isCurrent else {
            expireUndo(operationId: last.id)
            return
        }
        last.timer?.invalidate()
        let queueIndex = pendingUndos.count - 1
        pendingUndos.removeLast()
        let draftValue = last.draft
        restoringUndoIDs[draftValue.draftId] = last.id
        let insertIndex = min(last.index, drafts.count)
        // R21-A1：按草稿 ID 去重——B 的删盘未完成时它仍在列表里，
        // 此时点撤销不再把它插第二次（否则出现两张 B 卡片）。
        let alreadyInList = drafts.contains(where: { $0.draftId == draftValue.draftId })
        if !alreadyInList {
            drafts.insert(draftValue, at: insertIndex)
        }
        // E1-4：整库写回走后台队列，主线程只更新 UI。
        refreshUndoBar()
        // G5：恢复写盘带 Bool 回调；失败时从磁盘重读并 toast，不让内存态冒充已恢复。
        BearyDraftStore.saveAsyncReporting(draftValue, ticket: last.ticket) { [weak self] ok in
            guard let strongSelf = self, last.isCurrent,
                  strongSelf.restoringUndoIDs[draftValue.draftId] == last.id else { return }
            strongSelf.restoringUndoIDs.removeValue(forKey: draftValue.draftId)
            if ok {
                strongSelf.insertRestoredCard(draftValue: draftValue)
                // 审计 P1-9：撤销写盘成功后才通知容器绑回（容器按 clearedCurrentDraftId 过滤）。
                strongSelf.onUndoCurrentDraft?(draftValue)
            } else {
                // R21-B1：写盘失败不再只 toast——先把未落盘的草稿从内存与
                // 列表里摘掉（不让内存态冒充已恢复），再把该笔恢复数据插回
                // 队列原位、重起 6 秒计时：撤销条本身就是重试入口，再点
                // “撤销”即重存；过期才真正丢弃（与正常撤销过期同口径）。
                strongSelf.removeUnpersistedRestoredCard(draftValue: draftValue)
                var retry = last
                retry.timer = nil
                strongSelf.pendingUndos.insert(retry, at: min(queueIndex, strongSelf.pendingUndos.count))
                if let idx = strongSelf.pendingUndos.firstIndex(where: { $0.id == last.id }) {
                    strongSelf.refreshUndoBar()
                    strongSelf.pendingUndos[idx].timer = Timer.scheduledTimer(withTimeInterval: 6, repeats: false) { [weak self] _ in
                        self?.expireUndo(operationId: last.id)
                    }
                }
                strongSelf.showDraftToast(message: NSLocalizedString("trash.toast.restore_failed", comment: ""))
            }
        }
    }

    /// R21-A10：撤销成功只插回被撤销的那一张，不重建全部卡片。
    /// 该卡已在列表里（删盘未完成时撤销又插回）只刷新计数，不重复建卡；
    /// 箱内无卡（空态／失败态）时走原有全量渲染（本来也只有这一张）。
    private func insertRestoredCard(draftValue: BearyDraft) {
        guard !draftsLoadFailed else {
            renderDrafts()
            return
        }
        if let existing = cardEntries.first(where: { $0.draftValue.draftId == draftValue.draftId }) {
            // 退场动画进行中点的撤销：卡片已收透明／收到 0 高，单插修不回来，
            // 走全量重建（仅此竞态分支）；其余情况只刷新计数，不重复建卡。
            if existing.button.alpha < 1 || existing.button.bounds.height == 0 {
                renderDrafts()
                return
            }
            updateDraftCountLabel()
            return
        }
        guard !cardEntries.isEmpty else {
            renderDrafts()
            return
        }
        // makeCard 会把丢失图钮登记进 lostEntries（与 renderDrafts 同路）。
        let card = makeCard(for: draftValue, isLast: drafts.last?.draftId == draftValue.draftId)
        let restoredIndex = drafts.firstIndex(where: { $0.draftId == draftValue.draftId }) ?? drafts.count
        // 按草稿在 drafts 里的先后排位，不依赖卡片数组与草稿数组下标对齐。
        let position = cardEntries.filter { entry in
            (drafts.firstIndex(where: { $0.draftId == entry.draftValue.draftId }) ?? Int.max) < restoredIndex
        }.count
        let clamped = min(position, cardEntries.count)
        // 审计第 7 轮第 3 项：插卡前采样当前可见卡片锚点——写盘是异步的，
        // 点撤销后、回调到达前用户可能已滚动；插入布局后按锚点恢复偏移，
        // 插在视口上方的卡片不再把正在看的内容推走。
        let anchor = firstVisibleCardAnchor()
        cardEntries.insert((button: card, draftValue: draftValue), at: clamped)
        listStack.insertArrangedSubview(card, at: min(clamped, listStack.arrangedSubviews.count))
        updateDraftCountLabel()
        refreshLastDivider()
        restoreVisibleCardAnchor(anchor, restoredCard: card)
    }

    /// 插卡前采样首个可见卡片：draftId＋它相对可视区域顶部的距离。
    func firstVisibleCardAnchor() -> (draftId: String, viewportOffset: CGFloat)? {
        let visibleRect = CGRect(origin: sheetScrollView.contentOffset, size: sheetScrollView.bounds.size)
        for entry in cardEntries {
            let frameInScroll = entry.button.convert(entry.button.bounds, to: sheetScrollView)
            if frameInScroll.intersects(visibleRect) {
                return (entry.draftValue.draftId, frameInScroll.minY - sheetScrollView.contentOffset.y)
            }
        }
        return nil
    }

    /// 按锚点卡片算布局落定后的滚动偏移（锚点卡片相对视口的位置不变）；
    /// 锚点卡片已不在列表时返回 nil。调用方须先让布局落定再调（动画块内
    /// 先 layoutIfNeeded 再读帧，或布局已完成后直接调）。
    private func anchorContentOffsetY(for anchor: (draftId: String, viewportOffset: CGFloat)?) -> CGFloat? {
        guard let anchor,
              let anchorEntry = cardEntries.first(where: { $0.draftValue.draftId == anchor.draftId }) else {
            return nil
        }
        let anchorFrame = anchorEntry.button.convert(anchorEntry.button.bounds, to: sheetScrollView)
        let targetY = anchorFrame.minY - anchor.viewportOffset
        let maxY = max(sheetScrollView.contentSize.height - sheetScrollView.bounds.height, 0)
        return min(max(targetY, 0), maxY)
    }

    /// 插入并布局后按锚点恢复偏移；恢复的卡片在视口内时，卡片淡入与列表
    /// 重排走同一 0.26s 过渡。用户正在拖动／减速时只直设偏移，不与手势抢动画。
    func restoreVisibleCardAnchor(_ anchor: (draftId: String, viewportOffset: CGFloat)?, restoredCard: UIButton) {
        let animated = BearyMotion.animated(true) && !sheetScrollView.isDragging && !sheetScrollView.isDecelerating
        view.layoutIfNeeded()
        guard let clampedY = anchorContentOffsetY(for: anchor) else {
            return
        }
        // 布局已落定后再判恢复卡片是否在视口内（插卡前的帧还是 0，不可信）；
        // 在视口内时先置淡入初态，再与偏移恢复走同一动画。减动效时不碰 alpha。
        let restoredFrame = restoredCard.convert(restoredCard.bounds, to: sheetScrollView)
        let visibleRect = CGRect(origin: sheetScrollView.contentOffset, size: sheetScrollView.bounds.size)
        let restoredVisible = restoredFrame.intersects(visibleRect)
        if animated && restoredVisible {
            restoredCard.alpha = 0
            UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: .curveEaseOut, animations: {
                self.sheetScrollView.contentOffset = CGPoint(x: 0, y: clampedY)
                restoredCard.alpha = 1
            })
        } else {
            sheetScrollView.contentOffset = CGPoint(x: 0, y: clampedY)
        }
    }

    /// R21-B1：撤销写盘失败时把未落盘的草稿从内存与列表里摘掉（不让内存态冒充已恢复）；
    /// 删到空时走原有全量渲染出空态。其余卡片不动。
    private func removeUnpersistedRestoredCard(draftValue: BearyDraft) {
        if let idx = drafts.firstIndex(where: { $0.draftId == draftValue.draftId }) {
            drafts.remove(at: idx)
        }
        if drafts.isEmpty || cardEntries.isEmpty {
            renderDrafts()
            return
        }
        if let cardEntry = cardEntries.first(where: { $0.draftValue.draftId == draftValue.draftId }) {
            listStack.removeArrangedSubview(cardEntry.button)
            cardEntry.button.removeFromSuperview()
        }
        cardEntries.removeAll { $0.draftValue.draftId == draftValue.draftId }
        lostEntries.removeAll(id: draftValue.draftId)
        updateDraftCountLabel()
    }

    /// 撤销条刷新：队列空→藏条；非空→显条并写份数（多笔时“N 份草稿已删除”），
    /// 条已在屏时只改文案不重播入场动效（已有元素不重播）。
    func refreshUndoBar() {
        guard !pendingUndos.isEmpty else {
            hideUndoAnimated()
            return
        }
        if pendingUndos.count == 1, let only = pendingUndos.first {
            let short = summaryText(for: only.draft)
            // 撤销条文案走转换器：先全文渲染再取前 20 字，记号变单个附件格。
            let rendered = BearyText.inlineAttributedText(from: short, font: undoLabel.font, color: BearyColors.ink, paragraphStyle: nil, dark: traitCollection.userInterfaceStyle == .dark, gifImageKeys: only.draft.images.compactMap { $0.serverKey })
            let deletedPrefix = NSLocalizedString("draftbox.deleted_prefix", comment: "")
            let result = NSMutableAttributedString(string: deletedPrefix, attributes: [.font: undoLabel.font, .foregroundColor: BearyColors.ink])
            // Closing quote follows the prefix opening quote (zh corner bracket vs en curly).
            let closingQuote = deletedPrefix.unicodeScalars.last?.value == 0x300C ? "\u{300D}" : "\u{201D}"
            if rendered.string.count > 20 {
                let prefixLength = rendered.string.prefix(20).utf16.count
                result.append(rendered.attributedSubstring(from: NSRange(location: 0, length: prefixLength)))
                result.append(NSAttributedString(string: "…" + closingQuote, attributes: [.font: undoLabel.font, .foregroundColor: BearyColors.ink]))
            } else {
                result.append(rendered)
                result.append(NSAttributedString(string: closingQuote, attributes: [.font: undoLabel.font, .foregroundColor: BearyColors.ink]))
            }
            undoLabel.attributedText = result
            // 附件只显首帧：覆盖层按文案里的 [gif:] 贴动画图；撤销条里
            // 无 GIF 时 attach 是空操作。
            undoGIFOverlay.attach(
                to: undoLabel,
                gifKeys: only.draft.images.compactMap { $0.serverKey }
            )
        } else {
            // 多笔是纯文本：上一笔的覆盖图若还在，先摘掉，别残留在条上。
            undoGIFOverlay.clear()
            undoLabel.text = NSString.localizedStringWithFormat(NSLocalizedString("draftbox.deleted_count", comment: "") as NSString, pendingUndos.count) as String
        }
        if undoWrap.isHidden {
            showUndoAnimated()
        }
    }

    /// 单笔撤销过期：只丢弃本笔（草稿文件在删除时已清），不重建列表、不动其余笔。
    private func expireUndo(operationId: UUID) {
        guard let idx = pendingUndos.firstIndex(where: { $0.id == operationId }) else { return }
        pendingUndos[idx].timer?.invalidate()
        pendingUndos.remove(at: idx)
        refreshUndoBar()
    }

}
