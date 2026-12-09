import UIKit

// O-2 拆分：虚线 + 钮（自 BearyDiaryCardCell.swift 纯搬移，零行为变化）


// MARK: - 虚线 + 钮：34px 圆圈、CAShapeLayer 虚线边框、灰色加号（网页 .emote-add 口径）

/// 首页原 BearyFeedDashedAddButton，合并时父类由 UIButton 换为
/// BearyHit44Button（视觉 34×34 不变，热区扩到 44）；虚线描边仍自带 trait 重刷。
final class BearyDiaryCardDashedAddButton: BearyHit44Button {

    private let dashedLayer = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        dashedLayer.fillColor = UIColor.clear.cgColor
        dashedLayer.lineWidth = 1
        dashedLayer.lineDashPattern = [4, 3]
        updateStrokeColor()
        layer.addSublayer(dashedLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func updateStrokeColor() {
        dashedLayer.strokeColor = BearyColors.line.cgColor
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        dashedLayer.frame = bounds
        // 描边以 path 为中心：path 贴 bounds 边时，外侧一半落在 layer 背板外被裁掉，
        // 上下粗细不一（草稿箱 #2019 同款毛病）。path 内缩半个线宽（线宽 1 → 0.5），
        // 整条描边落进 layer 内，四边同粗；外沿仍贴 bounds、圆角同步减半个线宽，
        // 34px 圆圈外形不动。
        let halfLine = dashedLayer.lineWidth / 2
        dashedLayer.path = UIBezierPath(
            roundedRect: bounds.insetBy(dx: halfLine, dy: halfLine),
            cornerRadius: bounds.height / 2 - halfLine
        ).cgPath
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateStrokeColor()
    }

    /// 回应行末 + 钮共享构造（详情页、卡片 feed、卡片 profile 三处同款）：
    /// 34 虚线圆、icon_plus 24、灰色、无障碍名「贴一只小熊」、34×34、
    /// 按压反馈（同收藏钮，通用按压缩 .84 + .light）。target 由调用方挂
    ///（各处 emoteAddTapped 分属不同类）。
    static func makeEmoteAddButton() -> BearyDiaryCardDashedAddButton {
        let made = BearyDiaryCardDashedAddButton(frame: .zero)
        made.translatesAutoresizingMaskIntoConstraints = false
        made.setImage(BearyFeedIconCache.image(named: "icon_plus", pointSize: 24), for: .normal)
        made.tintColor = BearyColors.gray
        made.accessibilityLabel = NSLocalizedString("emote_picker.sticker_title", comment: "")
        made.widthAnchor.constraint(equalToConstant: 34).isActive = true
        made.heightAnchor.constraint(equalToConstant: 34).isActive = true
        made.bearyAddPressFeedback()
        return made
    }
}
