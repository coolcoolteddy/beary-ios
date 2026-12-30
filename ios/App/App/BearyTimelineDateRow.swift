import UIKit

/// Shared by the timeline and the hostless UIKit tests. The caller supplies
/// the actual activation label, weather stack, status views and menu button.
final class BearyTimelineDateRow: UIView {
    struct Layout {
        let dateHeader: CGRect
        let stamp: CGRect
        let weather: CGRect
        let lock: CGRect
        let bookmark: CGRect
        let menu: CGRect
        let height: CGFloat

        init(width: CGFloat, dateSize: CGSize = .zero, stampSize: CGSize,
             weatherSize: CGSize, locked: Bool, marked: Bool) {
            // Day and localized weekday occupy their own line only on rows that
            // already display a date. The continuation keeps the original height.
            dateHeader = CGRect(x: 0, y: 0, width: min(width, dateSize.width), height: dateSize.height)
            let top = dateSize.height > 0 ? dateSize.height + BearySpace.sm : 0
            // Preserve the 28pt glyph box and its 44pt hit area at the right edge.
            let menuX = width - 28
            let markerX = menuX - 8 - (marked ? 13 : 0)
            let rightGap: CGFloat = marked ? (locked ? BearySpace.xs : BearySpace.tightGap) : 0
            let leftLimit = max(0, markerX - rightGap)
            let lockGap: CGFloat = locked && (stampSize.width > 0 || weatherSize.width > 0) ? BearySpace.tightGap : 0
            let available = max(0, leftLimit - (locked ? 13 : 0) - lockGap)
            let gap: CGFloat = stampSize.width > 0 && weatherSize.width > 0 ? BearySpace.sm : 0
            let wraps = weatherSize.width > 0 && stampSize.width + gap + weatherSize.width > available
            let first = max(28, stampSize.height, wraps ? 0 : weatherSize.height)
            let mid = top + first / 2
            menu = CGRect(x: menuX, y: mid - 14, width: 28, height: 28)
            bookmark = CGRect(x: markerX, y: mid - 6.5, width: 13, height: 13)
            stamp = CGRect(x: 0, y: mid - stampSize.height / 2,
                           width: min(available, stampSize.width), height: stampSize.height)
            let weatherX = wraps ? 0 : stamp.maxX + gap
            weather = weatherSize.width > 0
                ? CGRect(x: weatherX, y: wraps ? top + first : mid - weatherSize.height / 2,
                         width: min(weatherSize.width, wraps ? max(0, menuX - 8) : max(0, available - weatherX)),
                         height: weatherSize.height)
                : .zero
            // Lock remains in the left metadata group, never next to the bookmark.
            // At narrow widths the weather reflows; the lock remains by the time.
            let leftEnd = !wraps && weatherSize.width > 0 ? weather.maxX : stamp.maxX
            lock = CGRect(x: leftEnd + lockGap, y: mid - 6.5, width: 13, height: 13)
            height = top + first + (wraps ? max(24, weatherSize.height + 4) : 0)
        }
    }

    private let stamp: UILabel
    // Visual day header only. VoiceOver retains the single existing activation
    // target whose combined label includes day, weekday and each entry's time.
    let dateHeader: UILabel = {
        let label = UILabel()
        label.numberOfLines = 1
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.25
        label.baselineAdjustment = .alignCenters
        label.textColor = BearyColors.gray
        label.isAccessibilityElement = false
        label.accessibilityElementsHidden = true
        label.isUserInteractionEnabled = false
        label.isHidden = true
        return label
    }()
    private let weather: UIStackView
    private let weatherHost = UIView()
    private let weatherText: UILabel
    private let lock: UIView
    private let bookmark: UIView
    private let menu: UIButton
    private var date: String?
    private var weekday: String?
    private var time = ""
    private var dateSize = CGSize.zero
    private var stampSize = CGSize.zero
    private var weatherSize = CGSize.zero
    private var fittingWidth: CGFloat = 0

    init(stamp: UILabel, weather: UIStackView, weatherText: UILabel,
         lock: UIView, bookmark: UIView, menu: UIButton) {
        self.stamp = stamp
        self.weather = weather
        self.weatherText = weatherText
        self.lock = lock
        self.bookmark = bookmark
        self.menu = menu
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setContentCompressionResistancePriority(.required, for: .vertical)
        // As before the date or timestamp can scale only if its natural width cannot fit.
        stamp.adjustsFontSizeToFitWidth = true
        stamp.minimumScaleFactor = 0.25
        stamp.baselineAdjustment = .alignCenters
        weatherText.adjustsFontSizeToFitWidth = true
        weatherText.minimumScaleFactor = 0.5
        weather.accessibilityElementsHidden = true // merged into the row's activation label
        lock.isAccessibilityElement = false
        menu.bounds.size = CGSize(width: 28, height: 28)
        // A stack owns Auto Layout for its arranged subviews. Keep its
        // position in a frame-driven plain view and isolate the stack's
        // internal constraints from the row's absolute frame ownership.
        for view in [dateHeader, stamp, weatherHost, lock, bookmark, menu] as [UIView] {
            view.translatesAutoresizingMaskIntoConstraints = true
            addSubview(view)
        }
        weatherHost.isAccessibilityElement = false
        weatherHost.isUserInteractionEnabled = false
        weather.translatesAutoresizingMaskIntoConstraints = false
        weatherHost.addSubview(weather)
        NSLayoutConstraint.activate([
            weather.leadingAnchor.constraint(equalTo: weatherHost.leadingAnchor),
            weather.trailingAnchor.constraint(equalTo: weatherHost.trailingAnchor),
            weather.topAnchor.constraint(equalTo: weatherHost.topAnchor),
            weather.bottomAnchor.constraint(equalTo: weatherHost.bottomAnchor),
        ])
        bookmark.isHidden = true
    }

    required init?(coder: NSCoder) { nil }

    func configure(date: String?, weekday: String?, time: String, locked: Bool, marked: Bool) {
        self.date = date
        self.weekday = weekday
        self.time = time
        lock.isHidden = !locked
        bookmark.isHidden = !marked
        rebuildText()
    }

    // The activation host may be the body, title or stamp. Never read weather or
    // content into its accessibility label while the card is sealed.
    func activationText(protection: String?, sealed: Bool, title: String? = nil, body: String? = nil) -> String {
        let visualStamp = [dateHeader.text, stamp.text].compactMap { $0 }
            .filter { !$0.isEmpty }.joined(separator: " ")
        var parts = [visualStamp, protection]
        if !sealed {
            if !weather.isHidden && !weatherText.isHidden { parts.append(weatherText.text) }
            parts.append(title)
            parts.append(body)
        }
        return parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "，")
    }

    func applySealedAccessibility(protection: String?) {
        stamp.isAccessibilityElement = true
        stamp.accessibilityElementsHidden = false
        stamp.accessibilityTraits = .button
        stamp.accessibilityLabel = activationText(protection: protection, sealed: true)
        stamp.accessibilityHint = nil
    }

    var dayInMargin = false
    private func rebuildText() {
        let result = NSMutableAttributedString(string: "")
        func append(_ value: String?, font: UIFont) {
            guard let value, !value.isEmpty else { return }
            if result.length > 0 {
                result.append(NSAttributedString(string: " ", attributes: [.font: font, .kern: 2]))
            }
            result.append(NSAttributedString(string: value, attributes: [.font: font]))
        }
        let regular = BearyDynamicType.secondaryFont()
        append(date, font: BearyDynamicType.secondarySemiboldFont())
        append(weekday, font: regular)
        dateHeader.attributedText = NSAttributedString(attributedString: result)
        dateHeader.isHidden = dayInMargin || result.length == 0
        let dayNatural = dateHeader.isHidden ? CGSize.zero : dateHeader.intrinsicContentSize
        dateSize = CGSize(width: dayNatural.width, height: ceil(dayNatural.height))
        stamp.attributedText = NSAttributedString(
            string: time,
            attributes: [.font: BearyDynamicType.scaledFont(for: .monospacedDigitSystemFont(ofSize: 15, weight: .regular))])
        weatherText.font = regular
        let natural = time.isEmpty ? CGSize.zero : stamp.intrinsicContentSize
        stampSize = CGSize(width: natural.width, height: ceil(natural.height))
        weatherHost.isHidden = weather.isHidden
        let group = weather.isHidden ? CGSize.zero : weatherHost.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        weatherSize = CGSize(width: group.width, height: ceil(group.height))
        invalidateIntrinsicContentSize()
        setNeedsLayout()
    }

    func setMarked(_ marked: Bool) {
        guard bookmark.isHidden == marked else { return }
        bookmark.isHidden = !marked
        invalidateIntrinsicContentSize()
        setNeedsLayout()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory
            || previousTraitCollection?.legibilityWeight != traitCollection.legibilityWeight {
            rebuildText()
        }
    }

    // UITableView asks for a height before assigning the final cell bounds.
    func prepareForWidth(_ width: CGFloat) {
        guard width > 0, width != fittingWidth else { return }
        fittingWidth = width
        invalidateIntrinsicContentSize()
        setNeedsLayout()
    }

    private func layout(for width: CGFloat) -> Layout {
        Layout(width: width, dateSize: dateSize, stampSize: stampSize, weatherSize: weatherSize,
               locked: !lock.isHidden, marked: !bookmark.isHidden)
    }

    override var intrinsicContentSize: CGSize {
        let width = fittingWidth > 0 ? fittingWidth : bounds.width
        return CGSize(width: UIView.noIntrinsicMetric, height: layout(for: width).height)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0 else { return }
        prepareForWidth(bounds.width)
        let frames = layout(for: bounds.width)
        dateHeader.frame = frames.dateHeader
        // A legacy panel entry can have a visible day but no actual time.
        // Keep the existing activation target reachable without inventing time text.
        stamp.frame = time.isEmpty && !dateHeader.isHidden ? frames.dateHeader : frames.stamp
        if !weather.isHidden {
            weatherHost.frame = frames.weather
            weatherHost.layoutIfNeeded()
        }
        lock.frame = frames.lock
        bookmark.frame = frames.bookmark
        // Press feedback can transform the button. Do not resize its transformed frame.
        menu.center = CGPoint(x: frames.menu.midX, y: frames.menu.midY)
    }
}
