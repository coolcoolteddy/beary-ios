import UIKit

/// The artwork accepts only a layout bit. The three template masks partition
/// the approved R2 alpha channel. No diary data, random seeds or drawing loop.
final class BearySealArtwork: UIView {
    static let textHeight: CGFloat = 68
    static let mediaGap: CGFloat = 16
    static let ratio: CGFloat = 3.0 / 4.0
    static let lead: TimeInterval = 0.09
    static let tail: TimeInterval = 0.15
    static let fadeKey = "beary.seal.opacity"

    private let ink = (0..<3).map { _ in UIImageView() }
    private let frost = UIImageView()
    private(set) var hasMedia = false
    private var loaded = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        for plane in ink { addSubview(plane) }
        frost.clipsToBounds = true
        frost.layer.cornerRadius = BearyCorners.single
        frost.alpha = 0.94
        frost.isHidden = true
        addSubview(frost)
    }

    required init?(coder: NSCoder) { nil }

    static func mediaFrame(width: CGFloat) -> CGRect {
        CGRect(x: 0, y: textHeight + mediaGap, width: width, height: width * ratio)
    }

    func configure(hasMedia: Bool) {
        self.hasMedia = hasMedia
        if !loaded {
            for (index, plane) in ink.enumerated() {
                plane.image = UIImage(named: "seal_ink_\(index)")?.withRenderingMode(.alwaysTemplate)
                plane.tintColor = BearyColors.ink
            }
            loaded = true
        }
        frost.isHidden = !hasMedia
        refreshAppearance()
        setNeedsLayout()
    }

    private func refreshAppearance() {
        let dark = traitCollection.userInterfaceStyle == .dark
        for plane in ink { plane.alpha = dark ? 0.99 : 0.87 }
        frost.image = hasMedia ? UIImage(named: "seal_frost", in: nil, compatibleWith: traitCollection) : nil
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if loaded, traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            refreshAppearance()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let textFrame = CGRect(x: 0, y: 0, width: bounds.width, height: Self.textHeight)
        for plane in ink { plane.frame = textFrame }
        frost.frame = Self.mediaFrame(width: bounds.width)
    }

    /// At most four compositor animations. Model opacity stays intact on abort.
    private static let endOpacity: [Float] = [0.15, 0.52, 0.88, 0.65]
    private var planes: [CALayer] { ink.map { $0.layer } + (hasMedia ? [frost.layer] : []) }

    func beginDissolve(reduced: Bool) {
        let targets = reduced ? [layer] : planes
        for (index, target) in targets.enumerated() {
            let end: Float = reduced ? 0.55 : Self.endOpacity[index]
            Self.fade(target, from: target.opacity, to: target.opacity * end, duration: Self.lead)
        }
    }

    // Continue each plane from its lead opacity, with no brightness step
    // when the verified row is rebound. No per-particle work during a frame.
    func finishDissolve(reduced: Bool) {
        if reduced {
            Self.fade(layer, from: 0.55, to: 0, duration: Self.tail)
            return
        }
        for (index, target) in planes.enumerated() {
            Self.fade(target, from: target.opacity * Self.endOpacity[index], to: 0, duration: Self.tail)
        }
    }

    static func fade(_ target: CALayer, from: Float, to: Float, duration: TimeInterval) {
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        animation.fillMode = .forwards
        animation.isRemovedOnCompletion = false
        animation.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
        target.add(animation, forKey: fadeKey)
    }

    func reset() {
        layer.removeAnimation(forKey: Self.fadeKey)
        for plane in ink { plane.layer.removeAnimation(forKey: Self.fadeKey) }
        frost.layer.removeAnimation(forKey: Self.fadeKey)
    }
}

final class BearySealSlot: UIView {
    let artwork = BearySealArtwork()
    private(set) weak var transient: BearySealArtwork?
    private var fadingLayers: [CALayer] = []
    private var sizing: NSLayoutConstraint?
    private var transition = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        addSubview(artwork)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        artwork.frame = bounds
    }

    func clear() {
        finish()
        accessibilityElementsHidden = true
        isUserInteractionEnabled = false
    }

    func seal(hasMedia: Bool) {
        clear()
        if sizing == nil || artwork.hasMedia != hasMedia {
            sizing?.isActive = false
            let height = BearySealArtwork.textHeight
            let constraint = hasMedia
                ? heightAnchor.constraint(equalTo: widthAnchor, multiplier: BearySealArtwork.ratio,
                                          constant: height + BearySealArtwork.mediaGap)
                : heightAnchor.constraint(equalToConstant: height)
            constraint.priority = UILayoutPriority(999)
            constraint.isActive = true
            sizing = constraint
        }
        artwork.configure(hasMedia: hasMedia)
    }

    // Only the synthetic layer moves out of the arranged slot. The original
    // UIKit views stay in their own hierarchy and keep their actions and AX.
    func reveal(in host: UIView, frame: CGRect, fading targets: [UIView], reduced: Bool,
                completion: @escaping () -> Void) {
        finish()
        guard let window, host.window === window, !window.isHidden, !frame.isEmpty,
              host.convert(frame, to: window).intersects(window.bounds) else { completion(); return }
        let ticket = transition
        let overlay = BearySealArtwork(frame: frame)
        overlay.configure(hasMedia: artwork.hasMedia)
        host.addSubview(overlay)
        overlay.layoutIfNeeded()
        transient = overlay
        overlay.finishDissolve(reduced: reduced)
        let duration = BearySealArtwork.tail
        fadingLayers = targets.prefix(3).map { $0.layer }
        for layer in fadingLayers {
            BearySealArtwork.fade(layer, from: 0, to: layer.opacity, duration: duration)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
            guard let self, self.transition == ticket else { return }
            self.finish()
            completion()
        }
    }

    func finish() {
        transition &+= 1
        artwork.reset()
        transient?.reset()
        transient?.removeFromSuperview()
        transient = nil
        for layer in fadingLayers { layer.removeAnimation(forKey: BearySealArtwork.fadeKey) }
        fadingLayers.removeAll()
    }
}
