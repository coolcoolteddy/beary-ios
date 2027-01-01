import UIKit

final class SproutPanel: UIView, UIGestureRecognizerDelegate {
    var valid: () -> Bool = { false }
    var close: () -> Void = {}
    var turn: (Int) -> Void = { _ in }

    private enum Phase: Equatable { case idle, opening, open, closing, retired }
    private var phase = Phase.idle
    private weak var sourceButton: UIView?
    private let card = UIView()
    private let glass = BearyGlass.effectView()
    private let tint = CAGradientLayer()
    private let content = UIView()
    private let title = UILabel()
    private let closeButton = BearyGlassButton.navCircle(type: .custom)
    private let canvas: SproutCanvas
    private var animator: UIViewPropertyAnimator?
    private var shown: (() -> Void)?
    private var anchor = CGRect.zero
    private var settled = CGRect.zero
    private var initialBounds = CGRect.zero
    private var origin = CGPoint.zero

    init(growth: SproutGrowth, memory: SproutMemory) {
        canvas = SproutCanvas(growth, memory)
        super.init(frame: .zero)
        // The approved preview leaves the Review page and bottom dock visible.
        // This transparent surface still consumes all touches in its own bounds.
        backgroundColor = .clear
        accessibilityViewIsModal = true
        glass.isUserInteractionEnabled = false
        addSubview(card)
        card.addSubview(glass)
        glass.layer.cornerCurve = .continuous
        glass.clipsToBounds = true
        glass.contentView.layer.insertSublayer(tint, at: 0)
        tint.startPoint = CGPoint(x: 0.15, y: 0)
        tint.endPoint = CGPoint(x: 0.85, y: 1)
        card.layer.shadowRadius = 16
        card.layer.shadowOffset = CGSize(width: 0, height: 10)
        card.addSubview(content)
        content.clipsToBounds = true
        content.addSubview(title)
        title.font = UIFont.systemFont(ofSize: 15, weight: .semibold) // beary-lint: allow — approved Garden header
        title.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: title.font)
        title.adjustsFontForContentSizeCategory = true
        title.text = NSLocalizedString("review.sprout.garden", comment: "")
        title.numberOfLines = 0
        title.accessibilityTraits = .header
        content.addSubview(canvas)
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
            [weak self] _ in self?.requestClose(); return true
        })
        canvas.accessibilityCustomActions = actions

        closeButton.setImage(UIImage(systemName: "xmark", withConfiguration:
            UIImage.SymbolConfiguration(pointSize: 17, weight: .medium)), for: .normal)
        closeButton.tintColor = BearyColors.ink
        closeButton.accessibilityLabel = NSLocalizedString("review.sprout.close", comment: "")
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        closeButton.translatesAutoresizingMaskIntoConstraints = true
        addSubview(closeButton)
        let tap = UITapGestureRecognizer(target: self, action: #selector(tap(_:)))
        let drag = UIPanGestureRecognizer(target: self, action: #selector(drag(_:)))
        tap.delegate = self
        drag.delegate = self
        addGestureRecognizer(tap)
        addGestureRecognizer(drag)
        updateTint()
    }

    required init?(coder: NSCoder) { return nil }

    deinit { NotificationCenter.default.removeObserver(self) }

    override func accessibilityPerformEscape() -> Bool { requestClose(); return true }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if let view = touch.view, view === closeButton || view.isDescendant(of: closeButton) { return false }
        return phase == .open || gestureRecognizer is UITapGestureRecognizer
    }

    private func updateTint() {
        let dark = traitCollection.userInterfaceStyle == .dark
        func rgba(_ rgb: UInt32, _ alpha: CGFloat) -> CGColor {
            UIColor(red: CGFloat((rgb >> 16) & 255) / 255,
                    green: CGFloat((rgb >> 8) & 255) / 255,
                    blue: CGFloat(rgb & 255) / 255, alpha: alpha).cgColor
        }
        tint.colors = dark ? [rgba(0x48484a, 234.0 / 255), rgba(0x29292c, 242.0 / 255)]
                           : [rgba(0xfffef8, 204.0 / 255), rgba(0xf8f3e7, 190.0 / 255)]
        glass.layer.borderWidth = 1
        glass.layer.borderColor = rgba(0xffffff, dark ? 48.0 / 255 : 138.0 / 255)
        card.layer.shadowColor = rgba(dark ? 0x000000 : 0x362811, 1)
        card.layer.shadowOpacity = dark ? 0.20 : 0.15
        title.textColor = dark ? .white : UIColor(red: 96.0 / 255, green: 92.0 / 255, blue: 77.0 / 255, alpha: 1)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        updateTint()
    }

    private func currentAnchor() -> CGRect? {
        guard let sourceButton, sourceButton.window === window, window != nil,
              !sourceButton.isHidden, !sourceButton.bounds.isEmpty else { return nil }
        let rect = sourceButton.convert(sourceButton.bounds, to: self)
        guard rect.width > 0, rect.height > 0, bounds.contains(rect) else { return nil }
        return rect
    }

    private func destination(in host: UIView) -> CGRect {
        let height = host.bounds.height
        let width = min(540, bounds.width * 0.90)
        let top = max(host.safeAreaInsets.top, height * 0.1335)
        let bottom = min(bounds.maxY, height - min(155, max(112, height * 0.166)))
        return CGRect(x: bounds.midX - width / 2, y: top, width: width, height: max(0, bottom - top))
    }

    private func placeContent() {
        // The final Garden CSS is a centered square object-fit canvas
        // (91% × 72%) scaled 1.15, not a stretched plant.
        let width = settled.width
        let height = settled.height
        let titleWidth = max(0, width - 46)
        let titleHeight = ceil(title.sizeThatFits(CGSize(width: titleWidth, height: .greatestFiniteMagnitude)).height)
        title.frame = CGRect(x: 23, y: 19, width: titleWidth, height: titleHeight)
        let side = max(0, min(width * 0.91, height * 0.72) * 1.15)
        canvas.frame = CGRect(x: (width - side) / 2, y: (height - side) / 2, width: side, height: side)
    }

    private func applyCard(_ rect: CGRect, radius: CGFloat, opacity: CGFloat) {
        card.frame = rect
        card.alpha = opacity
        card.layer.cornerRadius = radius
        glass.frame = card.bounds
        glass.layer.cornerRadius = radius
        tint.frame = glass.bounds
        content.frame = card.bounds
        content.layer.cornerRadius = radius
        content.alpha = opacity
    }

    func present(in view: UIView, from source: UIView, shown: @escaping () -> Void) {
        guard valid() else { close(); return }
        sourceButton = source
        self.shown = shown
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
        guard let sourceRect = currentAnchor() else { close(); return }
        settled = destination(in: view)
        guard settled.width > 0, settled.height > 0 else { close(); return }
        anchor = sourceRect
        initialBounds = bounds
        closeButton.frame = anchor
        placeContent()
        // Keep exactly one visible/accessibility-active button, at the same
        // real coordinate, while the glass expands behind the replacement X.
        source.alpha = 0
        source.isUserInteractionEnabled = false
        source.accessibilityElementsHidden = true
        applyCard(anchor, radius: anchor.width / 2, opacity: 0)
        phase = .opening
        NotificationCenter.default.addObserver(self, selector: #selector(interruptForPrivacy),
            name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(reduceMotionChanged),
            name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
        animate(opening: true)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard phase != .idle, phase != .retired else { return }
        // The original source lives in a scrolling view. Rotation / reflow
        // may invalidate its location; retire rather than target a stale point.
        guard bounds == initialBounds, currentAnchor() == anchor else {
            close()
            return
        }
    }

    private var canAnimate: Bool {
        BearyMotion.animated(true) && UIApplication.shared.applicationState == .active
            && !UIAccessibility.isReduceMotionEnabled
    }

    // Smoothstep (the original HTML's S(x)), .62s from and back to the source.
    private func animate(opening: Bool, time: TimeInterval = 0.62) {
        let target = opening ? settled : anchor
        let radius = opening ? 35 : anchor.width / 2
        let opacity: CGFloat = opening ? 1 : 0
        guard canAnimate else {
            applyCard(target, radius: radius, opacity: opacity)
            if opening { completeOpen() } else { close() }
            return
        }
        let curve = UICubicTimingParameters(controlPoint1: CGPoint(x: 1.0 / 3, y: 0),
                                              controlPoint2: CGPoint(x: 2.0 / 3, y: 1))
        let transition = UIViewPropertyAnimator(duration: time, timingParameters: curve)
        animator = transition
        transition.addAnimations { [weak self] in
            self?.applyCard(target, radius: radius, opacity: opacity)
        }
        transition.addCompletion { [weak self, weak transition] position in
            guard let self, let transition, self.animator === transition, position == .end else { return }
            self.animator = nil
            if opening { self.completeOpen() } else { self.close() }
        }
        transition.startAnimation()
    }

    private func completeOpen() {
        guard phase == .opening else { return }
        let feedback = SproutDay.feedback(current: valid(), attached: window != nil,
                                          active: UIApplication.shared.applicationState == .active,
                                          reduced: UIAccessibility.isReduceMotionEnabled)
        guard feedback.show else { close(); return }
        phase = .open
        UIAccessibility.post(notification: .screenChanged, argument: canvas)
        if feedback.animate { canvas.reveal() } else { canvas.follow(0) }
        let completion = shown
        shown = nil
        completion?()
    }

    // A tap on the original-location X during opening continues from the
    // render server's actually presented geometry, never from a final frame.
    private func freezeAnimation() {
        guard let animator else { return }
        let frame = card.layer.presentation()?.frame ?? card.frame
        let radius = glass.layer.presentation()?.cornerRadius ?? glass.layer.cornerRadius
        let opacity = CGFloat(card.layer.presentation()?.opacity ?? Float(card.alpha))
        self.animator = nil
        animator.stopAnimation(true)
        UIView.performWithoutAnimation {
            applyCard(frame, radius: radius, opacity: opacity)
        }
    }

    @objc private func closeTapped() { requestClose() }

    private func requestClose() {
        guard phase == .opening || phase == .open else { return }
        guard valid(), window != nil, currentAnchor() == anchor else { close(); return }
        freezeAnimation()
        phase = .closing
        shown = nil
        canvas.follow(0)
        // Reverse a partial opening proportionally; a full open uses .62s.
        let distance = max(abs(card.frame.width - anchor.width), abs(card.frame.height - anchor.height))
        let maximum = max(1, max(abs(settled.width - anchor.width), abs(settled.height - anchor.height)))
        animate(opening: false, time: max(0.08, 0.62 * Double(min(1, distance / maximum))))
    }

    @objc private func interruptForPrivacy() { close() }

    @objc private func reduceMotionChanged() {
        guard !canAnimate else { return }
        freezeAnimation()
        if phase == .opening {
            applyCard(settled, radius: 35, opacity: 1)
            completeOpen()
        } else if phase == .closing {
            close()
        } else {
            canvas.follow(0)
        }
    }

    // Authority withdrawal calls this synchronously, never the visual reverse.
    func retire() {
        phase = .retired
        shown = nil
        animator?.stopAnimation(true)
        animator = nil
        NotificationCenter.default.removeObserver(self)
        canvas.follow(0)
        removeFromSuperview()
    }

    @objc private func tap(_ gesture: UITapGestureRecognizer) {
        let point = gesture.location(in: self)
        let visibleCard = card.layer.presentation()?.frame ?? card.frame
        guard visibleCard.contains(point) else { requestClose(); return }
        touchPlant(0)
    }

    private func touchPlant(_ direction: Int) {
        guard phase == .open else { return }
        guard valid() else { close(); return }
        if direction != 0 { turn(direction) }
        canvas.release(direction == 0 ? 0.38 : CGFloat(direction))
    }

    @objc private func drag(_ gesture: UIPanGestureRecognizer) {
        guard phase == .open else { return }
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
            if !horizontal && delta.y > 54 { requestClose(); return }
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
    private let leftLeaf: UIImage?
    private let rightLeaf: UIImage?
    private let bloom: UIImage?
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
        let life = CGFloat(growth.energy)
        let leaf = UIImage(named: "SproutLeaf")
        leftLeaf = Self.pigment(leaf, red: 0.48 - 0.24 * life, green: 0.62 - 0.11 * life,
                                blue: 0.21 - 0.07 * life, strength: 0.10 + 0.15 * life)
        rightLeaf = Self.pigment(leaf, red: 0.34 - 0.19 * life, green: 0.58 - 0.11 * life,
                                 blue: 0.34 + 0.07 * life, strength: 0.10 + 0.17 * life)
        bloom = Self.pigment(UIImage(named: "SproutBloom"), red: 1, green: 0.84 - 0.37 * life,
                             blue: 0.42 - 0.34 * life, strength: 0.12 + 0.16 * life)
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
        visitor = false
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
        if CACurrentMediaTime() - start >= 1.12 || !BearyMotion.animated(true) { follow(0) }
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

    // R4 growth remains the sole input. The Garden preview changes pigment
    // rather than fading the paper texture. Tint once at panel creation, with
    // source-atop preserving the supplied crayon asset's alpha and grain.
    private static func pigment(_ image: UIImage?, red: CGFloat, green: CGFloat,
                                blue: CGFloat, strength: CGFloat) -> UIImage? {
        guard let image, image.size.width > 0, image.size.height > 0 else { return nil }
        let pixelWidth = image.size.width * image.scale
        let pixelHeight = image.size.height * image.scale
        let ratio = min(1, 512 / max(pixelWidth, pixelHeight))
        let size = CGSize(width: max(1, pixelWidth * ratio), height: max(1, pixelHeight * ratio))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            let rect = CGRect(origin: .zero, size: size)
            image.draw(in: rect)
            let context = renderer.cgContext
            context.setBlendMode(.sourceAtop)
            context.setFillColor(UIColor(red: red, green: green, blue: blue, alpha: strength).cgColor)
            context.fill(rect)
        }
    }

    private func smooth(_ x: CGFloat) -> CGFloat {
        let t = max(0, min(1, x))
        return t * t * (3 - 2 * t)
    }

    private func spring(_ delay: CGFloat) -> CGFloat {
        guard link != nil else { return amount }
        // Same damped response and staggered release as the Garden source.
        let t = max(0, CGFloat(CACurrentMediaTime() - start) - delay)
        let damping = 13 - 7 * energy
        let frequency: CGFloat = 16
        let envelope = 1 - smooth((t - 0.6) / 0.23)
        return amount * exp(-damping * t) * (cos(frequency * t) + damping / frequency * sin(frequency * t)) * envelope
    }

    private func waxStroke(_ points: [CGPoint], width: CGFloat, salt: UInt64, in context: CGContext) {
        guard points.count > 1 else { return }
        // Each dab is bound to the same path interval and seed; the pigment
        // moves with the branch and does not regenerate/flicker during motion.
        var seed = salt
        func noise() -> CGFloat {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return CGFloat(seed & 0xffff) / 65_535
        }
        var darkDabs = [CGRect]()
        var lightDabs = [CGRect]()
        for index in 1..<points.count {
            let p = points[index - 1], q = points[index]
            let dx = q.x - p.x, dy = q.y - p.y
            let span = max(1, hypot(dx, dy))
            // Sample at a fixed nominal count per segment so the existing wax
            // marks keep their identity when the plant bends.
            let count = max(3, Int((width > 7 ? 28.0 : 16.0) / CGFloat(points.count - 1)) + 5)
            for i in 0..<count {
                let t = (CGFloat(i) + noise()) / CGFloat(count)
                let across = (noise() - 0.5) * width
                let dot = 1.5 + noise() * 1.4
                let rect = CGRect(x: p.x + dx * t - dy / span * across,
                                  y: p.y + dy * t + dx / span * across, width: dot, height: dot * 0.83)
                if noise() > 0.48 { darkDabs.append(rect) } else { lightDabs.append(rect) }
            }
        }
        context.setFillColor(UIColor(red: 0.33 - 0.18 * energy, green: 0.50 - 0.10 * energy,
                                     blue: 0.21 - 0.02 * energy, alpha: 0.88).cgColor)
        context.fill(darkDabs)
        context.setFillColor(UIColor(red: 0.51 - 0.08 * energy, green: 0.58, blue: 0.22,
                                     alpha: 0.70).cgColor)
        context.fill(lightDabs)
    }

    override func draw(_ rect: CGRect) {
        guard let c = UIGraphicsGetCurrentContext(), bounds.width > 0 else { return }
        let scale = bounds.width / 640
        c.scaleBy(x: scale, y: scale)
        pot?.draw(in: CGRect(x: 0, y: 0, width: 640, height: 640))
        let stem = spring(0)
        let leaves = spring(0.05 + 0.105 * energy)
        let flowers = spring(0.13)
        let petals = spring(0.28)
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
        c.setStrokeColor(green.withAlphaComponent(0.24).cgColor)
        c.setLineWidth(5)
        c.setLineJoin(.round)
        // Fixed vertical samples, including young plants: enough dabs to read
        // as a real stem while matching the existing day-index geometry.
        let stemPoints = (0...max(28, day)).map { sample -> CGPoint in
            let index = CGFloat(sample) * CGFloat(day) / CGFloat(max(28, day))
            let low = Int(index)
            let high = min(day, low + 1)
            let a = point(low, bend: stem), b = point(high, bend: stem)
            let t = index - CGFloat(low)
            return CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        }
        c.addLines(between: stemPoints)
        c.strokePath()
        waxStroke(stemPoints, width: 9, salt: 42, in: c)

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
                            blendMode: .normal, alpha: 1)
            } else {
                c.setFillColor((day >= 60 ? UIColor.systemOrange : green).cgColor)
                c.fillEllipse(in: CGRect(x: -size * 0.12, y: -size * 0.3, width: size * 0.24, height: size * 0.36))
            }
            c.restoreGState()
        }
        var branchLeafAnchors = [Int: CGPoint]()
        for threshold in [30, 45] where day >= threshold {
            let side: CGFloat = threshold == 30 ? -1 : 1
            let root = point(threshold - 16, bend: stem)
            let length = min(1, 0.33 + CGFloat(day - threshold) / 30) * (revealStage == threshold ? opening : 1)
            let end = CGPoint(x: root.x + (side * 112 + flowers * 15) * length, y: root.y - 68 * length)
            let control = CGPoint(x: end.x - side * 32, y: root.y)
            func at(_ t: CGFloat) -> CGPoint {
                let a = 1 - t
                return CGPoint(x: a * a * root.x + 2 * a * t * control.x + t * t * end.x,
                               y: a * a * root.y + 2 * a * t * control.y + t * t * end.y)
            }
            c.setStrokeColor(green.withAlphaComponent(0.24).cgColor)
            c.setLineWidth(3.5)
            c.move(to: root)
            c.addQuadCurve(to: end, control: control)
            c.strokePath()
            waxStroke((0...22).map { at(CGFloat($0) / 22) }, width: 6, salt: UInt64(threshold), in: c)
            branchLeafAnchors[threshold] = at(0.53)
            if day >= 60 { flower(end, size: 90, open: day >= 90) }
        }
        for (i, threshold) in [7, 7, 14, 14, 36, 52].enumerated() where day >= threshold {
            let anchor = i >= 4
                ? (branchLeafAnchors[i == 4 ? 30 : 45] ?? point([1, 2, 8, 10, 27, 42][i], bend: stem))
                : point([1, 2, 8, 10, 27, 42][i], bend: stem)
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
            let leaf = side > 0 ? rightLeaf : leftLeaf
            leaf?.draw(in: CGRect(x: -22, y: -160, width: 180, height: 180))
            // The original ladybug is on the lower right leaf, in its local
            // coordinates, so it retains the leaf's exact motion and angle.
            if visitor && i == 1 && link != nil {
                let elapsed = CGFloat(CACurrentMediaTime() - start)
                let reveal = smooth((elapsed - 0.32) / 0.20) * (1 - smooth((elapsed - 0.88) / 0.24))
                c.setAlpha(reveal)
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
