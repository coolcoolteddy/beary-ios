import UIKit

// MARK: - 批注（新增功能，评论保留文末）

/// 一条段下批注的版面凭据：选中范围／批注行范围／所在段范围均为
/// 插入批注行后的正文坐标，覆盖层据此取 rect 画手绘线。
struct BearyAnnotationLayoutItem {
    var uuid: String
    var selectedRange: NSRange
    var annotationRange: NSRange
    var paragraphRange: NSRange
    var lane: Int
    var seedText: String
}

/// 正文只读可选中文本框：长按选字走系统菜单（复制／粘贴旁加「批注」，
/// 见 CommentInput 的 editMenuForTextIn）。不滚动（高度随内容，栈内排版）、
/// 无内边距，与原 UILabel 同宽同行距，版面不跳。
final class BearyAnnotationBodyTextView: UITextView {
    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        isEditable = false
        isSelectable = true
        isScrollEnabled = false
        backgroundColor = .clear
        textContainerInset = .zero
        // 形参 textContainer 遮蔽同名属性：裸写 textContainer?. 是对形参
        // （无参构造时为 nil）操作，清零从未生效，正文默认 5pt
        // lineFragmentPadding 让正文整体右移、与标题错列。须写 self.。
        self.textContainer.lineFragmentPadding = 0
        self.textContainer.lineBreakMode = .byWordWrapping
        dataDetectorTypes = []
        tintColor = BearyColors.deepOrangeText
        setContentCompressionResistancePriority(.defaultHigh, for: .vertical)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// 批注手绘线覆盖层：盖在正文上、左右各扩进页边距，不挡触摸。
/// 笔触复用同步缝线画法（BearySyncSeamView.drawHandLine：6pt 步进、
/// sin(dist/14)*0.6 微弯、圆头），叠加批注种子抖动与逐段线宽变化，
/// 小孩手绘的歪扭粗细不均；同条每次一致、不同条不同。
final class BearyAnnotationLineView: UIView {
    weak var textView: UITextView?
    var items: [BearyAnnotationLayoutItem] = [] {
        didSet {
            // No annotations means this transparent, noninteractive overlay
            // has nothing to rasterize, even on a very tall diary.
            if isHidden != items.isEmpty { isHidden = items.isEmpty }
        }
    }
    /// 覆盖层相对正文框的横向扩边（线走页边距不压字）与纵向扩边。
    var sideInset: CGFloat = 14
    /// 纵向扩边须容下段顶横段＋抖动＋线宽：首段段顶线离正文顶
    /// 仅 5pt，扩边太小横段会被覆盖层上沿间歇裁断。
    var topInset: CGFloat = 14

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false
        isHidden = true
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        setNeedsDisplay()
    }

    /// 字符范围在覆盖层坐标中的首行／末行 rect（正文 inset 为零，
    /// 只补扩边偏移）。
    private func rects(for range: NSRange, in textView: UITextView) -> [CGRect] {
        guard range.length > 0,
              let start = textView.position(
                from: textView.beginningOfDocument, offset: range.location),
              let end = textView.position(from: start, offset: range.length),
              let textRange = textView.textRange(from: start, to: end) else { return [] }
        return textView.selectionRects(for: textRange)
            .map { $0.rect.offsetBy(dx: sideInset, dy: topInset) }
            .filter { $0.width > 0 && $0.height > 0 }
    }

    override func draw(_ rect: CGRect) {
        guard let textView, !items.isEmpty, textView.bounds.width > 0 else { return }
        let textLeft = sideInset
        let textRight = sideInset + textView.bounds.width
        let midX = sideInset + textView.bounds.width / 2
        for item in items {
            let selectedRects = rects(for: item.selectedRange, in: textView)
            let annotationRects = rects(for: item.annotationRange, in: textView)
            let paragraphRects = rects(for: item.paragraphRange, in: textView)
            guard let firstSelected = selectedRects.first,
                  let annotation = annotationRects.first else { continue }
            let union = selectedRects.reduce(firstSelected) { $0.union($1) }
            // 最短路径：选中中心在左半屏线走左侧、右半屏走右侧，
            // 绕段顶与侧边到段下批注行；同段多条车道逐条外移。
            let goesLeft = union.midX <= midX
            // 车道步进 2.5pt、首道离字 4pt，且钳在覆盖层内 7pt
            // 安全边距内：行首／行尾选中时线不贴屏边，多条同段
            // 超出车道宁可贴最外道，也不被屏边裁掉。
            let laneOffset = CGFloat(item.lane) * 2.5
            let laneX = goesLeft
                ? max(7, textLeft - 4 - laneOffset)
                : min(bounds.width - 7, textRight + 4 + laneOffset)
            let paragraphTop = (paragraphRects.first?.minY ?? firstSelected.minY) - 5
            let startX = goesLeft
                ? min(union.maxX, textRight - 2)
                : max(union.minX, textLeft + 2)
            // 终点收进批注行边缘 4pt：底部横段够长，转角才圆得
            // 起来（旧版横段仅约 2pt，必然是直角 L 形）。
            let endX = goesLeft
                ? annotation.minX + 4
                : annotation.maxX - 4
            let points = [
                CGPoint(x: startX, y: paragraphTop),
                CGPoint(x: laneX, y: paragraphTop),
                CGPoint(x: laneX, y: annotation.midY),
                CGPoint(x: endX, y: annotation.midY),
            ]
            drawHandPath(points: points, seedText: item.seedText)
        }
    }

    /// 手绘线：转角先切圆（二次贝塞尔，半径随种子 10~16pt，
    /// 每条不同），再沿曲线每 3pt 采样，垂直方向叠微弯＋种子
    /// 抖动（端点与转角处收小），逐段 stroke 且线宽平滑变化，
    /// 圆头圆角；采样点钳在覆盖层安全边距内不被裁。
    private func drawHandPath(points: [CGPoint], seedText: String) {
        guard points.count > 1 else { return }
        var rng = BearyAnnotationSeededRNG(seedText: seedText)
        // 折线转圆角曲线：每个内拐角退让半径距离起弧。
        var curve: [CGPoint] = [points[0]]
        for index in 1..<points.count {
            let corner = points[index]
            let previous = points[index - 1]
            if index == points.count - 1 {
                curve.append(corner)
                break
            }
            let next = points[index + 1]
            let inLength = hypot(corner.x - previous.x, corner.y - previous.y)
            let outLength = hypot(next.x - corner.x, next.y - corner.y)
            let radius = min(10 + rng.nextUnit() * 6, inLength / 2, outLength / 2)
            guard radius > 1 else {
                curve.append(corner)
                continue
            }
            let arcStart = CGPoint(
                x: corner.x - (corner.x - previous.x) / inLength * radius,
                y: corner.y - (corner.y - previous.y) / inLength * radius)
            let arcEnd = CGPoint(
                x: corner.x + (next.x - corner.x) / outLength * radius,
                y: corner.y + (next.y - corner.y) / outLength * radius)
            curve.append(arcStart)
            let arcSteps = max(3, Int(radius / 3))
            for step in 1..<arcSteps {
                let t = CGFloat(step) / CGFloat(arcSteps)
                let a = (1 - t) * (1 - t)
                let b = 2 * (1 - t) * t
                let c = t * t
                curve.append(CGPoint(
                    x: a * arcStart.x + b * corner.x + c * arcEnd.x,
                    y: a * arcStart.y + b * corner.y + c * arcEnd.y))
            }
            curve.append(arcEnd)
        }
        // 沿曲线采样并叠抖动；总长先算好，抖动在两端收小。
        var lengths: [CGFloat] = []
        var total: CGFloat = 0
        for index in 1..<curve.count {
            let length = hypot(
                curve[index].x - curve[index - 1].x,
                curve[index].y - curve[index - 1].y)
            lengths.append(length)
            total += length
        }
        guard total > 0 else { return }
        var sampled: [CGPoint] = [curve[0]]
        var travelled: CGFloat = 0
        for index in 1..<curve.count {
            let from = curve[index - 1]
            let to = curve[index]
            let length = lengths[index - 1]
            guard length > 0 else { continue }
            let direction = CGPoint(
                x: (to.x - from.x) / length, y: (to.y - from.y) / length)
            let normal = CGPoint(x: -direction.y, y: direction.x)
            var step: CGFloat = 3
            while step < length {
                let dist = travelled + step
                let envelope = min(1, min(dist, total - dist) / 18)
                let wobble = (sin(dist / 14) * 0.6 + rng.nextSigned() * 1.4) * envelope
                sampled.append(clamped(CGPoint(
                    x: from.x + direction.x * step + normal.x * wobble,
                    y: from.y + direction.y * step + normal.y * wobble)))
                step += 3
            }
            travelled += length
            sampled.append(clamped(to))
        }
        BearyColors.deepOrangeText.setStroke()
        var width: CGFloat = 1.9
        for index in 1..<sampled.count {
            width += (1.5 + rng.nextUnit() * 1.1 - width) * 0.35
            let path = UIBezierPath()
            path.lineWidth = width
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.move(to: sampled[index - 1])
            path.addLine(to: sampled[index])
            path.stroke()
        }
    }

    /// 采样点钳进覆盖层安全边距（线宽一半＋余量），不贴边被裁。
    private func clamped(_ point: CGPoint) -> CGPoint {
        CGPoint(
            x: min(max(point.x, 3), max(3, bounds.width - 3)),
            y: min(max(point.y, 3), max(3, bounds.height - 3)))
    }
}

/// 批注种子随机：SplitMix64，种子由批注 uuid＋选中文本哈希，
/// 同一条每次画同一条线，不同条抖动不同。
struct BearyAnnotationSeededRNG {
    private var state: UInt64

    init(seedText: String) {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in seedText.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        state = hash
    }

    mutating func nextUnit() -> CGFloat {
        state = state &+ 0x9e3779b97f4a7c15
        var z = state
        z = (z ^ (z >> 30)) &* 0xbf58476d1ce4e5b9
        z = (z ^ (z >> 27)) &* 0x94d049bb133111eb
        z = z ^ (z >> 31)
        return CGFloat(z % 10000) / 10000
    }

    mutating func nextSigned() -> CGFloat { nextUnit() * 2 - 1 }
}
