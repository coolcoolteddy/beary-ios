import UIKit

// O-2 拆分：UIScrollViewDelegate：图片条滚动转发＋顶栏中间小字淡入

extension BearyDetailViewController: UIScrollViewDelegate {
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if scrollView === imagesScrollView {
            imageCarousel.scrollViewDidScroll(scrollView)
            return
        }
        if scrollView === self.scrollView {
            updateTopCenterLabelAlpha()
        }
    }

    /// 顶栏中间小字「日记本名 · 日期」淡入（2026-12-15 Li 定）：
    /// 标题（无标题时正文首行区）底边滚过滚动区顶边后 24pt 内
    /// 线性淡入，滚回即淡出，跟手不另起动画；减动效直达终值
    /// （过线即显、回线即藏）。alpha 0 时移出无障碍树，不留
    /// 不可见焦点；有文案且 alpha>0 才进无障碍树。
    func updateTopCenterLabelAlpha() {
        guard isViewLoaded else { return }
        let anchor: UIView = !titleLabel.isHidden ? titleLabel : bodyLabel
        let anchorFrame = anchor.convert(anchor.bounds, to: contentColumnView)
        let scrolledPast = scrollView.contentOffset.y - anchorFrame.maxY
        let progress: CGFloat
        if UIAccessibility.isReduceMotionEnabled {
            progress = scrolledPast > 0 ? 1 : 0
        } else {
            progress = max(0, min(1, scrolledPast / 24))
        }
        topCenterLabel.alpha = progress
        topCenterLabel.isAccessibilityElement = progress > 0 && !(topCenterLabel.text ?? "").isEmpty
    }
}
