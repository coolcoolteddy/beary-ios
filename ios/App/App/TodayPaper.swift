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
    private let picture = UIView()
    private let rim = UIImageView(image: UIImage(named: "TodayRim"))
    private let layers: [(UIImageView, CGRect)] = [
        (UIImageView(image: UIImage(named: "TodayPeak")), CGRect(x: 0, y: 0, width: 1230, height: 270)),
        (UIImageView(image: UIImage(named: "TodayForest")), CGRect(x: 0, y: 184, width: 1230, height: 94)),
        (UIImageView(image: UIImage(named: "TodayLake")), CGRect(x: 0, y: 258, width: 1230, height: 127)),
        (UIImageView(image: UIImage(named: "TodayPlane")), CGRect(x: 568.5, y: 213, width: 231, height: 100)),
        (UIImageView(image: UIImage(named: "TodayPine")), CGRect(x: 20, y: 10, width: 237, height: 189))
    ]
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
            label.textColor = BearyColors.ink
            if label === date { label.textAlignment = .center }
        }
        month.textColor = BearyColors.ink
        prompt.textColor = BearyColors.gray
        weekday.textColor = BearyColors.gray
        boundary.addSubview(picture)
        for (image, _) in layers { picture.addSubview(image) }
        picture.mask = rim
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

    func update(_ now: Date) {
        title.font = BearyDynamicType.pageTitleFont()
        hello.font = BearyDynamicType.largeTitleFont()
        prompt.font = BearyDynamicType.diaryBodyFont()
        let base = BearyDynamicType.largeTitleFont()
        date.font = UIFont(name: "BradleyHandITCTT-Bold", size: base.pointSize) ?? base
        weekday.font = BearyDynamicType.secondaryFont()
        dates.axis = traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? .vertical : .horizontal
        let hour = BearyBeijingDay.deviceCalendar.component(.hour, from: now)
        switch hour {
        case 5..<12: hello.text = NSLocalizedString("today.morning", comment: "")
        case 12..<18: hello.text = NSLocalizedString("today.afternoon", comment: "")
        default: hello.text = NSLocalizedString("today.evening", comment: "")
        }
        prompt.text = NSLocalizedString("today.prompt", comment: "")
        let formatter = DateFormatter()
        formatter.calendar = BearyBeijingDay.deviceCalendar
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

    func place() {
        let scale = CGFloat.random(in: 0.93...1.02)
        picture.transform = CGAffineTransform(translationX: .random(in: -8...8), y: .random(in: -4...4))
            .scaledBy(x: scale, y: scale)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        date.layer.cornerRadius = date.bounds.height / 2
        let w = boundary.bounds.width
        let h = boundary.bounds.height
        picture.bounds = boundary.bounds
        picture.center = CGPoint(x: w / 2, y: h / 2)
        rim.frame = picture.bounds.insetBy(dx: 0, dy: -h * 0.065)
        for (image, frame) in layers {
            image.frame = frame.applying(CGAffineTransform(scaleX: w / 1230, y: h / 385))
        }
        CATransaction.commit()
    }
}
