import UIKit

// O-2 拆分：自定义下拉刷新（自 BearySearchViewController.swift 纯搬移，零行为变化）

extension BearySearchViewController {

    /// 改 contentInset.top 或重载顶 offset，都会把阈值顶到手指下面，旧口径
    /// 一清锚点 fingerRaw 即归零、指示高塌掉，图标还没触发就缩回去。
    /// 锚点只在拖动结束清（scrollViewDidEndDragging 与下方 !isDragging 分支）。
    func updateCustomPullIndicator() {
        if isCustomPullRefreshing {
            return
        }
        if !scrollView.isDragging {
            pullEngageTranslation = nil
            pullView.frame = CGRect(x: 0, y: -116, width: scrollView.bounds.width, height: 116)
            pullIconView.setPullProgress(0)
            return
        }
        let contentRaw = max(0, -(scrollView.contentOffset.y + scrollView.contentInset.top))
        let panTranslation = scrollView.panGestureRecognizer.translation(in: scrollView).y
        if scrollView.contentOffset.y <= -scrollView.contentInset.top && pullEngageTranslation == nil {
            pullEngageTranslation = panTranslation
        }
        let fingerRaw = max(0, panTranslation - (pullEngageTranslation ?? panTranslation))
        let indicatorHeight = min(fingerRaw * 0.48, 116)
        pullView.frame = CGRect(x: 0, y: indicatorHeight - 116 - contentRaw, width: scrollView.bounds.width, height: 116)
        if indicatorHeight <= 0 {
            pullIconView.setPullProgress(0)
        } else {
            let progress = min(1, indicatorHeight / 67.2)
            pullIconView.setPullProgress(progress)
        }
    }

    func beginCustomPullRefresh() {
        // 初始态（最近搜索）是本地内容、无可刷新的服务端结果，不触发。
        if isCustomPullRefreshing || lastQuery.isEmpty {
            return
        }
        isCustomPullRefreshing = true
        pullIconView.startSpinning()
        // 回程一次到位：先掐断松手后的表减速/回弹（位置不动、仅停掉动量）。
        // 否则表自带物理动画会与下面 easing 动画双路驱动 contentOffset：
        // 先随惯性多下一截、再被拉回 84 位，即“先下降一点再回去”。
        scrollView.setContentOffset(scrollView.contentOffset, animated: false)
        let pullIn = {
            self.scrollView.contentInset.top = Self.pullInHeight
            self.scrollView.scrollIndicatorInsets.top = Self.pullInHeight
            self.scrollView.contentOffset = CGPoint(x: 0, y: -Self.pullInHeight)
            self.pullView.frame = CGRect(x: 0, y: -Self.pullInHeight, width: self.scrollView.bounds.width, height: Self.pullInHeight)
        }
        if UIAccessibility.isReduceMotionEnabled {
            pullIn()
        } else {
            UIView.animate(withDuration: BearyMotion.screen, delay: 0, options: [.curveEaseOut, .beginFromCurrentState], animations: pullIn)
        }
        runSearch(query: lastQuery)
    }

    func endCustomPullRefresh() {
        if !isCustomPullRefreshing || customPullEndInFlight {
            return
        }
        customPullEndInFlight = true
        // 收回动画全程仍持刷新旗：跟随侧不中途重写 pullView.frame。
        // 结束时只收指示器——若刷新在途用户已滑到深处（或仍按住拖动），
        // 不再把 contentOffset 拽回顶部，只复位内边距、藏指示头，留在原位置；
        // 仍停在下拉位的才按旧口径回到基线顶（指示区须收掉）。
        // 下拉位 = -84（见 beginCustomPullRefresh）；8pt 容差内算仍在下拉位。
        let baseTop = pullBaseTopInset
        let stillAtPullPosition = !self.scrollView.isDragging
            && self.scrollView.contentOffset.y <= -Self.pullInHeight + 8
        // 动量截断（进入侧同款）：只在仍停在下拉位时——此时收回动画要接管
        // offset；松手后的表减速若还在跑，会与收回 easing 双路驱动
        // contentOffset，图标先往下掉一下再上去；先掐断再播动画。
        // 用户已滑走时 offset 不参与收回动画，不碰他的滚动。
        if stillAtPullPosition {
            scrollView.setContentOffset(scrollView.contentOffset, animated: false)
        }
        let pullOut = {
            self.scrollView.contentInset.top = baseTop
            self.scrollView.scrollIndicatorInsets.top = baseTop
            if stillAtPullPosition {
                self.scrollView.contentOffset = CGPoint(x: 0, y: -baseTop)
            }
            self.pullView.frame = CGRect(x: 0, y: -116, width: self.scrollView.bounds.width, height: 116)
        }
        if UIAccessibility.isReduceMotionEnabled {
            pullOut()
            self.isCustomPullRefreshing = false
            self.customPullEndInFlight = false
            self.pullIconView.stopSpinning()
        } else {
            UIView.animate(withDuration: BearyMotion.screen, delay: 0, options: [.curveEaseOut, .beginFromCurrentState], animations: pullOut, completion: { _ in
                self.isCustomPullRefreshing = false
                self.customPullEndInFlight = false
                self.pullIconView.stopSpinning()
            })
        }
    }
}
