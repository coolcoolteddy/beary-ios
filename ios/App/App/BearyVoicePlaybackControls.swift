import UIKit

/// One 44pt+ adjustable, seekable plot plus the original time row.
/// The displayed position changes only after the owning player acknowledges it.
final class BearyVoiceSeekTrack: UIControl {
    var peaks: [CGFloat] = [] { didSet { setNeedsDisplay() } }
    var suppressPlot = false { didSet { setNeedsDisplay() } }
    private(set) var fraction: CGFloat = 0
    private(set) var requestedFraction: CGFloat = 0
    var shouldSeek: (() -> Bool)?
    let plotHeight: CGFloat = 24
    var plotRect: CGRect {
        CGRect(x: 0, y: 0, width: bounds.width, height: min(plotHeight, bounds.height))
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        isAccessibilityElement = true
        accessibilityTraits = [.adjustable]
        accessibilityLabel = NSLocalizedString("composer.voice.seek", comment: "")
        backgroundColor = .clear
        isOpaque = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setProgress(_ value: CGFloat) {
        let next = value.isFinite ? min(1, max(0, value)) : 0
        requestedFraction = next
        guard next != fraction else { return }
        fraction = next
        setNeedsDisplay()
    }

    func setTimeValue(_ current: String, duration: String) {
        let value = String(format: NSLocalizedString("composer.voice.seek_value_format", comment: ""), current, duration)
        if accessibilityValue != value { accessibilityValue = value }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) { setNeedsDisplay() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        super.draw(rect)
        let plot = plotRect
        guard !suppressPlot, !plot.isEmpty else { return }
        let muted = BearyColors.gray.withAlphaComponent(0.45)
        if peaks.isEmpty {
            // No file samples yet: an honest progress line, never fake bars.
            muted.setFill()
            UIBezierPath(roundedRect: CGRect(x: 0, y: plot.midY - 1, width: plot.width, height: 2), cornerRadius: 1).fill()
            if fraction > 0 {
                BearyColors.ink.setFill()
                UIBezierPath(roundedRect: CGRect(x: 0, y: plot.midY - 1, width: plot.width * fraction, height: 2), cornerRadius: 1).fill()
            }
        } else {
            for segment in BearyVoiceMorphGeometry.destination(peaks: peaks, in: plot) {
                guard let first = segment.points.first, let last = segment.points.last else { continue }
                ((first.x + last.x) / 2 <= plot.width * fraction ? BearyColors.ink : muted).setStroke()
                let path = UIBezierPath()
                path.move(to: first)
                for point in segment.points.dropFirst() { path.addLine(to: point) }
                path.lineWidth = segment.width
                path.lineCapStyle = .round
                path.stroke()
            }
        }
        guard fraction > 0, plot.width >= 6 else { return }
        let x = max(3, min(plot.width - 3, plot.width * fraction))
        let top = plot.minY + 3
        BearyColors.ink.setFill()
        let cursorWidth: CGFloat = 1.5
        UIBezierPath(roundedRect: CGRect(x: x - cursorWidth / 2, y: top, width: cursorWidth, height: max(2, plot.height - 4)), cornerRadius: cursorWidth / 2).fill()
        UIBezierPath(ovalIn: CGRect(x: x - 3, y: top - 3, width: 6, height: 6)).fill()
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        isEnabled && shouldSeek?() != false && super.point(inside: point, with: event)
    }

    private func request(_ value: CGFloat) {
        guard isEnabled, shouldSeek?() != false, value.isFinite else { return }
        requestedFraction = min(1, max(0, value))
        sendActions(for: .valueChanged)
    }

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        guard isEnabled, shouldSeek?() != false, bounds.width > 0 else { return false }
        request(touch.location(in: self).x / bounds.width)
        return true
    }

    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        guard isEnabled, shouldSeek?() != false, bounds.width > 0 else { return false }
        request(touch.location(in: self).x / bounds.width)
        return true
    }

    override func accessibilityIncrement() { request(requestedFraction + 0.05) }
    override func accessibilityDecrement() { request(requestedFraction - 0.05) }
}

/// Non-interactive, in-memory geometry only. Hold the actual last curve while
/// real PCM is pending, then rotate/elongate contiguous segments into bars.
final class BearyVoiceMorphOverlay: UIView {
    private var start: [BearyVoiceMorphGeometry.Segment] = []
    private var end: [BearyVoiceMorphGeometry.Segment] = []
    private var visible: [BearyVoiceMorphGeometry.Segment] = []
    private var started: CFTimeInterval = 0
    private var fraction: CGFloat = 0
    private var displayLink: CADisplayLink?
    var onFinished: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
        isAccessibilityElement = false
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { displayLink?.invalidate() }

    func hold(points: [CGPoint], source: CGRect) {
        start = BearyVoiceMorphGeometry.source(normalized: points, in: source)
        visible = start
        fraction = 0
        setNeedsDisplay()
    }

    func begin(peaks: [CGFloat], destination: CGRect) -> Bool {
        guard displayLink == nil, !start.isEmpty, !peaks.isEmpty else { return false }
        end = BearyVoiceMorphGeometry.destination(peaks: peaks, in: destination)
        guard end.count == start.count else { return false }
        started = CACurrentMediaTime()
        let link = CADisplayLink(target: WeakTarget(self), selector: #selector(WeakTarget.tick(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
        return true
    }

    private final class WeakTarget {
        weak var owner: BearyVoiceMorphOverlay?
        init(_ owner: BearyVoiceMorphOverlay) { self.owner = owner }
        @objc func tick(_ link: CADisplayLink) { owner?.tick(link) }
    }

    private func tick(_ link: CADisplayLink) {
        let raw = CGFloat(min(1, max(0, (link.timestamp - started) / BearyMotion.normal)))
        fraction = 1 - pow(1 - raw, 3)
        visible = BearyVoiceMorphGeometry.interpolate(start, end, fraction: fraction)
        setNeedsDisplay()
        if raw >= 1 {
            let callback = onFinished
            cancel()
            callback?()
        }
    }

    func cancel() {
        displayLink?.invalidate()
        displayLink = nil
        onFinished = nil
        visible = []
        start = []
        end = []
        removeFromSuperview()
    }

    override func draw(_ rect: CGRect) {
        let from = BearyColors.orange.resolvedColor(with: traitCollection)
        let to = BearyColors.gray.withAlphaComponent(0.45).resolvedColor(with: traitCollection)
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 1
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 1
        from.getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
        to.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        let t = fraction
        UIColor(red: r1 + (r2 - r1) * t, green: g1 + (g2 - g1) * t,
                blue: b1 + (b2 - b1) * t, alpha: a1 + (a2 - a1) * t).setStroke()
        for segment in visible {
            guard let first = segment.points.first else { continue }
            let path = UIBezierPath()
            path.move(to: first)
            for point in segment.points.dropFirst() { path.addLine(to: point) }
            path.lineWidth = segment.width
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.stroke()
        }
    }
}
