import UIKit

// O-2 拆分：交互（自 BearyDiaryCardCell.swift 纯搬移，零行为变化）

extension BearyDiaryCardCell {

    // MARK: - 交互

    /// F1：点图进查看器（带下标）；正文点按走行导航进详情（展开只走「展开全文」钮）。
    /// 重试图标可见时点按只走重试，不进查看器（钮是槽位子视图，父层手势可能同收该点按）。
    @objc func imageTapped(_ sender: UITapGestureRecognizer) {
        // 实况长按后的抬手点按：压住一次，不进灯箱（覆盖层在长按 began 时
        // 已置 3 秒窗，ended 后又延 0.35 秒；窗外点按照常进灯箱）。
        let tappedIndex = sender.view?.tag ?? -1
        if tappedIndex >= 0, tappedIndex < imageSlotLiveViews.count,
           let until = imageSlotLiveViews[tappedIndex].suppressTapUntil, until > Date() {
            return
        }
        if cardMode == .feed {
            if let iv = sender.view as? UIImageView,
               iv.subviews.contains(where: { ($0 as? BearyFeedRetryButton)?.isHidden == false }) {
                return
            }
            let index = sender.view?.tag ?? 0
            if index < 0 || index >= currentImageKeys.count { return }
            onImageTapped?(index, sender.view.map { $0.convert($0.bounds, to: nil) }, (sender.view as? UIImageView)?.image)
            return
        }
        // N7 主页图片条点按：下标取自槽位 tag，keys 为 configure 存下的本条图 key；
        // 手势截获此次点按，行点按进详情（didSelectRowAt）不再触发（时间线／首页同款守卫）；
        // 卡片其他区域无手势，仍走 didSelectRowAt 进详情。
        let index = sender.view?.tag ?? 0
        guard index >= 0, index < currentImageKeys.count else { return }
        onTapImages?(currentImageKeys, index, sender.view.map { $0.convert($0.bounds, to: nil) }, (sender.view as? UIImageView)?.image)
    }

    /// 按压反馈（Li 2026-11-21 点选：按下 0.95 / 0.1s、松手弹簧回 1 / 0.18s，
    /// 走按钮层，与共用按压路径同款核心；震动仍由各点按流程自理，不在此补）。
    @objc func iconTouchDown(_ sender: UIButton) {
        BearyIconMotion.pressDownVisual(on: sender)
    }

    @objc func iconTouchUp(_ sender: UIButton) {
        BearyIconMotion.pressUp(on: sender)
    }

    /// 跟手批：按下即给视觉预态（预取消赞），手指的按压不等抬起；
    /// 首页模式守卫与 likeTapped 完全一致（公开、已登录、非忙碌、有 id），不满足不预览；
    /// 个人主页模式守卫为登录态（原口径）；API 仍只在抬起确认时发。
    @objc func likePressDown() {
        if cardMode == .profile {
            guard SessionManager.shared.isLoggedIn else { return }
            if cellLikedByMe {
                applyCellPreUnlike()
            }
            // 审计动效组：按下只做视觉预态（按压缩放由 iconTouchDown 给），
            // 震动＋音效移到抬起确认后播（个人页由控制器补，首页由 feedLikeTapped 播），
            // 取消时只复位视觉预态（见 likePressCancelled）；此处先 prepare。
            BearyHaptics.prepareLike()
            likePressPreviewActive = true
            return
        }
        // 及时性口径：按下预览不拿在途请求门控——在途时按下仍按当前
        // （最新点按态）模型给预览，抬起取消时复原到同一模型。
        // 2026-10-31 私密自互动口径：按下预览守卫与抬起确认同款（有效公开 或 作者本人）。
        guard currentEntry.map({ $0.isPublic == true || isEntryAuthor($0) }) ?? false else { return }
        guard SessionManager.shared.isLoggedIn else { return }
        guard let entryIdValue = cellEntryId, !entryIdValue.isEmpty else { return }
        if currentEntry?.likedByMe == true {
            applyPreUnlike()
        }
        // 审计动效组：按下只做视觉预态（同上），震动＋音效移到抬起确认后播；
        // 此处先 prepare，确认时 likeTap 低延迟。
        BearyHaptics.prepareLike()
        likePressPreviewActive = true
    }

    /// 跟手批：抬起在外或滚动取消时复原按下预览（API 未发，状态一字未动）。
    @objc func likePressCancelled() {
        guard likePressPreviewActive else { return }
        likePressPreviewActive = false
        if cardMode == .profile {
            if cellLikedByMe {
                likeButton.setImage(BearyFeedIconCache.image(named: "icon_heart_fill", pointSize: 24), for: .normal)
                likeButton.tintColor = BearyColors.likeRed
                likeButton.setTitleColor(BearyColors.destructiveText, for: .normal)
            }
            likeButton.imageView?.transform = .identity
            return
        }
        updateLikeButton()
    }

    @objc func likeButtonTapped() {
        if cardMode == .profile {
            // 按下没给过预览（极少数触摸直达抬起）才在这里补一次，避免与按下预览重复；
            // 预览本身不随抬起消失，留给控制器 API 回包后的同步复原。
            if likePressPreviewActive == false {
                likePressDown()
            }
            likePressPreviewActive = false
            onLike?()
            return
        }
        self.feedLikeTapped()
    }

    /// F8（首页模式）：点赞——Li 2026-10-27 定全量先行：抬起确认时立即填红色、
    /// 计数 +1，不等服务端；回包后以服务端值为准对齐，成功补爆点（填充已先行，
    /// 不再重播填充淡入）；失败按原模型回滚 + 拒绝动效 + 通用提示。
    /// 取消点赞双向即时（2026-10-29 定版，覆盖 pre-unlike 只改视图旧口径）：
    /// 抬起确认时立即褪色、计数 -1，失败同样回滚。
    /// 离线已排队提示：卡片是 cell，toast 挂自己身上会被裁剪；
    /// 沿响应链找宿主 VC，挂它 view 上（与详情页 toast 同款落点）。
    func showOfflineQueuedToast() {
        var responder: UIResponder? = self
        while let current = responder {
            if let vc = current as? UIViewController {
                BearyToast.show(in: vc.view, message: NSLocalizedString("offline.toast.queued", comment: ""))
                return
            }
            responder = current.next
        }
    }

    func feedLikeTapped() {
        // 按下已给过先行反馈时抬起不再重播（否则震动来两次）；
        // 守卫失败时把按下预览复原（按下与抬起之间状态几乎不可能变，纯防御）。
        let hadPressPreview = likePressPreviewActive
        likePressPreviewActive = false
        func restorePressPreview() {
            updateLikeButton()
        }
        guard let entryIdValue = cellEntryId, !entryIdValue.isEmpty else {
            if hadPressPreview { restorePressPreview() }
            return
        }
        if !(currentEntry.map({ $0.isPublic == true || isEntryAuthor($0) }) ?? false) {
            if hadPressPreview { restorePressPreview() }
            return
        }
        if SessionManager.shared.isLoggedIn == false {
            if hadPressPreview { restorePressPreview() }
            onRequireLogin?()
            return
        }
        // 2026-10-29 及时性口径：快连点不再丢点按——每次点按都立即按本次
        // 点按后的态渲染（填色＋计数点按瞬间就变，不等服务端）；在途请求只
        // 带代次，过期回包直接丢弃，不得覆盖更新的点按态。
        let currentlyLiked = currentEntry?.likedByMe ?? false
        let originalCount = currentEntry?.likeCount ?? 0
        // 审计动效组：按下已改为纯视觉预态，故确认时恒播震动（不再以
        // hadPressPreview 跳过）；hadPressPreview 只用于上方守卫失败时复位视觉。
        // 点赞音随点按立即播（不等回包，网络往返是此前延迟的根因）；
        // 回包成功不再重播，失败只回滚、不补播。
        if currentlyLiked == false {
            BearyHaptics.likeTap()
        } else {
            applyPreUnlike()
            // 取消点赞与点赞对称：确认时同样补一次 likeTap（按下仅 prepare，不双震）。
            BearyHaptics.likeTap()
        }
        let targetLiked = currentlyLiked == false
        if targetLiked {
            // 点赞全量先行（Li 2026-10-27 定）：抬起确认时立即填亮红、计数 +1；
            // 液体炸开与填色同起——点按确认时即播，不再等服务端回包。
            currentEntry?.likedByMe = true
            currentEntry?.likeCount = originalCount + 1
            updateLikeButton()
            playLikeBurst()
        } else {
            // 取消点赞双向即时（2026-10-29 定版）：抬起确认时立即褪色、计数 -1；
            // 按下预览（applyPreUnlike 的空心 + .8）与新模型渲染一致，不闪；
            // 若上一轮炸开微粒还在飞，一并清掉，屏幕只反映最新点按态。
            currentEntry?.likedByMe = false
            currentEntry?.likeCount = max(0, originalCount - 1)
            updateLikeButton()
            clearLikeBurst()
        }
        BearySoundPlayer.play(targetLiked ? .likePop : .unlikeSoft)
        if BearyConnectivity.isOffline && !likeInFlight {
            // 无网且无在途请求：不发请求，意图落盘排队；先行态保留，联网后补发最后一次。
            // 有在途请求时不落盘，只在内存记最新意图，等在途回包时再落盘。
            BearyOfflineOutbox.enqueueLike(entryId: entryIdValue, liked: targetLiked)
            showOfflineQueuedToast()
            return
        }
        // 串行提交（详情页 submitLike 同款）：在途时只记最新意图，不并行发请求。
        if likeInFlight {
            pendingLikeTarget = (entryId: entryIdValue, target: targetLiked)
            return
        }
        submitLike(entryId: entryIdValue, targetLiked: targetLiked)
    }

    /// 发一次点赞写请求（串行：调用前须确认无在途请求）。回包后若期间有
    /// 更新的点按意图，按最新意图再发一次；意图与已确认态相同（两次点按
    /// 互相抵消）时不发，只把界面刷回已确认态。
    func submitLike(entryId: String, targetLiked: Bool) {
        likeInFlight = true
        let reqSeq = likeState.beginRequest()
        // 超 800ms 未确认才给轻量待定态（图标变淡）；800ms 内回包则延迟
        // 根本没触发过，点按瞬间仍是最终态。
        BearyPendingVisual.begin(for: likeButton)
        BearyAPI.shared.toggleLike(id: entryId, liked: targetLiked) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                // 代次守卫：复用换条或已有更新点按时，过期回包直接丢弃；
                // 复用换条时同时清在途标记——新条的点按不再被旧条的在途态拦住。
                guard strongSelf.cellEntryId == entryId, strongSelf.likeState.isCurrent(reqSeq) else {
                    BearyPendingVisual.end(for: strongSelf.likeButton)
                    strongSelf.likeInFlight = false
                    strongSelf.drainPendingLike()
                    return
                }
                strongSelf.likeState.markConfirmed(reqSeq)
                BearyIconMotion.animateIconScale(on: strongSelf.likeButton, to: 1)
                strongSelf.updateActionInteractivity()
                switch result {
                case .success(let resp):
                    let newLiked = resp.liked ?? targetLiked
                    strongSelf.currentEntry?.likedByMe = newLiked
                    if let countValue = resp.count {
                        strongSelf.currentEntry?.likeCount = countValue
                    }
                    strongSelf.likeState.confirm(reqSeq, value: BearyLikeState(liked: newLiked, count: strongSelf.currentEntry?.likeCount ?? 0))
                    strongSelf.updateLikeButton()
                    // 炸开已在点按时播过，成功回包不再重播（否则已填好的爱心
                    // 会再炸一次）；取消点赞不炸。
                    strongSelf.onInteractionChanged?(entryId, strongSelf.currentEntry?.likeCount, newLiked)
                case .failure(let err):
                    if case .network = err {
                        // 在途中断网：意图落盘排队，不回滚，先行态保留；
                        // 有更新的点按意图时落盘该意图（更新的优先），否则落盘在途目标。
                        // 联网后补发最后一次。
                        if let pending = strongSelf.pendingLikeTarget, pending.entryId == entryId {
                            strongSelf.pendingLikeTarget = nil
                            BearyOfflineOutbox.enqueueLike(entryId: pending.entryId, liked: pending.target)
                        } else {
                            BearyOfflineOutbox.enqueueLike(entryId: entryId, liked: targetLiked)
                        }
                        strongSelf.showOfflineQueuedToast()
                        // 结算即结束待定态（意图已落盘排队，本次请求不再补发）。
                        BearyPendingVisual.end(for: strongSelf.likeButton)
                        strongSelf.likeInFlight = false
                        return
                    } else {
                        if case .unauthorized = err {
                            // 401 走登录门：回滚＋登录入口，不复核。
                            strongSelf.currentEntry?.likedByMe = strongSelf.likeState.confirmed.liked
                            strongSelf.currentEntry?.likeCount = strongSelf.likeState.confirmed.count
                            strongSelf.updateLikeButton()
                            // 回滚到未填色：在飞的点赞微粒一并清掉，屏幕只反映最新点按态。
                            strongSelf.clearLikeBurst()
                            strongSelf.onRequireLogin?()
                        } else {
                            // 回滚前复核一次：服务端若已是目标态（回包丢了／别处
                            // 已写），静默保留成功态，不回滚、不提示；否则回滚＋
                            // 原失败反馈。
                            BearyRollbackRefetch.refetch(
                                fetch: { completion in BearyAPI.shared.fetchEntry(id: entryId, completion: completion) },
                                matches: { $0.likedByMe == targetLiked }
                            ) { [weak strongSelf] server in
                                guard let strongSelf = strongSelf,
                                      strongSelf.cellEntryId == entryId,
                                      strongSelf.likeState.isCurrent(reqSeq) else { return }
                                if let server = server {
                                    strongSelf.currentEntry?.likedByMe = server.likedByMe ?? targetLiked
                                    if let count = server.likeCount { strongSelf.currentEntry?.likeCount = count }
                                    strongSelf.likeState.confirm(reqSeq, value: BearyLikeState(liked: strongSelf.currentEntry?.likedByMe ?? targetLiked, count: strongSelf.currentEntry?.likeCount ?? 0))
                                    strongSelf.updateLikeButton()
                                    strongSelf.onInteractionChanged?(entryId, strongSelf.currentEntry?.likeCount, strongSelf.currentEntry?.likedByMe)
                                } else {
                                    // 失败回滚到最后服务端确认态（不是本次点按前的中间态），
                                    // 再走既有失败路径（拒绝动效 + 通用提示），不另起一套。
                                    strongSelf.currentEntry?.likedByMe = strongSelf.likeState.confirmed.liked
                                    strongSelf.currentEntry?.likeCount = strongSelf.likeState.confirmed.count
                                    strongSelf.updateLikeButton()
                                    // 回滚到未填色：在飞的点赞微粒一并清掉，屏幕只反映最新点按态。
                                    strongSelf.clearLikeBurst()
                                    strongSelf.playDenyShake(on: strongSelf.likeButton)
                                    strongSelf.onActionFailed?()
                                }
                            }
                        }
                    }
                }
                // 结算即结束待定态——放在补发之前，补发会重新 begin，
                // 不被本次的 end 取消。
                BearyPendingVisual.end(for: strongSelf.likeButton)
                strongSelf.likeInFlight = false
                strongSelf.drainPendingLike()
            }
        }
    }

    /// 补发在途期间记下的最新点按意图（只属于当前条的才补发；两次点按
    /// 互相抵消时不发，只把界面刷回已确认态；先行反馈已在点按时给过，
    /// 这里只发请求，不重播动效与音效）。
    func drainPendingLike() {
        guard let pending = pendingLikeTarget, pending.entryId == cellEntryId else {
            pendingLikeTarget = nil
            return
        }
        pendingLikeTarget = nil
        guard let entryId = cellEntryId, !entryId.isEmpty else { return }
        if pending.target != likeState.confirmed.liked {
            submitLike(entryId: entryId, targetLiked: pending.target)
        } else {
            currentEntry?.likedByMe = likeState.confirmed.liked
            currentEntry?.likeCount = likeState.confirmed.count
            updateLikeButton()
        }
    }
}
