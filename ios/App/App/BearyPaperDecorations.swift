import UIKit

/// The pin and its shadow stay on the actual paper; no overlay covers the note.
@MainActor
final class PaperMarks: NSObject, UIGestureRecognizerDelegate {
    static let inset: CGFloat = 18
    private let pin = UIImageView(image: UIImage(named: "PaperInkPin"))
    private let shadow = UIImageView(image: UIImage(named: "PaperInkShadow"))
    private let bookmark = BearyBookmarkMarkerView(frame: .zero)
    private var edges: [NSLayoutConstraint] = []
    private var owner: BearyBookmarkProjection.Owner?

    private weak var mountedPage: UIView?
    private var pressedGeneration: Int?
    private static let flightScale: CGFloat = 29.44 / 32

    init(page: UIView) {
        super.init()
        mountedPage = page
        if let host = page.superview {
            let tap = UITapGestureRecognizer(target: self, action: #selector(reseatPin(_:)))
            tap.delegate = self
            host.addGestureRecognizer(tap)
        }
        for event in [UIApplication.willResignActiveNotification, UIAccessibility.reduceMotionStatusDidChangeNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(stopMotion), name: event, object: nil)
        }
        for image in [pin, shadow] {
            image.translatesAutoresizingMaskIntoConstraints = false
            page.insertSubview(image, at: 0)
            edges.append(image.trailingAnchor.constraint(equalTo: page.trailingAnchor))
            NSLayoutConstraint.activate([
                image.widthAnchor.constraint(equalToConstant: 29.44),
                image.heightAnchor.constraint(equalTo: image.widthAnchor),
                image.topAnchor.constraint(equalTo: page.topAnchor, constant: -5)
            ])
        }
        // Clip only the ribbon at the rotated paper edge. The pin must still overhang.
        let edge = UIView()
        edge.isUserInteractionEnabled = false
        edge.translatesAutoresizingMaskIntoConstraints = false
        edge.clipsToBounds = true
        page.addSubview(edge)
        edge.addSubview(bookmark)
        edges.append(edge.trailingAnchor.constraint(equalTo: page.trailingAnchor))
        NSLayoutConstraint.activate([
            edge.topAnchor.constraint(equalTo: page.topAnchor),
            edge.widthAnchor.constraint(equalTo: bookmark.widthAnchor),
            edge.heightAnchor.constraint(equalTo: bookmark.heightAnchor),
            bookmark.centerXAnchor.constraint(equalTo: edge.centerXAnchor),
            bookmark.centerYAnchor.constraint(equalTo: edge.centerYAnchor, constant: -2)
        ])
        // Carry the transparent padding and rounded cap behind the top of the sheet.
        bookmark.transform = CGAffineTransform(scaleX: 1, y: 17.0 / 13.0)
        NSLayoutConstraint.activate(edges)
        reset()
    }

    func bind(_ entry: Entry, today: Bool, projection: BearyBookmarkProjection, label: String?) {
        reset()
        guard let id = entry.id, !id.isEmpty, projection.owner == BearyBookmarkStore.currentOwner() else { return }
        owner = projection.owner
        edges[0].constant = today ? -26 : -50
        edges[1].constant = edges[0].constant
        edges[2].constant = today ? -13 : -33
        bookmark.bind(entryId: id, projection: projection)
        boundPinned = entry.isPinned
        pin.isHidden = !entry.isPinned
        shadow.isHidden = pin.isHidden
        pin.isAccessibilityElement = entry.isPinned
        pin.accessibilityLabel = entry.isPinned ? label : nil
    }

    func refresh(_ projection: BearyBookmarkProjection) {
        guard owner == projection.owner else { reset(); return }
        bookmark.refresh(projection)
    }

    private var boundPinned = false
    private var motionID = 0

    private var pinDetails: [CALayer] = []

    @objc func stopMotion() {
        motionID += 1
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for detail in pinDetails { detail.removeFromSuperlayer() }
        pinDetails.removeAll()
        pin.layer.mask = nil
        shadow.layer.mask = nil
        for image in [pin, shadow] {
            image.layer.removeAnimation(forKey: "paperLand")
            image.layer.removeAnimation(forKey: "paperShade")
            image.isHidden = !boundPinned
        }
    }

    func reset() {
        boundPinned = false
        owner = nil
        bookmark.clearBinding()
        stopMotion()
        pin.isAccessibilityElement = false
        pin.accessibilityLabel = nil
    }

    // The approved ink-pin preview lifts and reseats the pin on a direct tap.
    // This is visual feedback only: never change pin state, open a menu, or
    // consume taps on the ribbon, editor controls, media or a multi-select row.
    private var canReseat: Bool {
        guard boundPinned, !pin.isHidden, pin.window != nil,
              let mountedPage, !mountedPage.isHidden, mountedPage.alpha > 0,
              !BearyBatchSelectController.isAnyActive, !BearyAppLockManager.shared.isLocked,
              !UIAccessibility.isVoiceOverRunning, !UIAccessibility.isReduceMotionEnabled,
              BearyMotion.animated(true), owner == BearyBookmarkStore.currentOwner() else { return false }
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRequireFailureOf other: UIGestureRecognizer) -> Bool {
        other.view === gestureRecognizer.view && other is UILongPressGestureRecognizer
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        pressedGeneration = nil
        guard pin.bounds.contains(touch.location(in: pin)), canReseat else { return false }
        var node = touch.view
        while let view = node, view !== gestureRecognizer.view {
            if view is UIControl || view is UIScrollView || view is UITextView { return false }
            node = view.superview
        }
        pressedGeneration = motionID
        return true
    }

    @objc private func reseatPin(_ tap: UITapGestureRecognizer) {
        guard tap.state == .ended, pressedGeneration == motionID, canReseat,
              pin.bounds.contains(tap.location(in: pin)),
              pin.layer.animation(forKey: "paperLand") == nil else { return }
        animatePin(reseat: true, pinned: true)
    }

    func land(pinned: Bool) {
        guard owner == BearyBookmarkStore.currentOwner(), boundPinned == pinned else { return }
        animatePin(reseat: false, pinned: pinned)
    }

    private func animatePin(reseat: Bool, pinned: Bool) {
        stopMotion()
        guard BearyMotion.animated(true), !UIAccessibility.isReduceMotionEnabled,
              pin.window != nil, UIApplication.shared.applicationState == .active else { return }
        let token = motionID
        let duration: CFTimeInterval = reseat ? 0.51 : 0.20
        let scale = Self.flightScale
        let frames = reseat ? 32 : 14
        let lifts: [CGFloat] = (0...frames).map { frame in
            let t = CGFloat(frame) / CGFloat(frames)
            if reseat {
                let phase = sin(CGFloat.pi * t)
                return phase * phase
            }
            return pinned ? (1 - t) * (1 - t) : t * t
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self] in
            DispatchQueue.main.async {
                guard let self, self.motionID == token else { return }
                self.stopMotion()
            }
        }
        func keyframes(_ key: String) -> CAKeyframeAnimation {
            let animation = CAKeyframeAnimation(keyPath: key)
            animation.duration = duration
            animation.calculationMode = .linear
            if !pinned {
                animation.fillMode = .forwards
                animation.isRemovedOnCompletion = false
            }
            return animation
        }
        pin.isHidden = false
        shadow.isHidden = false
        let head = keyframes("transform")
        head.values = lifts.map { f in
            NSValue(caTransform3D: CATransform3DMakeTranslation(6 * scale * f, -9.6 * scale * f, 0))
        }
        let cast = keyframes("transform")
        cast.values = lifts.map { f in
            let expansion = 1 + 0.11 * f
            // CSS scales about the SVG origin; CALayer scales about its centre.
            let offset = 16 * (expansion - 1)
            let shift = CATransform3DMakeTranslation((5 * f + offset) * scale, (1.8 * f + offset) * scale, 0)
            return NSValue(caTransform3D: CATransform3DScale(shift, expansion, expansion, 1))
        }
        let shade = keyframes("opacity")
        shade.values = lifts.map { NSNumber(value: Double(1 - 0.56 * $0)) }
        // Reuse the two shipped transparent 32-unit assets. Only during
        // flight, isolate the contact spot and metal shaft from the artwork.
        // Their rest state is the original image, not another rendered asset.
        if let page = mountedPage, pin.bounds.width > 0, shadow.bounds.width > 0 {
            func split(_ image: UIImageView, part: UIBezierPath) -> CALayer {
                let fixed = CALayer()
                fixed.frame = image.frame
                fixed.contents = image.image?.cgImage
                fixed.contentsScale = image.image?.scale ?? 1
                let clip = CAShapeLayer()
                clip.frame = image.bounds
                clip.path = part.cgPath
                fixed.mask = clip
                let rest = UIBezierPath(rect: image.bounds)
                rest.append(part)
                let reverse = CAShapeLayer()
                reverse.frame = image.bounds
                reverse.fillRule = .evenOdd
                reverse.path = rest.cgPath
                image.layer.mask = reverse
                page.layer.insertSublayer(fixed, below: image.layer)
                pinDetails.append(fixed)
                return fixed
            }
            let hole = split(shadow, part: UIBezierPath(ovalIn: CGRect(
                x: 6.25 * scale, y: 21.55 * scale, width: 3.98 * scale, height: 2.6 * scale)))
            let contact = keyframes("opacity")
            contact.values = lifts.map { NSNumber(value: Double(max(0, 1 - 4 * $0))) }
            hole.add(contact, forKey: "contact")

            let shaft = UIBezierPath()
            shaft.move(to: CGPoint(x: 9 * scale, y: 16 * scale))
            shaft.addLine(to: CGPoint(x: 12.1 * scale, y: 18.25 * scale))
            shaft.addLine(to: CGPoint(x: 9 * scale, y: 24.2 * scale))
            shaft.addLine(to: CGPoint(x: 6 * scale, y: 23 * scale))
            shaft.close()
            let needle = split(pin, part: shaft)
            // Work in the tilted shaft's axis so its thickness stays constant.
            let restAngle = atan2(CGFloat(-9.1), CGFloat(6))
            let restLength = hypot(CGFloat(6), CGFloat(9.1))
            let flex = keyframes("transform")
            flex.values = lifts.map { f -> NSValue in
                let dx = 6 + 2.6 * f
                let dy = -9.1 - 4.7 * f
                let stretch = hypot(dx, dy) / restLength
                var t = CGAffineTransform(translationX: (-8 + 3.4 * f) * scale, y: (6.7 - 4.9 * f) * scale)
                t = t.rotated(by: atan2(dy, dx)).scaledBy(x: stretch, y: 1).rotated(by: -restAngle)
                t = t.translatedBy(x: 8 * scale, y: -6.7 * scale)
                return NSValue(caTransform3D: CATransform3DMakeAffineTransform(t))
            }
            needle.add(flex, forKey: "shaft")
        }
        pin.layer.add(head, forKey: "paperLand")
        shadow.layer.add(cast, forKey: "paperLand")
        shadow.layer.add(shade, forKey: "paperShade")
        CATransaction.commit()
    }
}


/// Cache one small tile per pitch, not a bitmap the height of every entry.
@MainActor
final class BearyDiaryLeaf: UIView {
    private static func makeGrains(for style: UIUserInterfaceStyle) -> [UIColor] {
        let pigment = BearyColors.diaryGrain.resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
        return (14...16).map { pitch in
            let side = CGFloat(pitch)
            let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { _ in
                pigment.setFill()
                UIBezierPath(ovalIn: CGRect(x: side / 2 - 0.8, y: side / 2 - 0.8, width: 1.6, height: 1.6)).fill()
            }
            return UIColor(patternImage: image)
        }
    }
    private static let lightGrains = makeGrains(for: .light)
    private static let darkGrains = makeGrains(for: .dark)
    private let texture = UIView()

    // Explicit treatment per host; never infer the grain view from layer order.
    func setGrainOpacity(_ opacity: CGFloat) {
        texture.alpha = max(0, min(1, opacity))
    }
    private var lastSize = CGSize.zero
    private var grainIndex = 0

    private func updateGrain() {
        let grains = traitCollection.userInterfaceStyle == .dark ? Self.darkGrains : Self.lightGrains
        texture.backgroundColor = grains[grainIndex]
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) else { return }
        updateGrain()
    }

    func apply(seed: UInt32) {
        backgroundColor = BearyColors.diaryPaper
        if texture.superview == nil {
            texture.isUserInteractionEnabled = false
            texture.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            texture.frame = bounds
            insertSubview(texture, at: 0)
        }
        grainIndex = Int(seed % 3)
        updateGrain()
        let tilt = (seed % 2 == 1 ? 1.0 : -1.0) * (0.48 + Double(seed % 5) * 0.10)
        transform = CGAffineTransform(rotationAngle: CGFloat(tilt * .pi / 180))
        layer.cornerRadius = BearyCorners.diaryLeaf
        layer.shadowColor = BearyColors.diaryShadow.cgColor
        setLifted(false)
    }

    func setLifted(_ lifted: Bool) {
        layer.shadowOffset = CGSize(width: 0, height: lifted ? 5 : 2)
        layer.shadowRadius = lifted ? 6 : 4
        layer.shadowOpacity = lifted ? 0.15 : 0.075
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard lastSize != bounds.size else { return }
        lastSize = bounds.size
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: layer.cornerRadius).cgPath
    }
}

@MainActor
enum BearyPaperFace {
    static func style(_ sheet: UIView, id: String?) {
        if let leaf = sheet as? BearyDiaryLeaf {
            let seed = (id ?? "").utf16.reduce(UInt32(7)) { ($0 &* 31) &+ UInt32($1) }
            leaf.apply(seed: seed)
            return
        }
        let variant = (id ?? "").utf8.reduce(0) { ($0 * 31 + Int($1)) % 3 }
        sheet.layer.cornerRadius = CGFloat(4 + variant * 2)
        sheet.layer.maskedCorners = variant == 0 ? [.layerMinXMinYCorner, .layerMaxXMaxYCorner] :
            [.layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        sheet.transform = CGAffineTransform(rotationAngle: CGFloat(variant - 1) * 0.004)
    }

    @discardableResult
    static func install(in host: UIView, id: String?) -> UIView {
        let sheet = UIView()
        sheet.isUserInteractionEnabled = false
        sheet.accessibilityElementsHidden = true
        sheet.backgroundColor = BearyColors.surface1Warm
        sheet.layer.cornerCurve = .continuous
        sheet.translatesAutoresizingMaskIntoConstraints = false
        host.insertSubview(sheet, at: 0)
        NSLayoutConstraint.activate([
            sheet.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 3),
            sheet.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -3),
            sheet.topAnchor.constraint(equalTo: host.topAnchor, constant: 3),
            sheet.bottomAnchor.constraint(equalTo: host.bottomAnchor, constant: -3)
        ])
        style(sheet, id: id)
        return sheet
    }
}
