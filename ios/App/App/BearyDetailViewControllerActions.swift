import UIKit

// O-2 拆分：停留埋点＋关闭/提及/更多菜单/点赞/看图/引用动作（自 BearyDetailViewController.swift 纯搬移，零行为变化）

extension BearyDetailViewController {

    // MARK: - 停留埋点

    func reportDwell() {
        guard !dwellReported, let start = dwellStart, let entryId = entry.id, !entryId.isEmpty else { return }
        dwellReported = true
        // 共享 plumbing（BearyDwell）：App 保持无门槛直报，minimumMs 默认 0；
        // 网页 ≥1000ms 才报，与 App 已分叉，不统一门槛。
        BearyDwell.report(entryId: entryId, since: start)
    }

    // MARK: - 动作

    @objc func closeTapped() {
        dismiss(animated: BearyMotion.animated(true), completion: nil)
    }

    /// @ 行跳转唯一入口（审计 ①-P2）：点按手势 mentionTapped 与 VoiceOver
    /// 双击 accessibilityActivate 共用——有效 ID 守卫（>0）与 0.8s 防重复
    /// 导航节流只在此一处，返回是否真的发起了跳转。
    func openMentionedUser() -> Bool {
        guard let mentionedId = entry.mentionedUserId, mentionedId > 0 else { return false }
        guard navigationThrottle.tryFire(interval: 0.8) else { return false }
        onAuthorTapped?(mentionedId)
        return true
    }

    @objc func mentionTapped() {
        _ = openMentionedUser()
    }

    @objc func moreTapped() {
        presentDetailMoreMenu()
    }

    /// 2026-11-11 详情 ⋯ 菜单迁底部弹窗（BearyConfirmSheet；原 actionSheet 文案/
    /// 顺序/语义全保留）：本人篇 编辑／快照／删除。未登录无菜单（⋯ 已藏）。
    /// 2026-12-06 本地优先收窄：举报／拉黑与“修改权限”整段删掉（可见性已死）。
    /// 点赞／收藏／分享是互动，仍在底部操作行，不进菜单。
    /// 编辑不限时（2026-12-08 Li 定去掉发布后 1 小时限制）；菜单项本身不置灰。
    func presentDetailMoreMenu() {
        var actions: [BearyConfirmSheet.Action] = []
        if isAuthor {
            actions.append(BearyConfirmSheet.Action(title: "编辑", style: .default) { [weak self] in
                guard let self = self else { return }
                self.onEdit?(self.entry)
            })
            // 冲突清单第 4 条：快照入口（仅作者本人），进快照列表。
            // 暗格篇不进快照（2026-12-09 白名单）：暗格篇不显示快照入口。
            if !entry.isArchived {
                actions.append(BearyConfirmSheet.Action(title: "快照", style: .default) { [weak self] in
                    guard let self = self else { return }
                    self.presentSnapshotList()
                })
            }
            // 暗格（2026-12-09）：隐私页（放进暗格／只留在这台手机两个开关），
            // 变化经 onVaultChanged 交容器刷新时间线；放进暗格后容器关详情。
            actions.append(BearyConfirmSheet.Action(title: NSLocalizedString("vault.sheet.title", comment: ""), style: .default) { [weak self] in
                guard let self = self else { return }
                self.presentVaultSheet()
            })
            actions.append(BearyConfirmSheet.Action(title: "删除", style: .destructive) { [weak self] in
                guard let self = self else { return }
                self.onDelete?(self.entry)
            })
        }
        // 2026-11-17 底部弹窗取消行去掉：关闭走抓手下滑／点外收起，不再垫底放“取消”。
        // 审计 2026-11-02 弹窗组：present 不写死 animated，走减动效口径
        // （BearyConfirmSheet.show 内部已走 BearyMotion.animated）。
        BearyConfirmSheet.show(from: self, title: "", message: nil, actions: actions)
    }

    /// 冲突清单第 4 条：快照列表（2026-11-14 Li 定版：底部弹窗两层，不再走全屏 modal 导航栈）。
    /// 「恢复到编辑器」经 onRestoreSnapshotToEditor 交容器开编辑器（快照文字预填、手动保存）。
    func presentSnapshotList() {
        // 暗格篇不进快照（2026-12-09 白名单）：暗格篇不得打开快照列表。
        guard !entry.isArchived else { return }
        guard entry.id?.isEmpty == false else { return }
        BearySnapshotListViewController.show(from: self, entry: entry) { [weak self] snapshot in
            guard let self = self else { return }
            self.onRestoreSnapshotToEditor?(self.entry, snapshot)
        }
    }

    /// 暗格隐私页（2026-12-09 暗格）：两个开关上下排；编辑器不加东西。
    /// 变化经 onVaultChanged 交容器（更新本页 entry、刷新时间线；放进暗格后关详情）。
    func presentVaultSheet() {
        guard entry.id?.isEmpty == false else { return }
        BearyDiaryVaultSheetViewController.show(from: self, entry: entry) { [weak self] updated in
            guard let self = self else { return }
            self.entry = updated
            self.onVaultChanged?(updated)
        }
    }

    @objc func likePressDown() {
        // 2026-11-19 震动精简：touchDown 只 prepare，不再发 press 轻震；
        // likeTap 在抬起确认时恒播一次（与卡片页同款）。
        BearyHaptics.prepareLike()
    }

    @objc func likeTapped() {
        guard let entryId = entry.id, !entryId.isEmpty else { return }
        if !SessionManager.shared.isLoggedIn {
            onRequireLogin?()
            return
        }
        // 2026-10-29 及时性口径：快连点不再丢点按——每次点按都立即按本次
        // 点按后的态渲染；写请求串行发，在途点按只记最新意图，回包后补发。
        let currentlyLiked = entry.likedByMe ?? false
        let originalCount = entry.likeCount ?? 0
        let targetLiked = !currentlyLiked
        // 先行反馈（卡片口径）：点赞即填亮红＋计数 +1，取消即褪色＋计数 −1；
        // 液体炸开与填色同起——点按确认时即播，不再等服务端回包。
        // 审计动效组：确认时恒播 likeTap（touchDown 已不再发 press 轻震，
        // 不会双震；与卡片页 feedLikeTapped 同款）。
        BearyHaptics.likeTap()
        // 点赞音随点按立即播（不等回包）；回包成功不再重播，失败只回滚、不补播。
        BearySoundPlayer.play(targetLiked ? .likePop : .unlikeSoft)
        entry.likedByMe = targetLiked
        entry.likeCount = max(0, originalCount + (currentlyLiked ? -1 : 1))
        refreshActionRow()
        if targetLiked {
            BearyIconMotion.playLikeBurst(on: likeButton)
            BearyBurstParticles.burstLike(from: likeButton)
        } else {
            BearyIconMotion.clearLikeBurst(on: likeButton)
            BearyBurstParticles.clear(from: likeButton)
        }
        // 串行提交：一次只发一个写请求；在途时只记最新意图，不并行发请求，
        // 回包后再按最新意图补发——先前成功的回包不再被后发的请求丢弃。
        if likeInFlight {
            pendingLikeTarget = targetLiked
            return
        }
        submitLike(entryId: entryId, targetLiked: targetLiked)
    }

    /// 发一次点赞写请求（串行：调用前须确认无在途请求）。回包后若期间有
    /// 更新的点按意图，按最新意图再发一次；意图与已确认态相同（两次点按
    /// 互相抵消）时不发，只把界面刷回已确认态。
    func submitLike(entryId: String, targetLiked: Bool) {
        if BearyConnectivity.isOffline {
            // 无网：不发请求，意图落盘排队；先行态保留，联网后补发最后一次。
            BearyOfflineOutbox.enqueueLike(entryId: entryId, liked: targetLiked)
            BearyToast.show(in: view, message: NSLocalizedString("offline.toast.queued", comment: ""))
            return
        }
        let reqSeq = likeState.beginRequest()
        likeInFlight = true
        BearyPendingVisual.begin(for: likeButton)
        BearyAPI.shared.toggleLike(id: entryId, liked: targetLiked) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                // 代次守卫：已有更新点按时，过期回包直接丢弃。
                guard self.likeState.isCurrent(reqSeq) else {
                    BearyPendingVisual.end(for: self.likeButton)
                    return
                }
                self.likeState.markConfirmed(reqSeq)
                BearyIconMotion.animateIconScale(on: self.likeButton, to: 1)
                // 复核分支自己结算（清在途＋补发）：失败复核是异步的，
                // switch 后的公共尾巴只给成功／401 走。
                var deferSettle = false
                switch result {
                case .success(let resp):
                    let newLiked = resp.liked ?? targetLiked
                    self.entry.likedByMe = newLiked
                    if let count = resp.count {
                        self.entry.likeCount = count
                    }
                    self.likeState.confirm(reqSeq, value: BearyLikeState(liked: newLiked, count: self.entry.likeCount ?? 0))
                    self.refreshActionRow()
                    // 炸开已在点按时播过，成功回包不再重播；取消点赞不炸。
                case .failure(let err):
                    if case .network = err {
                        // 在途中断网：意图落盘排队，不回滚，先行态保留；
                        // 有更新的点按意图时落盘该意图（更新的优先），否则落盘在途目标。
                        // 联网后补发最后一次（补发时仍走本函数，先行态已在点按时给过）。
                        if let pending = self.pendingLikeTarget {
                            self.pendingLikeTarget = nil
                            BearyOfflineOutbox.enqueueLike(entryId: entryId, liked: pending)
                        } else {
                            BearyOfflineOutbox.enqueueLike(entryId: entryId, liked: targetLiked)
                        }
                        BearyToast.show(in: self.view, message: NSLocalizedString("offline.toast.queued", comment: ""))
                        // 结算即结束待定态（意图已落盘排队，本次请求不再补发）。
                        BearyPendingVisual.end(for: self.likeButton)
                        self.likeInFlight = false
                        return
                    } else {
                        if case .unauthorized = err {
                            // 401 走登录门：回滚＋登录入口，不复核。
                            self.entry.likedByMe = self.likeState.confirmed.liked
                            self.entry.likeCount = self.likeState.confirmed.count
                            self.refreshActionRow()
                            // 回滚到未填色：在飞的点赞微粒一并清掉。
                            BearyIconMotion.clearLikeBurst(on: self.likeButton)
                            BearyBurstParticles.clear(from: self.likeButton)
                            self.onRequireLogin?()
                        } else {
                            // 回滚前复核一次：服务端若已是目标态（回包丢了／别处
                            // 已写），静默保留成功态，不回滚、不提示；否则回滚＋
                            // 原失败反馈；结算等复核结果回来再做。
                            deferSettle = true
                            BearyRollbackRefetch.refetch(
                                fetch: { completion in BearyAPI.shared.fetchEntry(id: entryId, completion: completion) },
                                matches: { $0.likedByMe == targetLiked }
                            ) { [weak self] server in
                                guard let self = self, self.likeState.isCurrent(reqSeq) else { return }
                                if let server = server {
                                    self.entry.likedByMe = server.likedByMe ?? targetLiked
                                    if let count = server.likeCount { self.entry.likeCount = count }
                                    self.likeState.confirm(reqSeq, value: BearyLikeState(liked: self.entry.likedByMe ?? targetLiked, count: self.entry.likeCount ?? 0))
                                    self.refreshActionRow()
                                } else {
                                    // 失败回滚到最后服务端确认态（不是本次点按前的中间态）。
                                    self.entry.likedByMe = self.likeState.confirmed.liked
                                    self.entry.likeCount = self.likeState.confirmed.count
                                    self.refreshActionRow()
                                    // 回滚到未填色：在飞的点赞微粒一并清掉。
                                    BearyIconMotion.clearLikeBurst(on: self.likeButton)
                                    BearyBurstParticles.clear(from: self.likeButton)
                                    self.playDenyShake(on: self.likeButton)
                                    BearyToast.show(in: self.view, message: NSLocalizedString("common.operation_failed_retry", comment: ""))
                                }
                                // 复核回来再结算：待定态到这里才结束，放在补发之前。
                                BearyPendingVisual.end(for: self.likeButton)
                                self.likeInFlight = false
                                if let pending = self.pendingLikeTarget {
                                    self.pendingLikeTarget = nil
                                    if pending != self.likeState.confirmed.liked {
                                        // 按最新意图补发：先行反馈已在点按时给过，这里只同步
                                        // 字段与计数，不重播动效与音效。
                                        self.entry.likedByMe = pending
                                        self.entry.likeCount = max(0, self.likeState.confirmed.count + (pending ? 1 : -1))
                                        self.refreshActionRow()
                                        self.submitLike(entryId: entryId, targetLiked: pending)
                                    } else {
                                        self.entry.likedByMe = self.likeState.confirmed.liked
                                        self.entry.likeCount = self.likeState.confirmed.count
                                        self.refreshActionRow()
                                    }
                                }
                            }
                        }
                    }
                }
                if !deferSettle {
                    // 结算即结束待定态——放在补发之前，补发会重新 begin，
                    // 不被本次的 end 取消。
                    BearyPendingVisual.end(for: self.likeButton)
                    self.likeInFlight = false
                    if let pending = self.pendingLikeTarget {
                        self.pendingLikeTarget = nil
                        if pending != self.likeState.confirmed.liked {
                            // 按最新意图补发：先行反馈已在点按时给过，这里只同步
                            // 字段与计数，不重播动效与音效。
                            self.entry.likedByMe = pending
                            self.entry.likeCount = max(0, self.likeState.confirmed.count + (pending ? 1 : -1))
                            self.refreshActionRow()
                            self.submitLike(entryId: entryId, targetLiked: pending)
                        } else {
                            self.entry.likedByMe = self.likeState.confirmed.liked
                            self.entry.likeCount = self.likeState.confirmed.count
                            self.refreshActionRow()
                        }
                    }
                }
            }
        }
    }


    /// 批 B：回应入口只剩行末 + 钮（首页 feedAddButton 同款）；旧“写回应…”
    /// 实心钮与操作行回应钮已删，本函数即 + 钮动作。
    @objc func emoteAddTapped() {
        if !SessionManager.shared.isLoggedIn {
            onRequireLogin?()
            return
        }
        if !SessionManager.shared.isLoggedIn {
            onRequireLogin?()
            return
        }
        presentEmotePicker()
    }

    @objc func emoteChipTapped(_ sender: UIButton) {
        let index = sender.tag
        guard index >= 0, index < chipKeys.count else { return }
        chooseEmote(key: chipKeys[index])
    }

    /// 审计 P2-14：图片重试（广场同款 bearyFeedPerformRetry）。
    @objc func detailImageRetryTapped(_ sender: BearyFeedRetryButton) {
        bearyFeedPerformRetry(sender)
    }

    @objc func imageTapped(_ sender: UITapGestureRecognizer) {
        let index = sender.view?.tag ?? 0
        // 实况长按后的抬手点按：压住一次，不进灯箱（卡片同款 suppressTapUntil）。
        if index >= 0, index < imageSlotLiveViews.count,
           let until = imageSlotLiveViews[index].suppressTapUntil, until > Date() {
            return
        }
        openImageViewer(index: index, thumbnail: (sender.view as? UIImageView)?.image, originFrame: sender.view.map { $0.convert($0.bounds, to: nil) }, focusReturnElement: sender.view)
    }

    /// 内联九宫格点格：与图片条 imageTapped 同款开灯箱（只差原处来自格子）。
    func inlineGridCellTapped(index: Int, frame: CGRect?, thumbnail: UIImage?) {
        openImageViewer(index: index, thumbnail: thumbnail, originFrame: frame, focusReturnElement: nil)
    }

    /// 点图开灯箱（图片条／内联网格共用）：下标取 imageKeys 全量；无障碍：
    /// 关闭后焦点回被点的缩略图。关场回当前图原处——九宫格档取网格格子，
    /// 横列档取图片条槽位，槽位被图片条横向滚出视口时返回 nil、走淡出兜底。
    func openImageViewer(index: Int, thumbnail: UIImage?, originFrame: CGRect?, focusReturnElement: UIView?) {
        guard !imageKeys.isEmpty, index >= 0, index < imageKeys.count else { return }
        if presentedViewController != nil { return }
        // 默认示例日记：bundle: 图走本地图模式直显，不拼服务端 URL。
        if let localImage = BearySampleDiaries.bundledImage(forKey: imageKeys[index]) {
            presentImageViewer(startIndex: 0, localImages: [localImage], thumbnail: thumbnail, originFrame: originFrame) { viewer in
                viewer.focusReturnElement = focusReturnElement
                viewer.dismissOriginProvider = { [weak self] index in
                    guard let self = self else { return nil }
                    if !self.inlineGridView.isHidden {
                        return self.inlineGridView.origin(at: index)
                    }
                    guard index >= 0, index < self.imageSlots.count else { return nil }
                    let slot = self.imageSlots[index]
                    guard !slot.isHidden else { return nil }
                    let frame = slot.convert(slot.bounds, to: nil)
                    let visible = self.imagesScrollView.convert(self.imagesScrollView.bounds, to: nil)
                    guard frame.intersects(visible) else { return nil }
                    return (frame: frame, element: slot)
                }
            }
            return
        }
        presentImageViewer(imageKeys: imageKeys, liveVideos: entry.liveVideos, startIndex: index, thumbnail: thumbnail, originFrame: originFrame) { viewer in
            viewer.focusReturnElement = focusReturnElement
            viewer.dismissOriginProvider = { [weak self] index in
                guard let self = self else { return nil }
                // 九宫格档：原处在内联网格里（图片条已隐藏）。
                if !self.inlineGridView.isHidden {
                    return self.inlineGridView.origin(at: index)
                }
                guard index >= 0, index < self.imageSlots.count else { return nil }
                let slot = self.imageSlots[index]
                guard !slot.isHidden else { return nil }
                let frame = slot.convert(slot.bounds, to: nil)
                let visible = self.imagesScrollView.convert(self.imagesScrollView.bounds, to: nil)
                guard frame.intersects(visible) else { return nil }
                return (frame: frame, element: slot)
            }
        }
    }

    @objc func quoteTapped() {
        guard let quote = entry.quote, let quoteId = quote.id, !quoteId.isEmpty else { return }
        // gone/locked 卡不导航；其余一律经容器先校验可见性再放行（私密显占位）。
        if quote.gone == true || quote.locked == true { return }
        guard navigationThrottle.tryFire(interval: 0.8) else { return }
        onQuoteTapped?(quoteId)
    }

    /// 引用卡展开后重算滚动内容高（审计第十轮第 4 项）：卡片在 bodyStack 内，
    /// 行数放开后 intrinsic 高变大。A5：开启减少动态效果时直接落终态，
    /// 不播视觉动画；A6：不再用 layoutIfNeeded 插值布局——先无动画结算
    /// 最终布局，再对引用卡做 0.26s transform/opacity 视觉过渡。
    func notifyQuoteExpanded() {
        // A5：减动效直接落终态。
        if UIAccessibility.isReduceMotionEnabled {
            UIView.performWithoutAnimation {
                self.view.layoutIfNeeded()
            }
            return
        }
        // A6：先结算最终布局（无插值），再播视觉过渡。
        UIView.performWithoutAnimation {
            self.view.layoutIfNeeded()
        }
        quoteView.transform = CGAffineTransform(translationX: 0, y: 4)
        quoteView.alpha = 0.75
        UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseOut, .beginFromCurrentState], animations: {
            self.quoteView.transform = .identity
            self.quoteView.alpha = 1
        }, completion: { [weak self] _ in
            self?.quoteView.transform = .identity
            self?.quoteView.alpha = 1
        })
    }
}
