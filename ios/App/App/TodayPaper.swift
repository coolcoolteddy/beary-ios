import UIKit

final class TodayPaper: UIView {
    private let profileSize: CGFloat = 44
    let profile = UIButton(type: .system)
    let write = UIButton(type: .system)
    private let title = UILabel()
    private let hello = UILabel()
    private let prompt = UILabel()
    func showEntries(_ present: Bool?) {
        prompt.isHidden = present != false
        write.isHidden = present == true
    }
    let date = TimelineInkNumber()
    private let month = TimelineInkNumber()
    private let weekday = UILabel()
    private let picture = QuietLandscape()
    private let boundary = UIView()
    private let dates = UIStackView()

    private var displayedPortrait: String?

    var onWindowChange: (() -> Void)?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        onWindowChange?()
    }

    func isShowingPortrait(_ asset: String) -> Bool { displayedPortrait == asset }

    func showPortrait(_ asset: String?, image: UIImage? = nil) {
        if let asset, let image {
            displayedPortrait = asset
            profile.setImage(image, for: .normal)
            profile.imageView?.contentMode = .scaleAspectFit
            profile.backgroundColor = .clear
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
        profile.tintColor = BearyColors.ink
        profile.accessibilityLabel = NSLocalizedString("today.preferences", comment: "")
        profile.layer.cornerRadius = profileSize / 2
        dates.addArrangedSubview(month)
        dates.addArrangedSubview(date)
        date.backgroundColor = BearyColors.orange
        date.clipsToBounds = true
        date.widthAnchor.constraint(equalTo: date.heightAnchor).isActive = true
        date.heightAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true
        dates.addArrangedSubview(weekday)
        dates.spacing = BearySpace.compactInset
        dates.alignment = .center
        let dateLine = UIStackView(arrangedSubviews: [UIView(), dates])
        let content = UIStackView(arrangedSubviews: [bar, boundary, dateLine, prompt, hello, write])
        content.axis = .vertical
        content.alignment = .leading
        content.spacing = BearySpace.sm
        content.setCustomSpacing(18, after: bar)
        content.setCustomSpacing(2, after: prompt)
        content.setCustomSpacing(8, after: dateLine)
        addSubview(content)
        content.translatesAutoresizingMaskIntoConstraints = false
        for label in [title, hello, prompt, date, weekday] {
            label.numberOfLines = 0
            label.adjustsFontForContentSizeCategory = true
            label.textColor = label === date ? BearyColors.onBrand : BearyColors.ink
            if label === date { label.textAlignment = .center }
        }
        month.textColor = BearyColors.ink
        prompt.textColor = BearyColors.gray
        weekday.textColor = BearyColors.gray
        boundary.addSubview(picture)
        picture.isUserInteractionEnabled = false
        write.backgroundColor = BearyColors.surface1Warm
        write.layer.cornerRadius = BearyCorners.single
        content.setCustomSpacing(20, after: hello)
        dates.semanticContentAttribute = .forceLeftToRight
        var action = UIButton.Configuration.plain()
        action.title = NSLocalizedString("today.compose", comment: "")
        action.image = UIImage(named: "TodayNote")?.preparingThumbnail(of: CGSize(width: 54, height: 54))?.withRenderingMode(.alwaysOriginal)
        action.imagePadding = 10
        action.baseForegroundColor = BearyColors.ink
        write.configuration = action
        write.isHidden = true
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            content.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -28),
            dateLine.widthAnchor.constraint(equalTo: content.widthAnchor),
            bar.widthAnchor.constraint(equalTo: content.widthAnchor),
            profile.widthAnchor.constraint(equalToConstant: profileSize),
            profile.heightAnchor.constraint(equalToConstant: profileSize),
            write.widthAnchor.constraint(equalTo: content.widthAnchor),
            write.heightAnchor.constraint(greaterThanOrEqualToConstant: 118),
            boundary.widthAnchor.constraint(equalTo: content.widthAnchor),
            boundary.heightAnchor.constraint(equalTo: boundary.widthAnchor, multiplier: 243.0 / 776.0)
        ])
        update(Date())
    }

    required init?(coder: NSCoder) { nil }

    func update(_ now: Date, timeZone: TimeZone = BearyBeijingDay.deviceCalendar.timeZone) {
        picture.show(Self.scenery(on: now, timeZone: timeZone))
        title.font = BearyDynamicType.pageTitleFont()
        hello.font = BearyDynamicType.largeTitleFont()
        prompt.font = BearyDynamicType.diaryBodyFont()
        let base = BearyDynamicType.largeTitleFont()
        date.font = UIFont(name: "BradleyHandITCTT-Bold", size: base.pointSize) ?? base
        weekday.font = BearyDynamicType.secondaryFont()
        dates.axis = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? .vertical : .horizontal
        let hour = BearyBeijingDay.calendar(timeZone: timeZone).component(.hour, from: now)
        switch hour {
        case 5..<12: hello.text = NSLocalizedString("today.morning", comment: "")
        case 12..<18: hello.text = NSLocalizedString("today.afternoon", comment: "")
        default: hello.text = NSLocalizedString("today.evening", comment: "")
        }
        prompt.text = NSLocalizedString("today.prompt", comment: "")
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
        date.layer.cornerRadius = max(40, date.font.lineHeight) / 2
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

    func setSceneVisible(_ visible: Bool) { picture.visible = visible }

    override func layoutSubviews() {
        super.layoutSubviews()
        date.layer.cornerRadius = date.bounds.height / 2
        picture.frame = boundary.bounds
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
