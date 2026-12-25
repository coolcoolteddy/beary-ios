import UIKit

/// 记忆回访配图高度：按真实宽高比完整显示，最高 240。
/// 加载前用固定占位高，避免先落到错误高度。换约束时先拆旧的再装新的。
enum BearyMemoryPhotoLayout {
    static let placeholderHeight: CGFloat = 120
    static let maxHeight: CGFloat = 240

    static func displayHeight(imageSize: CGSize, displayWidth: CGFloat) -> CGFloat {
        guard imageSize.width > 0, imageSize.height > 0, displayWidth > 0 else {
            return placeholderHeight
        }
        let natural = displayWidth * imageSize.height / imageSize.width
        return min(natural, maxHeight)
    }

    static func replaceHeightConstraint(
        on view: UIView,
        existing: NSLayoutConstraint?,
        height: CGFloat
    ) -> NSLayoutConstraint {
        existing?.isActive = false
        let constraint = view.heightAnchor.constraint(equalToConstant: height)
        constraint.priority = UILayoutPriority(rawValue: 998)
        constraint.isActive = true
        return constraint
    }
}
