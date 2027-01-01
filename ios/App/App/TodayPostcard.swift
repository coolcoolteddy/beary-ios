import UIKit

// Beary-Postcard-R2: the paper slides out of a clipped slot, never a table row.
final class TodayPostcard: UIView {
    static func text(_ key: String) -> String {
        NSLocalizedString(key, tableName: "TodayPostcard", comment: "")
    }

    private weak var source: UIView?
    private let veil = UIControl()
    private let slot = UIView()
    private let paper = UIView()
    private let inside = UIScrollView()
    private let place = UILabel()
    private let line = UILabel()
    private let stamp = Postmark()
    private var clock: CADisplayLink?
    private var began: CFTimeInterval = 0
    private var amount: CGFloat = 0
    private var origin: CGFloat = 0
    private var opening = true
    private var dragStart: CGFloat = 0
    var onClose: (() -> Void)?
    var onProgress: ((CGFloat) -> Void)?

    init(source: UIView, scene: String, date: String, host: UIView) {
        self.source = source
        super.init(frame: host.bounds)
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        accessibilityViewIsModal = true
        veil.backgroundColor = UIColor(red: 71/255, green: 54/255, blue: 25/255, alpha: 19/255)
        veil.accessibilityIdentifier = "today.postcard.dismiss"
        veil.isAccessibilityElement = true
        veil.accessibilityTraits = .button
        veil.accessibilityLabel = Self.text("postcard.close")
        veil.addTarget(self, action: #selector(close), for: .touchUpInside)
        addSubview(veil)
        slot.clipsToBounds = true
        addSubview(slot)
        slot.addSubview(paper)
        slot.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(slotTapped(_:))))
        paper.accessibilityIdentifier = "today.postcard"
        paper.isAccessibilityElement = true
        paper.addSubview(inside)
        inside.contentInsetAdjustmentBehavior = .never
        inside.scrollsToTop = false
        paper.layer.cornerRadius = 5 // beary-lint: allow R2 letter paper has a 5pt edge, not a grouped card.
        paper.backgroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark ? BearyColors.surface1Warm :
                UIColor(red: 1, green: 250/255, blue: 240/255, alpha: 1)
        }
        paper.layer.shadowColor = BearyColors.diaryShadow.cgColor
        paper.layer.shadowRadius = 8.5
        paper.layer.shadowOpacity = 0.1
        paper.layer.shadowOffset = CGSize(width: 0, height: 5)
        place.text = Self.text("postcard." + scene + ".title")
        line.text = Self.text("postcard." + scene + ".line")
        place.font = BearyDynamicType.scaledFont(for: .systemFont(ofSize: 19, weight: .bold), textStyle: .headline)
        line.font = BearyDynamicType.scaledFont(for: .systemFont(ofSize: 16), textStyle: .body)
        for label in [place, line] {
            label.numberOfLines = 0
            label.adjustsFontForContentSizeCategory = true
            label.textColor = UIColor { traits in
                traits.userInterfaceStyle == .dark || traits.accessibilityContrast == .high ? BearyColors.ink :
                    UIColor(red: 73/255, green: 63/255, blue: 49/255, alpha: 1)
            }
            inside.addSubview(label)
        }
        paper.accessibilityLabel = [place.text, line.text, date].compactMap { $0 }.joined(separator: ", ")
        stamp.date = date
        stamp.isOpaque = false
        stamp.registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) { (view: Postmark, _: UITraitCollection) in
            view.setNeedsDisplay()
        }
        stamp.isUserInteractionEnabled = false
        inside.addSubview(stamp)
        accessibilityElements = [paper, veil]
        let pull = UIPanGestureRecognizer(target: self, action: #selector(drag(_:)))
        pull.delegate = pullGate
        paper.addGestureRecognizer(pull)
        inside.panGestureRecognizer.require(toFail: pull)
        NotificationCenter.default.addObserver(self, selector: #selector(policyChanged),
            name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(withdraw),
            name: UIApplication.willResignActiveNotification, object: nil)
    }

    required init?(coder: NSCoder) { nil }

    func reveal() {
        setNeedsLayout()
        layoutIfNeeded()
        flip(true)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let source else { return }
        veil.frame = bounds
        let anchor = source.convert(source.bounds, to: self)
        let w = min(550, min(bounds.width, anchor.width) - 40)
        guard w > 100 else { return }
        let stacked = w < 310 || traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        let column = stacked ? w - 36 : w - 131
        let titleHeight = ceil(place.sizeThatFits(CGSize(width: w - 36, height: .greatestFiniteMagnitude)).height)
        let lineHeight = ceil(line.sizeThatFits(CGSize(width: column, height: .greatestFiniteMagnitude)).height)
        place.frame = CGRect(x: 18, y: 20, width: w - 36, height: titleHeight)
        line.frame = CGRect(x: 18, y: place.frame.maxY + 7, width: column, height: lineHeight)
        let contentHeight = max(117, line.frame.maxY + (stacked ? 74 : 16))
        let limit = max(1, bounds.height - safeAreaInsets.top - safeAreaInsets.bottom - 12)
        let height = min(contentHeight, limit)
        inside.frame = CGRect(x: 0, y: 0, width: w, height: height)
        inside.isScrollEnabled = contentHeight > height
        inside.contentSize = CGSize(width: w, height: contentHeight)
        if !inside.isScrollEnabled { inside.contentOffset = .zero }
        let left = max(0, min(bounds.width - w, anchor.midX - w / 2))
        let y = max(safeAreaInsets.top, min(anchor.maxY - 2, bounds.height - safeAreaInsets.bottom - height - 12))
        slot.frame = CGRect(x: 0, y: y, width: bounds.width, height: height + 12)
        paper.bounds = CGRect(x: 0, y: 0, width: w, height: height)
        paper.center = CGPoint(x: left + w / 2, y: 6 + height / 2)
        stamp.bounds = CGRect(x: 0, y: 0, width: 88, height: 54)
        stamp.center = CGPoint(x: w - 57, y: contentHeight - 37)
        stamp.transform = CGAffineTransform(rotationAngle: -.pi / 15)
        paint(amount)
    }

    @objc private func slotTapped(_ tap: UITapGestureRecognizer) {
        if !paper.bounds.contains(tap.location(in: paper)) { close() }
    }

    private lazy var pullGate = PullGate(scroll: inside)
    @MainActor private final class PullGate: NSObject, UIGestureRecognizerDelegate {
        private weak var scroll: UIScrollView?
        init(scroll: UIScrollView) { self.scroll = scroll }
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer, let scroll else { return false }
            return scroll.contentOffset.y <= 0 && pan.velocity(in: scroll).y > 0
        }
    }

    @objc private func drag(_ pan: UIPanGestureRecognizer) {
        let distance = max(0, pan.translation(in: self).y)
        switch pan.state {
        case .began:
            stop()
            dragStart = amount
        case .changed:
            if !UIAccessibility.isReduceMotionEnabled { paint(max(0.01, dragStart - distance / 165)) }
        case .ended: flip(distance <= 34)
        case .cancelled, .failed: flip(true)
        default: break
        }
    }

    @objc private func close() { if opening { flip(false) } }
    override func accessibilityPerformEscape() -> Bool { close(); return true }
    @objc private func policyChanged() { flip(opening) }
    private func stop() {
        clock?.invalidate()
        clock = nil
    }
    @objc func withdraw() {
        stop()
        guard let completion = onClose else { return }
        onClose = nil
        onProgress = nil
        removeFromSuperview()
        completion()
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil && superview != nil { withdraw() }
    }
    private func flip(_ open: Bool) {
        stop()
        opening = open
        origin = amount
        began = CACurrentMediaTime()
        guard !UIAccessibility.isReduceMotionEnabled else { finish(); return }
        let link = CADisplayLink(target: self, selector: #selector(step(_:)))
        clock = link
        link.add(to: .main, forMode: .common)
    }

    private func finish() {
        stop()
        let target = opening ? paper : source
        paint(opening ? 1 : 0)
        if !opening { withdraw() }
        if UIAccessibility.isVoiceOverRunning {
            UIAccessibility.post(notification: .screenChanged, argument: target)
        }
    }

    @objc private func step(_ sender: CADisplayLink) {
        guard window != nil, source?.window === window else { withdraw(); return }
        let end: CGFloat = opening ? 1 : 0
        let duration: Double = (opening ? 0.440 : 0.305) * max(0.4, Double(abs(end - origin)))
        let p = CGFloat(max(0, (sender.targetTimestamp - began) / duration))
        guard p < 1 else { finish(); return }
        func ease(_ t: CGFloat) -> CGFloat { t * t * (3 - 2 * t) }
        func curve(_ t: CGFloat) -> CGFloat {
            t < 0.32 ? 0.29 * ease(t / 0.32) : 0.29 + 0.71 * ease((t - 0.32) / 0.68)
        }
        let progress = opening ? curve(p) : 1 - curve(1 - p)
        paint(origin + (end - origin) * progress)
    }

    private func paint(_ value: CGFloat) {
        amount = value
        veil.alpha = value
        let rest = UIAccessibility.isReduceMotionEnabled ? 0 : 1 - value
        paper.transform = CGAffineTransform(translationX: 0, y: -(paper.bounds.height + 22) * rest)
            .rotated(by: rest * .pi / 36)
        onProgress?(value)
    }
}

private final class Postmark: UIView {
    var date = ""
    override func draw(_ rect: CGRect) {
        guard let g = UIGraphicsGetCurrentContext() else { return }
        g.scaleBy(x: bounds.width / 96, y: bounds.height / 58)
        let color = traitCollection.userInterfaceStyle == .dark ? BearyColors.orange :
            UIColor(red: 176/255, green: 96/255, blue: 60/255, alpha: 0.86)
        g.setStrokeColor(color.cgColor)
        g.setLineWidth(1.35)
        g.setLineCap(.round)
        for i in 0..<3 {
            let y = CGFloat(20 + i * 6)
            g.move(to: CGPoint(x: 2, y: y))
            for j in 0..<3 {
                let x = CGFloat(2 + j * 16)
                g.addQuadCurve(to: CGPoint(x: x + 16, y: y), control: CGPoint(x: x + 8, y: y + (j == 1 ? 5 : -5)))
            }
        }
        g.move(to: CGPoint(x: 90, y: 29))
        g.addCurve(to: CGPoint(x: 39, y: 30), control1: CGPoint(x: 91, y: 61), control2: CGPoint(x: 40, y: 62))
        g.addCurve(to: CGPoint(x: 90, y: 29), control1: CGPoint(x: 38, y: -4), control2: CGPoint(x: 90, y: -5))
        g.move(to: CGPoint(x: 86, y: 29))
        g.addCurve(to: CGPoint(x: 43, y: 30), control1: CGPoint(x: 87, y: 56), control2: CGPoint(x: 44, y: 57))
        g.addCurve(to: CGPoint(x: 86, y: 29), control1: CGPoint(x: 42, y: 1), control2: CGPoint(x: 86, y: 1))
        g.addLines(between: [CGPoint(x: 54, y: 19), CGPoint(x: 60, y: 20), CGPoint(x: 65, y: 13),
                             CGPoint(x: 69, y: 20), CGPoint(x: 75, y: 19)])
        g.move(to: CGPoint(x: 54, y: 39))
        g.addQuadCurve(to: CGPoint(x: 75, y: 39), control: CGPoint(x: 64, y: 43))
        g.strokePath()
        let sealSize: CGFloat = 11 // Coordinates in the 96 by 58 postmark artwork.
        let attrs: [NSAttributedString.Key: Any] = [.foregroundColor: color,
            .font: UIFont(name: "Georgia", size: sealSize) ?? UIFont.systemFont(ofSize: sealSize)]
        let width = (date as NSString).size(withAttributes: attrs).width
        (date as NSString).draw(at: CGPoint(x: 65 - width / 2, y: 22), withAttributes: attrs)
    }
}
