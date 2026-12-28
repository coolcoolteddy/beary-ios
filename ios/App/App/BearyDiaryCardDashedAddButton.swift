import UIKit

// O-2 拆分：虚线 + 钮（自 BearyDiaryCardCell.swift 纯搬移，零行为变化）


// MARK: - 虚线 + 钮：34px 圆圈、CAShapeLayer 虚线边框、灰色加号（2026-12-21 Li 定恢复虚线圆、规整带一点手绘感；熊脸 chip 仍无外框）

/// 首页原 BearyFeedDashedAddButton，合并时父类由 UIButton 换为
/// BearyHit44Button（视觉 34×34 不变，热区扩到 44）；虚线描边仍自带 trait 重刷。
final class BearyDiaryCardDashedAddButton: BearyHit44Button {

    private let dashedLayer = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        dashedLayer.fillColor = UIColor.clear.cgColor
        dashedLayer.lineWidth = 1.1
        // 虚线等长、圆头收尾，只留一点手绘感；整体是规整圆。
        dashedLayer.lineDashPattern = [4, 3]
        dashedLayer.lineCap = .round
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
        dashedLayer.path = Self.regularHandDrawnCirclePath(in: bounds, lineWidth: dashedLayer.lineWidth)
    }

    /// 规整带一点手绘感：半径随角度轻轻起伏（固定公式、幅度约 ±0.35pt，
    /// 每颗钮同一形状，cell 复用不跳形），整体仍是规整圆。
    /// 描边以 path 为中心，基圆半径先扣半个线宽再扣最大起伏，
    /// 整条描边落进 layer 内不被裁（草稿箱 #2019 同款毛病）。
    private static func regularHandDrawnCirclePath(in bounds: CGRect, lineWidth: CGFloat) -> CGPath {
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let maxWobble: CGFloat = 0.35
        let baseRadius = min(bounds.width, bounds.height) / 2 - lineWidth / 2 - maxWobble
        let path = UIBezierPath()
        let steps = 72
        for step in 0...steps {
            let angle = CGFloat(step) / CGFloat(steps) * 2 * .pi
            let wobble = sin(angle * 3 + 0.7) * 0.22 + sin(angle * 5 + 2.1) * 0.13
            let radius = baseRadius + wobble
            let point = CGPoint(
                x: center.x + cos(angle) * radius,
                y: center.y + sin(angle) * radius
            )
            if step == 0 {
                path.move(to: point)
            } else {
                path.addLine(to: point)
            }
        }
        path.close()
        return path.cgPath
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateStrokeColor()
    }

    /// 回应行末 + 钮共享构造（详情页、卡片 feed、卡片 profile 三处同款）：
    /// 34 虚线圆、icon_plus 24、灰色、无障碍名「贴一只小熊」、34×34、
    /// 按压反馈（同收藏钮，通用按压缩 .84 + .light）。target 由调用方挂
    ///（各处 emoteAddTapped 分属不同类）。
    static let responseSide: CGFloat = 34

    static func makeEmoteAddButton() -> BearyDiaryCardDashedAddButton {
        let made = BearyDiaryCardDashedAddButton(frame: .zero)
        made.translatesAutoresizingMaskIntoConstraints = false
        made.setImage(BearyFeedIconCache.image(named: "icon_plus", pointSize: 24), for: .normal)
        made.tintColor = BearyColors.gray
        made.accessibilityLabel = NSLocalizedString("emote_picker.sticker_title", comment: "")
        made.widthAnchor.constraint(equalToConstant: responseSide).isActive = true
        made.heightAnchor.constraint(equalToConstant: responseSide).isActive = true
        made.bearyAddPressFeedback()
        return made
    }
}
