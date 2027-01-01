import UIKit

final class TodayPaper: UIView {
    private let profileSize: CGFloat = 44
    private let dateSize: CGFloat = 34
    let profile = UIButton(type: .system)
    let write = UIButton(type: .system)
    private let title = UILabel()
    private let hello = UILabel()
    private let salutation = UILabel()

    // Keep header geometry stable while the selection controls replace its title and portrait.
    func setPickingPapers(_ active: Bool) {
        picking = active
        if active { postcard?.withdraw() }
        updatePostcardEntry()
        title.alpha = active ? 0 : 1
        profile.alpha = active ? 0 : 1
        profile.isUserInteractionEnabled = !active
        title.accessibilityElementsHidden = active
        profile.accessibilityElementsHidden = active
    }

    func showNickname(_ value: String?) {
        let name = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !name.isEmpty, !name.contains("@"), !name.contains("＠"),
              name.rangeOfCharacter(from: .controlCharacters) == nil else {
            salutation.text = NSLocalizedString("today.hi", comment: "")
            return
        }
        salutation.text = String(format: NSLocalizedString("today.hiNamed", comment: ""), name)
    }
    private var greetingHour = 12
    private(set) var isConfirmedEmpty = false
    private(set) var isHoldingEmptyAppearance = false
    private let blankNote = TodayBlankNote()
    private var writeHeight: NSLayoutConstraint?

    // Geometry only; never capture the note's pixels or the editor's contents.
    func confirmedEmptyFrameInWindow() -> CGRect? {
        guard isConfirmedEmpty, !write.isHidden, let window = blankNote.window,
              blankNote.bounds.width > 0, blankNote.bounds.height > 0 else { return nil }
        let frame = blankNote.convert(blankNote.bounds, to: nil)
        guard window.bounds.contains(frame) else { return nil }
        return frame
    }

    // A first-write notification retires the old empty proof. Until its real
    // local projection arrives, preserve only the benign empty paper appearance.
    func holdEmptyAppearance() {
        isConfirmedEmpty = false
        isHoldingEmptyAppearance = true
        write.isHidden = false
        write.isUserInteractionEnabled = false
        write.accessibilityElementsHidden = true
        write.isAccessibilityElement = false
        updateGreeting()
    }

    func setViewportHeight(_ height: CGFloat) {
        guard height > 0 else { return }
        writeHeight?.constant = min(236, max(140, height * 0.24))
    }
    func showEntries(_ present: Bool?) {
        isHoldingEmptyAppearance = false
        isConfirmedEmpty = present == false
        write.isHidden = !isConfirmedEmpty
        write.isUserInteractionEnabled = isConfirmedEmpty
        write.accessibilityElementsHidden = !isConfirmedEmpty
        write.isAccessibilityElement = isConfirmedEmpty
        updateGreeting()
    }

    private func updateGreeting() {
        guard postcard == nil else { return }
        let empty = !write.isHidden
        switch greetingHour {
        case 5..<12:
            hello.text = empty ? NSLocalizedString("today.empty.morning", comment: "") : NSLocalizedString("today.morning", comment: "")
        case 12..<18:
            hello.text = empty ? NSLocalizedString("today.empty.afternoon", comment: "") : NSLocalizedString("today.afternoon", comment: "")
        default:
            hello.text = empty ? NSLocalizedString("today.empty.evening", comment: "") : NSLocalizedString("today.evening", comment: "")
        }
    }
    let date = TimelineInkNumber()
    private let month = TimelineInkNumber()
    private let weekday = UILabel()
    private let picture = QuietLandscape()
    private let boundary = UIControl()
    private weak var postcard: TodayPostcard?
    private var pendingUpdate: (Date, TimeZone)?
    private var pendingInstant = false
    private var writing = false

    func holdScenery() {
        writing = true
        picture.holdCurrentArt()
        updatePostcardEntry()
    }

    func releaseScenery(animated: Bool) {
        writing = false
        // Use the latest device time, including a time-zone change while writing.
        updateScene(Date(), timeZone: BearyBeijingDay.deviceCalendar.timeZone, animated: animated)
        updatePostcardEntry()
    }
    var isReadingPostcard: Bool { postcard != nil }
    var onPostcardDayChange: (() -> Void)?
    func dismissPostcard() { postcard?.withdraw() }
    private var stampDate = ""
    private var picking = false
    private let dates = UIStackView()

    private var displayedPortrait: String?

    var onWindowChange: (() -> Void)?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { postcard?.withdraw() }
        onWindowChange?()
    }

    func isShowingPortrait(_ asset: String) -> Bool { displayedPortrait == asset }

    func showPortrait(_ asset: String?, image: UIImage? = nil) {
        if let asset, let image {
            displayedPortrait = asset
            profile.setImage(image, for: .normal)
            profile.imageView?.contentMode = .scaleAspectFit
            profile.backgroundColor = BearyColors.surface1Warm
            profile.accessibilityValue = BearyCrayonPortraits.label(asset)
        } else {
            displayedPortrait = nil
            profile.setImage(UIImage(named: "icon_user")?.withRenderingMode(.alwaysTemplate), for: .normal)
            profile.backgroundColor = BearyColors.surface2
            profile.accessibilityValue = nil
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        let bar = UIStackView(arrangedSubviews: [title, profile])
        bar.alignment = .center
        title.text = NSLocalizedString("date.relative.today", comment: "")
        title.accessibilityTraits = .header
        showPortrait(nil)
        showNickname(nil)
        profile.layer.shadowColor = UIColor.black.cgColor
        profile.layer.shadowOffset = CGSize(width: 0, height: 1)
        profile.layer.shadowRadius = 2
        profile.layer.shadowOpacity = 0.08
        profile.tintColor = BearyColors.ink
        profile.accessibilityLabel = NSLocalizedString("today.preferences", comment: "")
        profile.layer.cornerRadius = profileSize / 2
        dates.addArrangedSubview(month)
        dates.addArrangedSubview(date)
        date.backgroundColor = BearyColors.orange
        date.clipsToBounds = true
        date.widthAnchor.constraint(equalTo: date.heightAnchor).isActive = true
        date.heightAnchor.constraint(greaterThanOrEqualToConstant: dateSize).isActive = true
        dates.addArrangedSubview(weekday)
        dates.spacing = BearySpace.todayDateGap
        dates.alignment = .center
        let dateLine = UIStackView(arrangedSubviews: [UIView(), dates])
        let content = UIStackView(arrangedSubviews: [bar, boundary, dateLine, salutation, hello, write])
        content.axis = .vertical
        content.alignment = .center
        content.setCustomSpacing(38, after: bar)
        content.setCustomSpacing(20, after: boundary)
        content.setCustomSpacing(10, after: dateLine)
        content.setCustomSpacing(9, after: salutation)
        content.setCustomSpacing(12, after: hello)
        addSubview(content)
        content.translatesAutoresizingMaskIntoConstraints = false
        for label in [title, hello, salutation, date, weekday, month] {
            label.numberOfLines = 0
            label.adjustsFontForContentSizeCategory = true
            label.textColor = BearyColors.ink
        }
        date.textColor = BearyColors.onBrand
        date.textAlignment = .center
        date.numberOfLines = 1
        month.numberOfLines = 1
        weekday.textColor = BearyColors.gray
        salutation.numberOfLines = 1
        salutation.lineBreakMode = .byTruncatingTail
        dates.semanticContentAttribute = .forceLeftToRight
        boundary.addSubview(picture)
        picture.isUserInteractionEnabled = false
        picture.onSceneChanged = { [weak self] in self?.updatePostcardEntry() }
        boundary.accessibilityIdentifier = "today.landscape"
        boundary.accessibilityTraits = .button
        boundary.accessibilityHint = TodayPostcard.text("postcard.open")
        boundary.addTarget(self, action: #selector(openPostcard), for: .touchUpInside)
        updatePostcardEntry()

        let note = blankNote
        note.isUserInteractionEnabled = false
        note.contentMode = .redraw
        note.isOpaque = false
        note.registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) { (view: TodayBlankNote, _: UITraitCollection) in
            view.setNeedsDisplay()
        }
        note.backgroundColor = .clear
        note.transform = CGAffineTransform(rotationAngle: -1.2 * .pi / 180)
        note.translatesAutoresizingMaskIntoConstraints = false
        note.layer.masksToBounds = false
        note.layer.shadowOffset = CGSize(width: 0, height: 4)
        note.layer.shadowRadius = 7
        note.layer.shadowOpacity = 0.06
        note.layer.shadowColor = BearyColors.diaryShadow.cgColor
        write.addSubview(note)
        let caption = UILabel()
        caption.text = NSLocalizedString("today.compose", comment: "")
        // MetaFinishPaper's ink on the empty note is warm, not pure black.
        caption.textColor = UIColor { traits in
            if traits.accessibilityContrast == .high { return BearyColors.ink.resolvedColor(with: traits) }
            return traits.userInterfaceStyle == .dark
                ? UIColor(red: 238/255, green: 233/255, blue: 222/255, alpha: 1)
                : UIColor(red: 85/255, green: 72/255, blue: 57/255, alpha: 1)
        }
        caption.font = BearyDynamicType.diaryBodyFont()
        caption.adjustsFontForContentSizeCategory = true
        caption.numberOfLines = 0
        let pencil = UIImageView(image: UIImage(named: "TodayInkpot"))
        pencil.isAccessibilityElement = false
        pencil.contentMode = .scaleAspectFit
        for view in [caption as UIView, pencil] {
            view.translatesAutoresizingMaskIntoConstraints = false
            note.addSubview(view)
        }
        write.accessibilityLabel = caption.text
        write.isHidden = true
        let height = write.heightAnchor.constraint(equalToConstant: 204)
        height.priority = .defaultHigh
        writeHeight = height
        let cap = write.heightAnchor.constraint(lessThanOrEqualToConstant: 236)
        cap.priority = UILayoutPriority(999)
        let fullWidth = content.widthAnchor.constraint(equalTo: widthAnchor)
        fullWidth.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            content.centerXAnchor.constraint(equalTo: centerXAnchor),
            content.widthAnchor.constraint(lessThanOrEqualToConstant: 540),
            fullWidth,
            content.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
            dateLine.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -56),
            salutation.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -56),
            hello.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -56),
            bar.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -32),
            profile.widthAnchor.constraint(equalToConstant: profileSize),
            profile.heightAnchor.constraint(equalToConstant: profileSize),
            write.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -56),
            height, cap,
            note.leadingAnchor.constraint(equalTo: write.leadingAnchor),
            note.trailingAnchor.constraint(equalTo: write.trailingAnchor),
            note.topAnchor.constraint(equalTo: write.topAnchor),
            note.bottomAnchor.constraint(equalTo: write.bottomAnchor),
            caption.topAnchor.constraint(equalTo: note.topAnchor, constant: 20),
            caption.leadingAnchor.constraint(equalTo: note.leadingAnchor, constant: 20),
            caption.trailingAnchor.constraint(equalTo: note.trailingAnchor, constant: -20),
            pencil.trailingAnchor.constraint(equalTo: note.trailingAnchor, constant: -9),
            pencil.bottomAnchor.constraint(equalTo: note.bottomAnchor, constant: 13),
            pencil.widthAnchor.constraint(equalToConstant: 91),
            pencil.heightAnchor.constraint(equalToConstant: 91),
            boundary.widthAnchor.constraint(equalTo: content.widthAnchor),
            boundary.heightAnchor.constraint(equalTo: boundary.widthAnchor, multiplier: 243.0 / 776.0)
        ])
        let gap = pencil.topAnchor.constraint(greaterThanOrEqualTo: caption.bottomAnchor, constant: 12)
        gap.priority = UILayoutPriority(998)
        gap.isActive = true
        update(Date())
    }

    required init?(coder: NSCoder) { nil }

    private func updateScene(_ now: Date, timeZone: TimeZone, animated: Bool) {
        if postcard != nil || writing {
            pendingUpdate = (now, timeZone)
            pendingInstant = pendingInstant || !animated
            return
        }
        let fade = animated && !pendingInstant
        pendingUpdate = nil
        pendingInstant = false
        let scene = Self.scenery(on: now, timeZone: timeZone)
        let day = BearyBeijingDay.calendar(timeZone: timeZone).dateComponents([.month, .day], from: now)
        if let month = day.month, let day = day.day { stampDate = String(month) + "." + String(day) }
        picture.show(scene, animated: fade)
    }

    func update(_ now: Date, timeZone: TimeZone = BearyBeijingDay.deviceCalendar.timeZone,
                animateScene: Bool = true) {
        updateScene(now, timeZone: timeZone, animated: animateScene)
        // Match the dated postcard until it closes. This only holds labels;
        // the diary projection in BearyToday still refreshes independently.
        guard postcard == nil else { return }
        title.font = BearyDynamicType.pageTitleFont()
        hello.font = BearyDynamicType.largeTitleFont()
        salutation.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 16, weight: .medium), textStyle: .body)
        // Beary-Tabs / Trio: the handwritten day is a compact accent, not a second headline.
        let base = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 21, weight: .medium), textStyle: .body)
        date.font = UIFont(name: "BradleyHandITCTT-Bold", size: base.pointSize) ?? base
        weekday.font = BearyDynamicType.captionFont()
        dates.axis = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? .vertical : .horizontal
        greetingHour = BearyBeijingDay.calendar(timeZone: timeZone).component(.hour, from: now)
        updateGreeting()
        let formatter = DateFormatter()
        formatter.calendar = BearyBeijingDay.calendar(timeZone: timeZone)
        formatter.timeZone = timeZone
        month.font = date.font
        formatter.dateFormat = "M"
        month.text = formatter.string(from: now) + "."
        formatter.dateFormat = "d"
        date.text = formatter.string(from: now)
        formatter.setLocalizedDateFormatFromTemplate("EEEE")
        weekday.text = formatter.string(from: now)
        dates.alignment = .center
        date.layer.cornerRadius = max(dateSize, date.font.lineHeight) / 2
    }

    // New Delhi Lakshmi Puja, local MMDD. Extend only after checking each year at
    // drikpanchang.com/festivals/lakshmipuja/festivals-lakshmipuja-timings.html?geoname-id=1261481
    private static let diwali: [Int: Int] = [
        2025: 1020, 2026: 1108, 2027: 1029, 2028: 1017, 2029: 1105,
        2030: 1026, 2031: 1114, 2032: 1102, 2033: 1022, 2034: 1110,
        2035: 1030, 2036: 1018, 2037: 1107
    ]

    // Same local civil day for everyone. No account, locale or location input.
    static func scenery(on date: Date, timeZone: TimeZone) -> String {
        let calendar = BearyBeijingDay.calendar(timeZone: timeZone)
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        if let year = parts.year, let month = parts.month, let day = parts.day {
            if diwali[year] == month * 100 + day { return "diwali" }
            if month == 7 && day == 7 { return "tanabata" }
        }
        let festivals = BearyFestival.eligiblePickerFestivals(on: date, calendar: calendar)
        if festivals.contains(.dongzhi) { return "dongzhi" }
        if let festival = festivals.first {
            return festival == .dayofthedead ? "muertos" : festival.rawValue
        }
        let countries = ["china", "usa", "japan", "germany", "canada", "korea", "lisbon", "iceland", "morocco"]
        // Count civil days rather than elapsed 24-hour periods across DST.
        guard let origin = calendar.date(from: DateComponents(year: 2026, month: 1, day: 5)),
              let offset = calendar.dateComponents([.day], from: origin,
                  to: calendar.startOfDay(for: date)).day else { return "canada" }
        return countries[(offset % countries.count + countries.count) % countries.count]
    }

    func place() { picture.recenter() }

    func setSceneVisible(_ visible: Bool) {
        picture.visible = visible
        if !visible {
            if pendingUpdate != nil { pendingInstant = true }
            postcard?.withdraw()
        }
        updatePostcardEntry()
    }

    private func updatePostcardEntry() {
        let scene = picture.displayedScene
        boundary.isEnabled = picture.visible && !writing && !picking && scene != nil && postcard == nil
        boundary.isAccessibilityElement = boundary.isEnabled
        boundary.accessibilityElementsHidden = !boundary.isEnabled
        boundary.accessibilityLabel = scene.map { TodayPostcard.text("postcard." + $0 + ".title") }
    }

    @objc private func openPostcard() {
        guard boundary.isEnabled, postcard == nil, !picking, picture.visible,
              !BearyAppLockManager.shared.isLocked, let scene = picture.displayedScene,
              let window, window.isKeyWindow, window.windowScene?.activationState == .foregroundActive else { return }
        var ancestor = superview
        while let view = ancestor, !(view is UITableView) { ancestor = view.superview }
        guard let table = ancestor as? UITableView, !table.isDragging, !table.isDecelerating,
              let host = table.superview, host.window === window else { return }
        let card = TodayPostcard(source: boundary, scene: scene, date: stampDate, host: host)
        card.onClose = { [weak self] in
            guard let self else { return }
            self.postcard = nil
            self.picture.postcardProgress = 0
            if let (next, zone) = self.pendingUpdate {
                self.update(next, timeZone: zone, animateScene: self.picture.visible)
            }
            self.updateGreeting()
            let after = self.onPostcardDayChange
            self.onPostcardDayChange = nil
            after?()
            self.updatePostcardEntry()
        }
        card.onProgress = { [weak self] in self?.picture.postcardProgress = $0 }
        postcard = card
        updatePostcardEntry()
        host.addSubview(card)
        card.reveal()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        date.layer.cornerRadius = date.bounds.height / 2
        picture.frame = boundary.bounds
    }
}

private final class TodayBlankNote: UIView {
    private func outline() -> UIBezierPath {
        let p = UIBezierPath()
        let w = bounds.width, h = bounds.height
        p.move(to: CGPoint(x: 5, y: 0))
        p.addLine(to: CGPoint(x: w - 6, y: 0))
        p.addQuadCurve(to: CGPoint(x: w, y: 6), controlPoint: CGPoint(x: w, y: 0))
        p.addLine(to: CGPoint(x: w, y: h - 18))
        p.addQuadCurve(to: CGPoint(x: w - 18, y: h), controlPoint: CGPoint(x: w, y: h))
        p.addLine(to: CGPoint(x: 5, y: h))
        p.addQuadCurve(to: CGPoint(x: 0, y: h - 5), controlPoint: CGPoint(x: 0, y: h))
        p.addLine(to: CGPoint(x: 0, y: 5))
        p.addQuadCurve(to: CGPoint(x: 5, y: 0), controlPoint: .zero)
        p.close()
        return p
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        layer.shadowPath = outline().cgPath
    }
    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let paper = outline()
        BearyColors.diaryPaper.resolvedColor(with: traitCollection).setFill()
        paper.fill()
        paper.addClip()
        context.setFillColor(BearyColors.diaryGrain.resolvedColor(with: traitCollection).cgColor)
        for y in stride(from: CGFloat(7), to: bounds.height, by: 17) {
            for x in stride(from: CGFloat(8), to: bounds.width, by: 17) {
                context.fillEllipse(in: CGRect(x: x, y: y, width: 1.5, height: 1.5))
            }
        }
    }
}

#if DEBUG && targetEnvironment(simulator)
extension TodayPaper {
    // No account or diary data. Drive the production calendar and renderer in a real scene.
    static func sceneryWindow(in scene: UIWindowScene) -> UIWindow? {
        guard BearyScreenshotSeed.requestedPage == .timeline, BearyScreenshotSeed.isSeedEnabled,
              ProcessInfo.processInfo.arguments.contains("-BearySceneryProbe") else { return nil }
        let window = UIWindow(windowScene: scene)
        let controller = UIViewController()
        window.rootViewController = controller
        controller.view.backgroundColor = .systemBackground
        let paper = TodayPaper()
        let advance = UIButton(type: .system)
        advance.setImage(UIImage(systemName: "arrow.right.circle.fill"), for: .normal)
        advance.accessibilityIdentifier = "scenery.next"
        for view in [paper as UIView, advance] {
            controller.view.addSubview(view)
            view.translatesAutoresizingMaskIntoConstraints = false
        }
        let guide = controller.view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            paper.topAnchor.constraint(equalTo: guide.topAnchor),
            paper.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            paper.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            advance.centerXAnchor.constraint(equalTo: guide.centerXAnchor),
            advance.bottomAnchor.constraint(equalTo: guide.bottomAnchor)
        ])
        let samples = [
            "2026-01-01", "2026-01-02", "2026-01-03", "2026-01-04", "2026-01-05", "2026-01-06",
            "2026-01-07", "2026-02-17", "2026-03-03", "2026-04-05", "2026-08-19", "2026-09-25",
            "2026-10-31", "2026-11-02", "2026-12-25", "2026-10-31", "2026-10-31", "2026-10-31",
            "2026-01-08", "2026-01-09", "2026-01-10", "2026-02-16", "2026-06-19", "2026-06-01",
            "2026-12-22", "2026-12-23", "2026-02-14", "2026-11-08", "2026-10-18", "2026-07-07",
            "2027-04-05", "2032-11-01", "2032-11-02", "2027-02-05", "2027-02-06"
        ]
        var index = 0
        let iso = ISO8601DateFormatter()
        func show(_ paper: TodayPaper, _ advance: UIButton) {
            let day = samples[index]
            let instant = iso.date(from: "\(day)T04:00:00Z")!
            let zone = TimeZone(secondsFromGMT: (index == 16 ? -7 : 8) * 3600)!
            let step = index
            paper.picture.loaded = { [weak advance] name, layers in
                advance?.accessibilityValue = [String(step), name, layers.joined(separator: ",")].joined(separator: " ")
            }
            paper.update(instant, timeZone: zone)
            paper.update(instant, timeZone: zone)
        }
        advance.addAction(UIAction { [weak advance, weak paper] _ in
            guard let advance, let paper else { return }
            index = (index + 1) % samples.count
            show(paper, advance)
        }, for: .touchUpInside)
        show(paper, advance)
        return window
    }
}
#endif
