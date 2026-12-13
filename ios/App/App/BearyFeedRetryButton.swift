import UIKit

// O-2 拆分：图片失败重试钮（自 BearyDiaryCardCell.swift 纯搬移，零行为变化）


// MARK: - 图片失败重试（清单第 13 项首页部分：主卡图片 + 头像；合并后两页同款）

/// 纯图标重试钮（用户定形态就是图标，不要文字按钮）：28pt bg 色圆盘 + icon_refresh（#224 误用 icon_restore 已回退；icon_restore 是回收站恢复图标，不得用于重试）。
/// 只由失败回调显示；点按先藏、重载成功后保持隐藏、再失败则重新出现。
/// 加载中与成功态不碰——成功路径不回调，图标自然不会出现。
final class BearyFeedRetryButton: UIButton {
    weak var targetImageView: UIImageView?
    var retryURL: URL?
    /// 重试沿用首次加载口径：图片槽走模糊到清晰（见 bearyFeedLoadImage），
    /// 头像等不走。本标志由 bearyFeedLoadImage 在挂重试钮时写入。
    var retryBlurUp = false
    /// 重试沿用首次加载的成功回调（图片条按实测尺寸纠槽宽，见 bearyFeedLoadImage）：
    /// 失败重试成功后同样纠宽，否则重试回来的图仍停在 280 默认宽下被裁切。
    var retryOnSuccess: ((UIImage) -> Void)?
    // B 组：帧 28 时 point 外扩至 44（头像帧另改 44 后本扩不生效，图片重试仍靠它）。
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let dx: CGFloat = bounds.width < 44 ? (44 - bounds.width) / 2 : 0
        let dy: CGFloat = bounds.height < 44 ? (44 - bounds.height) / 2 : 0
        if dx == 0 && dy == 0 { return super.point(inside: point, with: event) }
        return bounds.insetBy(dx: -dx, dy: -dy).contains(point)
    }
}

func bearyFeedRetryButton(target: Any?, action: Selector) -> BearyFeedRetryButton {
    let btn = BearyFeedRetryButton(type: .system)
    btn.translatesAutoresizingMaskIntoConstraints = false
    btn.setImage(BearyFeedIconCache.image(named: "icon_refresh", pointSize: 24), for: .normal)
    btn.tintColor = BearyColors.gray
    btn.backgroundColor = BearyColors.bg
    btn.layer.cornerRadius = BearyCorners.single
    btn.clipsToBounds = true
    btn.isHidden = true
    btn.accessibilityLabel = NSLocalizedString("search.thumb_retry_hint", comment: "")
    btn.addTarget(target, action: action, for: .touchUpInside)
    btn.bearyAddPressFeedback()
    return btn
}
