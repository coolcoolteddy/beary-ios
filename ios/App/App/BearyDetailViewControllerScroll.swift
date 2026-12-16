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

    /// 顶栏中间小字日期时间淡入（2026-12-16 Li 定）：
    /// 正文标题底边滚过滚动区顶边后 24pt 内线性淡入，滚回
    /// 即淡出，跟手不另起动画；减动效直达终值（过线即显、回线
    /// 即藏）。alpha 0 时移出无障碍树，不留不可见焦点；有文案且
    /// alpha>0 才进无障碍树。
    /// 锚点根因（2026-12-16 Li 真机报往上滑顶栏不显示）：此前无
    /// 标题时锚 bodyLabel，anchorFrame.maxY 是整篇正文底边（长篇
    /// 数千 pt），contentOffset 永远追不上、alpha 恒 0。改锚正文
    /// 标题（无标题退常显日期行，再退正文顶）：标题挪出视线后
    /// 顶栏日期时间渐显接棒。
    func updateTopCenterLabelAlpha() {
        guard isViewLoaded else { return }
        let anchor: UIView = !titleLabel.isHidden ? titleLabel
            : (!detailDateLabel.isHidden ? detailDateLabel : bodyLabel)
        let anchorFrame = anchor.convert(anchor.bounds, to: contentColumnView)
        // 正文兜底锚只认首行区（顶边＋一行），不认整篇底边。
        let anchorBottom = anchor === bodyLabel
            ? anchorFrame.minY + BearyDynamicType.diaryBodyFont().lineHeight
            : anchorFrame.maxY
        let scrolledPast = scrollView.contentOffset.y - anchorBottom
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
