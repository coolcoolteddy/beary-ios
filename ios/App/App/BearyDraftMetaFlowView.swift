import UIKit

/// 草稿卡片 meta 区流式布局视图（v3 行内已不用，保留给流式标签场景）。
/// 高度走同步量高契约（2026-12-17 根治重叠）：sizeThatFits／
/// intrinsicContentSize 与排版共用同一计算，Auto Layout 在解约束阶段
/// 一次拿到正确高度；layoutSubviews 只摆子控件、不改约束，
/// 不再出现 stack 按旧高排下一行压住 meta 的中间态。
final class BearyDraftMetaFlowView: UIView {
    var itemSpacing: CGFloat = 8
    var lineSpacing: CGFloat = 6
    private var lastLayoutWidth: CGFloat = 0

    override func didAddSubview(_ subview: UIView) {
        super.didAddSubview(subview)
        invalidateIntrinsicContentSize()
    }

    override func willRemoveSubview(_ subview: UIView) {
        super.willRemoveSubview(subview)
        invalidateIntrinsicContentSize()
    }

    private func itemSizes(forWidth width: CGFloat) -> [CGSize] {
        return subviews.map { item in
            var size = item.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
            if width > 0 && size.width > width { size.width = width }
            return size
        }
    }

    private func requiredHeight(forWidth width: CGFloat) -> CGFloat {
        guard width > 0, !subviews.isEmpty else { return 0 }
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        for size in itemSizes(forWidth: width) {
            if x > 0 && x + itemSpacing + size.width > width {
                y += lineHeight + lineSpacing
                x = 0
                lineHeight = 0
            }
            if x > 0 { x += itemSpacing }
            x += size.width
            lineHeight = max(lineHeight, size.height)
        }
        return y + lineHeight
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        return CGSize(width: size.width, height: requiredHeight(forWidth: size.width))
    }

    override var intrinsicContentSize: CGSize {
        return CGSize(width: UIView.noIntrinsicMetric, height: requiredHeight(forWidth: bounds.width))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width
        guard width > 0 else { return }
        if abs(width - lastLayoutWidth) > 0.5 {
            lastLayoutWidth = width
            invalidateIntrinsicContentSize()
        }
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        for (item, size) in zip(subviews, itemSizes(forWidth: width)) {
            if x > 0 && x + itemSpacing + size.width > width {
                y += lineHeight + lineSpacing
                x = 0
                lineHeight = 0
            }
            if x > 0 { x += itemSpacing }
            item.frame = CGRect(x: x, y: y, width: size.width, height: size.height)
            x += size.width
            lineHeight = max(lineHeight, size.height)
        }
    }
}
