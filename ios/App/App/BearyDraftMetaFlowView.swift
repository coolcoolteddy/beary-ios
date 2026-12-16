import UIKit

/// 审计第 2 项：草稿卡片 meta 区流式布局视图。
/// 原 metaRow 是单行横排 stack（字数 required + 写给/心情 chip +
/// 正在写 + 保存状态 required + 末尾 spacer；“忽略丢失图片”钮已收到
/// 卡片操作区状态行右端，见展示审计 G5-12）：窄屏多标签时横排总宽超卡片宽，
/// 只能靠压 chip 或触发约束冲突。UIStackView 本身不换行，故此处用手动分行：
/// 按现有顺序从左到右排，排不下即另起一行；行高取本行最高项，行距 6。
/// 高度由内部 height 约束驱动（layoutSubviews 按当前宽度重算、变化时才更新，
/// 不循环触发布局）；子项用手动 frame，不参与 Auto Layout 竞争，故不再出现
/// 约束冲突。字号、chip 上限宽、文案、顺序一律不动，不靠缩小字号解决。
final class BearyDraftMetaFlowView: UIView {
    var itemSpacing: CGFloat = 8
    var lineSpacing: CGFloat = 6
    private var heightConstraint: NSLayoutConstraint?

    override init(frame: CGRect) {
        super.init(frame: frame)
        let constraint = heightAnchor.constraint(equalToConstant: 0)
        constraint.isActive = true
        heightConstraint = constraint
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width
        guard width > 0 else { return }
        var x: CGFloat = 0
        var y: CGFloat = 0
        var lineHeight: CGFloat = 0
        var totalHeight: CGFloat = 0
        for item in subviews {
            var size = item.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
            if size.width > width { size.width = width }
            if x > 0 && x + itemSpacing + size.width > width {
                y += lineHeight + lineSpacing
                x = 0
                lineHeight = 0
            }
            if x > 0 { x += itemSpacing }
            item.frame = CGRect(x: x, y: y, width: size.width, height: size.height)
            x += size.width
            lineHeight = max(lineHeight, size.height)
            totalHeight = y + lineHeight
        }
        if heightConstraint?.constant != totalHeight {
            heightConstraint?.constant = totalHeight
            // 高度是在 layoutSubviews 里算出来的：只改约束常数不会让外层
            // stack 在同一轮重排，状态行会停在旧位置压住 meta 行
            // （2026-12-16 Li 真机：字数/正在写与草稿已保存重叠）。
            // 让父视图再排一轮，高度才真正落到 stack 上（只在高度变化时
            // 走到这里，不会循环）。
            superview?.setNeedsLayout()
        }
    }
}
