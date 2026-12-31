import UIKit

// MARK: - 手绘小件（v4 精致化；全部矢量绘制，不贴图）

/// 手绘波浪线：small 为 120×9 波形（标题行／大数字／宁波／脚注下划线），
/// cover 为 190×12 波形（封面加长下划线）；均按视图尺寸拉伸。
final class SquiggleView: UIView {
    enum Variant { case small, cover }
    private let variant: Variant
    var lineWidth: CGFloat = 2.5 { didSet { shapeLayer.lineWidth = lineWidth } }
    private let shapeLayer = CAShapeLayer()

    init(variant: Variant = .small) {
        self.variant = variant
        super.init(frame: .zero)
        shapeLayer.fillColor = UIColor.clear.cgColor
        shapeLayer.strokeColor = AnnualReportPalette.orange.cgColor
        shapeLayer.lineWidth = lineWidth
        shapeLayer.lineCap = .round
        layer.addSublayer(shapeLayer)
        isUserInteractionEnabled = false
    }

    override init(frame: CGRect) {
        self.variant = .small
        super.init(frame: frame)
        shapeLayer.fillColor = UIColor.clear.cgColor
        shapeLayer.strokeColor = AnnualReportPalette.orange.cgColor
        shapeLayer.lineWidth = lineWidth
        shapeLayer.lineCap = .round
        layer.addSublayer(shapeLayer)
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { return nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        shapeLayer.frame = bounds
        let path = UIBezierPath()
        switch variant {
        case .small:
            // 120×9 波形：M2 6 Q17 1, 32 5.5 T62 5.5 T92 5.5 T118 5（T 为前一段控制点的镜像）。
            path.move(to: CGPoint(x: 2, y: 6))
            path.addQuadCurve(to: CGPoint(x: 32, y: 5.5), controlPoint: CGPoint(x: 17, y: 1))
            path.addQuadCurve(to: CGPoint(x: 62, y: 5.5), controlPoint: CGPoint(x: 47, y: 10))
            path.addQuadCurve(to: CGPoint(x: 92, y: 5.5), controlPoint: CGPoint(x: 77, y: 1))
            path.addQuadCurve(to: CGPoint(x: 118, y: 5), controlPoint: CGPoint(x: 107, y: 10))
            path.apply(CGAffineTransform(scaleX: bounds.width / 120, y: bounds.height / 9))
        case .cover:
            // 190×12 波形：M3 8 Q18 2, 36 7 T72 7 T108 7 T144 7 T187 6。
            path.move(to: CGPoint(x: 3, y: 8))
            path.addQuadCurve(to: CGPoint(x: 36, y: 7), controlPoint: CGPoint(x: 18, y: 2))
            path.addQuadCurve(to: CGPoint(x: 72, y: 7), controlPoint: CGPoint(x: 54, y: 12))
            path.addQuadCurve(to: CGPoint(x: 108, y: 7), controlPoint: CGPoint(x: 90, y: 2))
            path.addQuadCurve(to: CGPoint(x: 144, y: 7), controlPoint: CGPoint(x: 126, y: 12))
            path.addQuadCurve(to: CGPoint(x: 187, y: 6), controlPoint: CGPoint(x: 162, y: 2))
            path.apply(CGAffineTransform(scaleX: bounds.width / 190, y: bounds.height / 12))
        }
        shapeLayer.path = path.cgPath
    }
}

/// 波浪分隔线（P11 两节之间）：60×8 单元波形横向平铺，透明度 0.55。
final class SquiggleDividerView: UIView {
    private let shapeLayer = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        shapeLayer.fillColor = UIColor.clear.cgColor
        shapeLayer.strokeColor = AnnualReportPalette.orange.cgColor
        shapeLayer.lineWidth = 2
        shapeLayer.lineCap = .round
        shapeLayer.opacity = 0.55
        layer.addSublayer(shapeLayer)
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { return nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        shapeLayer.frame = bounds
        // 单元波形 60×8：M1 5 Q8 1, 16 4.5 T31 4.5 T46 4.5 T59 4.5；单张拉伸即覆全宽。
        let path = UIBezierPath()
        path.move(to: CGPoint(x: 1, y: 5))
        path.addQuadCurve(to: CGPoint(x: 16, y: 4.5), controlPoint: CGPoint(x: 8, y: 1))
        path.addQuadCurve(to: CGPoint(x: 31, y: 4.5), controlPoint: CGPoint(x: 24, y: 8))
        path.addQuadCurve(to: CGPoint(x: 46, y: 4.5), controlPoint: CGPoint(x: 39, y: 1))
        path.addQuadCurve(to: CGPoint(x: 59, y: 4.5), controlPoint: CGPoint(x: 54, y: 8))
        path.apply(CGAffineTransform(scaleX: bounds.width / 60, y: bounds.height / 8))
        shapeLayer.path = path.cgPath
    }
}

/// 四角星（18×18 手绘星形，封面装饰／7 月柱顶／月亮旁）。
final class StarView: UIView {
    var fillColor: UIColor = AnnualReportPalette.orange { didSet { shapeLayer.fillColor = fillColor.cgColor } }
    private let shapeLayer = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        shapeLayer.fillColor = fillColor.cgColor
        layer.addSublayer(shapeLayer)
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { return nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        shapeLayer.frame = bounds
        let path = UIBezierPath()
        path.move(to: CGPoint(x: 9, y: 0))
        path.addLine(to: CGPoint(x: 10.8, y: 6.2))
        path.addLine(to: CGPoint(x: 17, y: 8))
        path.addLine(to: CGPoint(x: 10.8, y: 9.8))
        path.addLine(to: CGPoint(x: 9, y: 16))
        path.addLine(to: CGPoint(x: 7.2, y: 9.8))
        path.addLine(to: CGPoint(x: 1, y: 8))
        path.addLine(to: CGPoint(x: 7.2, y: 6.2))
        path.close()
        path.apply(CGAffineTransform(scaleX: bounds.width / 18, y: bounds.height / 18))
        shapeLayer.path = path.cgPath
    }
}

/// 笑脸小太阳：大版带脸（封面 2026 里的 0），迷你版只有圆脸＋射线（副标题／页脚年份里用）。
/// 几何按预览 SVG 画：8 条射线＋蜜桃圆脸＋橙色描边；大版另有两眼＋微笑。
private final class SunView: UIView {
    private let detailed: Bool

    init(detailed: Bool) {
        self.detailed = detailed
        super.init(frame: .zero)
        backgroundColor = .clear
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { return nil }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let size = min(bounds.width, bounds.height)
        guard size > 0 else { return }
        // 全部坐标按 120 盒归一化；线宽按版式取相对值（大版 4/120，迷你版 2/24）。
        let unit: CGFloat = size / 120
        let rayWidth: CGFloat = detailed ? 4 * unit : 10 * unit
        let circleWidth: CGFloat = detailed ? 4 * unit : 9 * unit
        let center = CGPoint(x: bounds.width / 2, y: bounds.height / 2)
        let faceRadius: CGFloat = 30 * unit
        context.setStrokeColor(AnnualReportPalette.orange.cgColor)
        context.setLineCap(.round)
        // 8 条射线：圆外 11pt 起、向外 13pt。
        let rayInner: CGFloat = faceRadius + 11 * unit
        let rayOuter: CGFloat = faceRadius + 24 * unit
        context.setLineWidth(rayWidth)
        for angle in stride(from: CGFloat(0), to: CGFloat.pi * 2, by: CGFloat.pi / 4) {
            let inner = CGPoint(x: center.x + rayInner * cos(angle), y: center.y + rayInner * sin(angle))
            let outer = CGPoint(x: center.x + rayOuter * cos(angle), y: center.y + rayOuter * sin(angle))
            context.move(to: inner)
            context.addLine(to: outer)
        }
        context.strokePath()
        // 圆脸。
        context.setFillColor(AnnualReportPalette.peach.cgColor)
        context.setStrokeColor(AnnualReportPalette.orange.cgColor)
        context.setLineWidth(circleWidth)
        context.addArc(center: center, radius: faceRadius, startAngle: 0, endAngle: CGFloat.pi * 2, clockwise: true)
        context.drawPath(using: .fillStroke)
        guard detailed else { return }
        // 两眼＋微笑。
        context.setFillColor(AnnualReportPalette.orange.cgColor)
        let eyeRadius: CGFloat = 3.2 * unit
        context.addArc(center: CGPoint(x: center.x - 8 * unit, y: center.y - 4 * unit), radius: eyeRadius, startAngle: 0, endAngle: CGFloat.pi * 2, clockwise: true)
        context.fillPath()
        context.addArc(center: CGPoint(x: center.x + 10 * unit, y: center.y - 4 * unit), radius: eyeRadius, startAngle: 0, endAngle: CGFloat.pi * 2, clockwise: true)
        context.fillPath()
        let smile = UIBezierPath()
        smile.move(to: CGPoint(x: center.x - 10 * unit, y: center.y + 8 * unit))
        smile.addQuadCurve(to: CGPoint(x: center.x + 10 * unit, y: center.y + 8 * unit), controlPoint: CGPoint(x: center.x, y: center.y + 16 * unit))
        context.setStrokeColor(AnnualReportPalette.orange.cgColor)
        context.setLineWidth(3.5 * unit)
        context.setLineCap(.round)
        context.addPath(smile.cgPath)
        context.strokePath()
    }
}

/// 创意年份大字：衬线数字大小错落＋微旋转，0 换成笑脸太阳（大版带脸）。
/// 位置规格（4 位年份，第 1 位 98/-4°/-5、第 2 位 92/+5°/+3、第 3 位 88/+2.5°/+4、
//  第 4 位 94/-2°/-3；0 固定 86 太阳，用所在位的旋转与位移）。
final class CreativeYearView: UIView {
    private let year: Int

    init(year: Int) {
        self.year = year
        super.init(frame: .zero)
        isAccessibilityElement = true
        accessibilityLabel = String(year)
        let digits = String(year)
        let specs: [(size: CGFloat, degrees: CGFloat, dy: CGFloat)] = [
            (98, -4, -5),
            (92, 5, 3),
            (88, 2.5, 4),
            (94, -2, -3),
        ]
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = AnnualReportMetrics.yearDigitGap
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
        ])
        for (index, char) in digits.enumerated() {
            let spec = index < specs.count ? specs[index] : (size: 92, degrees: 0, dy: 0)
            let radians = spec.degrees * CGFloat.pi / 180
            if char == "0" {
                let sun = SunView(detailed: true)
                sun.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([
                    sun.widthAnchor.constraint(equalToConstant: 86),
                    sun.heightAnchor.constraint(equalToConstant: 86),
                ])
                sun.transform = CGAffineTransform(rotationAngle: radians).translatedBy(x: 0, y: spec.dy)
                stack.addArrangedSubview(sun)
            } else {
                let label = UILabel()
                label.translatesAutoresizingMaskIntoConstraints = false
                label.font = BearyDynamicType.annualReportCoverYearDigitFont(pointSize: spec.size)
                label.adjustsFontForContentSizeCategory = true
                label.textColor = AnnualReportPalette.orangeText
                label.text = String(char)
                label.transform = CGAffineTransform(rotationAngle: radians).translatedBy(x: 0, y: spec.dy)
                stack.addArrangedSubview(label)
            }
        }
    }

    required init?(coder: NSCoder) { return nil }
}

/// 迷你年份（副标题／结尾页脚里 inline 的年份）：无衬线小字＋微旋转，0 换迷你太阳（无脸）。
/// 位置旋转：第 1 位 -4°、第 3 位 +3°（下沉 0.5pt）、第 4 位 -2°；太阳 0.95em、下沉 0.14em、转 8°。
final class MiniYearView: UIView {
    init(year: Int, font: UIFont, textColor: UIColor) {
        super.init(frame: .zero)
        isAccessibilityElement = true
        accessibilityLabel = String(year)
        let digits = String(year)
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = AnnualReportMetrics.miniYearDigitGap
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        let rotations: [CGFloat] = [-4, 0, 3, -2]
        for (index, char) in digits.enumerated() {
            let degrees = index < rotations.count ? rotations[index] : 0
            let radians = degrees * CGFloat.pi / 180
            if char == "0" {
                let sunSize = font.pointSize * 0.95
                let sun = SunView(detailed: false)
                sun.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([
                    sun.widthAnchor.constraint(equalToConstant: sunSize),
                    sun.heightAnchor.constraint(equalToConstant: sunSize),
                ])
                sun.transform = CGAffineTransform(rotationAngle: 8 * CGFloat.pi / 180).translatedBy(x: 0, y: font.pointSize * 0.14)
                stack.addArrangedSubview(sun)
            } else {
                let label = UILabel()
                label.translatesAutoresizingMaskIntoConstraints = false
                label.font = font
                label.adjustsFontForContentSizeCategory = true
                label.textColor = textColor
                label.text = String(char)
                var transform = CGAffineTransform(rotationAngle: radians)
                if index == 2 { transform = transform.translatedBy(x: 0, y: 0.5) }
                label.transform = transform
                stack.addArrangedSubview(label)
            }
        }
    }

    required init?(coder: NSCoder) { return nil }
}

/// 径向柔光（火苗／月亮光晕）：CAGradientLayer radial，
/// endPoint 的 x/y 分别定横纵半径，须同取 1 才是圆光；
/// 取 (1, 0.5) 纵半径为 0，光晕会被拉成方形色块（封面小熊同款已删）。
final class RadialGlowView: UIView {
    private let glowLayer = CAGradientLayer()
    private let color: UIColor
    private let innerAlpha: CGFloat
    private let fadeStop: CGFloat

    init(color: UIColor, innerAlpha: CGFloat, fadeStop: CGFloat) {
        self.color = color
        self.innerAlpha = innerAlpha
        self.fadeStop = fadeStop
        super.init(frame: .zero)
        backgroundColor = .clear
        isOpaque = false
        glowLayer.type = .radial
        glowLayer.startPoint = CGPoint(x: 0.5, y: 0.5)
        glowLayer.endPoint = CGPoint(x: 1, y: 1)
        layer.addSublayer(glowLayer)
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { return nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        glowLayer.frame = bounds
        glowLayer.colors = [color.withAlphaComponent(innerAlpha).cgColor, UIColor.clear.cgColor]
        glowLayer.locations = [0, fadeStop as NSNumber]
    }
}

/// 明信片描边框（封面＋结尾）：四角半径不一（左上 24/28、右上 28/22、
//  右下 22/30、左下 30/24），橙色 38% 描边 1.5。
final class PostcardBorderView: UIView {
    private let shapeLayer = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        shapeLayer.fillColor = UIColor.clear.cgColor
        shapeLayer.strokeColor = AnnualReportPalette.orange.withAlphaComponent(0.38).cgColor
        shapeLayer.lineWidth = AnnualReportMetrics.postcardLineWidth
        layer.addSublayer(shapeLayer)
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { return nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        shapeLayer.frame = bounds
        shapeLayer.path = unevenRoundedRectPath(
            in: bounds,
            topLeft: CGSize(width: 24, height: 28),
            topRight: CGSize(width: 28, height: 22),
            bottomRight: CGSize(width: 22, height: 30),
            bottomLeft: CGSize(width: 30, height: 24)
        )
    }
}

/// 四角半径各不相同的圆角矩形路径（每角椭圆弧；addArc 的 transform 参数做椭圆缩放）。
private func unevenRoundedRectPath(in rect: CGRect, topLeft: CGSize, topRight: CGSize, bottomRight: CGSize, bottomLeft: CGSize) -> CGPath {
    let path = CGMutablePath()
    let left = rect.minX
    let right = rect.maxX
    let top = rect.minY
    let bottom = rect.maxY
    func arc(center: CGPoint, radii: CGSize, startDegrees: CGFloat, endDegrees: CGFloat) {
        let transform = CGAffineTransform(translationX: center.x, y: center.y).scaledBy(x: radii.width, y: radii.height)
        path.addArc(center: .zero, radius: 1, startAngle: startDegrees * CGFloat.pi / 180, endAngle: endDegrees * CGFloat.pi / 180, clockwise: true, transform: transform)
    }
    path.move(to: CGPoint(x: left, y: top + topLeft.height))
    arc(center: CGPoint(x: left + topLeft.width, y: top + topLeft.height), radii: topLeft, startDegrees: 180, endDegrees: 270)
    path.addLine(to: CGPoint(x: right - topRight.width, y: top))
    arc(center: CGPoint(x: right - topRight.width, y: top + topRight.height), radii: topRight, startDegrees: 270, endDegrees: 360)
    path.addLine(to: CGPoint(x: right, y: bottom - bottomRight.height))
    arc(center: CGPoint(x: right - bottomRight.width, y: bottom - bottomRight.height), radii: bottomRight, startDegrees: 0, endDegrees: 90)
    path.addLine(to: CGPoint(x: left + bottomLeft.width, y: bottom))
    arc(center: CGPoint(x: left + bottomLeft.width, y: bottom - bottomLeft.height), radii: bottomLeft, startDegrees: 90, endDegrees: 180)
    path.closeSubpath()
    return path
}

/// 全页纸纹颗粒：140×140 轻量噪点平铺，透明度 4%（v4；一次生成、静态缓存，不影响性能）。
final class PaperGrainView: UIView {
    private static let grainImage: UIImage = {
        let size = Int(AnnualReportMetrics.grainTile)
        var bytes = [UInt8](repeating: 0, count: size * size * 4)
        for index in 0..<(size * size) {
            let gray = UInt8.random(in: 0...255)
            bytes[index * 4] = gray
            bytes[index * 4 + 1] = gray
            bytes[index * 4 + 2] = gray
            bytes[index * 4 + 3] = 255
        }
        let data = Data(bytes)
        guard let provider = CGDataProvider(data: data as CFData),
              let cg = CGImage(
                  width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32,
                  bytesPerRow: size * 4, space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
              ) else { return UIImage() }
        return UIImage(cgImage: cg)
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(patternImage: Self.grainImage)
        alpha = AnnualReportMetrics.grainAlpha
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { return nil }
}

/// 月亮（深夜页）：预览 SVG 新月形＋右上小星。外弧 r12（大弧）＋内弧 r9.5（小弧）
//  在 34 盒里算好圆心与起止角，按视图尺寸缩放；描边橙、填充淡金。
final class MoonView: UIView {
    private let shapeLayer = CAShapeLayer()
    private let star = StarView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        shapeLayer.fillColor = AnnualReportPalette.paleGold.cgColor
        shapeLayer.strokeColor = AnnualReportPalette.orange.cgColor
        layer.addSublayer(shapeLayer)
        star.fillColor = AnnualReportPalette.orange
        addSubview(star)
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { return nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        shapeLayer.frame = bounds
        let scale = bounds.width / 34
        shapeLayer.lineWidth = 2.4 * scale
        let path = UIBezierPath()
        path.move(to: CGPoint(x: 24, y: 20))
        path.addArc(withCenter: CGPoint(x: 12.41, y: 16.89), radius: 12, startAngle: 15 * CGFloat.pi / 180, endAngle: 277.6 * CGFloat.pi / 180, clockwise: true)
        path.addArc(withCenter: CGPoint(x: 21.5, y: 10.84), radius: 9.5, startAngle: 218 * CGFloat.pi / 180, endAngle: 74.7 * CGFloat.pi / 180, clockwise: false)
        path.close()
        path.apply(CGAffineTransform(scaleX: scale, y: scale))
        shapeLayer.path = path.cgPath
        let starSize = bounds.width * 10 / 34
        star.frame = CGRect(x: bounds.width * 22 / 34 - starSize / 2, y: bounds.width * 8 / 34 - starSize / 2, width: starSize, height: starSize)
    }
}

// MARK: - 图表（P3 折线、P4 点阵）

/// P3 月度折线图：342×200 视图空间；装饰色带固定，其余按每月写的天数算。
/// y(v) = 111 − 72 × v / maxV；x = 16 + i × 310/11；最佳月圆点 r6.5 橙填，其余 r4.5 纸填。
final class LineChartView: UIView {
    private let values: [Int]
    private let lineLayer = CAShapeLayer()
    private let areaLayer = CAShapeLayer()
    private let band1Layer = CAShapeLayer()
    private let band2Layer = CAShapeLayer()
    private var dotLayers: [CAShapeLayer] = []
    /// 减动效用时现读，不在出生时定死（系统开关中途改即时生效）。
    private var reduceMotion: Bool { !BearyMotion.animated(true) }
    private var hasAnimated = false

    init(values: [Int]) {
        self.values = values
        super.init(frame: .zero)
        band1Layer.fillColor = AnnualReportPalette.paleGold.withAlphaComponent(0.65).cgColor
        band2Layer.fillColor = AnnualReportPalette.peach.withAlphaComponent(0.55).cgColor
        areaLayer.fillColor = AnnualReportPalette.orangeLight.withAlphaComponent(0.14).cgColor
        lineLayer.fillColor = UIColor.clear.cgColor
        lineLayer.strokeColor = AnnualReportPalette.orange.cgColor
        lineLayer.lineWidth = 3
        lineLayer.lineCap = .round
        lineLayer.lineJoin = .round
        lineLayer.strokeEnd = 0
        layer.addSublayer(band1Layer)
        layer.addSublayer(band2Layer)
        layer.addSublayer(areaLayer)
        layer.addSublayer(lineLayer)
        isUserInteractionEnabled = false
        NotificationCenter.default.addObserver(self, selector: #selector(reduceMotionChanged), name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
        // 审查批2-33：折线图读屏报结论句（最多月＋天数），不逐点读。
        isAccessibilityElement = true
        let peak = values.max() ?? 0
        let peakMonths = peak > 0 ? values.enumerated().filter { $0.element == peak }.map { $0.offset + 1 } : []
        if peakMonths.isEmpty {
            accessibilityLabel = NSLocalizedString("annual_report.chart_empty_label", comment: "")
        } else if peakMonths.count > 1 {
            let joined = peakMonths.map { String($0) }
                .joined(separator: NSLocalizedString("annual_report.tied_separator", comment: ""))
            accessibilityLabel = String(format: AnnualReportCountCopy.text(.lineChartTied, count: peak), joined, peak)
        } else {
            accessibilityLabel = String(format: AnnualReportCountCopy.text(.lineChart, count: peak), peakMonths.first ?? 1, peak)
        }
    }

    required init?(coder: NSCoder) { return nil }

    deinit { NotificationCenter.default.removeObserver(self) }

    /// 页面开着开减动效：在途描边/淡入即时停、落终态。
    @objc private func reduceMotionChanged() {
        guard reduceMotion else { return }
        lineLayer.removeAllAnimations()
        lineLayer.strokeEnd = 1
        for dot in dotLayers { dot.removeAllAnimations(); dot.opacity = 1 }
    }

    private func point(at index: Int, maxValue: Int, scaleX: CGFloat, scaleY: CGFloat) -> CGPoint {
        let value = index < values.count ? values[index] : 0
        let x = (16 + CGFloat(index) * 310 / 11) * scaleX
        let y = maxValue > 0 ? (111 - 72 * CGFloat(value) / CGFloat(maxValue)) * scaleY : 111 * scaleY
        return CGPoint(x: x, y: y)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let scaleX = bounds.width / 342
        let scaleY = bounds.height / 200
        let maxValue = values.max() ?? 0
        let scale = CGAffineTransform(scaleX: scaleX, y: scaleY)
        // 装饰色带（固定路径）。
        let band1 = UIBezierPath()
        band1.move(to: CGPoint(x: 0, y: 143))
        band1.addQuadCurve(to: CGPoint(x: 170, y: 135), controlPoint: CGPoint(x: 80, y: 117))
        band1.addQuadCurve(to: CGPoint(x: 342, y: 127), controlPoint: CGPoint(x: 260, y: 153))
        band1.addLine(to: CGPoint(x: 342, y: 200))
        band1.addLine(to: CGPoint(x: 0, y: 200))
        band1.close()
        band1.apply(scale)
        band1Layer.path = band1.cgPath
        band1Layer.frame = bounds
        let band2 = UIBezierPath()
        band2.move(to: CGPoint(x: 0, y: 161))
        band2.addQuadCurve(to: CGPoint(x: 220, y: 157), controlPoint: CGPoint(x: 120, y: 141))
        band2.addQuadCurve(to: CGPoint(x: 342, y: 149), controlPoint: CGPoint(x: 320, y: 173))
        band2.addLine(to: CGPoint(x: 342, y: 200))
        band2.addLine(to: CGPoint(x: 0, y: 200))
        band2.close()
        band2.apply(scale)
        band2Layer.path = band2.cgPath
        band2Layer.frame = bounds
        // 数据区与折线。
        let points = (0..<12).map { point(at: $0, maxValue: maxValue, scaleX: scaleX, scaleY: scaleY) }
        let area = UIBezierPath()
        if let first = points.first {
            area.move(to: first)
            for point in points.dropFirst() { area.addLine(to: point) }
            area.addLine(to: CGPoint(x: 326 * scaleX, y: 200 * scaleY))
            area.addLine(to: CGPoint(x: 16 * scaleX, y: 200 * scaleY))
            area.close()
        }
        areaLayer.path = area.cgPath
        areaLayer.frame = bounds
        let line = UIBezierPath()
        if let first = points.first {
            line.move(to: first)
            for point in points.dropFirst() { line.addLine(to: point) }
        }
        lineLayer.path = line.cgPath
        lineLayer.frame = bounds
        // 圆点：最佳月 r6.5 橙填，其余 r4.5 纸填、橙描边 2.5。
        for layer in dotLayers { layer.removeFromSuperlayer() }
        dotLayers = []
        for (index, point) in points.enumerated() {
            let isBest = values[index] == maxValue && maxValue > 0
            let dot = CAShapeLayer()
            dot.path = UIBezierPath(arcCenter: point, radius: isBest ? 6.5 : 4.5, startAngle: 0, endAngle: CGFloat.pi * 2, clockwise: true).cgPath
            dot.fillColor = (isBest ? AnnualReportPalette.orange : AnnualReportPalette.paper).cgColor
            dot.strokeColor = AnnualReportPalette.orange.cgColor
            dot.lineWidth = 2.5
            dot.opacity = (hasAnimated || reduceMotion) ? 1 : 0
            dot.name = isBest ? "best" : "normal"
            dot.frame = bounds
            layer.addSublayer(dot)
            dotLayers.append(dot)
        }
        if reduceMotion || hasAnimated {
            lineLayer.strokeEnd = 1
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) else { return }
        band1Layer.fillColor = AnnualReportPalette.paleGold.withAlphaComponent(0.65).cgColor
        band2Layer.fillColor = AnnualReportPalette.peach.withAlphaComponent(0.55).cgColor
        areaLayer.fillColor = AnnualReportPalette.orangeLight.withAlphaComponent(0.14).cgColor
        for dot in dotLayers {
            dot.fillColor = (dot.name == "best" ? AnnualReportPalette.orange : AnnualReportPalette.paper).cgColor
            dot.strokeColor = AnnualReportPalette.orange.cgColor
        }
    }

    /// 入场：折线 1.4s 描边（0.15s 延迟）＋圆点依次淡入；减动效直接到终态。
    func animateIn() {
        guard !reduceMotion else { return }
        hasAnimated = true
        lineLayer.strokeEnd = 1
        let draw = CABasicAnimation(keyPath: "strokeEnd")
        draw.fromValue = 0
        draw.toValue = 1
        draw.duration = AnnualReportMetrics.lineDrawDuration
        draw.beginTime = CACurrentMediaTime() + AnnualReportMetrics.lineDrawDelay
        draw.fillMode = .backwards
        lineLayer.add(draw, forKey: "annualReportLineDraw")
        for (index, dot) in dotLayers.enumerated() {
            dot.opacity = 1
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = 0.3
            fade.beginTime = CACurrentMediaTime() + AnnualReportMetrics.lineDrawDelay + Double(index) * 0.04
            fade.fillMode = .backwards
            dot.add(fade, forKey: "annualReportDotFade")
        }
    }
}

/// P4 点阵年历卡：米白底＋描边＋圆角 14＋投影；365 点按当天篇数分档
/// （0 空、1 f1、2 f2、3 f3、4+ f4），按列错峰淡入。
final class DotGridView: UIView {
    private let dayCounts: [Int: Int]
    private let daysInYear: Int
    private var dots: [UIView] = []
    private var heightConstraint: NSLayoutConstraint?
    /// 减动效用时现读，不在出生时定死。
    private var reduceMotion: Bool { !BearyMotion.animated(true) }

    init(dayOfYearCounts: [Int: Int], daysInYear: Int) {
        self.dayCounts = dayOfYearCounts
        self.daysInYear = daysInYear
        super.init(frame: .zero)
        backgroundColor = AnnualReportPalette.card
        layer.borderWidth = 1
        layer.borderColor = AnnualReportPalette.dotCardBorder.cgColor
        layer.cornerRadius = AnnualReportMetrics.dotCardRadius
        layer.shadowColor = BearyShadow.annualCardShadowColor
        layer.shadowOpacity = 0.08
        layer.shadowRadius = 9
        layer.shadowOffset = CGSize(width: 0, height: 6)
        isUserInteractionEnabled = false
        // 审查批2-33：点阵图读屏报结论句（写了几天／全年几天），点子不逐个读。
        isAccessibilityElement = true
        accessibilityLabel = String(format: NSLocalizedString("annual_report.chart_dot_label", comment: ""), dayCounts.values.filter { $0 > 0 }.count, daysInYear)
        for day in 1...daysInYear {
            let count = dayCounts[day] ?? 0
            let dot = UIView()
            dot.backgroundColor = color(for: count)
            dot.alpha = 0
            addSubview(dot)
            dots.append(dot)
        }
        let constraint = heightAnchor.constraint(equalToConstant: 0)
        constraint.isActive = true
        heightConstraint = constraint
        NotificationCenter.default.addObserver(self, selector: #selector(reduceMotionChanged), name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    /// 页面开着开减动效：错峰淡入即时停、全部显现。
    @objc private func reduceMotionChanged() {
        guard reduceMotion else { return }
        for dot in dots { dot.layer.removeAllAnimations(); dot.alpha = 1 }
    }

    required init?(coder: NSCoder) { return nil }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) else { return }
        layer.borderColor = AnnualReportPalette.dotCardBorder.cgColor
    }

    private func color(for count: Int) -> UIColor {
        switch count {
        case 0: return AnnualReportPalette.emptyBorder
        case 1: return AnnualReportPalette.peach
        case 2: return AnnualReportPalette.orangeLight
        case 3: return AnnualReportPalette.orange
        default: return AnnualReportPalette.clay
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let columns = AnnualReportMetrics.dotColumns
        let gap = AnnualReportMetrics.dotGap
        let innerWidth = bounds.width - AnnualReportMetrics.dotCardSidePadding * 2
        let dotSize = (innerWidth - CGFloat(columns - 1) * gap) / CGFloat(columns)
        guard dotSize > 0 else { return }
        let rows = (daysInYear + columns - 1) / columns
        let totalHeight = AnnualReportMetrics.dotCardTopPadding
            + CGFloat(rows) * dotSize + CGFloat(max(rows - 1, 0)) * gap
            + AnnualReportMetrics.dotCardBottomPadding
        if let constraint = heightConstraint, abs(constraint.constant - totalHeight) > 0.5 {
            constraint.constant = totalHeight
        }
        for (index, dot) in dots.enumerated() {
            let column = index % columns
            let row = index / columns
            dot.frame = CGRect(
                x: AnnualReportMetrics.dotCardSidePadding + CGFloat(column) * (dotSize + gap),
                y: AnnualReportMetrics.dotCardTopPadding + CGFloat(row) * (dotSize + gap),
                width: dotSize, height: dotSize
            )
            dot.layer.cornerRadius = dotSize / 2
        }
    }

    /// 入场：按列错峰淡入（列号 × 12ms）；减动效直接显现。
    func animateIn() {
        if reduceMotion {
            for dot in dots { dot.alpha = 1 }
            return
        }
        for (index, dot) in dots.enumerated() {
            let column = index % AnnualReportMetrics.dotColumns
            UIView.animate(withDuration: AnnualReportMetrics.dotFadeDuration, delay: Double(column) * AnnualReportMetrics.dotStagger, options: [.curveEaseOut], animations: {
                dot.alpha = 1
            }, completion: nil)
        }
    }
}

/// 小熊裁切图（LogoHorizontal 资产，620×220 大写 Beary；裁 (30,10,189,204)，
//  按实际像素宽换算；静态缓存一次）。
enum BearImage {
    static let image: UIImage? = {
        guard let source = UIImage(named: "LogoHorizontal"), let cg = source.cgImage else { return nil }
        let scale = CGFloat(cg.width) / 620
        let crop = CGRect(x: 30 * scale, y: 10 * scale, width: 189 * scale, height: 204 * scale)
        guard let cropped = cg.cropping(to: crop) else { return nil }
        return UIImage(cgImage: cropped, scale: source.scale, orientation: .up)
    }()
}

/// 数字滚动（count-up，1.1s ease-out cubic，千分位 en-US 分隔）。
final class CountUpAnimator {
    private let label: UILabel
    private let target: Int
    private let duration: TimeInterval
    private var displayLink: CADisplayLink?
    private var startTime: CFTimeInterval = 0
    private let countUnitLabel: UILabel?
    private let countUnitKey: AnnualReportCountCopy.Key?
    private var lastUnitWasSingular: Bool?
    // 不走 BearyFormatters：此处写死 en_US 分组，与默认 locale 版不等价；
    // 已是类内 static 共享，保留原样。
    private static let formatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.numberStyle = .decimal
        return formatter
    }()

    init(label: UILabel, target: Int, duration: TimeInterval = AnnualReportMetrics.countUpDuration,
         unitLabel: UILabel? = nil, unitKey: AnnualReportCountCopy.Key? = nil) {
        self.label = label
        self.target = target
        self.duration = duration
        self.countUnitLabel = unitLabel
        self.countUnitKey = unitKey
        if let key = unitKey {
            unitLabel?.accessibilityLabel = AnnualReportCountCopy.text(key, count: target)
        }
        // 审查批2-32：读屏 label／value 恒为终值，滚动中间值不被读到。
        label.accessibilityLabel = Self.grouped(target)
        label.accessibilityValue = Self.grouped(target)
        NotificationCenter.default.addObserver(self, selector: #selector(reduceMotionChanged), name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    @objc private func reduceMotionChanged() {
        if !BearyMotion.animated(true) { stop() }
    }

    func start() {
        stop()
        label.accessibilityValue = Self.grouped(target)
        // 审查批2-32：减动效直设终值，不滚动。
        guard BearyMotion.animated(true) else {
            setDisplayedValue(target)
            return
        }
        setDisplayedValue(0)
        startTime = CACurrentMediaTime()
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        // count-up 限 30fps（18 新轻微 3）：数字滚动视觉无差，省逐帧格式化。
        link.preferredFramesPerSecond = 30
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    func stop() {
        displayLink?.invalidate()
        displayLink = nil
        // 停在半途直设终值，不残留滚动中间值（start 会先 stop 再归零重滚，不受影响）。
        setDisplayedValue(target)
    }

    @objc private func tick(_ link: CADisplayLink) {
        let elapsed = CACurrentMediaTime() - startTime
        let progress = (elapsed / duration).clampedToUnit
        let eased = 1 - pow(1 - progress, 3)
        setDisplayedValue(Int((Double(target) * eased).rounded()))
        if progress >= 1 { stop() }
    }

    private func setDisplayedValue(_ value: Int) {
        label.text = Self.grouped(value)
        let singular = value == 1
        if let unitLabel = countUnitLabel, let key = countUnitKey, lastUnitWasSingular != singular {
            unitLabel.text = AnnualReportCountCopy.text(key, count: value)
            lastUnitWasSingular = singular
        }
    }

    /// 千分位分组字符串（与 count-up 终态一致的 en-US 格式）。
    static func grouped(_ value: Int) -> String {
        formatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }
}

/// 浮动动画（bob 2.6s：上下 7px＋旋转 ±4°，循环；additive，不改动视图原位置）。
func bobAnimation(stagger: TimeInterval) -> CAAnimationGroup {
    let move = CABasicAnimation(keyPath: "position.y")
    move.fromValue = 0
    move.toValue = -AnnualReportMetrics.bobLift
    move.duration = AnnualReportMetrics.bobDuration / 2
    move.autoreverses = true
    move.isAdditive = true
    move.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
    let rotate = CABasicAnimation(keyPath: "transform.rotation.z")
    rotate.fromValue = -AnnualReportMetrics.bobRotation * CGFloat.pi / 180
    rotate.toValue = AnnualReportMetrics.bobRotation * CGFloat.pi / 180
    rotate.duration = AnnualReportMetrics.bobDuration / 2
    rotate.autoreverses = true
    rotate.isAdditive = true
    rotate.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
    let group = CAAnimationGroup()
    group.animations = [move, rotate]
    group.duration = AnnualReportMetrics.bobDuration
    group.repeatCount = .infinity
    group.beginTime = CACurrentMediaTime() + stagger
    group.fillMode = .backwards
    return group
}

// MARK: - 建页小件

/// 和纸胶带（92×22，卡片顶 -11 居中，转 -2°，底色浅橙 55%，左右白虚线边，投影）。
final class TapeView: UIView {
    private let edgeLayer = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = AnnualReportPalette.orangeLight.withAlphaComponent(0.55)
        layer.shadowColor = BearyShadow.annualCardShadowColor
        layer.shadowOpacity = 0.14
        layer.shadowRadius = 2.5
        layer.shadowOffset = CGSize(width: 0, height: 2)
        edgeLayer.strokeColor = UIColor.white.withAlphaComponent(0.65).cgColor
        edgeLayer.lineWidth = 1
        edgeLayer.lineDashPattern = [4, 3]
        edgeLayer.fillColor = UIColor.clear.cgColor
        layer.addSublayer(edgeLayer)
        transform = CGAffineTransform(rotationAngle: -2 * CGFloat.pi / 180)
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { return nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        edgeLayer.frame = bounds
        let path = UIBezierPath()
        path.move(to: CGPoint(x: 1, y: 0))
        path.addLine(to: CGPoint(x: 1, y: bounds.height))
        path.move(to: CGPoint(x: bounds.width - 1, y: 0))
        path.addLine(to: CGPoint(x: bounds.width - 1, y: bounds.height))
        edgeLayer.path = path.cgPath
    }
}

/// 虚线横线（票根中间行两侧，1.5px 虚线 #D8C9AE）。
final class DashedLineView: UIView {
    private let shapeLayer = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        shapeLayer.strokeColor = UIColor(red: 216 / 255, green: 201 / 255, blue: 174 / 255, alpha: 1).cgColor
        shapeLayer.lineWidth = 1.5
        shapeLayer.lineDashPattern = [5, 4]
        shapeLayer.fillColor = UIColor.clear.cgColor
        layer.addSublayer(shapeLayer)
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { return nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        shapeLayer.frame = bounds
        let path = UIBezierPath()
        path.move(to: CGPoint(x: 0, y: bounds.height / 2))
        path.addLine(to: CGPoint(x: bounds.width, y: bounds.height / 2))
        shapeLayer.path = path.cgPath
    }
}

// MARK: - 报告小视图（柱形／刻度条／chips 流式布局／虚线边框／轨道／渐变填充／胶囊字）

/// 审查批2-33：进度段 adjustable 页码元素（VO 上下滑翻页）。
final class AnnualReportPageControlView: UIStackView {
    var onIncrement: (() -> Void)?
    var onDecrement: (() -> Void)?
    override func accessibilityIncrement() { onIncrement?() }
    override func accessibilityDecrement() { onDecrement?() }
}

/// 柱形（上圆角 7、下圆角 3；小时条上 4 下 2）：CAShapeLayer 路径随 bounds 走。
final class BarView: UIView {
    private let shapeLayer = CAShapeLayer()
    private let fillColor: UIColor
    private let topRadius: CGFloat
    private let bottomRadius: CGFloat

    init(color: UIColor, topRadius: CGFloat, bottomRadius: CGFloat) {
        self.fillColor = color
        self.topRadius = topRadius
        self.bottomRadius = bottomRadius
        super.init(frame: .zero)
        shapeLayer.fillColor = color.cgColor
        layer.addSublayer(shapeLayer)
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { return nil }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) else { return }
        shapeLayer.fillColor = fillColor.resolvedColor(with: traitCollection).cgColor
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        shapeLayer.frame = bounds
        shapeLayer.path = unevenRoundedRectPath(
            in: bounds,
            topLeft: CGSize(width: topRadius, height: topRadius),
            topRight: CGSize(width: topRadius, height: topRadius),
            bottomRight: CGSize(width: bottomRadius, height: bottomRadius),
            bottomLeft: CGSize(width: bottomRadius, height: bottomRadius)
        )
    }
}

/// 刻度条（书页装饰）：条数随宽自适应、封顶 60；高 12–34 确定性伪随机；
/// 底色浅橙，每 3 条主橙、每 5 条蜜桃。
final class TicksView: UIView {
    private var builtWidth: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { return nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        // 宽变化（旋转/分屏/宽屏上限）按新宽重排，不锁首次布局的根数。
        guard bounds.width > 0, abs(bounds.width - builtWidth) > AnnualReportMetrics.tickWidth + AnnualReportMetrics.tickGap else { return }
        builtWidth = bounds.width
        for subview in subviews { subview.removeFromSuperview() }
        let count = min(Int((bounds.width + AnnualReportMetrics.tickGap) / (AnnualReportMetrics.tickWidth + AnnualReportMetrics.tickGap)), 60)
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .horizontal
        stack.alignment = .bottom
        stack.spacing = AnnualReportMetrics.tickGap
        addSubview(stack)
        // 只钉左不钉右：bar 定宽总和若两边钉满 ticks，会反钉整列宽
        // （宽屏 60 根封顶时列被钉成 461 而非 600）。
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
        ])
        for index in 0..<count {
            let height = 12 + CGFloat((index * 37) % 23)
            let bar = UIView()
            bar.translatesAutoresizingMaskIntoConstraints = false
            if (index + 1) % 5 == 0 {
                bar.backgroundColor = AnnualReportPalette.peach
            } else if (index + 1) % 3 == 0 {
                bar.backgroundColor = AnnualReportPalette.orange
            } else {
                bar.backgroundColor = AnnualReportPalette.orangeLight
            }
            bar.layer.cornerRadius = 2
            NSLayoutConstraint.activate([
                bar.widthAnchor.constraint(equalToConstant: AnnualReportMetrics.tickWidth),
                bar.heightAnchor.constraint(equalToConstant: height),
            ])
            stack.addArrangedSubview(bar)
        }
    }
}

/// 单个城市 chip（白底胶囊、描边、投影、17 bold）。
private final class ChipView: UIView {
    init(text: String) {
        super.init(frame: .zero)
        backgroundColor = AnnualReportPalette.card
        layer.borderWidth = 1
        layer.borderColor = AnnualReportPalette.cardBorder.cgColor
        layer.cornerRadius = 999
        layer.shadowColor = BearyShadow.annualCardShadowColor
        layer.shadowOpacity = 0.10
        layer.shadowRadius = 4
        layer.shadowOffset = CGSize(width: 0, height: 3)
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = BearyDynamicType.annualReportChipFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = AnnualReportPalette.ink
        label.text = text
        addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor, constant: BearySpace.compactInset),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -BearySpace.compactInset),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
        ])
    }

    required init?(coder: NSCoder) { return nil }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) else { return }
        layer.borderColor = AnnualReportPalette.cardBorder.resolvedColor(with: traitCollection).cgColor
    }
}

/// chips 流式布局（多行换行，行间距与列间距均为 10）。
final class ChipFlowView: UIView {
    private var chips: [ChipView] = []
    private var computedHeight: CGFloat = 0

    func addChip(_ text: String) {
        let chip = ChipView(text: text)
        chip.translatesAutoresizingMaskIntoConstraints = false
        addSubview(chip)
        chips.append(chip)
        invalidateIntrinsicContentSize()
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: computedHeight)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for chip in chips {
            let size = chip.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
            if x > 0, x + size.width > bounds.width {
                x = 0
                y += rowHeight + AnnualReportMetrics.chipGap
                rowHeight = 0
            }
            chip.frame = CGRect(x: x, y: y, width: size.width, height: size.height)
            x += size.width + AnnualReportMetrics.chipGap
            rowHeight = max(rowHeight, size.height)
        }
        let total = chips.isEmpty ? 0 : y + rowHeight
        if abs(total - computedHeight) > 0.5 {
            computedHeight = total
            invalidateIntrinsicContentSize()
        }
    }
}


/// 月亮虚线轨道（150×76 椭圆、1.5px 虚线、倾斜 -16°）。
final class OrbitView: UIView {
    private let shapeLayer = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        shapeLayer.fillColor = UIColor.clear.cgColor
        shapeLayer.strokeColor = UIColor(red: 242 / 255, green: 166 / 255, blue: 94 / 255, alpha: 0.55).cgColor
        shapeLayer.lineWidth = 1.5
        shapeLayer.lineDashPattern = [5, 4]
        layer.addSublayer(shapeLayer)
        transform = CGAffineTransform(rotationAngle: -16 * CGFloat.pi / 180)
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { return nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        shapeLayer.frame = bounds
        shapeLayer.path = UIBezierPath(ovalIn: bounds).cgPath
    }
}

/// 纸面渐隐：透明 → 纸色，盖在锁定影下段，影融进纸面。
/// 动态色在 trait 变化时重解析，深浅切换不留旧色带。
final class AnnualPaperFadeView: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        applyColors()
    }
    required init?(coder: NSCoder) { return nil }
    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            applyColors()
        }
    }
    private func applyColors() {
        guard let gradient = layer as? CAGradientLayer else { return }
        let paper = AnnualReportPalette.paper.resolvedColor(with: traitCollection)
        gradient.colors = [paper.withAlphaComponent(0).cgColor, paper.cgColor]
        gradient.startPoint = CGPoint(x: 0.5, y: 0)
        gradient.endPoint = CGPoint(x: 0.5, y: 1)
    }
}

/// 渐变填充（标签轨道用）：CAGradientLayer 作图层，渐变自动跟随视图尺寸。
final class GradientFillView: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }

    override init(frame: CGRect) {
        super.init(frame: frame)
        if let layer = self.layer as? CAGradientLayer {
            layer.colors = [AnnualReportPalette.orangeLight.cgColor, AnnualReportPalette.orange.cgColor]
            layer.startPoint = CGPoint(x: 0, y: 0.5)
            layer.endPoint = CGPoint(x: 1, y: 0.5)
            layer.masksToBounds = true
        }
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { return nil }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection),
              let layer = self.layer as? CAGradientLayer else { return }
        layer.colors = [AnnualReportPalette.orangeLight.resolvedColor(with: traitCollection).cgColor,
                        AnnualReportPalette.orange.resolvedColor(with: traitCollection).cgColor]
    }
}

/// 胶囊字（当季词用）：UILabel 自带内边距（左右 11、上下 3），边框与圆角由调用方配。
final class PillLabel: UILabel {
    override var intrinsicContentSize: CGSize {
        let size = super.intrinsicContentSize
        return CGSize(width: size.width + 22, height: size.height + 6)
    }

    override func drawText(in rect: CGRect) {
        super.drawText(in: rect.insetBy(dx: 11, dy: 3))
    }
}
