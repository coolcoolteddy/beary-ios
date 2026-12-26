import UIKit

/// 编辑器原有的一次性天气层。只持有当前动画与首次布局前的请求，不持有编辑器或正文。
@MainActor
final class BearyComposerWeatherIntro {
    private static let duration: CFTimeInterval = 1.9
    private static let paperWidth: CGFloat = 136
    // 与 BearyText 的九个公开键及三个历史键一致。moon 仅是夜间的资源名。
    private enum Kind: String {
        case sun, cloud, cloudy, rain, snow, fog, thunder, wind, night, drizzle, hail, overcast
    }
    private var requested: Kind?
    var pending: String? { requested?.rawValue }
    private(set) var scene: CALayer?

    func request(_ key: String?, offscreen: Bool) {
        cancel()
        guard !offscreen, let key else { return }
        requested = Kind(rawValue: key)
    }

    func cancel() {
        requested = nil
        guard let old = scene else { return }
        scene = nil
        old.removeFromSuperlayer()
        old.removeAllAnimations()
    }

    func finish(_ completed: CALayer) {
        guard scene === completed else { return }
        cancel()
    }

    func play(in stack: CALayer, below body: CALayer, frame: CGRect, hintWidth: CGFloat,
              empty: Bool, today: Bool, active: Bool, reduceMotion: Bool, constrained: Bool,
              rightToLeft: Bool, dark: Bool) {
        guard let key = requested else { return }
        requested = nil
        guard empty, today, active, !reduceMotion, !constrained, !rightToLeft,
              body.superlayer === stack, frame.height >= 120,
              frame.width >= hintWidth + 4 + Self.paperWidth else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let root = CALayer()
        root.frame = CGRect(origin: frame.origin, size: CGSize(width: frame.width, height: 120))
        root.masksToBounds = true
        root.opacity = 0
        let fadeMask = CAGradientLayer()
        fadeMask.frame = root.bounds
        let clear = UIColor.clear.cgColor
        let solid = UIColor.black.cgColor
        fadeMask.colors = [clear, solid, solid, clear]
        fadeMask.locations = [0, NSNumber(value: 13.0 / 120), 0.45, 1]
        root.mask = fadeMask
        stack.insertSublayer(root, below: body)
        scene = root

        // 右对齐到实际正文边缘。宽屏不拉伸，窄屏不挤动正文。
        let paper = CALayer()
        paper.frame = CGRect(x: frame.width - Self.paperWidth, y: 0, width: Self.paperWidth, height: 120)
        paper.masksToBounds = true
        let edge = CAGradientLayer()
        edge.frame = paper.bounds
        edge.startPoint = CGPoint(x: 0, y: 0.5)
        edge.endPoint = CGPoint(x: 1, y: 0.5)
        edge.colors = [clear, solid, solid, clear]
        edge.locations = [0, NSNumber(value: 12.0 / 136), NSNumber(value: 126.0 / 136), 1]
        paper.mask = edge
        root.addSublayer(paper)

        CATransaction.setCompletionBlock { [weak self, weak root] in
            guard let root else { return }
            self?.finish(root)
        }
        paint(key, on: paper, dark: dark)
        envelope(root, peak: 1, from: 0, at: 0.152, until: 1.5, end: Self.duration)
        CATransaction.commit()
    }

    // 两段平滑淡入淡出，中间停留。模型值始终透明，结束后不会闪回。
    private func envelope(_ layer: CALayer, peak: CGFloat, from start: Double, at rise: Double,
                          until hold: Double, end: Double) {
        layer.opacity = 0
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.duration = Self.duration
        var times = [start, rise, hold, end]
        var values: [CGFloat] = [0, peak, peak, 0]
        if start > 0 { times.insert(0, at: 0); values.insert(0, at: 0) }
        if end < Self.duration { times.append(Self.duration); values.append(0) }
        fade.keyTimes = times.map { NSNumber(value: $0 / Self.duration) }
        fade.values = values.map { NSNumber(value: Double($0)) }
        let smooth = CAMediaTimingFunction(controlPoints: 1.0 / 3, 0, 2.0 / 3, 1)
        fade.timingFunctions = Array(repeating: smooth, count: times.count - 1)
        layer.add(fade, forKey: "fade")
    }

    // 仅在创建时采样轨迹。所有位移由 Core Animation 播放，无逐帧回调。
    private func move(_ layer: CALayer, from start: Double, span: Double,
                      point: (CGFloat) -> CGPoint) {
        let path = CAKeyframeAnimation(keyPath: "position")
        path.duration = Self.duration
        let steps = 20
        var times = [NSNumber]()
        var points = [NSValue]()
        for index in 0...steps {
            let time = Self.duration * Double(index) / Double(steps)
            let progress = CGFloat(min(1, max(0, (time - start) / span)))
            times.append(NSNumber(value: time / Self.duration))
            points.append(NSValue(cgPoint: point(progress)))
        }
        path.keyTimes = times
        path.values = points
        layer.position = point(1)
        layer.add(path, forKey: "drift")
    }

    // V4 的柔边函数 (1 - r²)⁵，局部径向渐变代替模糊滤镜或整屏位图。
    private func softSpot(on paper: CALayer, color: UIColor, width: CGFloat, height: CGFloat,
                          slanted: Bool = false) -> CALayer {
        let spot = CAGradientLayer()
        let radius = 3 * max(width, height)
        spot.bounds = CGRect(x: 0, y: 0, width: 2 * radius, height: 2 * radius)
        spot.type = .radial
        spot.startPoint = CGPoint(x: 0.5, y: 0.5)
        spot.endPoint = CGPoint(x: 1, y: 1)
        spot.colors = (0...12).map { i -> CGColor in
            let u = CGFloat(i) / 12
            let a = 1 - u * u
            return color.withAlphaComponent(a * a * a * a * a).cgColor
        }
        let sx = 3 * width / radius
        let sy = 3 * height / radius
        if slanted {
            // 将预览斜光的局部坐标 (x + 0.96y, y - 0.5x) 反变换回纸面。
            spot.setAffineTransform(CGAffineTransform(a: sx / 1.48, b: 0.5 * sx / 1.48,
                                                     c: -0.96 * sy / 1.48, d: sy / 1.48, tx: 0, ty: 0))
        } else {
            spot.setAffineTransform(CGAffineTransform(scaleX: sx, y: sy))
        }
        paper.addSublayer(spot)
        return spot
    }

    private func paint(_ key: Kind, on paper: CALayer, dark: Bool) {
        let ink = dark ? UIColor(red: 169/255, green: 199/255, blue: 216/255, alpha: 1)
                       : UIColor(red: 88/255, green: 128/255, blue: 152/255, alpha: 1)
        let strength: CGFloat = dark ? 0.72 : 1

        // 同一纸边上的软光、云影、风丝与星点。尺寸为柔边尺度，位移以 pt 计。
        func trace(_ x: CGFloat, _ y: CGFloat, width: CGFloat, height: CGFloat,
                   dx: CGFloat, dy: CGFloat, peak: CGFloat, delay: Double, slope: CGFloat = 0) {
            let layer = softSpot(on: paper, color: ink, width: width, height: height)
            if slope != 0 {
                var transform = layer.affineTransform()
                transform.b = slope * transform.a
                layer.setAffineTransform(transform)
            }
            move(layer, from: delay, span: 1.84 - delay) { p in
                let u = p * p * (3 - 2 * p)
                return CGPoint(x: x + dx * u, y: y + dy * u)
            }
            envelope(layer, peak: peak * strength, from: delay, at: delay + 0.62,
                     until: 1.08 + delay * 0.5, end: 1.84)
        }
        switch key {
        case .sun:
            sunlight(on: paper, dark: dark)
        case .cloud:
            trace(107, 31, width: 17, height: 8, dx: -14, dy: 2, peak: 0.084, delay: 0)
            trace(73, 46, width: 23, height: 6, dx: -9, dy: 1, peak: 0.053, delay: 0.19)
        case .cloudy:
            trace(96, 37, width: 27, height: 18, dx: -4, dy: 4, peak: 0.061, delay: 0.04)
        case .rain:
            rain(on: paper, color: ink, strength: strength)
        case .snow:
            snow(on: paper, dark: dark)
        case .fog:
            trace(69, 43, width: 30, height: 3.8, dx: 10, dy: -2, peak: 0.069, delay: 0)
            trace(104, 57, width: 24, height: 5, dx: -8, dy: -3, peak: 0.082, delay: 0.17)
        case .thunder:
            // 远光只缓慢起落一次，无闪白、脉冲或反复明灭。
            trace(96, 24, width: 22, height: 12, dx: -6, dy: 4, peak: 0.082, delay: 0.08)
            let shower: [Stroke] = [
                (105, 15, 15, 61, 0.49, 0.06, 1.01, 0.22), (64, 30, 12, 49, 0.46, 0.32, 1.02, 0.18),
                (120, 24, 17, 56, 0.51, 0.54, 1.13, 0.21), (87, 10, 14, 60, 0.46, 0.81, 1.02, 0.20)
            ]
            streaks(shower, on: paper, color: ink, strength: strength)
        case .wind:
            trace(48, 48, width: 19, height: 0.83, dx: 43, dy: -7, peak: 0.119, delay: 0, slope: -0.16)
            trace(70, 55, width: 13, height: 0.65, dx: 39, dy: -5, peak: 0.098, delay: 0.25, slope: -0.13)
        case .night:
            trace(104, 24, width: 1.24, height: 1.24, dx: -1, dy: 1, peak: 0.25, delay: 0)
            trace(63, 44, width: 0.94, height: 0.94, dx: -1, dy: 1, peak: 0.20, delay: 0.19)
            trace(96, 61, width: 0.81, height: 0.81, dx: -1, dy: 1, peak: 0.16, delay: 0.37)
        case .drizzle:
            let mist: [Stroke] = [
                (90, 15, 9, 41, 0.40, 0.04, 1.19, 0.17), (119, 25, 8, 44, 0.37, 0.32, 1.32, 0.16),
                (60, 32, 7, 38, 0.39, 0.64, 1.19, 0.15)
            ]
            streaks(mist, on: paper, color: ink, strength: strength)
        case .hail:
            let pellets: [(CGFloat, CGFloat, CGFloat, Double)] = [
                (98, 14, 1.05, 0.03), (58, 28, 0.94, 0.32), (118, 22, 1.14, 0.63), (79, 19, 0.98, 0.95)
            ]
            for (x, y, radius, start) in pellets {
                let dot = softSpot(on: paper, color: ink, width: radius, height: radius)
                move(dot, from: start, span: 0.89) { p in
                    CGPoint(x: x - 6 * p, y: y + 56 * p * (0.62 + 0.38 * p))
                }
                envelope(dot, peak: 0.23 * strength, from: start, at: start + 0.24,
                         until: start + 0.61, end: start + 0.89)
            }
        case .overcast:
            trace(95, 27, width: 31, height: 12, dx: -5, dy: 3, peak: 0.083, delay: 0)
            trace(81, 45, width: 25, height: 10, dx: -4, dy: 3, peak: 0.046, delay: 0.14)
        }
    }

    private func sunlight(on paper: CALayer, dark: Bool) {
        let color = dark ? UIColor(red: 244/255, green: 197/255, blue: 126/255, alpha: 1)
                         : UIColor(red: 239/255, green: 181/255, blue: 82/255, alpha: 1)
        let strength: CGFloat = dark ? 0.51 : 1
        func drift(_ layer: CALayer, _ dx: CGFloat, _ dy: CGFloat, dust: Bool = false) {
            move(layer, from: 0.03, span: 1.83) { progress in
                let u = progress * progress * (3 - 2 * progress)
                let travelX: CGFloat = dust ? -5 : -12
                let travelY: CGFloat = dust ? -9 : 13
                return CGPoint(x: 110 + dx + travelX * u, y: 26 + dy + travelY * u)
            }
        }
        let beam = softSpot(on: paper, color: color, width: 9.3, height: 33, slanted: true)
        drift(beam, 0, 0)
        envelope(beam, peak: 0.112 * strength, from: 0, at: 0.63, until: 1.03, end: 1.84)
        let rim = softSpot(on: paper, color: color, width: 4, height: 24, slanted: true)
        drift(rim, 23 / 1.48, 11.5 / 1.48)
        envelope(rim, peak: 0.048 * strength, from: 0.15, at: 0.75, until: 0.92, end: 1.68)
        let halo = softSpot(on: paper, color: color, width: 22, height: 20)
        drift(halo, 4, -9)
        envelope(halo, peak: 0.033 * strength, from: 0.07, at: 0.85, until: 1.1, end: 1.8)
        let motes: [(CGFloat, CGFloat, CGFloat, Double)] = [(-26, 12, 1.05, 0.23), (7, 27, 0.72, 0.51)]
        for (dx, dy, radius, start) in motes {
            let mote = softSpot(on: paper, color: color, width: radius, height: radius)
            drift(mote, dx, dy, dust: true)
            envelope(mote, peak: 0.27 * strength, from: start, at: start + 0.49, until: start + 0.62, end: start + 1.23)
        }
    }

    private typealias Stroke = (CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, Double, Double, CGFloat)

    private func rain(on paper: CALayer, color: UIColor, strength: CGFloat) {
        // 起点、长度、落差、半宽、延时、时长、峰值。六笔细雨错时落下。
        let strokes: [Stroke] = [
            (102, 10, 16, 62, 0.52, 0.025, 0.92, 0.25), (59, 22, 12, 58, 0.48, 0.16, 1.09, 0.18),
            (126, 27, 17, 53, 0.59, 0.32, 1.20, 0.26), (88, 12, 18, 64, 0.52, 0.55, 1.20, 0.24),
            (37, 39, 10, 46, 0.50, 0.69, 1.08, 0.16), (113, 12, 13, 57, 0.45, 0.91, 0.92, 0.23)
        ]
        streaks(strokes, on: paper, color: color, strength: strength)
        let drops: [(CGFloat, CGFloat, Double)] = [(88, 63, 0.83), (46, 72, 1.10), (114, 73, 1.34)]
        for (x, y, start) in drops {
            let dot = softSpot(on: paper, color: color, width: 3.64, height: 3.64)
            dot.position = CGPoint(x: x, y: y)
            let spread = CAKeyframeAnimation(keyPath: "transform")
            spread.duration = Self.duration
            let small = NSValue(caTransform3D: CATransform3DMakeScale(0.69 / 3.64, 0.63 / 3.64, 1))
            let large = NSValue(caTransform3D: CATransform3DMakeScale(1, 1.86 / 3.64, 1))
            spread.values = [small, small, large, large]
            spread.keyTimes = [0, NSNumber(value: start / Self.duration), NSNumber(value: (start + 0.55) / Self.duration), 1]
            dot.add(spread, forKey: "spread")
            envelope(dot, peak: 0.235 * strength, from: start, at: start + 0.077,
                     until: start + 0.1265, end: start + 0.55)
        }
    }

    private func streaks(_ strokes: [Stroke], on paper: CALayer, color: UIColor, strength: CGFloat) {
        for (x, y, length, fall, radius, start, span, alpha) in strokes {
            let line = CAGradientLayer()
            line.bounds = CGRect(x: 0, y: 0, width: radius * 3.1, height: length * 1.06)
            line.anchorPoint = CGPoint(x: 0.5, y: 1 / 1.06)
            line.setAffineTransform(CGAffineTransform(a: 1, b: 0, c: -0.26, d: 1, tx: 0, ty: 0))
            line.startPoint = CGPoint(x: 0, y: 0.5)
            line.endPoint = CGPoint(x: 1, y: 0.5)
            line.colors = [CGFloat(0), 0.65, 1, 0.65, 0].map { color.withAlphaComponent($0).cgColor }
            let tip = CAGradientLayer()
            tip.frame = line.bounds
            tip.locations = [0, 0.21, 0.41, 0.62, 0.82, 0.88, 1]
            tip.colors = [CGFloat(0), 0.16, 0.5, 0.84, 1, 1, 0].map { UIColor.black.withAlphaComponent($0).cgColor }
            line.mask = tip
            paper.addSublayer(line)
            move(line, from: start, span: span) { p in
                let distance = fall * p * (0.83 + 0.17 * p)
                return CGPoint(x: x - 0.26 * distance, y: y + distance)
            }
            envelope(line, peak: alpha * strength, from: start, at: start + 0.29 * span,
                     until: start + 0.69 * span, end: start + span)
        }
    }

    private func snow(on paper: CALayer, dark: Bool) {
        let color = dark ? UIColor(red: 184/255, green: 206/255, blue: 220/255, alpha: 1)
                         : UIColor(red: 103/255, green: 133/255, blue: 155/255, alpha: 1)
        let flakes: [(CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, Double, Double, CGFloat)] = [
            (68, 14, 7, 46, 1.30, 0.02, 1.68, 0.255),
            (108, 21, 8.6, 49, 1.63, 0.18, 1.72, 0.26),
            (37, 39, 5.1, 36, 1.08, 0.45, 1.35, 0.235)
        ]
        for (x, y, sway, fall, radius, start, span, alpha) in flakes {
            let flake = CALayer()
            flake.bounds = CGRect(x: -12, y: -12, width: 24, height: 24)
            paper.addSublayer(flake)
            let core = softSpot(on: flake, color: color, width: radius, height: radius * 0.94)
            core.opacity = 0.88
            let fringe = softSpot(on: flake, color: color, width: radius * 2.2, height: radius * 2.2)
            fringe.opacity = 0.12
            move(flake, from: start, span: span) { p in
                let phase = CGFloat.pi * (1.4 * p + CGFloat(start) * 3)
                return CGPoint(x: x - 10 * p + sway * sin(phase), y: y + fall * p * (0.76 + 0.24 * p))
            }
            envelope(flake, peak: alpha * (dark ? 0.8 : 1), from: start, at: start + 0.35 * span,
                     until: start + 0.60 * span, end: start + span)
        }
    }
}
