import UIKit

/// A single print with up to two companions from that same entry. The uneven edge is
/// an alpha mask on the image. It never captures pixels for a second, stale snapshot.
final class BearyReviewPrints: UIView {
    let prints = (0..<3).map { _ in ProfilePhotoButton(type: .custom) }
    private(set) var ids: [BearyProfilePhotoID] = []
    private(set) var presented = BearyReviewPrintState<BearyProfilePhotoID>()
    private let subscriptions = BearyReviewPrintSubscriptions()
    private weak var boundSource: BearyProfilePhotoSource?
    private var boundScope: BearyPeopleStore.ExposureScope?
    private var boundReviewRevision: Int?
    private var boundWidth: CGFloat = 0
    private var revision: Int { presented.generation }

    override init(frame: CGRect) {
        super.init(frame: frame)
        for button in prints {
            button.isHidden = true
            button.backgroundColor = BearyColors.surface2
            button.imageView?.contentMode = .scaleAspectFill
            button.contentHorizontalAlignment = .fill
            button.contentVerticalAlignment = .fill
            button.imageView?.clipsToBounds = true
            button.clipsToBounds = true
            button.accessibilityHint = NSLocalizedString("diary.image.accessibility_hint_view", comment: "")
            addSubview(button)
        }

    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard !ids.isEmpty, bounds.width > 0 else { return }
        let gap: CGFloat = 3
        let side = max(44, (bounds.width - gap) / 2.8)
        let wide = ids.count == 1 ? bounds.width : bounds.width - side - gap
        for (index, button) in prints.enumerated() where ids.indices.contains(index) {
            let h = ids.count == 2 ? bounds.height : (bounds.height - gap) / 2
            button.frame = index == 0 ? CGRect(x: 0, y: 0, width: wide, height: bounds.height) :
                CGRect(x: wide + gap, y: CGFloat(index - 1) * (h + gap), width: side, height: h)
            let path = UIBezierPath()
            let w = button.bounds.width, height = button.bounds.height
            let edge: [CGFloat] = [1, 2.2, 0.6, 1.5, 0.3, 2.1, 1.5, 0.5, 1]
            path.move(to: CGPoint(x: 0, y: edge[0]))
            for i in 1...8 { path.addLine(to: CGPoint(x: w * CGFloat(i) / 8, y: edge[i])) }
            for i in (0...8).reversed() {
                path.addLine(to: CGPoint(x: w * CGFloat(i) / 8, y: height - edge[8 - i]))
            }
            path.close()
            let mask = CAShapeLayer()
            mask.path = path.cgPath
            button.layer.mask = mask
        }
    }

    func clear() {
        presented.reset()
        subscriptions.cancelAll()
        boundSource = nil
        boundScope = nil
        boundReviewRevision = nil
        boundWidth = 0
        ids.removeAll()
        for button in prints {
            button.layer.removeAllAnimations()
            button.cancelTracking(with: nil)
            button.isHidden = true
            button.photoID = nil
            button.failed = false
            button.setImage(nil, for: .normal)
            button.setTitle(nil, for: .normal)
            button.accessibilityLabel = nil
        }
        isHidden = true
    }

    func bind(_ photos: [BearyProfilePhotoID], owner: BearyProfileViewController, preserveMatching: Bool = false) {
        guard owner.photoSourceIsCurrent, let original = owner.photoSource,
              let scope = owner.currentReviewExposure()?.scope, !photos.isEmpty else {
            clear()
            return
        }
        let nextIDs = Array(photos.prefix(prints.count))
        let requestedWidth = max(1, owner.headerWidthValue) * traitCollection.displayScale
        // Returning to the same authorized paper is not a new image request.
        // Keep in-flight subscriptions and the deduplication footprint of
        // already visible photos. Explicit retry still rebinds.
        if preserveMatching, !isHidden, ids == nextIDs,
           boundSource === original, boundScope == scope,
           boundReviewRevision == owner.reviewPhotoRevision, boundWidth == requestedWidth {
            return
        }
        clear()
        let source = original.ticketOnly
        guard source.isCurrent else { return }
        let request = revision, epoch = owner.reviewPhotoRevision
        boundSource = original
        boundScope = scope
        boundReviewRevision = epoch
        boundWidth = requestedWidth
        ids = nextIDs
        isHidden = false
        setNeedsLayout()
        for (i, id) in ids.enumerated() {
            let button = prints[i]
            button.photoID = id
            button.accessibilityLabel = String(format: NSLocalizedString("profile.photo_indexed_accessibility", comment: ""), i + 1)
            button.isHidden = false
            button.removeTarget(owner, action: #selector(BearyProfileViewController.photosWallButtonTapped(_:)), for: .touchUpInside)
            button.addTarget(owner, action: #selector(BearyProfileViewController.photosWallButtonTapped(_:)), for: .touchUpInside)
            guard let url = BearyImageURLs.imageURL(key: id.imageKey, thumb: true) else {
                button.failed = true
                button.setTitle(NSLocalizedString("common.retry", comment: ""), for: .normal)
                button.accessibilityLabel = button.currentTitle
                continue
            }
            let width = requestedWidth * (i == 0 ? 1 : 0.32)
            let task = BearyImageLoader.shared.load(url: url, downsampleToWidth: width) { [weak self, weak button, weak owner] image in
                guard let self, request == self.revision else { return }
                self.subscriptions.finish(slot: i)
                guard let button, button.photoID == id,
                      source.isCurrent, let owner, owner.currentReviewExposure() != nil,
                      epoch == owner.reviewPhotoRevision, owner.reviewIndex?.offsets[id] != nil,
                      !self.isHidden, !button.isHidden else { return }
                button.setImage(image, for: .normal)
                if self.presented.accept(id, request: request, current: source.isCurrent, loaded: image != nil) {
                    owner.reviewPrintDidChange()
                } else if image == nil {
                    button.failed = true
                    button.setTitleColor(BearyColors.ink, for: .normal)
                    button.titleLabel?.font = BearyDynamicType.secondaryFont()
                    button.setTitle(NSLocalizedString("common.retry", comment: ""), for: .normal)
                    button.accessibilityLabel = NSLocalizedString("common.retry", comment: "")
                }
            }
            subscriptions.track(task, slot: i)
        }
    }
}

final class BearyReviewMomentView: UIStackView {
    let rail = BearyReviewWeekRail(frame: .zero)
    let photos = BearyReviewPrints(frame: .zero)
    let marker = BearyBookmarkMarkerView(frame: .zero)
    let read = UIControl()
    let more = BearyHit44Button(type: .system)
    private let header = UIStackView()
    private let day = UILabel()
    private let moment = UIStackView()
    private let peekViewport = UIView()
    private var peekHeight: NSLayoutConstraint!
    private var naturalMomentHeight: NSLayoutConstraint!
    private var heldPeekHeight: CGFloat?
    private var heldPeekWidth: CGFloat = 0
    private var revealMask: CAShapeLayer?
    private var peekAnimator: UIViewPropertyAnimator?
    private let weekLine = UIStackView()
    private let words = UIStackView()
    private var printWidth: NSLayoutConstraint!
    private var printHeight: NSLayoutConstraint!
    private let meta = UILabel()
    let place = BearyHit44Button(type: .custom)
    private(set) var placeEntryID: String?
    private let headline = UILabel()
    private let excerpt = UILabel()
    private let tags = UILabel()
    private let empty = UILabel()
    private let info = UIStackView()
    private let text = UIStackView()
    private let title = UILabel()
    private let titleRow = UIStackView()
    private let track = UIView()
    private var trackWidth: NSLayoutConstraint!
    private var trackHeight: NSLayoutConstraint!

    override init(frame: CGRect) {
        super.init(frame: frame)
        axis = .vertical
        spacing = BearySpace.sm
        header.spacing = BearySpace.sm
        header.alignment = .center
        title.text = NSLocalizedString("profile.week.title", comment: "")
        title.accessibilityTraits.insert(.header)
        let heading = UIStackView(arrangedSubviews: [BearyReviewPaper.glyph(.week), title])
        heading.spacing = BearySpace.sm
        heading.alignment = .center
        header.addArrangedSubview(heading)
        header.addArrangedSubview(day)
        day.textAlignment = .right
        header.setContentCompressionResistancePriority(.required, for: .vertical)
        addArrangedSubview(header)
        track.addSubview(rail)
        rail.translatesAutoresizingMaskIntoConstraints = false
        trackWidth = rail.widthAnchor.constraint(equalTo: track.widthAnchor)
        trackHeight = track.heightAnchor.constraint(equalToConstant: rail.intrinsicContentSize.height)
        NSLayoutConstraint.activate([
            trackWidth, trackHeight, rail.topAnchor.constraint(equalTo: track.topAnchor),
            rail.bottomAnchor.constraint(equalTo: track.bottomAnchor), rail.centerXAnchor.constraint(equalTo: track.centerXAnchor),
        ])
        addArrangedSubview(track)
        moment.axis = .vertical
        moment.spacing = BearySpace.sm
        // A real clipping viewport, rather than an outgoing copy of the diary.
        // The new stack always receives its natural height; only the aperture
        // is held while the finger scrubs across the rail.
        peekViewport.clipsToBounds = true
        addArrangedSubview(peekViewport)
        moment.translatesAutoresizingMaskIntoConstraints = false
        peekViewport.addSubview(moment)
        peekHeight = peekViewport.heightAnchor.constraint(equalToConstant: 0)
        naturalMomentHeight = moment.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            peekHeight, naturalMomentHeight,
            moment.leadingAnchor.constraint(equalTo: peekViewport.leadingAnchor),
            moment.trailingAnchor.constraint(equalTo: peekViewport.trailingAnchor),
            moment.topAnchor.constraint(equalTo: peekViewport.topAnchor)
        ])
        setCustomSpacing(14, after: header)
        setCustomSpacing(BearySpace.xs, after: track)
        // The preview details span the whole column; only the text and prints
        // form a split row. Text-only entries use the same row without a date banner.
        moment.addArrangedSubview(info)
        moment.addArrangedSubview(weekLine)
        weekLine.alignment = .top
        weekLine.spacing = BearySpace.weekPrintGap // review.html .weekLine
        weekLine.addArrangedSubview(words)
        weekLine.addArrangedSubview(photos)
        printWidth = photos.widthAnchor.constraint(equalToConstant: 0).bearyPriority998()
        printHeight = photos.heightAnchor.constraint(equalToConstant: 0).bearyPriority998()
        NSLayoutConstraint.activate([printWidth, printHeight])
        words.axis = .vertical
        words.spacing = BearySpace.xs
        info.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).bearyPriority998().isActive = true
        info.alignment = .center
        info.spacing = BearySpace.sm
        info.addArrangedSubview(meta)
        info.addArrangedSubview(place)
        place.isHidden = true
        place.titleLabel?.numberOfLines = 0
        place.titleLabel?.adjustsFontForContentSizeCategory = true
        place.contentHorizontalAlignment = .leading
        place.setImage(BearyIconImages.image(named: "icon_location", pointSize: 16), for: .normal)
        place.tintColor = BearyColors.gray
        place.setTitleColor(BearyColors.gray, for: .normal)
        place.accessibilityHint = NSLocalizedString("map.title", comment: "")
        place.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).bearyPriority998().isActive = true
        place.bearyAddPressFeedback()
        info.addArrangedSubview(tags)
        info.addArrangedSubview(more)
        meta.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        place.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        more.setContentCompressionResistancePriority(.required, for: .horizontal)
        more.setContentHuggingPriority(.required, for: .horizontal)
        more.setTitle(NSLocalizedString("profile.week.read_day", comment: ""), for: .normal)
        more.setTitleColor(BearyColors.ink, for: .normal)
        more.setImage(BearyIconImages.image(named: "icon_chevron_right", pointSize: 14), for: .normal)
        more.tintColor = BearyColors.ink
        more.semanticContentAttribute = .forceRightToLeft
        more.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).bearyPriority998().isActive = true
        read.isAccessibilityElement = true
        read.accessibilityTraits = .button
        read.accessibilityHint = NSLocalizedString("profile.week.read_entry", comment: "")
        text.axis = .vertical
        text.spacing = BearySpace.sm
        text.translatesAutoresizingMaskIntoConstraints = false
        text.isUserInteractionEnabled = false
        titleRow.addArrangedSubview(headline)
        titleRow.addArrangedSubview(marker)
        titleRow.axis = .horizontal
        titleRow.spacing = BearySpace.sm
        titleRow.alignment = .center
        text.addArrangedSubview(titleRow)
        text.addArrangedSubview(excerpt)
        titleRow.addArrangedSubview(UIView())
        headline.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        read.addSubview(text)
        NSLayoutConstraint.activate([
            text.leadingAnchor.constraint(equalTo: read.leadingAnchor), text.trailingAnchor.constraint(equalTo: read.trailingAnchor),
            text.topAnchor.constraint(equalTo: read.topAnchor), text.bottomAnchor.constraint(lessThanOrEqualTo: read.bottomAnchor).bearyPriority998(),
            read.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).bearyPriority998(),
        ])
        words.addArrangedSubview(read)
        empty.textAlignment = .center
        empty.heightAnchor.constraint(greaterThanOrEqualToConstant: 88).bearyPriority998().isActive = true
        moment.addArrangedSubview(empty)
        for label in [title, day, meta, headline, excerpt, tags, empty] {
            label.textColor = label === title || label === headline || label === excerpt ? BearyColors.ink : BearyColors.gray
            label.adjustsFontForContentSizeCategory = true
            label.numberOfLines = 0
        }
        headline.numberOfLines = 2
        excerpt.numberOfLines = 3
        tags.numberOfLines = 1
        tags.lineBreakMode = .byTruncatingTail
        tags.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        clear()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitUserInterfaceStyle.self]) {
            (view: BearyReviewMomentView, _: UITraitCollection) in view.cancelPeekMotion()
        }
        NotificationCenter.default.addObserver(self, selector: #selector(cancelPeekMotion),
            name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(cancelPeekMotion),
            name: UIApplication.willResignActiveNotification, object: nil)
    }
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func fit(width: CGFloat, inset: CGFloat = 0) {
        for group in [header, moment] {
            group.insetsLayoutMarginsFromSafeArea = false
            group.isLayoutMarginsRelativeArrangement = true
            group.layoutMargins = UIEdgeInsets(top: 0, left: inset, bottom: 0, right: inset)
        }
        let expanded = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        title.font = BearyDynamicType.titleBoldFont()
        headline.font = BearyDynamicType.reviewExcerptTitleFont()
        excerpt.font = BearyDynamicType.diaryBodyFont()
        day.font = BearyDynamicType.captionFont()
        more.titleLabel?.font = BearyDynamicType.captionFont()
        meta.font = BearyDynamicType.captionFont()
        place.titleLabel?.font = BearyDynamicType.captionFont()
        tags.font = BearyDynamicType.captionFont()
        empty.font = BearyDynamicType.secondaryFont()
        let stacked = expanded || title.intrinsicContentSize.width + day.intrinsicContentSize.width + 56 > width - inset * 2
        header.axis = stacked ? .vertical : .horizontal
        header.alignment = stacked ? .leading : .center
        let available = max(0, width - 2 * inset)
        let multiple = photos.ids.count > 1
        let side = min(available * (multiple ? 0.39 : 0.33), available > 500 ? 145 : 156)
        weekLine.axis = expanded ? .vertical : .horizontal
        weekLine.alignment = expanded ? .fill : .top
        printWidth.isActive = !expanded && !photos.isHidden
        printWidth.constant = side
        printHeight.constant = photos.isHidden ? 0 : (expanded ? 146 : max(multiple ? 92 : 44, side / (multiple ? 1.35 : 1.24)))
        let textWidth = available
        let components: [UIView] = [meta, place, more]
        let measure = components.filter { !$0.isHidden }.reduce(CGFloat.zero) {
            $0 + max(0, $1.intrinsicContentSize.width) + BearySpace.sm
        }
        let wrap = expanded || measure > textWidth || (!tags.isHidden && measure + 32 > textWidth)
        info.axis = wrap ? .vertical : .horizontal
        info.alignment = wrap ? .leading : .center
        trackWidth.constant = max(0, 308 - width)
        trackHeight.constant = rail.intrinsicContentSize.height
        guard width > 0 else { return }
        if heldPeekHeight != nil, abs(width - heldPeekWidth) > 0.5 { releasePeekHold() }
        // Ignore the explicit old natural height while measuring the *new*
        // real stack. Width is the outer column, including its existing margins.
        naturalMomentHeight.isActive = false
        let natural = ceil(moment.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel).height)
        naturalMomentHeight.constant = natural
        naturalMomentHeight.isActive = true
        peekHeight.constant = heldPeekHeight ?? natural
    }

    var displayedPeekHeight: CGFloat {
        // During a release animation, read the visible aperture, not a prior model size.
        peekViewport.layer.presentation()?.bounds.height ?? peekViewport.bounds.height
    }

    var targetPeekHeight: CGFloat { peekHeight.constant }

    var canAnimatePeek: Bool {
        BearyMotion.animated(true) && UIView.areAnimationsEnabled && !UIAccessibility.isVoiceOverRunning &&
            window != nil && !isHidden && !peekViewport.bounds.isEmpty &&
            UIApplication.shared.applicationState == .active
    }

    func holdPeekHeight() {
        guard heldPeekHeight == nil, canAnimatePeek else { return }
        let height = displayedPeekHeight
        guard height.isFinite, height > 0 else { return }
        heldPeekWidth = bounds.width
        heldPeekHeight = height
        peekHeight.constant = height
    }

    @discardableResult func releasePeekHold() -> Bool {
        guard heldPeekHeight != nil else { return false }
        heldPeekHeight = nil
        heldPeekWidth = 0
        peekHeight.constant = naturalMomentHeight.constant
        return true
    }

    private func cancelReveal() {
        if let mask = revealMask, moment.layer.mask === mask {
            mask.removeAllAnimations()
            moment.layer.mask = nil
        }
        revealMask = nil
    }

    func finishPeekResize(atEnd: Bool = false) {
        guard let animator = peekAnimator else { return }
        peekAnimator = nil
        if animator.state == .active {
            animator.stopAnimation(false)
            animator.finishAnimation(at: atEnd ? .end : .current)
        }
    }

    func resizePeek(duration: TimeInterval, layout: @escaping () -> Void) {
        finishPeekResize()
        let timing = UICubicTimingParameters(controlPoint1: CGPoint(x: 0.26, y: 0.13),
                                             controlPoint2: CGPoint(x: 0.21, y: 1))
        let animator = UIViewPropertyAnimator(duration: duration, timingParameters: timing)
        peekAnimator = animator
        animator.addAnimations(layout)
        animator.addCompletion { [weak self, weak animator] _ in
            DispatchQueue.main.async {
                guard let self, let animator, self.peekAnimator === animator else { return }
                self.peekAnimator = nil
            }
        }
        animator.startAnimation()
    }

    @objc private func cancelPeekMotion() {
        cancelReveal()
        finishPeekResize(atEnd: true)
        releasePeekHold()
        peekViewport.layer.removeAllAnimations()
        moment.layer.removeAllAnimations()
        moment.alpha = 1
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { cancelPeekMotion() }
    }

    /// The HTML folds an outgoing ghost away. Production deliberately has no
    /// outgoing pixels: reveal the newly authorised native stack from its
    /// matching side with the same angled seam, timing and easing instead.
    func revealSelectedDay(direction: Int, live: Bool) {
        cancelReveal()
        guard canAnimatePeek, direction != 0, !weekLine.isHidden else { return }
        let size = moment.bounds.size
        guard size.width > 0, size.height > 0 else { return }
        let width = size.width, height = size.height
        let sign: CGFloat = direction > 0 ? 1 : -1
        let far = 64 / width
        func seam(_ fraction: CGFloat, bend: CGFloat) -> CGPath {
            // Forward date movement exposes the new paper from the right.
            let x = (sign > 0 ? 1 - fraction : fraction) * width
            let side = sign > 0 ? width + 64 : -64
            let a = x + sign * bend * width, b = x - sign * bend * width
            let path = UIBezierPath()
            path.move(to: CGPoint(x: side, y: -64))
            path.addLine(to: CGPoint(x: a, y: -64))
            path.addLine(to: CGPoint(x: x, y: height * 0.36))
            path.addLine(to: CGPoint(x: b, y: height * 0.65))
            path.addLine(to: CGPoint(x: x, y: height + 64))
            path.addLine(to: CGPoint(x: side, y: height + 64))
            path.close()
            return path.cgPath
        }
        let mask = CAShapeLayer()
        mask.frame = moment.bounds
        mask.fillColor = UIColor.white.cgColor
        mask.path = seam(1 + far, bend: 0)
        revealMask = mask
        moment.layer.mask = mask
        let reveal = CAKeyframeAnimation(keyPath: "path")
        reveal.values = [seam(-far, bend: 0), seam(0.48, bend: 0.03), seam(1 + far, bend: 0)]
        reveal.keyTimes = [0, 0.48, 1]
        reveal.duration = live ? 0.106 : 0.195
        reveal.timingFunction = CAMediaTimingFunction(controlPoints: 0.26, 0.13, 0.21, 1)
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self, weak mask] in
            DispatchQueue.main.async {
                guard let self, let mask, self.revealMask === mask else { return }
                self.cancelReveal()
            }
        }
        mask.add(reveal, forKey: "beary.review.peek")
        CATransaction.commit()
    }

    func clear() {
        isHidden = true
        cancelPeekMotion()
        rail.set([], selected: 0)
        photos.clear()
        marker.clearBinding()
        day.text = nil
        clearText()
    }

    func setPlace(_ text: String?, entryID: String?) {
        if placeEntryID != entryID || text == nil { place.cancelTracking(with: nil) }
        placeEntryID = text == nil ? nil : entryID
        place.setTitle(text, for: .normal)
        place.isHidden = text == nil
    }

    private func clearText() {
        setPlace(nil, entryID: nil)
        for label in [meta, headline, excerpt, tags, empty] { label.attributedText = nil; label.text = nil }
        read.accessibilityLabel = nil
        read.accessibilityValue = nil
        more.cancelTracking(with: nil)
        read.cancelTracking(with: nil)
    }

    func render(_ week: BearyReviewWeek, at slot: Int, entry: Entry?, owner: BearyProfileViewController, animate: Bool) {
        fit(width: bounds.width)
        let selected = week.days[slot]
        rail.set(week.days, selected: slot, animate: animate)
        let crossYear = week.days.first.map { selected.calendar.component(.year, from: $0.date) } !=
            week.days.last.map { selected.calendar.component(.year, from: $0.date) }
        day.text = BearyLocalizedDate.formatter(template: crossYear ? "yMMMdEEE" : "MMMdEEE",
            zhFormat: crossYear ? "yy.MM.dd  EEE" : "M月d日  EEE", timeZone: selected.calendar.timeZone).string(from: selected.date)
        cancelReveal()
        moment.layer.removeAllAnimations()
        moment.alpha = 1
        if !animate { releasePeekHold() }
        clearText()
        marker.clearBinding()
        isHidden = false
        weekLine.isHidden = entry == nil
        empty.isHidden = entry != nil
        info.isHidden = entry == nil
        read.isHidden = entry == nil
        more.isHidden = selected.ids.count < 2
        guard let entry else {
            photos.clear()
            empty.text = selected.label + "\n" + NSLocalizedString("profile.heatmap.no_entries", comment: "")
            return
        }
        photos.bind(selected.photos, owner: owner, preserveMatching: !animate)
        let time = entry.createdAt.map {
            BearyLocalizedDate.timeStringPadded(from: Date(millisecondsSince1970: $0), timeZone: entry.diaryCalendar.timeZone)
        }
        setPlace(owner.reviewMapPlace(for: entry), entryID: entry.id)
        meta.text = [time, selected.ids.count > 1 ? selected.count : nil].compactMap { $0 }
            .filter { !$0.isEmpty }.joined(separator: " · ")
        let name = (entry.title ?? "").trimmed
        titleRow.isHidden = name.isEmpty
        // Keep the bookmark visible for an untitled entry, in its metadata.
        marker.removeFromSuperview()
        if name.isEmpty { info.insertArrangedSubview(marker, at: max(0, info.arrangedSubviews.count - 1)) }
        else { titleRow.insertArrangedSubview(marker, at: 1) }
        headline.attributedText = name.isEmpty ? nil : BearyText.inlineAttributedText(
            from: name, font: headline.font, color: BearyColors.ink, paragraphStyle: NSMutableParagraphStyle(),
            dark: traitCollection.userInterfaceStyle == .dark, gifImageKeys: entry.images)
        let body = owner.personalExcerptAttributed(entry: entry, limit: 160, font: excerpt.font)
        excerpt.attributedText = !name.isEmpty && name == (entry.content ?? "").trimmed ? nil : body
        excerpt.isHidden = (excerpt.attributedText?.length ?? 0) == 0
        tags.text = entry.tags?.prefix(3).compactMap { $0.diaryTagDisplayTitle }.joined(separator: "  ")
        tags.isHidden = tags.text?.isEmpty != false
        if name.isEmpty && excerpt.isHidden {
            titleRow.isHidden = false
            headline.text = NSLocalizedString("profile.week.read_entry", comment: "")
        }
        read.accessibilityLabel = [meta.text, headline.text, excerpt.text, tags.text].compactMap { $0 }.joined(separator: ", ")
        owner.bindReviewBookmarkMarker(marker, entryId: entry.id, sourceOwner: owner.photoSource?.owner, row: read)

    }
}
