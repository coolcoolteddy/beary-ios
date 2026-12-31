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
            boundary.heightAnchor.constraint(equalTo: boundary.widthAnchor, multiplier: 385.0 / 1230.0)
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

    // Same local civil day for everyone. No account, locale or location input.
    static func scenery(on date: Date, timeZone: TimeZone) -> String {
        let calendar = BearyBeijingDay.calendar(timeZone: timeZone)
        switch BearyFestival.festival(on: date, calendar: calendar) {
        case .eve, .spring: return "spring"
        case .dayofthedead: return "muertos"
        case .halloween: return "halloween"
        case .lantern: return "lantern"
        case .qixi: return "qixi"
        case .midautumn: return "midautumn"
        case .newyear: return "newyear"
        case .christmas: return "christmas"
        case .easter: return "easter"
        default:
            let countries = ["china", "usa", "japan", "germany", "canada", "korea"]
            // Count civil days rather than elapsed 24-hour periods across DST.
            guard let origin = calendar.date(from: DateComponents(year: 2026, month: 1, day: 5)),
                  let offset = calendar.dateComponents([.day], from: origin,
                      to: calendar.startOfDay(for: date)).day else { return "canada" }
            return countries[(offset % countries.count + countries.count) % countries.count]
        }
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
        let samples = ["01-01", "01-02", "01-03", "01-04", "01-05", "01-06", "01-07",
                       "02-17", "03-03", "04-05", "08-19", "09-25", "10-31", "11-02", "12-25",
                       "10-31", "10-31", "10-31"]
        var index = 0
        let iso = ISO8601DateFormatter()
        func show(_ paper: TodayPaper, _ advance: UIButton) {
            let day = samples[index]
            let instant = iso.date(from: "2026-\(day)T04:00:00Z")!
            let zone = TimeZone(secondsFromGMT: (index == 16 ? -7 : 8) * 3600)!
            let step = index
            paper.picture.loaded = { [weak advance] name, layers in
                let ready = !layers.isEmpty && (name != "easter" || layers == ["sky", "grass", "rabbit", "pink"])
                advance?.accessibilityValue = [String(step), ready ? name : "missing"].joined(separator: " ")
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
