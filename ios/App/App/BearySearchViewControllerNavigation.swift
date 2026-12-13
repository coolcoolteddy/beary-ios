import UIKit

// O-2 拆分：吸顶盒＋返回＋边缘滑动＋离场停转（自 BearySearchViewController.swift 纯搬移，零行为变化）

extension BearySearchViewController {

    /// sticky 框体吸顶（6-2）：顶约束固定 48（栈顶 4 + 返回行 44，见 1-4），
    /// 吸顶位移只走 transform，滚动回调不再改约束：占位在视野内时框体跟随占位，
    /// 占位滚出后框体贴安全区顶 6px（网页 top:6px）。占位高度 50 不变。
    /// 框体无 transform 时顶在安全区顶 +48 处，故 transform.y = 目标顶距 - 48：
    /// 占位可见时 >= 0（跟随占位），滚出后 -42（贴顶 6）。
    func updateStickyBoxPosition() {
        let safeTop = view.safeAreaLayoutGuide.layoutFrame.minY
        let placeholderTop = boxPlaceholderView.convert(CGPoint.zero, to: view).y
        let target = max(6, placeholderTop - safeTop)
        searchBoxView.transform = CGAffineTransform(translationX: 0, y: target - 48)
    }

    @objc func backTapped() {
        onBack?()
    }

    func setupEdgeSwipeBack() {
        let pan = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(handleEdgeSwipeBack(_:)))
        pan.edges = .left
        view.addGestureRecognizer(pan)
    }

    @objc func handleEdgeSwipeBack(_ pan: UIScreenEdgePanGestureRecognizer) {
        let width = view.bounds.width
        guard width > 0 else { return }
        switch pan.state {
        case .began:
            edgeSwipeActive = true
            // 开拖即收键盘：取消时不重弹（原生同款），点搜索框再弹。
            view.endEditing(true)
            onEdgeSwipeUnderlyingVisibility?(true)
        case .changed:
            guard edgeSwipeActive else { return }
            // 位移量在不动的 superview 坐标系里：量在被拖动的 view 自身
            // 坐标系只有手指位移一半（与 BearyEdgeDismiss 同款教训），
            // 阈值实际要拖双倍宽度才够。
            let tx = max(0, pan.translation(in: view.superview ?? view).x)
            view.transform = CGAffineTransform(translationX: tx, y: 0)
        case .ended:
            guard edgeSwipeActive else { return }
            edgeSwipeActive = false
            let referenceView = view.superview ?? view
            let tx = max(0, pan.translation(in: referenceView).x)
            let velocityX = pan.velocity(in: referenceView).x
            // 与全屏 modal 同口径（2026-12-13 Li 定根据甩速判断）：慢拖过
            // 约三成、或轻甩够快且已拖出一小段即返回；向左甩回取消。
            let committed = velocityX < -500
                ? false
                : (tx > width * 0.3 || (velocityX > 500 && tx > width * 0.05))
            if committed {
                // 完成：先把视图滑出屏外（与容器 0.26s 交叉淡入同速），同步
                // 走 onBack 原路切首页；切页回调里视图会被隐藏，动画结束
                // 后把 transform 复位，下次进搜索页仍在原位。
                UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseOut], animations: {
                    self.view.transform = CGAffineTransform(translationX: width, y: 0)
                }) { _ in
                    self.view.transform = .identity
                }
                onBack?()
            } else {
                // 没滑够：先快后慢滑回取消，底层首页藏回。
                onEdgeSwipeUnderlyingVisibility?(false)
                UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseOut, .allowUserInteraction], animations: {
                    self.view.transform = .identity
                })
            }
        case .cancelled, .failed:
            guard edgeSwipeActive else { return }
            edgeSwipeActive = false
            onEdgeSwipeUnderlyingVisibility?(false)
            UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseOut, .allowUserInteraction], animations: {
                self.view.transform = .identity
            })
        default:
            break
        }
    }

    /// 审计 26-21：离页收尾——停框内圈与状态区转圈。旧回包凭 searchSeq 守卫丢弃，
    /// 永远走不到 setBoxBusy(false)，不收尾则转圈卡死；离页前正加载则记旗标，
    /// 返回时由 viewDidAppear 重发查询。骨架态离页同样记中断、摘骨架行：
    /// 回包已被序号守卫作废，不摘则骨架一直亮着、回来后也不重搜。
    func stopSearchSpinnersForLeave() {
        searchInterruptedOnLeave = !boxRingView.isHidden || !stateRingView.isHidden || !searchSkeletonRows.isEmpty
        setBoxBusy(false)
        stateRingView.isHidden = true
        BearyIconMotion.stopSpin(on: stateRingView, key: "bearyStateSpin")
        removeSearchSkeletonRows()
    }
}
