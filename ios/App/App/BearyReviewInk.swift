import UIKit

/// Pen samples from the approved Review paper. Each point is x, y and nib width.
/// Height is fixed by weekday slot. Only diameter and a gap encode entry count.
@MainActor
enum BearyReviewInk {
    static let lift: [CGFloat] = [25, 15, 20, 35, 24, 10, 22]
    static let angle: [CGFloat] = [-7, 2, -4, 4, -3, -7, 4]
    private static let links = [0, 0, 0, 1, 1, 2, 2, 3, 3, 3, 4, 4, 5, 5]
    private static let strokes: [[[[CGFloat]]]] = [
        [[[12, 3, 3.3], [5, 7, 4], [2, 20, 4.4], [4, 32, 4.7], [11, 36, 4], [17, 31, 4.5], [20, 17, 4], [18, 6, 4.1], [11, 3, 3.7]]],
        [[[1, 12, 3.7], [6, 8, 3.9], [12, 3, 4.4], [12, 10, 4.2], [11, 25, 4.8], [12, 36, 4.4]]],
        [[[1, 10, 3.8], [6, 4, 4.5], [14, 2, 4], [19, 7, 4.3], [17, 16, 4.2], [9, 26, 4.4], [2, 34, 4.7], [9, 34, 4.5], [20, 33, 3.8]]],
        [[[1, 7, 4], [8, 3, 4], [17, 4, 4.5], [14, 13, 4], [7, 18, 4], [16, 18, 4.4], [20, 25, 4.1], [16, 33, 4.4], [7, 36, 4.9], [1, 32, 4]]],
        [[[12, 2, 4.1], [6, 14, 4.4], [1, 24, 4.5], [9, 24, 4.2], [22, 23, 3.7]], [[17, 10, 4], [16, 20, 4.5], [17, 36, 4.7]]],
        [[[20, 3, 4.2], [8, 3, 4], [4, 5, 4.4], [3, 18, 4.2], [12, 15, 4], [19, 19, 4.1], [19, 29, 4.3], [13, 35, 4], [4, 34, 4.6], [1, 31, 4.2]]],
        [[[17, 2, 4], [9, 8, 4.4], [2, 26, 4.2], [7, 35, 4.5], [15, 34, 4], [20, 25, 4.2], [16, 19, 4], [10, 18, 4.2], [2, 25, 4]]],
        [[[1, 4, 4.1], [9, 3, 4.6], [21, 3, 4.1], [17, 12, 4.2], [12, 25, 4.4], [9, 36, 4.9]]],
        [[[14, 2, 4], [6, 4, 4.2], [3, 11, 4.3], [11, 19, 4.2], [20, 28, 4.2], [17, 35, 4.1], [6, 36, 4.5], [2, 29, 4], [9, 20, 4], [17, 13, 4.1], [18, 6, 4.3], [14, 2, 3.8]]],
        [[[18, 15, 4.4], [14, 5, 4.4], [7, 3, 4.2], [1, 14, 4.4], [5, 20, 4], [14, 19, 4.3], [19, 11, 4], [18, 24, 4.4], [13, 32, 4.2], [7, 36, 4.4]]],
    ]
    private static let trail: [[[CGFloat]]] = [
        [[24, 25, 2.8], [34, 25, 2.1], [40, 23, 1.9]],
        [[46, 21, 2], [55, 17, 2.5], [61, 16, 2.2]],
        [[67, 15, 2.1], [74, 15, 2.5], [84, 15, 1.8]],
        [[90, 15, 2], [97, 15, 2.2], [102, 12, 2.1], [102, 7, 2.4], [98, 6, 1.7], [96, 9, 2], [101, 15, 2.5], [109, 17, 2]],
        [[116, 18, 2], [125, 20, 2.5], [130, 22, 2]],
        [[136, 25, 2], [144, 30, 2.6], [148, 32, 2.1]],
        [[155, 34, 2.1], [164, 35, 2.6], [175, 35, 2]],
        [[181, 34, 2], [187, 33, 2.2], [192, 31, 1.8]],
        [[198, 30, 1.9], [204, 28, 2.5], [210, 27, 2.1]],
        [[216, 26, 1.8], [225, 24, 2.7], [232, 22, 1.9]],
        [[238, 20, 2.2], [247, 17, 2.4], [254, 14, 2.1]],
        [[260, 12, 2.3], [268, 10, 2.4], [275, 10, 2]],
        [[281, 11, 2], [288, 13, 2.5], [297, 17, 2]],
        [[303, 19, 2], [312, 22, 2.5], [325, 22, 2.1]],
    ]

    static func write(_ marks: [[CGFloat]], color: UIColor, in context: CGContext) {
        guard marks.count > 1 else { return }
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.setStrokeColor(color.cgColor)
        for index in 1..<marks.count {
            let a = marks[index - 1]
            let b = marks[index]
            let p = marks[max(0, index - 2)]
            let q = marks[min(index + 1, marks.count - 1)]
            context.setLineWidth((a[2] + b[2]) / 2)
            context.move(to: CGPoint(x: a[0], y: a[1]))
            let c1 = CGPoint(x: a[0] + (b[0] - p[0]) / 6, y: a[1] + (b[1] - p[1]) / 6)
            let c2 = CGPoint(x: b[0] - (q[0] - a[0]) / 6, y: b[1] - (q[1] - a[1]) / 6)
            context.addCurve(to: CGPoint(x: b[0], y: b[1]), control1: c1, control2: c2)
            context.strokePath()
        }
    }

    // PaperFinal Ink.write: sample all three pressure coordinates at ten
    // points per Catmull-Rom segment. The outline and both end caps are
    // subpaths of one fill; independent strokes can leave seams at 2x/3x.
    // A fixed winding prevents caps and crossing strokes from cancelling.
    private static func pressureOutline(_ nodes: [[CGFloat]], in path: CGMutablePath) {
        guard nodes.count > 1, let last = nodes.last else { return }
        func round2(_ x: CGFloat) -> CGFloat { (x * 100).rounded() / 100 }
        func curve(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat, _ t: CGFloat) -> CGFloat {
            let first = c - a
            let second = 2 * a - 5 * b + 4 * c - d
            let third = 3 * b - 3 * c + d - a
            return b + 0.5 * t * (first + t * (second + t * third))
        }
        var samples = [[CGFloat]]()
        for i in 1..<nodes.count {
            let a = nodes[max(i - 2, 0)], b = nodes[i - 1]
            let c = nodes[i], d = nodes[min(i + 1, nodes.count - 1)]
            for k in 0..<10 {
                samples.append((0..<3).map {
                    curve(a[$0], b[$0], c[$0], d[$0], CGFloat(k) / 10)
                })
            }
        }
        samples.append(last)
        func edge(_ i: Int, _ side: CGFloat) -> CGPoint {
            let a = samples[max(i - 1, 0)], b = samples[min(i + 1, samples.count - 1)]
            let p = samples[i], dx = b[0] - a[0], dy = b[1] - a[1]
            let length = 2 * hypot(dx, dy)
            let w = side * p[2] / (length > 0 ? length : 1)
            return CGPoint(x: round2(p[0] - w * dy), y: round2(p[1] + w * dx))
        }
        var polygon = samples.indices.map { edge($0, 1) }
        polygon.append(contentsOf: samples.indices.reversed().map { edge($0, -1) })
        // Nonzero winding is intentional: genuine counters (0/6/8/9) stay
        // open, overlapping pen marks stay opaque. Never use even-odd fill.
        let area = polygon.indices.reduce(CGFloat.zero) { value, i in
            let a = polygon[i], b = polygon[(i + 1) % polygon.count]
            return value + a.x * b.y - b.x * a.y
        }
        if area > 0 { polygon.reverse() }
        path.addLines(between: polygon)
        path.closeSubpath()

        // Explicit decreasing-angle cubic circles, same orientation as the
        // stroke polygon. Do not depend on addEllipse's winding direction.
        for end in [nodes[0], last] {
            appendCap(center: CGPoint(x: end[0], y: end[1]), radius: round2(end[2] / 2), in: path)
        }
    }

    private static func appendCap(center: CGPoint, radius r: CGFloat, in path: CGMutablePath) {
        let x = center.x, y = center.y, k = r * 0.5522847498307936
        path.move(to: CGPoint(x: x + r, y: y))
        path.addCurve(to: CGPoint(x: x, y: y - r),
                      control1: CGPoint(x: x + r, y: y - k), control2: CGPoint(x: x + k, y: y - r))
        path.addCurve(to: CGPoint(x: x - r, y: y),
                      control1: CGPoint(x: x - k, y: y - r), control2: CGPoint(x: x - r, y: y - k))
        path.addCurve(to: CGPoint(x: x, y: y + r),
                      control1: CGPoint(x: x - r, y: y + k), control2: CGPoint(x: x - k, y: y + r))
        path.addCurve(to: CGPoint(x: x + r, y: y),
                      control1: CGPoint(x: x + k, y: y + r), control2: CGPoint(x: x + r, y: y + k))
        path.closeSubpath()
    }

    // Only 40 uncolored paths are retained, independent of the user's dates,
    // color, device scale and animation. No per-frame pressure resampling.
    private static let glyphs: [[CGPath]] = {
        let shifts: [CGFloat] = [2, 1, 3, 0]
        let tilts: [CGFloat] = [-5, 3, 1, 5]
        return strokes.map { digit in
            let original = CGMutablePath()
            for line in digit { pressureOutline(line, in: original) }
            return (0..<4).map { slot in
                let rotated = CGMutablePath()
                let pose = CGAffineTransform(translationX: 11, y: 20 + shifts[slot])
                    .rotated(by: tilts[slot] * .pi / 180)
                    .translatedBy(x: -11, y: -20)
                rotated.addPath(original, transform: pose)
                return rotated
            }
        }
    }()

    private static let period: CGPath = {
        let path = CGMutablePath()
        appendCap(center: CGPoint(x: 2, y: 32), radius: 3.2, in: path)
        return path
    }()

    static func digitWidth(_ value: String) -> CGFloat {
        value.reduce(CGFloat(3)) { $0 + ($1 == "." ? 11 : ($1.wholeNumberValue == 1 ? 21 : 28)) }
    }

    /// The common, approved 42-unit ink alphabet. Accents, hue, external
    /// pose and size remain with the caller, e.g. the annual report spreads.
    static func drawDigits(_ value: String, from origin: CGPoint, height: CGFloat,
                           color: UIColor, in context: CGContext) {
        let path = CGMutablePath()
        var x: CGFloat = 3
        var slot = 0
        for ch in value {
            if ch == "." {
                path.addPath(period, transform: CGAffineTransform(translationX: x, y: 0))
                x += 11
            } else if let digit = ch.wholeNumberValue, glyphs.indices.contains(digit) {
                path.addPath(glyphs[digit][slot % 4], transform: CGAffineTransform(translationX: x, y: 0))
                x += digit == 1 ? 21 : 28
                slot += 1
            }
        }
        context.saveGState()
        context.translateBy(x: origin.x, y: origin.y)
        context.scaleBy(x: height / 42, y: height / 42)
        context.setFillColor(color.cgColor)
        context.addPath(path)
        context.drawPath(using: .fill)
        context.restoreGState()
    }

    static func digits(_ value: String, center: CGPoint, height: CGFloat, angle: CGFloat,
                       color: UIColor, in context: CGContext) {
        context.saveGState()
        context.translateBy(x: center.x, y: center.y)
        context.rotate(by: angle * .pi / 180)
        drawDigits(value, from: CGPoint(x: -digitWidth(value) * height / 84, y: -height / 2),
                   height: height, color: color, in: context)
        context.restoreGState()
    }

    static func path(_ counts: [Int], width: CGFloat, in context: CGContext) {
        guard counts.count == 7 else { return }
        context.saveGState()
        context.scaleBy(x: width / 350, y: 1)
        for (index, line) in trail.enumerated() {
            let slot = links[index]
            if counts[slot] > 0 && counts[slot + 1] > 0 {
                write(line, color: BearyColors.ink.withAlphaComponent(0.58), in: context)
            }
        }
        context.restoreGState()
    }

    static func drop(at center: CGPoint, size: CGFloat, hollow: Bool, in context: CGContext) {
        context.saveGState()
        context.translateBy(x: center.x, y: center.y)
        context.scaleBy(x: size / 38, y: size / 38)
        let drop = UIBezierPath()
        drop.move(to: CGPoint(x: -18, y: -2))
        drop.addCurve(to: CGPoint(x: 1, y: -19), controlPoint1: CGPoint(x: -17, y: -13),
                      controlPoint2: CGPoint(x: -10, y: -20))
        drop.addCurve(to: CGPoint(x: 19, y: 2), controlPoint1: CGPoint(x: 13, y: -19),
                      controlPoint2: CGPoint(x: 20, y: -11))
        drop.addCurve(to: CGPoint(x: -2, y: 18), controlPoint1: CGPoint(x: 18, y: 12),
                      controlPoint2: CGPoint(x: 10, y: 20))
        drop.addCurve(to: CGPoint(x: -18, y: -2), controlPoint1: CGPoint(x: -15, y: 17),
                      controlPoint2: CGPoint(x: -20, y: 11))
        drop.close()
        if hollow {
            BearyReviewPaper.page.setFill()
            drop.fill()
            BearyColors.orange.setStroke()
            drop.lineWidth = 2.6
            drop.stroke()
        } else {
            (size > 20 ? BearyColors.orange : BearyColors.ink).setFill()
            drop.fill()
        }
        context.restoreGState()
    }
}

final class BearyReviewInkDate: UIView {
    var text = "" { didSet { setNeedsDisplay() } }
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentMode = .redraw
        isAccessibilityElement = false
    }
    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: CGSize { CGSize(width: 122, height: 56) }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext(), !text.isEmpty else { return }
        let x = min(62, bounds.midX)
        BearyReviewInk.digits(text, center: CGPoint(x: x, y: 21), height: 37,
                              angle: -4, color: BearyColors.ink, in: ctx)
        BearyReviewInk.write([[2, 50, 1], [23, 46, 3], [63, 45, 3.7], [96, 44, 2.7], [112, 46, 1]],
                             color: BearyColors.orange, in: ctx)
    }
}
