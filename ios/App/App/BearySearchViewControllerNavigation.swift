import UIKit

// O-2 拆分：返回＋边缘滑动＋离场停转（自 BearySearchViewController.swift 纯搬移；2026-12-14 并一行后顶栏固定、无吸顶位移）

extension BearySearchViewController {

    @objc func backTapped() {
        onBack?()
    }

    func setupEdgeSwipeBack() {
        let pan = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(handleEdgeSwipeBack(_:)))
        pan.edges = view.effectiveUserInterfaceLayoutDirection == .rightToLeft ? .right : .left
        view.addGestureRecognizer(pan)
    }

    @objc func handleEdgeSwipeBack(_ pan: UIScreenEdgePanGestureRecognizer) {
        let direction: CGFloat = view.effectiveUserInterfaceLayoutDirection == .rightToLeft ? -1 : 1
        let width = view.bounds.width
        guard width > 0 else { return }
        switch pan.state {
        case .began:
            edgeSwipeGeneration += 1
            edgeSwipeActive = true
            // 开拖即收键盘：取消时不重弹（原生同款），点搜索框再弹。
            view.endEditing(true)
            onEdgeSwipeUnderlyingVisibility?(true)
        case .changed:
            guard edgeSwipeActive else { return }
            // 位移量在不动的 superview 坐标系里：量在被拖动的 view 自身
            // 坐标系只有手指位移一半（与 BearyEdgeDismiss 同款教训），
            // 阈值实际要拖双倍宽度才够。
            let tx = max(0, direction * pan.translation(in: view.superview ?? view).x)
            view.transform = CGAffineTransform(translationX: direction * tx, y: 0)
        case .ended:
            guard edgeSwipeActive else { return }
            edgeSwipeActive = false
            let referenceView = view.superview ?? view
            let tx = max(0, direction * pan.translation(in: referenceView).x)
            let velocityX = direction * pan.velocity(in: referenceView).x
            // 与全屏 modal 同口径（2026-12-13 Li 定根据甩速判断）：慢拖过
            // 约三成、或轻甩够快且已拖出一小段即返回；向左甩回取消。
            let committed = velocityX < -500
                ? false
                : (tx > width * 0.3 || (velocityX > 500 && tx > width * 0.05))
            if committed {
                // 完成：先把视图滑出屏外（与容器 0.26s 交叉淡入同速），同步
                // 走 onBack 原路切首页；切页回调里视图会被隐藏，动画结束
                // 后把 transform 复位，下次进搜索页仍在原位。
                let generation = edgeSwipeGeneration
                if BearyMotion.animated(true) {
                    UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseOut], animations: {
                        self.view.transform = CGAffineTransform(translationX: direction * width, y: 0)
                    }) { [weak self] _ in
                        guard let self, self.edgeSwipeGeneration == generation else { return }
                        self.view.transform = .identity
                    }
                } else {
                    UIView.performWithoutAnimation { self.view.transform = .identity }
                }
                onBack?()
            } else {
                // 没滑够：先快后慢滑回取消，底层首页藏回。
                onEdgeSwipeUnderlyingVisibility?(false)
                resetCancelledEdgeSwipe()
            }
        case .cancelled, .failed:
            guard edgeSwipeActive else { return }
            edgeSwipeActive = false
            onEdgeSwipeUnderlyingVisibility?(false)
            resetCancelledEdgeSwipe()
        default:
            break
        }
    }

    private func resetCancelledEdgeSwipe() {
        if BearyMotion.animated(true) {
            UIView.animate(withDuration: BearyMotion.normal, delay: 0,
                           options: [.curveEaseOut, .allowUserInteraction], animations: {
                self.view.transform = .identity
            })
        } else {
            UIView.performWithoutAnimation { self.view.transform = .identity }
        }
    }

    /// A hidden page has no animation work; interrupted intent survives
    /// even when local search intentionally shows no loading indicator.
    func stopSearchSpinnersForLeave() {
        searchPresentationIntent.leave()
        resetBoxSearchIcon()
        stateRingView.isHidden = true
        BearyIconMotion.stopSpin(on: stateRingView, key: "bearyStateSpin")
        removeSearchSkeletonRows()
    }

    /// The current visible ticket lost its owner. Drop its presentation, not
    /// its query into a different identity. Old callbacks never call this for
    /// a superseded ticket, and an already-hidden page is not mutated.
    func discardOwnedSearchPresentation(sequence: Int) {
        guard stateEmptyDecorPageActive, viewIfLoaded?.window != nil, !view.isHidden,
              searchSeq == sequence, searchPresentationIntent.pending == nil else { return }
        searchDebouncer.cancel()
        // The owned ticket is already consumed. A different scene may
        // have advanced the shared index; never cancel that newer work.
        searchSeq += 1
        resetDiscardedSearchDisplay()
    }

    /// Reset the accepted display/anchor independently of navigation and
    /// search cancellation. showInitialState clears result rows once.
    func resetDiscardedSearchDisplay() {
        resetSearchPagination()
        resetBoxSearchIcon()
        retainedSearchDisplayOwner = nil
        retainedMineSearchSource = nil
        needsMineSourceRefresh = false
        mineSourceRefreshLease = nil
        awaitingMineIndexSequence = nil
        awaitingMineIndexGeneration = nil
        mineIndexCatchUpCompletion = nil
        searchBookmarkDataOwner = nil
        lastRenderedData = nil
        lastRenderedQuery = nil
        lastResultQuery = nil
        lastResultRowKeys = []
        lastQuery = ""
        partialArchiveNotice = false
        savedResultsOffsetY = nil
        showInitialState()
    }

    /// Debounce/IME may have discarded the accepted pagination ticket
    /// while leaving the old rows visible. Those rows have their own owner.
    /// Do not cancel or relabel a pending request of the new identity.
    func clearRetainedSearchDisplayIfOwnerChanged() {
        guard let source = retainedSearchDisplayOwner,
              source != currentSearchPresentationOwner() else { return }
        retainedSearchDisplayOwner = nil
        retainedMineSearchSource = nil
        needsMineSourceRefresh = false
        mineSourceRefreshLease = nil
        awaitingMineIndexSequence = nil
        awaitingMineIndexGeneration = nil
        mineIndexCatchUpCompletion = nil
        searchBookmarkDataOwner = nil
        resetSearchPagination()
        clearResultRows()
        lastRenderedData = nil
        lastRenderedQuery = nil
        lastResultQuery = nil
        lastResultRowKeys = []
        partialArchiveNotice = false
        savedResultsOffsetY = nil
        showInitialState()
    }

    /// Both container return and UIKit appearance consume the same ticket once.
    @discardableResult
    func resumeInterruptedSearchIfNeeded() -> Bool {
        clearRetainedSearchDisplayIfOwnerChanged()
        _ = discardInvalidMineSearchSource()
        if refreshInvalidMineSearchIfNeeded(allowNewOwner: true) { return true }
        let owner = currentSearchPresentationOwner()
        let currentQuery = (searchField.text ?? "").trimmed
        switch searchPresentationIntent.resume(owner: owner, currentQuery: currentQuery,
                                               composing: searchField.markedTextRange != nil) {
        case .query(let query):
            runSearch(query: query)
            return true
        case .discarded:
            discardOwnedSearchPresentation(sequence: searchSeq)
            return false
        case .none:
            return false
        }
    }
}
