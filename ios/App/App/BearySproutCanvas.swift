import UIKit

final class SproutPanel: UIView {
    var valid: () -> Bool = { false }
    var close: () -> Void = {}
    var turn: (Int) -> Void = { _ in }
    private let glass = BearyGlass.effectView()
    private let canvas: SproutCanvas
    private let growth: SproutGrowth
    private var origin = CGPoint.zero

    init(growth: SproutGrowth, memory: SproutMemory) {
        self.growth = growth
        canvas = SproutCanvas(growth, memory)
        super.init(frame: .zero)
        backgroundColor = UIColor.black.withAlphaComponent(0.18)
        accessibilityViewIsModal = true
        addSubview(glass)
        glass.layer.cornerRadius = BearySpace.xxxl
        glass.layer.cornerCurve = .continuous
        glass.clipsToBounds = true
        addSubview(canvas)
        canvas.isAccessibilityElement = true
        canvas.accessibilityTraits = .button
        let name: String
        switch growth.heightDay {
        case 0: name = NSLocalizedString("review.sprout.seed", comment: "")
        case 1..<60: name = NSLocalizedString("review.sprout.leaf", comment: "")
        case 60..<75: name = NSLocalizedString("review.sprout.bud", comment: "")
        default: name = NSLocalizedString("review.sprout.flower", comment: "")
        }
        canvas.accessibilityLabel = name
        canvas.accessibilityHint = NSLocalizedString("review.sprout.tap", comment: "")
        canvas.activate = { [weak self] in self?.touchPlant(0) }
        var actions = [UIAccessibilityCustomAction]()
        if (1..<100).contains(growth.heightDay) {
            actions.append(UIAccessibilityCustomAction(name: NSLocalizedString("review.sprout.left", comment: "")) {
                [weak self] _ in self?.touchPlant(-1); return true
            })
            actions.append(UIAccessibilityCustomAction(name: NSLocalizedString("review.sprout.right", comment: "")) {
                [weak self] _ in self?.touchPlant(1); return true
            })
        }
        actions.append(UIAccessibilityCustomAction(name: NSLocalizedString("review.sprout.close", comment: "")) {
            [weak self] _ in self?.close(); return true
        })
        canvas.accessibilityCustomActions = actions
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tap(_:))))
        addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(drag(_:))))
    }

    required init?(coder: NSCoder) { return nil }

    override func accessibilityPerformEscape() -> Bool { close(); return true }

    func present(in view: UIView, shown: @escaping () -> Void) {
        guard valid() else { close(); return }
        canvas.isCurrent = { [weak self] in self?.valid() == true }
        view.addSubview(self)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            topAnchor.constraint(equalTo: view.topAnchor),
            leadingAnchor.constraint(equalTo: view.leadingAnchor),
            trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -76)
        ])
        view.layoutIfNeeded()
        let finish = { [weak self] in
            guard let self else { return }
            let feedback = SproutDay.feedback(current: self.valid(), attached: self.window != nil,
                                              active: UIApplication.shared.applicationState == .active,
                                              reduced: UIAccessibility.isReduceMotionEnabled)
            guard feedback.show else { self.close(); return }
            UIAccessibility.post(notification: .screenChanged, argument: self.canvas)
            if feedback.animate { self.canvas.reveal() } else { self.canvas.follow(0) }
            shown()
        }
        guard BearyMotion.animated(true) else { DispatchQueue.main.async(execute: finish); return }
        transform = CGAffineTransform(scaleX: 0.92, y: 0.92).translatedBy(x: 16, y: -24)
        alpha = 0
        BearyMotion.springAnimate(duration: BearyMotion.screen, animations: {
            self.transform = .identity
            self.alpha = 1
        }, completion: { done in if done { finish() } })
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let available = bounds.inset(by: safeAreaInsets).insetBy(dx: BearySpace.lg, dy: BearySpace.md)
        let width = min(540, available.width)
        glass.frame = CGRect(x: available.midX - width / 2, y: available.minY, width: width, height: available.height)
        let side = min(width, available.height)
        canvas.frame = CGRect(x: available.midX - side / 2, y: available.midY - side / 2, width: side, height: side)
    }

    @objc private func tap(_ gesture: UITapGestureRecognizer) {
        guard glass.frame.contains(gesture.location(in: self)) else { close(); return }
        touchPlant(0)
    }

    private func touchPlant(_ direction: Int) {
        guard valid() else { close(); return }
        if direction != 0 { turn(direction) }
        canvas.release(direction == 0 ? 0.38 : CGFloat(direction))
    }

    @objc private func drag(_ gesture: UIPanGestureRecognizer) {
        guard valid() else { close(); return }
        let delta = gesture.translation(in: canvas)
        if gesture.state == .began {
            let point = gesture.location(in: canvas)
            origin = CGPoint(x: point.x - delta.x, y: point.y - delta.y)
        }
        let horizontal = abs(delta.x) > abs(delta.y)
        let amount = max(-1, min(1, delta.x / max(45, canvas.bounds.width * 0.22)))
        switch gesture.state {
        case .began, .changed:
            canvas.follow(horizontal ? amount : 0)
        case .ended:
            if !horizontal && delta.y > 54 { close(); return }
            if horizontal && abs(delta.x) >= 18 && canvas.nearTip(origin) {
                turn(amount > 0 ? 1 : -1)
            }
            canvas.release(horizontal ? amount : 0)
        default: canvas.follow(0)
        }
    }
}

private final class SproutCanvas: UIView {
    private let growth: SproutGrowth
    private let offsets: [CGFloat]
    private let pot = UIImage(named: "SproutPot")
    private let leaf = UIImage(named: "SproutLeaf")
    private let bloom = UIImage(named: "SproutBloom")
    private var link: CADisplayLink?
    private var start = 0.0
    private var amount: CGFloat = 0
    private var visitor = false
    private var revealStage: Int?
    private var opening: CGFloat = 1
    var activate: () -> Void = {}
    var isCurrent: () -> Bool = { false }

    init(_ growth: SproutGrowth, _ memory: SproutMemory) {
        self.growth = growth
        revealStage = memory.pending
        if memory.pending != nil && BearyMotion.animated(true) { opening = 0 }
        offsets = (0...growth.heightDay).map { CGFloat(memory.offset($0)) }
        super.init(frame: .zero)
        isOpaque = false
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { return nil }
    override func accessibilityActivate() -> Bool { activate(); return true }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { follow(0) }
    }

    func follow(_ value: CGFloat) {
        link?.invalidate()
        link = nil
        opening = 1
        amount = BearyMotion.animated(true) ? value : 0
        setNeedsDisplay()
    }

    func release(_ value: CGFloat) {
        follow(value)
        guard amount != 0 else { return }
        visitor = growth.heightDay >= 14 && Int.random(in: 0..<8) == 0
        runClock()
    }

    func reveal() {
        guard revealStage != nil, BearyMotion.animated(true), link == nil else { opening = 1; setNeedsDisplay(); return }
        opening = 0
        runClock()
    }

    private func runClock() {
        start = CACurrentMediaTime()
        let clock = CADisplayLink(target: self, selector: #selector(tick))
        clock.preferredFramesPerSecond = 60
        link = clock
        clock.add(to: .main, forMode: .common)
    }

    @objc private func tick() {
        guard window != nil, isCurrent() else { follow(0); isHidden = true; return }
        if opening < 1 {
            let t = min(1, CGFloat(CACurrentMediaTime() - start) / 0.78)
            opening = t * t * (3 - 2 * t)
        }
        if CACurrentMediaTime() - start >= 0.82 || !BearyMotion.animated(true) { follow(0) }
        else { setNeedsDisplay() }
    }

    private var day: Int { growth.heightDay }
    private var energy: CGFloat { CGFloat(growth.energy) }
    private func point(_ index: Int, bend: CGFloat) -> CGPoint {
        let t = CGFloat(index) / 100
        var height: CGFloat = index == 0 ? 0 : 32 + 240 * sqrt(t)
        if revealStage == 1 { height *= opening }
        let x = 320 + offsets[index] + 12 * sin(t * 7) + 48 * bend * height / 272
        return CGPoint(x: x, y: 361 - height)
    }

    func nearTip(_ location: CGPoint) -> Bool {
        guard (1..<100).contains(day), bounds.width > 0 else { return false }
        let tip = point(day, bend: 0)
        return hypot(location.x - tip.x * bounds.width / 640, location.y - tip.y * bounds.width / 640) <= 44
    }

    private func spring(_ delay: CGFloat) -> CGFloat {
        guard link != nil else { return amount }
        let t = max(0, CGFloat(CACurrentMediaTime() - start) - delay * (0.35 + energy * 0.65))
        let frequency = 14 + energy * 4
        return amount * exp(-t * frequency * BearyMotion.springDamping) * cos(frequency * t)
    }

    override func draw(_ rect: CGRect) {
        guard let c = UIGraphicsGetCurrentContext(), bounds.width > 0 else { return }
        let scale = bounds.width / 640
        c.scaleBy(x: scale, y: scale)
        pot?.draw(in: CGRect(x: 0, y: 0, width: 640, height: 640))
        let stem = spring(0)
        let leaves = spring(0.08)
        let flowers = spring(0.16)
        let petals = spring(0.22)
        let ink = UIColor(red: 0.42, green: 0.2, blue: 0.09, alpha: 1)
        c.setFillColor(ink.cgColor)
        c.setStrokeColor(ink.cgColor)
        c.setLineCap(.round)
        for x: CGFloat in [280, 360] {
            c.fillEllipse(in: CGRect(x: x - 8 + 12 * stem, y: 436 - 5 * abs(stem), width: 16, height: 25))
        }
        c.setLineWidth(5)
        c.move(to: CGPoint(x: 304, y: 470))
        c.addQuadCurve(to: CGPoint(x: 336, y: 470), control: CGPoint(x: 320, y: 483 + 12 * abs(stem)))
        c.strokePath()
        guard day > 0 else { return }
        let green = UIColor(red: 0.38 - 0.12 * energy, green: 0.55, blue: 0.18, alpha: 1)
        c.setStrokeColor(green.cgColor)
        c.setLineWidth(9)
        c.setLineJoin(.round)
        c.move(to: point(0, bend: stem))
        for i in 1...day { c.addLine(to: point(i, bend: stem)) }
        c.strokePath()

        func flower(_ center: CGPoint, size: CGFloat, open: Bool) {
            c.saveGState()
            c.translateBy(x: center.x, y: center.y)
            c.rotate(by: flowers * 0.24 + petals * 0.18)
            if (revealStage == 75 && size > 100) || (revealStage == 90 && size < 100) ||
                revealStage == 1 || revealStage == 60 {
                let fraction = 0.25 + 0.75 * opening
                c.scaleBy(x: fraction, y: fraction)
            }
            if open {
                let width = size * (0.92 + energy * 0.08)
                bloom?.draw(in: CGRect(x: -width / 2, y: -width * 0.35, width: width, height: width * 0.714),
                            blendMode: .normal, alpha: 0.66 + 0.34 * energy)
            } else {
                c.setFillColor((day >= 60 ? UIColor.systemOrange : green).cgColor)
                c.fillEllipse(in: CGRect(x: -size * 0.12, y: -size * 0.3, width: size * 0.24, height: size * 0.36))
            }
            c.restoreGState()
        }
        for threshold in [30, 45] where day >= threshold {
            let side: CGFloat = threshold == 30 ? -1 : 1
            let root = point(threshold - 16, bend: stem)
            let length = min(1, 0.33 + CGFloat(day - threshold) / 30) * (revealStage == threshold ? opening : 1)
            let end = CGPoint(x: root.x + (side * 112 + flowers * 15) * length, y: root.y - 68 * length)
            c.setLineWidth(6)
            c.move(to: root)
            c.addQuadCurve(to: end, control: CGPoint(x: end.x - side * 32, y: root.y))
            c.strokePath()
            if day >= 60 { flower(end, size: 90, open: day >= 90) }
        }
        for (i, threshold) in [7, 7, 14, 14, 36, 52].enumerated() where day >= threshold {
            let anchor = point([1, 2, 8, 10, 27, 42][i], bend: stem)
            let side: CGFloat = i.isMultiple(of: 2) ? -1 : 1
            let width = CGFloat(142 - i * 10) * min(1, 0.52 + CGFloat(day - threshold) / 16)
            c.saveGState()
            c.translateBy(x: anchor.x, y: anchor.y)
            c.scaleBy(x: side, y: 1)
            if revealStage == threshold {
                let k = 0.34 + opening * 0.66
                c.scaleBy(x: k, y: k)
            }
            c.rotate(by: 0.51 - energy * 0.31 + leaves * side * 0.29)
            c.scaleBy(x: width / 180, y: width / 180)
            leaf?.draw(in: CGRect(x: -22, y: -160, width: 180, height: 180),
                       blendMode: .normal, alpha: 0.78 + 0.22 * energy)
            if visitor && i == 0 {
                c.setFillColor(ink.cgColor)
                c.fillEllipse(in: CGRect(x: 97, y: -118, width: 19, height: 19))
                c.setFillColor(UIColor.systemRed.cgColor)
                c.fillEllipse(in: CGRect(x: 79, y: -114, width: 30, height: 27))
                c.setFillColor(ink.cgColor)
                for x: CGFloat in [86, 97] { c.fillEllipse(in: CGRect(x: x, y: -104, width: 5, height: 5)) }
            }
            c.restoreGState()
        }
        flower(point(day, bend: stem), size: day < 60 ? 58 : 145, open: day >= 75)
    }
}
