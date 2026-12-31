import UIKit
import CoreMotion
import ImageIO

private struct QuietArt {
    struct Part: Decodable {
        let name, file: String
        let src, dest: [CGFloat]
        let depth: CGFloat
    }
    struct Scene: Decodable { let layers: [Part] }
    struct Catalog: Decodable { let scenes: [String: Scene] }

    static let queue = DispatchQueue(label: "beary.today.paper", qos: .userInitiated)
    let id: String
    let pieces: [(Part, CGImage)]
    let edge: CGImage

    static func read(_ id: String) -> QuietArt? {
        guard let root = Bundle.main.resourceURL?.appendingPathComponent("QuietMotion"),
              let data = FileManager.default.contents(atPath: root.appendingPathComponent("manifest.json").path),
              let scene = (try? JSONDecoder().decode(Catalog.self, from: data))?.scenes[id] else { return nil }
        var files = [String: CGImage]()
        func image(_ path: String) -> CGImage? {
            if let cached = files[path] { return cached }
            let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
            guard let source = CGImageSourceCreateWithURL(root.appendingPathComponent(path) as CFURL, nil),
                  let decoded = CGImageSourceCreateImageAtIndex(source, 0, options) else { return nil }
            files[path] = decoded
            return decoded
        }
        guard let edge = image("A.png") else { return nil }
        var parts = [(Part, CGImage)]()
        for part in scene.layers {
            let s = part.src
            guard s.count == 4, part.dest.count == 4,
                  let tile = image(part.file)?.cropping(to: CGRect(x: s[0], y: s[1], width: s[2], height: s[3])) else { return nil }
            parts.append((part, tile))
        }
        return QuietArt(id: id, pieces: parts, edge: edge)
    }
}

final class QuietLandscape: UIView {
    private var art: QuietArt?
    private var requested = ""
    private var generation = 0
    private let motion = CMMotionManager()
    private var baseline: CGPoint?
    private var orientation = UIInterfaceOrientation.unknown
    private var link: CADisplayLink?
    private var target = CGPoint.zero
    private var offset = CGPoint.zero
    private var started: CFTimeInterval = -.infinity
    private var last: CFTimeInterval = 0
    private var direction: CGFloat = 0
    private var armed = true
    var visible = false { didSet { if visible != oldValue { refresh() } } }
    #if DEBUG && targetEnvironment(simulator)
    var loaded: ((String, [String]) -> Void)?
    #endif

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        contentMode = .redraw
        accessibilityTraits = .image
        for name in BearyMotion.persistentAnimationGateNotifications {
            NotificationCenter.default.addObserver(self, selector: #selector(motionPolicyChanged(_:)), name: name, object: nil)
        }
    }

    required init?(coder: NSCoder) { nil }

    func show(_ id: String) {
        if requested == id {
            if art?.id == id { report() }
            return
        }
        requested = id
        generation += 1
        let stamp = generation
        QuietArt.queue.async { [weak self] in
            let result = autoreleasepool { QuietArt.read(id) }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == stamp else { return }
                guard let result else { self.requested = ""; return }
                let change = {
                    self.art = result
                    self.accessibilityLabel = BearyProfileViewController.FestivalTheme(rawValue: id)?.title
                    self.isAccessibilityElement = true
                    self.refresh()
                    self.layer.displayIfNeeded()
                }
                if self.visible && self.art != nil && !UIAccessibility.isReduceMotionEnabled {
                    BearyMotion.crossfade(self, duration: BearyMotion.screen, changes: change)
                } else { change() }
                self.report()
            }
        }
    }

    private func report() {
        #if DEBUG && targetEnvironment(simulator)
        if let art, link == nil, !motion.isDeviceMotionActive {
            loaded?(art.id, art.pieces.map { $0.0.name })
        }
        #endif
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        refresh()
    }

    func recenter() {
        baseline = nil
        link?.invalidate()
        link = nil
        target = .zero
        offset = .zero
        started = -.infinity
        armed = true
        setNeedsDisplay()
    }

    @objc private func motionPolicyChanged(_ notification: Notification) { refresh() }

    private func refresh() {
        motion.stopDeviceMotionUpdates()
        recenter()
        guard visible, window != nil, art != nil, BearyMotion.allowsPersistentAnimation,
              motion.isDeviceMotionAvailable else { return }
        motion.deviceMotionUpdateInterval = 1.0 / 20
        motion.startDeviceMotionUpdates(to: .main) { [weak self] sample, _ in
            guard let sample else { return }
            MainActor.assumeIsolated { self?.accept(sample.gravity) }
        }
    }

    private func accept(_ g: CMAcceleration) {
        guard motion.isDeviceMotionActive, let current = window?.windowScene?.interfaceOrientation else { return }
        if current != orientation { recenter(); orientation = current }
        let point: CGPoint
        switch current {
        case .portraitUpsideDown: point = CGPoint(x: -g.x, y: g.y)
        case .landscapeLeft: point = CGPoint(x: -g.y, y: -g.x)
        case .landscapeRight: point = CGPoint(x: g.y, y: g.x)
        default: point = CGPoint(x: g.x, y: -g.y)
        }
        guard let baseline else { self.baseline = point; return }
        func response(_ value: CGFloat) -> CGFloat {
            (value < 0 ? -1 : 1) * min(1, max(0, (abs(value) - 0.06) / 0.94))
        }
        let next = CGPoint(x: response((point.x - baseline.x) / 0.40), y: response((point.y - baseline.y) / 0.36))
        guard next != target, next == .zero || abs(next.x - target.x) + abs(next.y - target.y) >= 0.009 else { return }
        target = next
        guard link == nil else { return }
        last = CACurrentMediaTime()
        let clock = CADisplayLink(target: self, selector: #selector(step))
        clock.preferredFramesPerSecond = 30
        clock.add(to: .main, forMode: .common)
        link = clock
    }

    @objc private func step() {
        let now = CACurrentMediaTime()
        let gain = CGFloat(1 - exp(-12 * min(0.05, now - last)))
        last = now
        func approach(_ from: CGFloat, _ to: CGFloat) -> CGFloat {
            abs(from - to) < 0.0004 ? to : from + gain * (to - from)
        }
        if abs(offset.x) < 0.07 && now - started > 2.3 { armed = true }
        offset = CGPoint(x: approach(offset.x, target.x), y: approach(offset.y, target.y))
        let id = art?.id ?? ""
        if armed && abs(offset.x) > 0.23 && ["japan", "spring", "christmas"].contains(id) {
            started = now
            direction = offset.x < 0 ? -1 : 1
            armed = false
        }
        setNeedsDisplay()
        if offset == target && now - started >= (id == "christmas" ? 2.35 : 1.6) {
            link?.invalidate()
            link = nil
        }
    }

    override func draw(_ rect: CGRect) {
        guard let art, let g = UIGraphicsGetCurrentContext() else { return }
        g.scaleBy(x: bounds.width / 1230, y: bounds.height / 385)
        let value = offset.x + 0.16 * offset.y
        let soft = 1 - 0.15 * exp(-(abs(value) - 0.85) / 0.15)
        let r = abs(value) <= 0.85 ? value : (value < 0 ? -soft : soft)
        let pulse = min(9, CGFloat(CACurrentMediaTime() - started))
        func line(_ hex: Int, _ width: CGFloat, _ x: CGFloat, _ y: CGFloat, _ endX: CGFloat, _ endY: CGFloat) {
            g.setStrokeColor(pigment(hex).cgColor)
            g.setLineCap(.round)
            g.setLineWidth(width)
            g.move(to: CGPoint(x: x, y: y))
            g.addLine(to: CGPoint(x: endX, y: endY))
            g.strokePath()
        }
        func frame(_ part: QuietArt.Part) -> CGRect {
            let d = part.dest
            let vertical = min(3, abs(part.name == "train" ? 4 : part.depth) * 0.16)
            return CGRect(x: d[0] + part.depth * r, y: d[1] + vertical * offset.y, width: d[2], height: d[3])
        }
        for (index, piece) in art.pieces.enumerated() {
            g.saveGState()
            defer { g.restoreGState() }
            let (part, cg) = piece
            let n = part.name
            let image = UIImage(cgImage: cg)
            var box = frame(part)
            let mid = box.midX, b = box.minY
            if n == "cabin" {
                line(0x47332d, 2, 0, b - 0.065 * mid, 1230, b + 0.065 * (1230 - mid))
            } else if n == "kite" {
                line(0x654735, 1.4, mid, b + box.height * 0.6, 1021 + 8 * r, 314 + 1.28 * offset.y)
            } else if n == "bell" || n == "lamp" {
                let bell = n == "bell"
                let top: CGFloat = bell ? 50 : 0
                let amplitude = direction * (bell ? 0.165 : 0.085) * sin(pulse * (bell ? 9 : 6.8))
                let swing = amplitude * exp(-pulse * 2.7) * min(1, max(0, (1.6 - pulse) * 4))
                g.translateBy(x: mid, y: top)
                g.rotate(by: swing)
                g.translateBy(x: -mid, y: -top)
                line(bell ? 0x665039 : 0x75341c, bell ? 1.6 : 2, mid, top, mid, b + 9)
            } else if n == "post" {
                g.translateBy(x: box.maxX, y: b)
                g.rotate(by: .pi / 2)
                box = CGRect(x: 0, y: 0, width: box.height, height: box.width)
            } else if n == "silk" {
                g.translateBy(x: 615, y: 193)
                g.rotate(by: 0.13)
                g.translateBy(x: -615, y: -193)
            } else if n == "lotus" {
                g.saveGState()
                g.translateBy(x: 0, y: 337)
                g.scaleBy(x: 1, y: -0.34)
                g.translateBy(x: 0, y: -337)
                g.clip(to: CGRect(x: 0, y: 194, width: 1230, height: 143))
                g.setAlpha(0.65)
                g.beginTransparencyLayer(auxiliaryInfo: nil)
                for (other, tile) in art.pieces.prefix(index) {
                    UIImage(cgImage: tile).draw(in: frame(other))
                }
                g.endTransparencyLayer()
                g.restoreGState()
                g.saveGState()
                g.translateBy(x: box.minX, y: box.maxY - 1)
                g.scaleBy(x: 1, y: -0.58)
                image.draw(in: CGRect(x: 0, y: -box.height, width: box.width, height: box.height), blendMode: .normal, alpha: 0.51)
                g.restoreGState()
            }
            let alpha: CGFloat = n == "shadow" ? 0.78 : n == "flame" ? 0.24 : n == "sky" && art.id == "spring" ? 0.42 : 1
            image.draw(in: box, blendMode: .normal, alpha: alpha)
            if n == "sky" { wash(g, art.id, box) }
            if n == "globe" && pulse < 2.35 { snow(g, box, pulse) }
            if n == "rabbit" || n == "pink" {
                g.move(to: CGPoint(x: box.minX, y: box.maxY))
                for k in stride(from: CGFloat.zero, through: box.width, by: 2) {
                    let y = box.maxY - 5 - 3 * sin(1.8 * k) - 2 * cos(0.48 * k)
                    g.addLine(to: CGPoint(x: box.minX + k, y: y))
                }
                g.addLine(to: CGPoint(x: box.maxX, y: box.maxY))
                g.closePath()
                g.clip()
                let grass = art.pieces[1]
                UIImage(cgImage: grass.1).draw(in: frame(grass.0))
            }
        }
        let shift = CGFloat(art.id == "canada" ? 0 : art.id.count % 4)
        let edge = CGRect(x: -3 * shift, y: 0, width: 1230 + 5 * shift, height: 385)
        UIImage(cgImage: art.edge).draw(in: edge, blendMode: .destinationIn, alpha: 1)
    }

    // Pigments belong to the illustration, independent of the surrounding UI palette.
    private func pigment(_ rgb: Int) -> UIColor {
        UIColor(red: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }

    private func wash(_ g: CGContext, _ id: String, _ rect: CGRect) {
        let rgb: Int
        let stops: [CGFloat]
        switch id {
        case "china": rgb = 0xe9dfcf; stops = [255, 232, 156]
        case "christmas": rgb = 0x05101d; stops = [240, 205, 24]
        case "halloween": rgb = 0x020517; stops = [250, 236, 148]
        default: return
        }
        let colors = stops.map { pigment(rgb).withAlphaComponent($0 / 255).cgColor }
        guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray,
                                        locations: [0, 0.42, 1]) else { return }
        g.clip(to: rect)
        g.setBlendMode(.sourceAtop)
        g.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 1230, y: 0), options: [])
    }

    private func snow(_ g: CGContext, _ box: CGRect, _ pulse: CGFloat) {
        let w = box.width, h = box.height
        g.translateBy(x: box.minX, y: box.minY)
        g.addEllipse(in: CGRect(x: 0.16 * w, y: 0.423 * h - 0.34 * w, width: 0.68 * w, height: 0.68 * w))
        g.clip()
        g.setFillColor(pigment(0xfffdf1).cgColor)
        for i in 0..<19 {
            let j = CGFloat(i)
            let f = (pulse - 0.025 * j) / (1.35 + 0.085 * CGFloat(i % 7))
            guard f > 0, f < 1 else { continue }
            g.setAlpha(0.88 * min(1, f * 6) * min(1, (1 - f) * 6))
            let x = w * (0.5 + 0.265 * sin(43 * j) + 0.036 * sin(5 * f + j))
            let y = h * (0.22 + 0.43 * f)
            let radius = 1.65 + CGFloat(i % 3) * 0.42
            g.fillEllipse(in: CGRect(x: x - radius, y: y - radius, width: 2 * radius, height: 2 * radius))
        }
    }
}
