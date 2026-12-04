import UIKit

/// 粒子炸开的独立 overlay 层：透明、不接手势、锚在触发按钮上。
/// 粒子飞完自清；取消点赞／复用时由 BearyBurstParticles.clear(from:) 清掉。
/// 与按压层（按钮 transform）与图标层（imageView.layer 的 pop）互不干扰：
/// overlay 插在按钮下面、按按钮 center 定位，粒子从图标背后飞出来，
/// 图标始终盖在最上面；按钮缩放不影响粒子。
final class BearyBurstOverlayView: UIView {
    weak var anchorButton: UIButton?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// 点赞液体炸开／收藏炸星星的共用粒子 helper（卡片与详情共用，不各写一份）。
/// 每次全随机：每颗方向全随机、每轮颗数／大小／飞距／时长都重新随机，
/// 按一次换一个样子；无涟漪圈；只走 transform / opacity；减动效门控走 BearyMotion。
enum BearyBurstParticles {

    private struct Style {
        let colors: [UIColor]
        let countRange: ClosedRange<Int>
        let sizeMin: CGFloat
        let sizeMax: CGFloat
        let distMin: CGFloat
        let distMax: CGFloat
        let durMin: TimeInterval
        let durMax: TimeInterval
        let spin: Bool
        let stretch: CGFloat
    }

    /// 点赞红液滴：每轮 6–9 滴、4–7pt、16–30pt、450–680ms、沿飞行方向拉伸 1.3、
    /// 不旋转、末段下坠，像液体溅开。
    /// 颜色只用点按后填色本体（likeRed #ff3b30，单色），不配浅色渐变。
    private static let likeStyle = Style(
        colors: [BearyColors.likeRed],
        countRange: 6...9, sizeMin: 4, sizeMax: 7, distMin: 16, distMax: 30,
        durMin: 0.45, durMax: 0.68, spin: false, stretch: 1.3)

    /// 收藏星星：每轮 6–9 颗、2.5–4.5pt、10–18pt、500–720ms、旋转更明显、
    /// 飞行中闪烁一次再淡出，像星星散开。
    /// 颜色只用点按后填色本体（收藏金 #FFCC00，单色），不配浅色渐变。
    private static let starStyle = Style(
        colors: [BearyColors.bookmarkGold],
        countRange: 6...9, sizeMin: 2.5, sizeMax: 4.5, distMin: 10, distMax: 18,
        durMin: 0.50, durMax: 0.72, spin: true, stretch: 1.0)

    /// 点赞变红时炸（只在变红时调；取消点赞调 clear(from:)）。
    static func burstLike(from button: UIButton) {
        burst(from: button, style: likeStyle, star: false)
    }

    /// 收藏变金时炸（只在变金时调；取消收藏不调）。
    static func burstStar(from button: UIButton) {
        burst(from: button, style: starStyle, star: true)
    }

    /// 清掉该按钮在飞的粒子（取消点赞、复用时调；无粒子时无害）。
    static func clear(from button: UIButton) {
        guard let host = button.superview else { return }
        for view in host.subviews {
            guard let overlay = view as? BearyBurstOverlayView, overlay.anchorButton === button else { continue }
            overlay.removeFromSuperview()
        }
    }

    private static func burst(from button: UIButton, style: Style, star: Bool) {
        guard BearyMotion.animated(true) else { return }
        guard let host = button.superview else { return }
        // 先清上一轮（快速连点不堆叠），再起新一轮。
        clear(from: button)
        let side: CGFloat = 120
        let overlay = BearyBurstOverlayView(frame: CGRect(
            x: button.center.x - side / 2, y: button.center.y - side / 2, width: side, height: side))
        overlay.anchorButton = button
        // 插到按钮下面：粒子从图标中心起飞、从图标背后飞出来。
        host.insertSubview(overlay, belowSubview: button)
        let center = CGPoint(x: side / 2, y: side / 2)
        // 每轮颗数也随机（6–9 颗），方向每颗全随机，不再等分排布。
        let count = Int.random(in: style.countRange)
        var remaining = count
        for index in 0..<count {
            let angle = CGFloat.random(in: 0..<(CGFloat.pi * 2))
            let dist = CGFloat.random(in: style.distMin...style.distMax)
            let dx = cos(angle) * dist
            let dy = sin(angle) * dist
            let size = CGFloat.random(in: style.sizeMin...style.sizeMax)
            let color = style.colors[index % style.colors.count]
            let particle: UIView
            if star {
                particle = starView(size: size, color: color)
            } else {
                particle = UIView(frame: CGRect(x: 0, y: 0, width: size, height: size))
                particle.backgroundColor = color
                particle.layer.cornerRadius = size / 2
            }
            particle.center = center
            particle.transform = CGAffineTransform(scaleX: 0.4, y: 0.4)
            overlay.addSubview(particle)
            // 液滴沿飞行方向拉伸（先缩放到拉伸态、再转到飞行角、最后平移）；
            // 星星只转不拉伸，转得比以前更明显。末段带 12pt 下坠（预览同款）。
            let midRotation: CGFloat = star ? CGFloat.random(in: 1.2...3.0) : angle
            let endRotation: CGFloat = star ? CGFloat.random(in: 3.0...5.5) : angle
            let midTransform = CGAffineTransform(translationX: dx * 0.7, y: dy * 0.7)
                .rotated(by: midRotation)
                .scaledBy(x: style.stretch, y: 1 / style.stretch)
            let endTransform = CGAffineTransform(translationX: dx, y: dy + 12)
                .rotated(by: endRotation)
                .scaledBy(x: 0.7, y: 0.7)
            let duration = TimeInterval.random(in: style.durMin...style.durMax)
            UIView.animateKeyframes(withDuration: duration, delay: 0, options: .calculationModeLinear, animations: {
                UIView.addKeyframe(withRelativeStartTime: 0, relativeDuration: 0.55) {
                    particle.transform = midTransform
                }
                if star {
                    // 星星飞行中闪烁一次（先暗后亮），末段再淡出。
                    UIView.addKeyframe(withRelativeStartTime: 0, relativeDuration: 0.30) {
                        particle.alpha = 0.45
                    }
                    UIView.addKeyframe(withRelativeStartTime: 0.30, relativeDuration: 0.25) {
                        particle.alpha = 1
                    }
                }
                UIView.addKeyframe(withRelativeStartTime: 0.55, relativeDuration: 0.45) {
                    particle.transform = endTransform
                    particle.alpha = 0
                }
            }, completion: { _ in
                particle.removeFromSuperview()
                remaining -= 1
                if remaining == 0 {
                    overlay.removeFromSuperview()
                }
            })
        }
    }

    /// 四角星（预览同款 clip-path 顶点比例）。
    private static func starView(size: CGFloat, color: UIColor) -> UIView {
        let view = UIView(frame: CGRect(x: 0, y: 0, width: size, height: size))
        view.backgroundColor = .clear
        let points: [(CGFloat, CGFloat)] = [
            (0.5, 0), (0.62, 0.38), (1, 0.5), (0.62, 0.62),
            (0.5, 1), (0.38, 0.62), (0, 0.5), (0.38, 0.38),
        ]
        let path = UIBezierPath()
        for (index, point) in points.enumerated() {
            let target = CGPoint(x: point.0 * size, y: point.1 * size)
            if index == 0 {
                path.move(to: target)
            } else {
                path.addLine(to: target)
            }
        }
        path.close()
        let layer = CAShapeLayer()
        layer.frame = view.bounds
        layer.path = path.cgPath
        layer.fillColor = color.cgColor
        view.layer.addSublayer(layer)
        return view
    }
}
