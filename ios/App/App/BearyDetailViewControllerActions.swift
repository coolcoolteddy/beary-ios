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
    /// 顺序/语义全保留）：本人篇 编辑／收藏／快照／删除。未登录无菜单（⋯ 已藏）。
    /// 2026-12-06 本地优先收窄：举报／拉黑与“修改权限”整段删掉（可见性已死）。
    /// 收藏不做可见钮（2026-12-10 Li 定）：只进 ⋯ 菜单，书签图标，收藏／取消收藏切换。
    /// 编辑不限时（2026-12-08 Li 定去掉发布后 1 小时限制）；菜单项本身不置灰。
    func presentDetailMoreMenu() {
        var actions: [BearyConfirmSheet.Action] = []
        if isAuthor {
            actions.append(BearyConfirmSheet.Action(title: "编辑", style: .default) { [weak self] in
                guard let self = self else { return }
                self.onEdit?(self.entry)
            })
            actions.append(BearyBookmarkStore.menuAction(for: entry, in: self))
            // 冲突清单第 4 条：快照入口（仅作者本人），进快照列表。
            // 暗格篇照常用快照（2026-12-10 Li 定）：看内容先过 Face ID，
            // 门在打开日记那一步（暗格列表／回收站恢复均走 BearyDiaryVaultGate）。
            actions.append(BearyConfirmSheet.Action(title: "快照", style: .default) { [weak self] in
                guard let self = self else { return }
                self.presentSnapshotList()
            })
            // 分享成图 v11（2026-12-10 Li 定）：先开开关页（头像昵称／日期／logo），再离屏渲染走系统分享。
            actions.append(BearyConfirmSheet.Action(title: NSLocalizedString("diary.save_image", comment: ""), style: .default) { [weak self] in
                guard let self = self else { return }
                self.presentShareImageOptions()
            })
            // 暗格（2026-12-09）：隐私页（放进暗格／只留在这台手机两个开关），
            // 变化经 onVaultChanged 交容器刷新时间线；放进暗格后容器关详情。
            actions.append(BearyConfirmSheet.Action(title: NSLocalizedString("vault.sheet.title", comment: ""), style: .default) { [weak self] in
                guard let self = self else { return }
                self.presentVaultSheet()
            })
            // 日记上锁（2026-12-11）：隐私页之后、删除之前；已上锁显“取消上锁”。
            // 行首图标照 2026-12-11 01:53 定版（上锁 icon_lock、取消上锁 icon_lock_open）。
            // Action 的 handler 在 iconName 之后不能走尾随闭包，须显式传 handler:。
            actions.append(BearyConfirmSheet.Action(title: NSLocalizedString(entry.isFaceLocked ? "diary.unlock" : "diary.lock", comment: ""), style: .default, handler: { [weak self] in
                guard let self = self else { return }
                self.toggleDiaryLock()
            }, iconName: entry.isFaceLocked ? "icon_lock_open" : "icon_lock"))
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
        // 暗格篇照常用快照（2026-12-10 Li 定）：Face ID 门在打开日记那一步，此处不再二次拦。
        guard entry.id?.isEmpty == false else { return }
        // 日记上锁（2026-12-11）：已上锁的篇看快照先过 Face ID（2026-12-10 暗格
        // 同款：已有快照不删，看之前过 Face ID）；取消／失败不打开。
        if entry.isFaceLocked {
            BearyDiaryLock.requestAccessIfLocked(entry: entry) { [weak self] granted in
                guard let self = self else { return }
                guard granted else { return }
                self.presentSnapshotListVerified()
            }
            return
        }
        presentSnapshotListVerified()
    }

    /// 快照列表本体（presentSnapshotList 验锁后的落点）。
    func presentSnapshotListVerified() {
        BearySnapshotListViewController.show(from: self, entry: entry) { [weak self] snapshot in
            guard let self = self else { return }
            self.onRestoreSnapshotToEditor?(self.entry, snapshot)
        }
    }

    /// 日记上锁切换（2026-12-11）：先验 Face ID（上锁与取消上锁都要验），通过后
    /// 写盘，成功后更新本页 entry、经 onLockChanged 交容器刷新时间线；写盘失败
    /// 只 toast、不改界面。取消／失败静默留在原地。已上锁的详情页本身照常显示
    /// 内容（开详情时已验过一次），不关页。
    func toggleDiaryLock() {
        guard entry.id?.isEmpty == false else { return }
        let targetLocked = !entry.isFaceLocked
        BearyDiaryLock.requestAccessToChange(entry: entry) { [weak self] granted in
            guard let self = self else { return }
            guard granted else { return }
            guard let updated = BearyDiaryLock.setLocked(entry: self.entry, locked: targetLocked) else {
                BearyToast.show(in: self.view, message: BearyRepeatedCopy.operationFailedRetry)
                return
            }
            self.entry = updated
            self.onLockChanged?(updated)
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

    /// 分享成图 v11：开开关页（头像昵称／日期／logo，默认全开）；渲染与系统分享在开关页内完成。
    func presentShareImageOptions() {
        BearyShareImageOptionsViewController.show(from: self, entry: entry)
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
