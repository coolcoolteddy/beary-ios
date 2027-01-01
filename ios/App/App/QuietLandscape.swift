import UIKit
import CoreMotion
import ImageIO

private struct QuietArt {
    struct Part: Decodable {
        let file: String
        let dx, dy: CGFloat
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
        func image(_ path: String) -> CGImage? {
            let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
            guard let source = CGImageSourceCreateWithURL(root.appendingPathComponent(path) as CFURL, nil),
                  let decoded = CGImageSourceCreateImageAtIndex(source, 0, options) else { return nil }
            guard decoded.width == 824, decoded.height == 275 else { return nil }
            return decoded
        }
        guard scene.layers.count >= 3, let mask = image("paper.png") else { return nil }
        var parts = [(Part, CGImage)]()
        for part in scene.layers {
            guard let tile = image(part.file) else { return nil }
            parts.append((part, tile))
        }
        return QuietArt(id: id, pieces: parts, edge: mask)
    }
}

final class QuietLandscape: UIView {
    private var art: QuietArt?
    private var requested = ""
    private var fading = false
    var displayedScene: String? { !fading && art?.id == requested ? art?.id : nil }
    var onSceneChanged: (() -> Void)?
    var postcardProgress: CGFloat = 0 {
        didSet { if oldValue != postcardProgress { setNeedsDisplay() } }
    }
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
    private var fadeRequested = false
    private static let sceneFadeKey = "beary.landscape.fade"
    var visible = false {
        didSet {
            guard visible != oldValue else { return }
            if !visible { settleScene() }
            refresh()
        }
    }

    private func settleScene() {
        fadeRequested = false
        guard fading else { return }
        fading = false
        layer.removeAnimation(forKey: Self.sceneFadeKey)
        onSceneChanged?()
    }

    func holdCurrentArt() {
        // Invalidate a decode queued just before the editor appeared.
        generation += 1
        requested = art?.id ?? ""
        settleScene()
    }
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

    func show(_ id: String, animated: Bool = true) {
        if !animated { settleScene() }
        if requested == id {
            if art?.id == id { report() }
            return
        }
        settleScene()
        fadeRequested = animated && visible && window?.windowScene?.activationState == .foregroundActive
        requested = id
        onSceneChanged?()
        generation += 1
        if art?.id == id { report(); return }
        let stamp = generation
        QuietArt.queue.async { [weak self] in
            let result = autoreleasepool { QuietArt.read(id) }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == stamp else { return }
                guard let result else {
                    self.requested = ""
                    self.art = nil
                    self.onSceneChanged?()
                    self.isAccessibilityElement = false
                    self.refresh()
                    return
                }
                let change = {
                    self.art = result
                    self.onSceneChanged?()
                    self.accessibilityLabel = BearyProfileViewController.FestivalTheme(rawValue: id)?.title
                        ?? BearyFestival(rawValue: id).map { NSLocalizedString($0.titleKey, comment: "") }
                        ?? ["lisbon": "PT", "iceland": "IS", "morocco": "MA"][id].flatMap {
                            Locale.current.localizedString(forRegionCode: $0)
                        }
                    self.isAccessibilityElement = self.accessibilityLabel != nil
                    self.refresh()
                    self.layer.displayIfNeeded()
                }
                // Only a continuously visible, foreground request may fade.
                // Visibility at decode completion alone is not sufficient.
                if self.fadeRequested && self.visible && self.art != nil,
                   self.window?.windowScene?.activationState == .foregroundActive,
                   BearyMotion.allowsPersistentAnimation, !UIAccessibility.isReduceMotionEnabled {
                    self.fading = true
                    let transition = CATransition()
                    transition.type = .fade
                    transition.duration = 0.5
                    transition.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    CATransaction.begin()
                    CATransaction.setCompletionBlock { [weak self] in
                        DispatchQueue.main.async { [weak self] in
                            guard let self, self.generation == stamp, self.fading else { return }
                            self.fading = false
                            self.onSceneChanged?()
                        }
                    }
                    self.layer.add(transition, forKey: Self.sceneFadeKey)
                    change()
                    CATransaction.commit()
                } else { change() }
                self.report()
            }
        }
    }

    private func report() {
        #if DEBUG && targetEnvironment(simulator)
        if let art, link == nil, !motion.isDeviceMotionActive {
            loaded?(art.id, art.pieces.map { $0.0.file })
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

    @objc private func motionPolicyChanged(_ notification: Notification) {
        if !BearyMotion.allowsPersistentAnimation || UIAccessibility.isReduceMotionEnabled { settleScene() }
        refresh()
    }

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
        // Lamps27 uses a fixed paper aperture in the coordinate space of each full plate.
        g.scaleBy(x: bounds.width / 776, y: bounds.height / 243)
        g.translateBy(x: -24, y: -16)
        let plate = CGRect(x: 0, y: 0, width: 824, height: 275)
        let pulse = min(9, CGFloat(CACurrentMediaTime() - started))
        for (part, cg) in art.pieces {
            g.saveGState()
            defer { g.restoreGState() }
            let pull = UIAccessibility.isReduceMotionEnabled ? 0 : postcardProgress * 0.18
            let x = min(1, max(-1, offset.x + pull))
            g.translateBy(x: part.dx * x, y: part.dy * offset.y)
            let image = UIImage(cgImage: cg)
            switch part.file {
            case "15_15-veranda.png" where pulse < 1.6:
                swing(image, in: g, plate: plate, pivot: CGPoint(x: 560, y: 57),
                      area: CGRect(x: 518, y: 57, width: 76, height: 103), pulse: pulse, bell: true)
            case "27_27-lantern.png" where pulse < 1.6:
                swing(image, in: g, plate: plate, pivot: CGPoint(x: 643, y: 63),
                      area: CGRect(x: 581, y: 63, width: 124, height: 145), pulse: pulse, bell: false)
            default:
                image.draw(in: plate)
                if part.file == "20_20-room.png", pulse < 2.35 {
                    snow(g, CGRect(x: 580, y: 13, width: 114, height: 114), pulse)
                }
            }
        }
        UIImage(cgImage: art.edge).draw(in: plate, blendMode: .destinationIn, alpha: 1)
    }

    // The cut runs through transparent space except for the stationary hanging point.
    private func swing(_ image: UIImage, in g: CGContext, plate: CGRect, pivot: CGPoint,
                       area: CGRect, pulse: CGFloat, bell: Bool) {
        g.saveGState()
        g.addRect(plate)
        g.addRect(area)
        g.clip(using: .evenOdd)
        image.draw(in: plate)
        g.restoreGState()
        let amplitude = direction * (bell ? 0.165 : 0.085) * sin(pulse * (bell ? 9 : 6.8))
        let angle = amplitude * exp(-pulse * 2.7) * min(1, max(0, (1.6 - pulse) * 4))
        g.translateBy(x: pivot.x, y: pivot.y)
        g.rotate(by: angle)
        g.translateBy(x: -pivot.x, y: -pivot.y)
        g.clip(to: area)
        image.draw(in: plate)
    }

    private func snow(_ g: CGContext, _ box: CGRect, _ pulse: CGFloat) {
        let w = box.width, h = box.height
        g.translateBy(x: box.minX, y: box.minY)
        g.addEllipse(in: CGRect(x: 0.16 * w, y: 0.423 * h - 0.34 * w, width: 0.68 * w, height: 0.58 * w))
        g.clip()
        g.setFillColor(UIColor.white.cgColor)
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
