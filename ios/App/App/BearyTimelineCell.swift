import UIKit

// O-2 拆分：时间线时间线行（自 BearyTimelineViewController.swift 纯搬移，零行为变化）

// MARK: - 时间线行（网页 .tl-card：边框 1 line、圆角 14、padding 12/14；正文 16.5/1.75）

/// 时间线图片条单图（读屏）：整图即一个按钮元素，报第几张共几张，
/// 双击进灯箱（与点按手势同路 onTapImages）。加载失败时重试钮在图内
/// 居中亮起——整图已是无障碍元素、子钮不单独进读屏树，故失败态并入
/// 本元素：名称带加载失败、双击改为重试，与九宫格失败格同口径。
private final class BearyTimelineThumbImageView: UIImageView {
    var onAccessibilityActivate: (() -> Void)?
    weak var retryButton: UIButton?
    private var baseAccessibilityLabel: String?
    private var baseAccessibilityHint: String?

    private var showsRetry: Bool {
        guard let retryButton = retryButton else { return false }
        return retryButton.isHidden == false
    }

    override var accessibilityLabel: String? {
        get {
            guard let base = baseAccessibilityLabel else { return nil }
            return showsRetry ? base + NSLocalizedString("diary.image.accessibility_failed_suffix", comment: "") : base
        }
        set { baseAccessibilityLabel = newValue }
    }

    override var accessibilityHint: String? {
        get {
            showsRetry ? NSLocalizedString("diary.image.accessibility_hint_retry", comment: "") : baseAccessibilityHint
        }
        set { baseAccessibilityHint = newValue }
    }

    override func accessibilityActivate() -> Bool {
        if showsRetry, let retryButton = retryButton {
            retryButton.sendActions(for: .touchUpInside)
            return true
        }
        guard let onAccessibilityActivate = onAccessibilityActivate else { return false }
        onAccessibilityActivate()
        return true
    }
}

final class BearyTimelineCell: UITableViewCell {
    static let reuseIdentifier = "BearyTimelineCell"

    private let cardView = UIView()
    /// 对称分割线式（2026-10-31 Li 点头预览后施工，取代 #254 卡片式与
    /// #251 非对称分割线）：cardView 只作内容列容器，不再有卡片外框
    /// （无边线、无阴影、无圆角、底色即页面底 bg）；行间分隔只靠底缘的
    /// dividerView 横线——左起正文左线 16pt、右沿屏边减 16pt。
    private let dividerView: UIView = {
        let v = BearyDividerView.make()
        v.isUserInteractionEnabled = false
        return v
    }()
    private lazy var dateRow = BearyTimelineDateRow(
        stamp: timeLabel, weather: metaWeatherStack, weatherText: weatherLabel,
        lock: lockIconView, bookmark: bookmarkIconView, menu: moreButton)
    enum DatePosition: Equatable {
        case day(String), pinned(first: Bool), panelFirst(String, String), timeOnly

        var topInset: CGFloat { self == .timeOnly || self == .pinned(first: false) ? 6 : 0 }
    }

    // Transient inputs shared by rendering and cold sizing. Never put them in the height cache.
    @MainActor struct Geometry {
        static let inset: CGFloat = 16
        static func margin(_ position: DatePosition, traits: UITraitCollection, width: CGFloat) -> CGFloat {
            guard traits.preferredContentSizeCategory < .extraExtraLarge else { return 0 }
            switch position {
            case .day, .timeOnly: return width <= 360 ? 55 : 71
            case .pinned, .panelFirst: return 0
            }
        }
        static func trailing(margin: CGFloat) -> CGFloat { margin > 55 ? 24 : inset }
        static let bottom: CGFloat = 4
        static let paperTop: CGFloat = 7
        static let paperBottom: CGFloat = 11
        static let textGap: CGFloat = 14
        static let pinGap: CGFloat = 10
        static let tagMinimum: CGFloat = 28
        static let tagHorizontalInset: CGFloat = 10
        static let foldedPaperRadius: CGFloat = 9
        static let titleLines = 2
        static let titleSpacing: CGFloat = 0.24

        // Scope the two final paper-title hierarchies to this card family.
        // The body, global title token and selected stack are unchanged.
        static func paperTitleFont(today: Bool) -> UIFont {
            let base = UIFont.systemFont(ofSize: today ? 20 : 21, weight: today ? .bold : .heavy)
            return BearyDynamicType.scaledFont(for: today ? base : BearyDynamicType.serifDesign(for: base), textStyle: .headline)
        }

        let title: String
        let imageKeys: [String]
        let layout: BearyImageLayout
        let weatherKey: String?
        let weatherText: String?
        let tags: [String]

        init(_ entry: Entry) {
            title = (entry.title ?? "").trimmed
            imageKeys = Array((entry.images ?? []).filter {
                $0.nonBlank != nil && !BearyGIF.isInlineImageKey($0, content: entry.content ?? "", title: entry.title ?? "")
            }.prefix(9))
            layout = BearyImageLayout.current
            let key = entry.weather.nonBlank
            weatherKey = key
            weatherText = BearyText.validatedTemperatureC(entry.temperatureC).map { "\($0)°" }
                ?? key.flatMap { BearyText.weatherNames[BearyText.weatherStaticKey(for: $0)] }
            tags = entry.tags?.normalizedTags ?? []
        }

        var paperPair: Bool { layout == .row && imageKeys.count == 2 }
        static let pairHeight: CGFloat = 148
        var grid: Bool { layout == .grid && imageKeys.count > 1 }
        var carousel: Bool { layout == .carousel && imageKeys.count > 1 }
        var single: Bool { layout != .row && imageKeys.count == 1 }
        var bleedSingle: Bool { single && layout == .carousel }

        func stripHeight(pageWidth: CGFloat) -> CGFloat {
            guard !grid, !imageKeys.isEmpty else { return 0 }
            return carousel || single ? BearyImageStrip.carouselHeight(pageWidth: pageWidth) : BearyImageStrip.height
        }
    }

    struct HeightRecorder {
        let row: BearyTimelineHeights.Row
        let record: (CGFloat, CGFloat) -> Void
    }

    var onMeasuredHeight: HeightRecorder? {
        willSet { onMeasuredHeight?.row.finish() }
        didSet {
            // Installed after configure. Use the actual footer, without another
            // song-store read. Artwork can change intrinsic size at any time.
            guard let recorder = onMeasuredHeight else { return }
            // Fitting the table width does not settle child bounds. Single
            // images also use the carousel. Keep these rows on Geometry.
            if isLockFoamActive || imageCarousel.isActive || !inlineGridView.isHidden ||
                commentCountStack.superview === footStack ||
                footStack.arrangedSubviews.contains(where: { $0 is BearySongPlaybackButton }) {
                recorder.row.revoke()
                onMeasuredHeight = nil
            }
        }
    }

    private func revokeMeasuredHeight() {
        onMeasuredHeight?.row.revoke()
        onMeasuredHeight = nil
    }

    private var datePosition: DatePosition = .timeOnly
    private var timelinePaper = false
    private var sheet: UIView?
    private var sheetClock: UILabel?

    func paperMarkBox(_ source: BearySharedHeroSource, matching detail: Entry) -> BearyWeakViewBox? {
        guard paperFace != nil, let entry = currentEntry,
              entry.id == detail.id, entry.updatedAt == detail.updatedAt,
              entry.createdAt == detail.createdAt, entry.diaryTimeZone == detail.diaryTimeZone,
              entry.weather == detail.weather,
              let box = source.hideViews.first, let view = box.view else { return nil }
        if source.key == "time" {
            guard sheet == nil ? view === timeLabel : view === sheetClock else { return nil }
            return box
        }
        guard source.key == "weather" else { return nil }
        if sheet != nil { return view === sheetSky ? box : nil }
        guard view === metaWeatherStack, metaWeatherIconView.isDescendant(of: metaWeatherStack) else { return nil }
        let revision = heroBinding
        return BearyWeakViewBox(metaWeatherIconView) { [weak self] box in
            guard let self, self.heroBinding == revision, let icon = box.view else { return }
            self.hiddenHeroViews[ObjectIdentifier(icon)] = box
        }
    }
    private var sheetSky: UIImageView?

    private var paperMarks: PaperMarks?
    private var paperFace: UIView?
    private let bookPaper = BearyBookPaperView(frame: .zero)
    private var activeBookPaper: BearyBookPaperStyle?
    private lazy var cardBottom = cardView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -Geometry.bottom)
    private lazy var cardLeading = cardView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor)
    private lazy var cardTrailing = cardView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor)
    private var deskAngle: CGFloat = 0
    private var deskVariant: Int?

    func setTodayArrangement(_ variant: Int?) {
        guard reuseIdentifier != "Beary.SelectedPaper" else { return }
        guard let variant else {
            deskVariant = nil
            cardLeading.constant = 0
            cardTrailing.constant = 0
            cardBottom.constant = -Geometry.bottom
            deskAngle = 0
            cardView.transform = .identity
            return
        }
        deskVariant = variant
        updateDeskInsets(width: bounds.width)
        cardBottom.constant = -CGFloat(8 + variant % 2)
        let left = variant.isMultiple(of: 2)
        deskAngle = (left ? -1 : 1) * (0.28 + CGFloat(variant % 5) * 0.055) * .pi / 180
        applyDeskAngle()
    }

    // The visible leaf starts another 6 pt inside its card. Use the
    // approved roughly 7%-width reference and only vary its margins.
    private func updateDeskInsets(width: CGFloat) {
        guard let variant = deskVariant, width > 0 else { return }
        // One width per column. Only the signed position varies; the
        // two horizontal insets always sum to twice the same baseline.
        let baseline = min(max(4, (width * 0.07).rounded() - 6), max(0, (width - 12) / 2))
        let shift = min(CGFloat(2 + (variant / 2) % 3 * 2), max(0, baseline - 3))
        let dx = variant.isMultiple(of: 2) ? -shift : shift
        let leading = baseline + dx
        let trailing = -(baseline - dx)
        if cardLeading.constant != leading { cardLeading.constant = leading }
        if cardTrailing.constant != trailing { cardTrailing.constant = trailing }
    }

    private func applyDeskAngle() {
        guard deskAngle != 0 else { return }
        // Bound the long edge's horizontal excursion and the wide edge's
        // vertical excursion. No transforms on the cell or its row bounds.
        let room = max(0, min(cardLeading.constant, -cardTrailing.constant) - 3)
        let limit = min(2 * room / max(1, cardView.bounds.height),
                        6 / max(1, cardView.bounds.width))
        let angle = min(abs(deskAngle), limit) * (deskAngle < 0 ? -1 : 1)
        var placement = CGAffineTransform(rotationAngle: angle)
        placement.ty = cardView.transform.ty
        if cardView.transform != placement { cardView.transform = placement }
    }
    private var exposure: NSLayoutConstraint?
    #if DEBUG && targetEnvironment(simulator)
    var paperAXProbe: ((Int) -> Bool)?

    // In-memory seed only. Exercise the real in-place sealed configuration
    // without granting a reveal or changing a persisted diary.
    func probePaperReseal(rejectsOldActions: () -> Bool) -> Bool {
        guard var row = currentEntry, row.id?.hasPrefix("seed-pile-") == true,
              row.canJoinPaperSelection, accessibilityLabel?.contains("Paper fixture") == true else { return false }
        let owner = footerRenderedOwner
        for index in 0..<4 {
            var restricted = row
            switch index {
            case 0: restricted.archived = 1
            case 1: restricted.deviceOnly = true
            case 2: restricted.placeholder = true
            default: restricted.updatedAt = (row.updatedAt ?? 0) + 1
            }
            configure(entry: restricted, paper: true, footerSourceOwner: owner)
            guard accessibilityLabel == nil, accessibilityCustomActions == nil, rejectsOldActions() else { return false }
        }
        configure(entry: row, paper: true, footerSourceOwner: owner)
        row.faceLocked = 1
        row.faceLockedAt = 1
        // Simulate revocation before the observer runs, with the old labels still mounted.
        currentEntry = row
        guard accessibilityLabel?.contains("Paper fixture") == false else { return false }
        lockRevealCleared()
        guard lockBlurView.isSealed(row), titleLabel.text == nil, contentLabel.text == nil else { return false }
        let protection = NSLocalizedString("diary.locked.accessibility_label", comment: "")
        guard let label = accessibilityLabel, label == dateRow.activationText(protection: protection, sealed: true),
              label.contains(protection), !label.contains("Paper fixture"),
              accessibilityElements?.isEmpty != false, contentView.accessibilityElementsHidden,
              accessibilityCustomActions == nil, rejectsOldActions() else { return false }
        row.faceLocked = nil
        row.faceLockedAt = nil
        row.title = nil
        row.content = "Rebound fixture"
        configure(entry: row, paper: true, footerSourceOwner: owner)
        return accessibilityLabel?.contains("Rebound fixture") == true
            && accessibilityLabel?.contains("Paper fixture") == false && accessibilityCustomActions?.count == 2
            && rejectsOldActions()
    }
    #endif
    // Never store a second readable copy on the cell. A reveal may expire
    // before the main queue delivers the notification that reseals the card.
    var paperReadingAllowed: (() -> Bool)?
    var paperSourceAllows: ((Int?) -> Bool)?
    var makePaperActions: (() -> [UIAccessibilityCustomAction])?
    private var paperConfiguring = false
    private var ordinaryPaperReadable: Bool {
        guard !paperConfiguring, let entry = currentEntry, entry.canJoinPaperSelection,
              !lockBlurView.isSealed(entry), paperReadingAllowed?() == true else { return false }
        return paperSourceAllows?(entry.updatedAt) == true
    }

    override var accessibilityCustomActions: [UIAccessibilityCustomAction]? {
        get {
            if reuseIdentifier == "Beary.SelectedPaper", !ordinaryPaperReadable { return nil }
            return super.accessibilityCustomActions
        }
        set { super.accessibilityCustomActions = newValue }
    }
    override var accessibilityLabel: String? {
        get {
            guard reuseIdentifier == "Beary.SelectedPaper" else { return super.accessibilityLabel }
            guard !paperConfiguring, paperReadingAllowed?() == true, let entry = currentEntry else { return nil }
            if lockBlurView.isSealed(entry) || BearyDiaryLock.isLockedUnrevealed(entry: entry) {
                return dateRow.activationText(protection: NSLocalizedString("diary.locked.accessibility_label", comment: ""), sealed: true)
            }
            guard ordinaryPaperReadable else { return nil }
            return [titleLabel.text, contentLabel.text, sheetClock?.text].compactMap { $0 }.joined(separator: " ")
        }
        set {
            super.accessibilityLabel = reuseIdentifier == "Beary.SelectedPaper" ? nil : newValue
        }
    }

    func retirePaperReading() {
        guard reuseIdentifier == "Beary.SelectedPaper" else { return }
        paperReadingAllowed = nil
        paperSourceAllows = nil
        makePaperActions = nil
        accessibilityCustomActions = nil
        accessibilityElements = nil
        accessibilityElementsHidden = true
        contentView.accessibilityElementsHidden = true
        isAccessibilityElement = false
        accessibilityIdentifier = nil
        accessibilityValue = nil
        accessibilityHint = nil
        super.accessibilityLabel = nil
        #if DEBUG && targetEnvironment(simulator)
        paperAXProbe = nil
        #endif
    }
    var paperNaturalHeight: CGFloat {
        max(46, cardView.frame.maxY + Geometry.bottom)
    }

    // Only the two paper hosts opt into the leading check rail. Keep the date
    // column in place, and size the real paper narrower instead of clipping it.
    var reservePaperCheck = false
    private func paperRail(_ margin: CGFloat) -> CGFloat {
        guard reservePaperCheck else { return 0 }
        return margin > 0 ? 18 : 45
    }
    var paperCheckCenter: CGFloat {
        guard reservePaperCheck else { return 27 }
        return max(27, (leafLeft?.constant ?? 51) - 22)
    }

    // Only the front sheet is a real selectable row when folded. The two edges
    // behind it never copy text, photos, IDs, accessibility or gesture targets.
    private var foldedEdges: [UIView] = []
    private var foldedOffset: CGFloat = 0
    func setFoldedPaperDepth(_ depth: Int) {
        let depth = min(2, max(0, depth))
        foldedOffset = CGFloat(depth) * 5
        cardTopConstraint?.constant = 1 + foldedOffset
        for edge in foldedEdges { edge.removeFromSuperview() }
        foldedEdges.removeAll()
        guard depth > 0 else { return }
        for i in 0..<depth {
            let edge = UIView()
            edge.translatesAutoresizingMaskIntoConstraints = false
            edge.isUserInteractionEnabled = false
            edge.accessibilityElementsHidden = true
            edge.backgroundColor = BearyColors.surface1Warm
            edge.layer.cornerRadius = Geometry.foldedPaperRadius
            edge.layer.borderWidth = 1 / max(1, traitCollection.displayScale)
            edge.layer.bearyDynamicBorderColor = BearyColors.alpha(BearyColors.gray, 0.24)
            contentView.insertSubview(edge, belowSubview: cardView)
            let offset = CGFloat(depth - i) * 5
            NSLayoutConstraint.activate([
                edge.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 51 + offset),
                edge.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -15 - offset),
                edge.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 8 + CGFloat(i) * 5),
                edge.heightAnchor.constraint(equalToConstant: 30)
            ])
            foldedEdges.append(edge)
        }
    }

    // The full paper still has its natural height behind the next sheet.
    // The covered lip renders one existing line, not a second copy of its text.
    private var paperExposureHeight: CGFloat?
    private let paperLipMask = CALayer()

    private func updatePaperLipMask() {
        guard reuseIdentifier == "Beary.SelectedPaper", let stack = cardStackReference else { return }
        let lip = max(46, ceil(BearyDynamicType.diaryBodyFont().lineHeight) + 24)
        guard let height = paperExposureHeight, height <= lip + 0.5,
              let entry = currentEntry, entry.canJoinPaperSelection,
              !lockBlurView.isSealed(entry), !isLockFoamActive else {
            if stack.layer.mask === paperLipMask { stack.layer.mask = nil }
            return
        }
        // Use the actual authorized label, not a copied string or snapshot.
        let label = titleLabel.isHidden ? contentLabel : titleLabel
        guard !label.isHidden, !label.bounds.isEmpty else {
            if stack.layer.mask === paperLipMask { stack.layer.mask = nil }
            return
        }
        guard stack.layer.mask == nil || stack.layer.mask === paperLipMask else { return }
        var line = label.convert(label.bounds, to: stack)
        line.size.height = min(line.height, ceil(label.font?.lineHeight ?? BearyDynamicType.diaryBodyFont().lineHeight))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        paperLipMask.backgroundColor = UIColor.black.cgColor
        paperLipMask.frame = line
        stack.layer.mask = paperLipMask
        CATransaction.commit()
    }

    // Only newly exposed selected rows are suppressed during unfolding. The
    // controller releases them when the moving paper's actual frame clears.
    private(set) var paperUnfoldPending = false
    private var paperUnfoldOriginalOpacity: Float = 1

    func setPaperUnfoldPending(_ pending: Bool, animated: Bool) {
        guard reuseIdentifier == "Beary.SelectedPaper" else { return }
        guard paperUnfoldPending != pending else {
            if !pending && !animated { layer.removeAnimation(forKey: "paper.unfoldReveal") }
            return
        }
        paperUnfoldPending = pending
        if pending {
            paperUnfoldOriginalOpacity = layer.opacity
            layer.removeAnimation(forKey: "paper.unfoldReveal")
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.opacity = 0
            CATransaction.commit()
        } else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.opacity = paperUnfoldOriginalOpacity
            CATransaction.commit()
            if animated, BearyMotion.animated(true), window != nil {
                let reveal = CABasicAnimation(keyPath: "opacity")
                reveal.fromValue = 0
                reveal.toValue = paperUnfoldOriginalOpacity
                reveal.duration = BearyMotion.micro
                reveal.timingFunction = CAMediaTimingFunction(name: .easeOut)
                layer.add(reveal, forKey: "paper.unfoldReveal")
            }
        }
    }

    // The complete paper still lays out at natural height behind the next sheet.
    func setPaperExposure(_ height: CGFloat?) {
        paperExposureHeight = height
        if height == nil, cardStackReference?.layer.mask === paperLipMask {
            cardStackReference?.layer.mask = nil
        }
        setNeedsLayout()
        clipsToBounds = true
        // 42pt translation + 9pt inner left edge = 51pt; right inset = 15pt.
        cardTrailing.constant = -51
        if let height {
            cardBottom.isActive = false
            if exposure == nil {
                exposure = contentView.heightAnchor.constraint(equalToConstant: height)
                exposure?.priority = UILayoutPriority(999)
            }
            exposure?.constant = height + foldedOffset
            exposure?.isActive = true
        } else {
            exposure?.isActive = false
            cardBottom.isActive = true
        }
    }

    func animatePaperMove(from distance: CGFloat, previousHeight: CGFloat, lifted: Bool) {
        let move = CASpringAnimation(keyPath: "transform.translation.y")
        move.fromValue = distance + (previousHeight - bounds.height) / 2
        move.toValue = 0
        move.mass = 1
        move.stiffness = lifted ? 245 : 315
        move.damping = lifted ? 30 : 35
        move.duration = move.settlingDuration
        clipsToBounds = true
        let edge = CASpringAnimation(keyPath: "bounds.size.height")
        edge.mass = move.mass
        edge.stiffness = move.stiffness
        edge.damping = move.damping
        edge.duration = move.duration
        edge.fromValue = previousHeight
        edge.toValue = bounds.height
        layer.add(edge, forKey: "paper.edge")
        layer.add(move, forKey: "paper.move")
        if lifted {
            let lift = CAKeyframeAnimation(keyPath: "zPosition")
            lift.values = [2, 2, 0]
            lift.duration = move.duration
            layer.add(lift, forKey: "paper.lift")
        }
    }
    private var pressFeedback: PaperFeedback?
    func prepareDiarySheet() { _ = installPaper() }
    private func installPaper() -> UIView {
        if let paperFace { return paperFace }
        let page = BearyDiaryLeaf()
        page.translatesAutoresizingMaskIntoConstraints = false
        page.isUserInteractionEnabled = false
        page.backgroundColor = BearyColors.surface1Warm
        page.layer.cornerCurve = .continuous
        cardView.insertSubview(page, at: 0)
        let left = page.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 6)
        let right = page.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -6)
        leafLeft = left
        leafRight = right
        stackBottom?.constant = -Geometry.paperBottom
        NSLayoutConstraint.activate([
            left, right,
            page.topAnchor.constraint(equalTo: cardView.topAnchor, constant: Geometry.paperTop),
            page.bottomAnchor.constraint(equalTo: cardView.bottomAnchor)
        ])
        paperFace = page
        if reuseIdentifier != "Beary.SelectedPaper" {
            for name in [BearyAppLockManager.privateReadsRetired, BearyAppLockManager.privateReadsActivated,
                         BearyAppLockManager.didInstallLock, BearyDiaryLock.revealClearedNotification,
                         BearyLocalClearDurableState.didBeginNotification, .bearyLocalDataDidClear,
                         .bearyUserDidChange, .bearyPeoplePrivacySourcesDidChange, .bearyPeopleExposureDidChange,
                         .bearyLocalEntriesDidChange, BearyAPI.authEpochDidChange] {
                NotificationCenter.default.addObserver(self, selector: #selector(paperStampEvent(_:)), name: name, object: nil)
            }
        }
        bookPaper.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        bookPaper.frame = page.bounds
        bookPaper.clipsToBounds = true
        page.insertSubview(bookPaper, at: 0)
        paperMarks = PaperMarks(page: page)
        pressFeedback = PaperFeedback(host: cardView, page: page, stack: cardStackReference, strip: thumbsScrollView)
        return page
    }

    func releasePaper() { pressFeedback?.reset() }

    @objc private func refreshBookPaperStyle() {
        let owner = BearyBookmarkStore.currentOwner()
        guard let row = currentEntry, row.isContentExposable, !row.isSample,
              !BearyDiaryLock.isLockedUnrevealed(entry: row), footerRenderedOwner.map({ $0 == owner }) != false,
              let id = row.id, row.isMine != false else {
            activeBookPaper = nil
            bookPaper.apply(style: .none, lineHeight: 30, firstBaseline: 0, miniature: false)
            return
        }
        activeBookPaper = BearyDiaryBookStore.paperStyle(forEntryId: id, accountId: owner.accountId)
        updateBookPaperGeometry()
    }

    private func updateBookPaperGeometry() {
        guard let face = paperFace else { return }
        let normalGrain: CGFloat = reuseIdentifier == "Beary.SelectedPaper" ? 0.6 : (sheet == nil ? 0.18 : 1)
        (face as? BearyDiaryLeaf)?.setGrainOpacity(activeBookPaper == nil ? normalGrain : 0)
        bookPaper.layer.cornerRadius = face.layer.cornerRadius
        guard let style = activeBookPaper else {
            bookPaper.apply(style: .none, lineHeight: 30, firstBaseline: 0, miniature: false)
            return
        }
        let text = contentLabel.attributedText
        let fallback = contentLabel.font ?? BearyDynamicType.diaryBodyFont()
        let font: UIFont = (text?.length ?? 0) > 0
            ? (text?.attribute(.font, at: 0, effectiveRange: nil) as? UIFont ?? fallback)
            : fallback
        let pitch = font.lineHeight + BearyDynamicType.bodyLineSpacing(for: font)
        let body = visiblePaperBody
        let top = body.isHidden ? 0 : body.convert(body.bounds, to: face).minY
        bookPaper.apply(style: style, lineHeight: pitch, firstBaseline: top + font.ascender, miniature: false)
    }

    private func bindPaper(_ entry: Entry) {
        guard let sheet = paperFace else { return }
        releasePaper()
        paperMarks?.reset()
        BearyPaperFace.style(sheet, id: entry.id)
        // Diary uses the clean paper of the final three-tab reference;
        // Today keeps its recognisable dotted paper and the stack keeps its grain.
        (sheet as? BearyDiaryLeaf)?.setGrainOpacity(reuseIdentifier == "Beary.SelectedPaper" ? 0.6 : (self.sheet == nil ? 0.18 : 1))
        // Today rotates the entire note including the ink. Do not tilt the
        // paper a second time; the selected reading stack is always straight.
        if deskAngle != 0 || reuseIdentifier == "Beary.SelectedPaper" { sheet.transform = .identity }
    }

    // Only called by the dedicated Today reuse pool.
    func prepareTodaySheet() {
        guard sheet == nil, let stack = cardStackReference else { return }
        let page = installPaper()
        let clock = UILabel()
        clock.textColor = BearyColors.gray
        let sky = UIImageView()
        sky.contentMode = .scaleAspectFit
        sky.tintColor = BearyColors.gray
        let note = UIStackView(arrangedSubviews: [UIView(), clock, sky])
        note.spacing = BearySpace.compactInset
        note.alignment = .center
        stack.addArrangedSubview(note)
        let action = UIButton(type: .custom)
        action.translatesAutoresizingMaskIntoConstraints = false
        action.accessibilityLabel = NSLocalizedString("detail.more_actions", comment: "")
        lockBlurView.trackMenuPress(on: action)
        action.addTarget(self, action: #selector(moreTapped), for: .touchUpInside)
        note.addSubview(action)
        NSLayoutConstraint.activate([
            note.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            action.leadingAnchor.constraint(equalTo: clock.leadingAnchor, constant: -10),
            action.trailingAnchor.constraint(equalTo: note.trailingAnchor),
            action.topAnchor.constraint(equalTo: note.topAnchor),
            action.bottomAnchor.constraint(equalTo: note.bottomAnchor)
        ])
        NSLayoutConstraint.activate([
            sky.widthAnchor.constraint(lessThanOrEqualToConstant: 16),
            sky.heightAnchor.constraint(equalToConstant: 16)
        ])
        sheet = page
        sheetClock = clock
        sheetSky = sky
    }

    func todayPaperActions(current: @escaping () -> Bool) -> [BearyConfirmSheet.Action] {
        guard sheet != nil, current(), let entry = currentEntry, entry.isContentExposable,
              !entry.isFaceLocked, !isLockFoamActive else { return [] }
        var actions = [BearyConfirmSheet.Action(title: NSLocalizedString("emote_picker.sticker_title", comment: ""),
            style: .default, handler: { [weak self] in if current() { self?.responseTapped() } })]
        for tag in Geometry(entry).tags {
            actions.append(BearyConfirmSheet.Action(title: "#" + tag, style: .default, handler: { [weak self] in
                if current() { self?.onTagTapped?(tag) }
            }))
        }
        return actions
    }

    private func finishTodaySheet(_ entry: Entry) {
        guard sheet != nil else { return }
        dateRow.isHidden = true
        pinRow.isHidden = true
        moreButton.isHidden = true
        footStack.isHidden = true
        timelineLocationStack.isHidden = true
        timelineTagsScrollView.isHidden = true
        paperDay.isHidden = true
        paperWeekday.isHidden = true
        sheetClock?.font = BearyDynamicType.secondaryFont()
        sheetClock?.text = entry.createdAt.map {
            BearyLocalizedDate.timeStringPadded(from: Date(millisecondsSince1970: $0), timeZone: entry.diaryTimeZone)
        }
        sheetSky?.image = metaWeatherIconView.image
        sheetSky?.isHidden = metaWeatherIconView.image == nil
        sheetSky?.accessibilityLabel = weatherLabel.text
        sheetSky?.isAccessibilityElement = metaWeatherIconView.image != nil
        cardStackTopConstraint?.constant = max(BearySpace.md, PaperMarks.inset)
    }
    private var renderedImageLayout: BearyImageLayout?
    private var paperFloor: NSLayoutConstraint?
    private var paperLeading: NSLayoutConstraint?
    private var paperMargin: CGFloat = 0
    private var leafLeft: NSLayoutConstraint?
    private var leafRight: NSLayoutConstraint?
    private var stackRight: NSLayoutConstraint?
    private var stackBottom: NSLayoutConstraint?

    // The date rail is outside the paper. Today and the selected stack have no rail.
    private func updatePaperWidth(_ width: CGFloat) {
        let margin = timelinePaper && sheet == nil
            ? Geometry.margin(datePosition, traits: traitCollection, width: width) : 0
        let trailing = Geometry.trailing(margin: margin)
        paperMargin = margin
        let rail = paperRail(margin)
        let isStack = reuseIdentifier == "Beary.SelectedPaper"
        paperLeading?.constant = Geometry.inset + margin + rail + (isStack ? 7 : 0)
        stackRight?.constant = -trailing
        leafLeft?.constant = (isStack ? 9 : (margin == 0 ? 6 : (margin > 55 ? 74 : 61))) + rail
        leafRight?.constant = margin == 0 ? -6 : (margin > 55 ? -11 : -7)
        if paperFace != nil {
            thumbsBleedLeading?.constant = leafLeft?.constant ?? 6
            thumbsBleedTrailing?.constant = leafRight?.constant ?? -6
        }
    }
    private let paperWeekday = UILabel()
    private let paperDay = TimelineInkNumber()
    private let timeLabel = BearyActivateLabel()
    private let weatherLabel = UILabel()
    /// E3：天气 Lottie 覆盖层的锚图标（锚点为 meta 行天气图标 metaWeatherIconView；
    /// 2026-12-08 Li 定全站统一彩色动图：configure 逐行播 Lottie，不再只落点行播）。
    private var weatherIconView: UIImageView?
    private var weatherEmoteView: BearyEmoteView?
    /// meta 行天气图标（2026-12-11 Li 定：天气回 meta 行、跟在时间后面；
    /// 底层静态 icon_wx_* 图作回退，上面盖彩色 Lottie 层）。
    private let metaWeatherIconView: UIImageView = {
        let v = BearyIconImageView.make()
        // UIStackView collapses a hidden icon to zero for temperature-only rows.
        let width = v.widthAnchor.constraint(equalToConstant: 14)
        width.priority = UILayoutPriority(999)
        width.isActive = true
        v.setContentHuggingPriority(.required, for: .horizontal)
        v.setContentCompressionResistancePriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            v.heightAnchor.constraint(equalToConstant: 14),
        ])
        return v
    }()
    /// meta 行天气组（图标＋温度／天气名）：有天气才显，无天气整组隐藏、不占宽；
    /// 图标与文案间距 xs，日期行按整组实宽排版。
    private lazy var metaWeatherStack: UIStackView = {
        let st = UIStackView(arrangedSubviews: [metaWeatherIconView, weatherLabel])
        st.translatesAutoresizingMaskIntoConstraints = false
        st.axis = .horizontal
        st.spacing = BearySpace.xs
        st.alignment = .center
        st.isHidden = true
        return st
    }()
    private let recipientLabel = UILabel()
    private let contentLabel = BearyActivateLabel()
    private var stampRead: BlockOperation?
    private var stampBody: PaperStampBody?
    private var visiblePaperBody: UIView { stampBody ?? (contentLabel as UIView) }

    private func removePaperStamps() {
        stampRead?.cancel()
        stampRead = nil
        guard let body = stampBody else { return }
        bodyGIFOverlay.clear()
        bodyMoodOverlay.clear()
        body.removeFromSuperview()
        stampBody = nil
        contentLabel.isHidden = false
        cardStackReference?.setCustomSpacing(Geometry.textGap, after: contentLabel)
        revokeMeasuredHeight()
        if window != nil { BearyLockRowUpdate.scheduleRelockLayout(for: self) }
    }

    private func loadPaperStamps() {
        guard DiaryStamp.enabled, paperFace != nil, reuseIdentifier != "Beary.SelectedPaper",
              stampRead == nil, let window, let entry = currentEntry,
              !entry.isSample, !entry.isPlaceholder, !entry.isArchived,
              !lockBlurView.isSealed(entry), !isLockFoamActive,
              let owner = footerRenderedOwner, owner == BearyBookmarkStore.currentOwner() else { return }
        let binding = lockBlurView.bindingGeneration
        let work = BlockOperation()
        stampRead = work
        PaperStampBody.load(work, entry: entry, window: window, owner: owner, label: contentLabel) {
            [weak self, weak work] body in
            guard let self, let work, self.stampRead === work, self.window != nil,
                  self.lockBlurView.bindingGeneration == binding, !self.isLockFoamActive,
                  self.footerRenderedOwner == owner, self.currentEntry?.id == entry.id,
                  let stack = self.cardStackReference,
                  let index = stack.arrangedSubviews.firstIndex(of: self.contentLabel) else { return }
            self.revokeMeasuredHeight()
            self.stampBody = body
            stack.setCustomSpacing(0, after: self.contentLabel)
            self.contentLabel.isHidden = true
            stack.insertArrangedSubview(body, at: index + 1)
            stack.setCustomSpacing(Geometry.textGap, after: body)
            self.refreshGIFOverlays()
            BearyLockRowUpdate.scheduleRelockLayout(for: self)
        }
    }

    @objc private nonisolated func paperStampEvent(_ event: Notification) {
        let name = event.name
        if Thread.isMainThread {
            MainActor.assumeIsolated { receivePaperStampEvent(name) }
        } else {
            DispatchQueue.main.async { [weak self] in self?.receivePaperStampEvent(name) }
        }
    }

    private func receivePaperStampEvent(_ name: Notification.Name) {
        if name == BearyAppLockManager.privateReadsRetired || name == BearyLocalClearDurableState.didBeginNotification ||
           name == BearyAPI.authEpochDidChange || name == BearyDiaryLock.revealClearedNotification {
            PaperStampBody.retireReader()
        }
        removePaperStamps()
        if name == BearyAppLockManager.privateReadsActivated || name == .bearyLocalEntriesDidChange ||
           name == .bearyPeoplePrivacySourcesDidChange || name == .bearyPeopleExposureDidChange ||
           name == .bearyUserDidChange || name == BearyDiaryLock.revealClearedNotification {
            DispatchQueue.main.async { [weak self] in self?.loadPaperStamps() }
        }
    }
    /// 审计 P2-12：时间线补标题行（卡片同款 18 粗体、空标题不占位）。
    /// 展示审计 G1-10：与卡片一致放宽到 2 行截断（规范 v28 §九表：时间线标题 2 行截断）。
    private let titleLabel: BearyActivateLabel = {
        let lb = BearyActivateLabel()
        lb.translatesAutoresizingMaskIntoConstraints = false
        lb.font = BearyDynamicType.cardTitleFont()
        lb.adjustsFontForContentSizeCategory = true
        lb.textColor = BearyColors.ink
        lb.numberOfLines = Geometry.titleLines
        lb.lineBreakMode = .byTruncatingTail
        lb.isHidden = true
        return lb
    }()
    private let thumbsScrollView = UIScrollView()
    private let thumbsStack = UIStackView()
    /// 批 E 补漏（2026-10-30 定位卡片 bug）：时间线卡片此前根本没有位置行，
    /// 批 E 只做了 BearyDiaryCardCell（首页/个人页）与详情，时间线漏网——
    /// 作者在时间线看自己带定位的日记时位置行恒不出现，与字段/脱敏无关。
    /// 本组与卡片同款：官方 icon_location 13 灰 + 13 灰文案；公开篇作者本人
    /// 也只看区级，不再另附提示行；文案与脱敏全走 BearyLocationDisplay。
    private let timelineLocationIconView: UIImageView =
        BearyIconImageView.make(image: BearyLocationIcon.image(pointSize: 13))
    private let timelineLocationLabel: UILabel = {
        let lb = UILabel()
        lb.translatesAutoresizingMaskIntoConstraints = false
        lb.font = BearyDynamicType.secondaryFont()
        lb.adjustsFontForContentSizeCategory = true
        lb.textColor = BearyColors.gray
        lb.numberOfLines = 1
        lb.lineBreakMode = .byTruncatingTail
        return lb
    }()
    private lazy var timelineLocationLineRow: UIStackView = {
        // 底行只剩位置（2026-12-11 Li 定：天气回 meta 行，底行右端不再放天气）；
        // 无地址时整组隐藏，显隐由 configure／refreshTimelineLocationRow 定。
        let st = UIStackView(arrangedSubviews: [timelineLocationIconView, timelineLocationLabel])
        st.translatesAutoresizingMaskIntoConstraints = false
        st.axis = .horizontal
        st.spacing = BearySpace.xs
        st.alignment = .center
        return st
    }()
    private lazy var timelineLocationStack: UIStackView = {
        let st = UIStackView(arrangedSubviews: [timelineLocationLineRow])
        st.translatesAutoresizingMaskIntoConstraints = false
        st.axis = .vertical
        let labelGap = BearySpace.xs / 2
        st.spacing = labelGap
        st.isHidden = true
        return st
    }()
    /// 标签行（卡片同款：chip 高 28、圆角 14、gray 字色、无底、13pt 字；
    /// 无标签时整行隐藏、不占位）。落点 = 位置行之后、足行之前，与卡片同序。
    private lazy var timelineTagsStack: UIStackView = {
        let st = UIStackView()
        st.translatesAutoresizingMaskIntoConstraints = false
        st.axis = .horizontal
        st.spacing = BearySpace.sm
        st.alignment = .center
        return st
    }()
    /// 标签行可视高度约束（28pt）：只在有标签时启用；无标签时停用，
    /// 让 cardStack 把隐藏的整行压为 0（与卡片同款口径）。
    private lazy var timelineTagsScrollViewHeightConstraint: NSLayoutConstraint = {
        timelineTagsScrollView.heightAnchor.constraint(greaterThanOrEqualToConstant: Geometry.tagMinimum)
    }()
    private lazy var timelineTagsScrollView: BearyTimelineTagsScrollView = {
        let sv = BearyTimelineTagsScrollView()
        sv.translatesAutoresizingMaskIntoConstraints = false
        sv.showsHorizontalScrollIndicator = false
        sv.isHidden = true
        sv.addSubview(timelineTagsStack)
        NSLayoutConstraint.activate([
            timelineTagsStack.topAnchor.constraint(equalTo: sv.contentLayoutGuide.topAnchor),
            timelineTagsStack.bottomAnchor.constraint(equalTo: sv.contentLayoutGuide.bottomAnchor),
            timelineTagsStack.leadingAnchor.constraint(equalTo: sv.contentLayoutGuide.leadingAnchor),
            timelineTagsStack.trailingAnchor.constraint(equalTo: sv.contentLayoutGuide.trailingAnchor),
            timelineTagsStack.heightAnchor.constraint(greaterThanOrEqualToConstant: Geometry.tagMinimum),
            sv.heightAnchor.constraint(equalTo: timelineTagsStack.heightAnchor).withPriority(.defaultHigh),
        ])
        return sv
    }()
    /// 置顶标识行（卡片最上方，卡片同款）：官方 icon_pin 15（模板图＋deepOrangeText tint）
    /// ＋ 12 semibold 文案“置顶”；非置顶整组隐藏，不留空行（UIStackView 自动塌掉）。
    private let pinIconView: UIImageView = {
        let v = BearyIconImageView.make(
            image: BearyFeedIconCache.image(named: "icon_diary_pin_15", pointSize: 15),
            tintColor: BearyColors.deepOrangeText)
        // 固定 15 框＋高抗拉：横向栈的 slack 只许 spacer 吃，图标框
        // 不被 fill 撑宽（撑宽时图钉居中漂到行中、与「置顶」分家）。
        v.widthAnchor.constraint(equalToConstant: 15).isActive = true
        v.heightAnchor.constraint(equalToConstant: 15).isActive = true
        v.setContentHuggingPriority(.required, for: .horizontal)
        v.setContentCompressionResistancePriority(.required, for: .horizontal)
        return v
    }()

    /// 置顶图钉静态偏角（度）：按篇 id 稳定哈希 -3…3，手账插钉感；
    /// configure 写、微转读同一值，不从 transform 反推。
    private var pinTiltDegrees: CGFloat = 0

    private let pinLabel: UILabel = {
        let l = UILabel()
        l.translatesAutoresizingMaskIntoConstraints = false
        l.font = BearyDynamicType.captionSemiboldFont()
        l.adjustsFontForContentSizeCategory = true
        l.textColor = BearyColors.deepOrangeText
        l.setContentHuggingPriority(.required, for: .horizontal)
        l.setContentCompressionResistancePriority(.required, for: .horizontal)
        l.text = NSLocalizedString("diary.pin", comment: "")
        return l
    }()

    /// 置顶日期并入时间行，置顶标识和原来的动效仍在原行右端。
    private lazy var pinRow: UIStackView = {
        let spacer = UIView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let st = UIStackView(arrangedSubviews: [spacer, pinIconView, pinLabel])
        st.translatesAutoresizingMaskIntoConstraints = false
        st.axis = .horizontal
        st.spacing = BearySpace.xs
        st.alignment = .center
        st.isHidden = true
        return st
    }()

    /// 已验证查看时也保留小锁；未验证时另走密封卡路径。
    private let lockIconView: UIImageView = {
        let v = BearyIconImageView.make(
            image: BearyFeedIconCache.image(named: "icon_lock", pointSize: 13),
            isHidden: true)
        v.accessibilityLabel = NSLocalizedString("diary.locked.accessibility_label", comment: "")
        return v
    }()

    /// 收藏标只在已收藏且允许展示时占位。
    private let bookmarkIconView = BearyBookmarkMarkerView(frame: .zero)

    /// 上锁遮罩（2026-12-11 日记上锁）：盖住标题／正文／图片／引用／位置／
    /// 标签区；configure 按锁态显隐，layoutSubviews 里提到最前，复位时藏起。
    let lockBlurView = BearyDiaryLockBlurView()

    private let footStack = UIStackView()

    /// 评论条数（2026-12-22 Li 定）：足行右端官方 icon_comment＋「n 条评论」，
    /// 只露条数不露内容；无评论／暗格／上锁不进栈。点按整卡进详情看内容，
    /// 本组不单独接手势、不加说明文字。
    private let commentCountIconView: UIImageView = {
        let v = BearyIconImageView.make(
            image: BearyFeedIconCache.image(named: "icon_comment", pointSize: 16),
            tintColor: BearyColors.gray)
        v.widthAnchor.constraint(equalToConstant: 16).isActive = true
        v.heightAnchor.constraint(equalToConstant: 16).isActive = true
        v.setContentHuggingPriority(.required, for: .horizontal)
        v.setContentCompressionResistancePriority(.required, for: .horizontal)
        return v
    }()
    private let commentCountLabel: UILabel = {
        let l = UILabel()
        l.translatesAutoresizingMaskIntoConstraints = false
        l.font = BearyDynamicType.secondaryFont()
        l.adjustsFontForContentSizeCategory = true
        l.textColor = BearyColors.gray
        l.setContentHuggingPriority(.required, for: .horizontal)
        l.setContentCompressionResistancePriority(.required, for: .horizontal)
        return l
    }()
    private lazy var commentCountStack: UIStackView = {
        let st = UIStackView(arrangedSubviews: [commentCountIconView, commentCountLabel])
        st.translatesAutoresizingMaskIntoConstraints = false
        st.axis = .horizontal
        st.spacing = BearySpace.xs
        st.alignment = .center
        st.isAccessibilityElement = true
        return st
    }()
    /// 轮播出血占位（2026-12-17 Li 定首页轮播两侧不留空隙，照详情
    /// buildImages 同款）：占位进 cardStack 撑高／定间距，图片条本体挂
    /// cardView、上下钉占位，左右两套约束按档切换——轮播档贴
    /// cardView 两缘（窄屏即屏宽、宽屏即 600 列宽），其余档贴
    /// cardStack 两缘（正文列宽不变）。
    private let thumbsPlaceholder = UIView()
    /// 视频日记区（与卡片同序：正文之后、图片条之前第一媒体位）；
    /// 此前时间线根本没接视频，带视频日记在首页整区不显示。
    private let videoPlayerView = BearyVideoPlayerView()
    /// 录音日记区（视频之后、图片条之前，与详情同序）；此前时间线
    /// 没接录音条，带录音日记在首页整区不显示。
    private let voicePlayerView = BearyVoicePlayerView()
    private var thumbsColumnLeading: NSLayoutConstraint?
    private var thumbsColumnTrailing: NSLayoutConstraint?
    private var thumbsBleedLeading: NSLayoutConstraint?
    private var thumbsBleedTrailing: NSLayoutConstraint?
    private var thumbsHeightConstraint: NSLayoutConstraint?
    private var thumbsStackHeightConstraint: NSLayoutConstraint?
    private var thumbHeightConstraints: [NSLayoutConstraint] = []
    private weak var cardStackReference: UIStackView?
    private var thumbImageViews: [UIImageView] = []
    /// 缩略图实况覆盖层（与 thumbImageViews 同下标；无实况的槽为 nil）。
    /// 时间线此前没挂覆盖层，长按实况图只会进多选（2026-12-15 Li 定：
    /// 实况图上长按播实况，图片外长按才进多选）。
    private var thumbLiveViews: [BearyLivePhotoView?] = []
    /// 轮播档槽宽约束（与 thumbImageViews 同下标；复用时随缩略图一并清空）。
    private var thumbWidthConstraints: [NSLayoutConstraint] = []

    /// 轮播圆点行（图片排版第三档）：放进 cardStack、紧贴图片条下方；
    /// 只在轮播档多图时显，隐藏时栈自动塌掉不占位。
    private lazy var carouselDotsView = BearyImageCarouselDotsView()

    /// 图片轮播控制器（卡片／详情／时间线同款，状态机见 BearyDiaryCardCell.swift 顶部）。
    private let imageCarousel = BearyImageCarousel()

    /// 内联九宫格（图片排版选九宫格时多图日记直接嵌 3×3 网格，不再走图片条；
    /// 单图不受影响；点格走 onTapImages，与图片条同款签名，VC 开灯箱）。
    /// 九宫格入口 pill 已随设置里的图片排版行删掉（2026-12-07 Li 定）。
    private lazy var inlineGridView: BearyInlineImageGridView = {
        let view = BearyInlineImageGridView()
        view.onHeightWillChange = { [weak self] in self?.revokeMeasuredHeight() }
        view.isHidden = true
        view.onCellTapped = { [weak self] index, frame, thumbnail in
            guard let self = self, let entry = self.currentEntry, !self.isLockFoamActive else { return }
            // 与 didTapThumb 同口径重算 keys（去空、去内联图），下标才对得上。
            let keys = (entry.images ?? []).filter { $0.nonBlank != nil && BearyGIF.isInlineImageKey($0, content: entry.content ?? "", title: entry.title ?? "") == false }
            guard index >= 0 && index < keys.count else { return }
            // 日记上锁：九宫格点格先验锁，泡沫消散后才开灯箱。
            self.guardLockAccessThen { [weak self] in
                self?.onTapImages?(keys, index, frame, thumbnail, BearyCorners.single)
            }
        }
        return view
    }()

    // 2026-12-16 Li 定：时间线去竖线圆点，日期＋日间距撑层级，
    // 正文左线统一 16（卡片左 0＋栈内边距 16）。
    private var cardTopConstraint: NSLayoutConstraint?
    private var cardStackTopConstraint: NSLayoutConstraint?
    // TL-3 引用卡与私密操作行：C4 起复用公共 BearyQuoteCardView，
    // 自绘卡（标题 11.5 不缩放、正文限 2 行、每 configure 新建缩略图视图）已删。
    private let quoteCard = BearyQuoteCardView()
    private var currentEntry: Entry? {
        didSet { inlineTokenPresence = nil }
    }
    // Cache only the marker check for this binding. Same-ID edits, sealing and
    // reuse replace currentEntry. Never inspect sealed text during assignment.
    private var inlineTokenPresence: Bool?

    private func hasInlineTokens() -> Bool {
        if let inlineTokenPresence { return inlineTokenPresence }
        let titleText = currentEntry?.title ?? ""
        let bodyText = currentEntry?.content ?? ""
        let found = titleText.contains("[mood:") || titleText.contains("[gif:")
            || bodyText.contains("[mood:") || bodyText.contains("[gif:")
        inlineTokenPresence = found
        return found
    }

    private(set) var footerRenderedOwner: BearyBookmarkProjection.Owner?
    var footerProjectionEntry: Entry? { currentEntry }
    var onFooterNeedsProjection: (() -> Void)?
    /// 当前展示篇 id（定位高亮消费前核对，防复用错行）。
    var displayedEntryId: String? { currentEntry?.id }
    /// 本地回填到的引用体（quoteTapped 导航判定用，不写回 entry 防快照落盘）。
    private var resolvedQuote: Quote?
    /// 当前回应 chip／+ 钮（configure 每轮新建）：回应变更后单行
    /// reload 再对它播 popIn，见 popInResponseChip。
    private weak var responseChipView: UIView?
    /// 内联 GIF 覆盖层（正文＋标题各一）：按 label 实际排版贴动画 GIF，
    /// 只播可见的；长按 GIF 弹「添加表情」进我的库。
    private let bodyGIFOverlay = BearyInlineGIFOverlay()
    private let titleGIFOverlay = BearyInlineGIFOverlay()
    private let bodyMoodOverlay = BearyInlineMoodOverlay()
    private let titleMoodOverlay = BearyInlineMoodOverlay()
    var onEditEntry: ((Entry) -> Void)?
    var onDeleteEntry: ((Entry) -> Void)?
    var onQuoteEntry: ((String) -> Void)?
    /// N7 时间线图片灯箱：主图条点按回调（keys=本条过滤后图 key，index=点按位置），
    /// VC 侧复用独立文件内的 BearyEntryImageViewerViewController 全屏弹出；
    /// 另传被点缩略图已显示的 UIImage，灯箱打开先显它。
    /// 引用卡小图不走此路（点按引用卡仍走 onQuoteEntry 打开被引用日记）。
    /// 末参为源图圆角（轮播 0、其余 BearyCorners.single），随 origin
    /// 一并传给灯箱转场插值。
    var onTapImages: (([String], Int, CGRect?, UIImage?, CGFloat) -> Void)?
    // 时间线卡片 ⋯ 菜单钮（2026-10-29 改版）：卡片顶行右端（meta 行末），
    // 官方 icon_more 横向三点 21pt 灰色，44pt 热区由 BearyHit44Button 的 28 帧扩后保证；
    // 点开菜单：编辑内容／删除（原 meta 行末地球切换钮与右下角删除钮均已摘除，
    // 删除走菜单“删除”，回调与原按钮同一路）。
    private let moreButton = BearyHit44Button(type: .custom)
    var onMoreEntry: ((Entry, UIView) -> Void)?
    /// 标签 chip 点按：容器接线（统一标签路由 presentTagPage）。
    var onTagTapped: ((String) -> Void)?
    /// 小熊回应行点按（+ 或已贴 chip）：容器开回应弹窗。
    weak var responsePicker: BearyBearResponse.Picker?
    var onResponseTapped: ((BearyDiaryLock.ResponseIntent) -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshBookPaperStyle),
            name: BearyDiaryBookStore.paperStyleDidChange, object: nil)
        selectionStyle = .none
        // N17：iPad 指针悬停高亮＋轻抬（触摸设备无 hover 事件，不受影响）。
        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hoverChanged(_:))))
        backgroundColor = BearyColors.bg
        contentView.backgroundColor = BearyColors.bg

        cardView.translatesAutoresizingMaskIntoConstraints = false
        // 2026-10-31 对称分割线式：#254 卡片外框整组去掉——无边线、无阴影、
        // 无圆角，底色即页面底（bg），行间分隔只靠底缘的 dividerView 横线
        // （线宽 1pt、线色 BearyColors.divider 动态色，2026-12-18
        // Li 定照 Threads：深底 #101010 上线约 RGB 50、浅白底约 217，
        // 深浅切换自动跟随，无需手动重刷）。
        cardView.backgroundColor = BearyColors.bg
        cardView.layer.borderWidth = 0
        cardView.layer.cornerRadius = 0
        cardView.layer.masksToBounds = true

        timeLabel.textColor = BearyColors.gray
        weatherLabel.textColor = BearyColors.gray
        weatherLabel.isHidden = true
        // 同行时间和天气在日期行内缩放。
        // 默认档仍为 12 粗体，仅跟随系统字号，170 上限与单行截断口径不动。
        recipientLabel.font = BearyDynamicType.smallBoldFont()
        recipientLabel.adjustsFontForContentSizeCategory = true
        recipientLabel.textColor = BearyColors.ink
        // B-G12 (web .tl-to): max-width 170 + single-line ellipsis, never wrap.
        recipientLabel.numberOfLines = 1
        recipientLabel.lineBreakMode = .byTruncatingTail
        recipientLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        recipientLabel.setContentHuggingPriority(.required, for: .horizontal)
        recipientLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 170).isActive = true

        contentLabel.translatesAutoresizingMaskIntoConstraints = false
        contentLabel.font = BearyDynamicType.diaryBodyFont()
        contentLabel.adjustsFontForContentSizeCategory = true
        contentLabel.textColor = BearyColors.ink
        contentLabel.numberOfLines = 0
        contentLabel.lineBreakMode = .byWordWrapping // polish-p2-1
        // 2026-12-05 三套审查 L-02：标点避头尾——“。”等标点不再单独占一行成孤字（卡片同款）。
        contentLabel.lineBreakStrategy = .pushOut
        contentLabel.attributedText = nil

        thumbsScrollView.translatesAutoresizingMaskIntoConstraints = false
        thumbsScrollView.showsHorizontalScrollIndicator = false
        thumbsScrollView.delaysContentTouches = false
        thumbsScrollView.delegate = self
        thumbsStack.translatesAutoresizingMaskIntoConstraints = false
        thumbsStack.axis = .horizontal
        // 主图条：网页 tl-item grabrow / 广场卡口径——216 高、间距 8、圆角 12、
        // 按宽高比定宽（见 configure 内 timelineStripWidth），不再是 74 方块。
        thumbsStack.spacing = BearySpace.sm
        thumbsScrollView.addSubview(thumbsStack)
        thumbsStackHeightConstraint = thumbsStack.heightAnchor.constraint(equalToConstant: BearyImageStrip.height)
        NSLayoutConstraint.activate([
            thumbsStack.topAnchor.constraint(equalTo: thumbsScrollView.topAnchor),
            thumbsStack.leadingAnchor.constraint(equalTo: thumbsScrollView.leadingAnchor),
            thumbsStack.trailingAnchor.constraint(equalTo: thumbsScrollView.trailingAnchor),
            thumbsStack.bottomAnchor.constraint(equalTo: thumbsScrollView.bottomAnchor),
            thumbsStackHeightConstraint,
        ].compactMap { $0 })

        footStack.translatesAutoresizingMaskIntoConstraints = false
        footStack.axis = .horizontal
        footStack.spacing = BearySpace.lg
        footStack.alignment = .center

        quoteCard.translatesAutoresizingMaskIntoConstraints = false
        // 点按走共享卡 onTapped（卡片手势 + 来源行按钮同一路）；gone/locked
        // 不导航的守卫仍在 quoteTapped 内，不凭渲染快照放行。
        quoteCard.onTapped = { [weak self] in self?.quoteTapped() }
        quoteCard.onExpansionChanged = { [weak self] animated in self?.notifyQuoteExpanded(animated: animated) }
        // 2026-10-29 改版：⋯ 菜单钮接替原 meta 行末地球钮的位置，
        // 21pt 灰色图标、28×28 帧（BearyHit44Button 扩后热区仍 44）。
        if let moreImage = BearyIconImages.image(named: "icon_more", pointSize: 24) {
            moreButton.setImage(moreImage, for: .normal)
        }
        moreButton.tintColor = BearyColors.gray
        moreButton.imageView?.contentMode = .scaleAspectFit
        moreButton.accessibilityLabel = NSLocalizedString("detail.more_actions", comment: "")
        moreButton.heightAnchor.constraint(equalToConstant: 28).isActive = true
        moreButton.widthAnchor.constraint(equalToConstant: 28).isActive = true
        lockBlurView.trackMenuPress(on: moreButton)
        moreButton.addTarget(self, action: #selector(moreTapped), for: .touchUpInside)
        moreButton.bearyAddPressFeedback()

        // 批 E 补漏：位置行落点 = 图片条 → 引用卡 → 位置行 → 足行（操作行一带），与卡片
        // “图片条之后、操作行之前”同序；图片条后的动态间距（configure 内按有图
        // 9 / 无图 0）现为图片条→引用卡间距，位置行隐藏时栈自动塌掉不留空行。
        let cardStack = UIStackView(arrangedSubviews: [pinRow, dateRow, titleLabel, contentLabel, videoPlayerView, voicePlayerView, thumbsPlaceholder, carouselDotsView, inlineGridView, quoteCard, timelineLocationStack, timelineTagsScrollView, footStack])
        cardStack.translatesAutoresizingMaskIntoConstraints = false
        cardStack.axis = .vertical
        cardStack.spacing = 0
        // 时间行→正文 0：28pt 高的时间行已把 13pt 时间字垂直居中，时间字下方
        // 自带约 9pt 留白，这 9pt 即充当 meta→正文间距；再加 12pt 栈间距是
        // 时间行→正文空白三段之一。
        cardStack.setCustomSpacing(Geometry.pinGap, after: pinRow) // 规范 §3 置顶行→下一行 10
        cardStack.setCustomSpacing(0, after: dateRow)
        // 标题→正文 12（2026-12-10 Li 定：标题与正文的空须大于正文行间空；
        // 偏离规范表 6pt 口径，规范同步另行处理；卡片/详情仍为 6，不动）。
        cardStack.setCustomSpacing(BearySpace.sm, after: titleLabel)
        cardStack.setCustomSpacing(Geometry.textGap, after: contentLabel)
        // 视频区隐藏时 configure 把其后间距归零（栈会算隐藏行后间距）。
        cardStack.setCustomSpacing(0, after: videoPlayerView)
        cardStack.setCustomSpacing(0, after: voicePlayerView)
        cardStack.setCustomSpacing(BearySpace.md, after: thumbsPlaceholder)
        cardStack.setCustomSpacing(BearySpace.md, after: carouselDotsView)
        // 九宫格档时内联网格占图片条的位置，图片区→引用卡同样取 12。
        cardStack.setCustomSpacing(BearySpace.md, after: inlineGridView)
        cardStack.setCustomSpacing(BearySpace.md, after: quoteCard)
        cardStack.setCustomSpacing(Geometry.textGap, after: timelineLocationStack)
        cardStack.setCustomSpacing(12, after: footStack)
        cardStackReference = cardStack
        cardView.addSubview(cardStack)
        thumbsPlaceholder.translatesAutoresizingMaskIntoConstraints = false
        thumbsPlaceholder.isUserInteractionEnabled = false
        thumbsPlaceholder.isAccessibilityElement = false
        cardView.addSubview(thumbsScrollView)
        lockBlurView.isHidden = true
        cardStack.addArrangedSubview(lockBlurView)
        contentView.addSubview(cardView)
        contentView.addSubview(dividerView)
        // 可选约束逐条激活（不可直接放进 activate 数组，类型不匹配）。
        cardTopConstraint = cardView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: BearySpace.tightGap)
        cardStackTopConstraint = cardStack.topAnchor.constraint(equalTo: cardView.topAnchor, constant: BearySpace.sm)
        cardTopConstraint?.isActive = true
        cardStackTopConstraint?.isActive = true
        let paperStart = cardStack.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: Geometry.inset)
        paperLeading = paperStart
        let right = cardStack.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -Geometry.inset)
        let bottom = cardStack.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -BearySpace.tightGap)
        stackRight = right
        stackBottom = bottom
        for label in [paperWeekday, paperDay] {
            label.translatesAutoresizingMaskIntoConstraints = false
            label.isAccessibilityElement = false
            label.isHidden = true
            label.textAlignment = .center
            label.adjustsFontSizeToFitWidth = true
            cardView.addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 13),
                label.widthAnchor.constraint(equalToConstant: 42)
            ])
        }
        paperFloor = paperDay.bottomAnchor.constraint(lessThanOrEqualTo: cardView.bottomAnchor)
        paperFloor?.priority = .defaultHigh
        paperWeekday.font = BearyDynamicType.secondaryFont()
        paperWeekday.textColor = BearyColors.gray
        paperDay.font = BearyDynamicType.largeTitleFont()
        paperDay.textColor = BearyColors.ink
        NSLayoutConstraint.activate([
            paperWeekday.topAnchor.constraint(equalTo: cardView.topAnchor, constant: Geometry.paperTop + 3),
            paperDay.topAnchor.constraint(equalTo: paperWeekday.bottomAnchor, constant: 2)
        ])
        NSLayoutConstraint.activate([
            // 对称分割线式：卡片左右贴齐（轮播出血用）＋栈左右各 16（右缘 -16 与左缘、
            // 分割线右缘同线，2026-12-20 批3 1A 收口旧 -32 不对称）；
            // 2026-12-18 空距收紧（Li 定）：内容到线 14 → 10（栈底 6 + 列底 4）、
            // 线到下一行首 20 → 14（行首 6 + 栈顶 8）；分割线钉 cell 底缘、
            // 只定左右与高，不参与行高计算（行高仍由内容列底缘 -4 定）。
            // 分割线左 16 = 正文左线，右 -16；日期组头／吸顶日期同取左 16；
            // 每行底缘都留线（含同日末行——组间分隔同样靠它，见预览 §2）。
            cardLeading,
            cardTrailing,
            cardBottom,
            dividerView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            dividerView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            dividerView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            paperStart,
            right, bottom,
        ])
        // 批 E 补漏：位置图标固定 13（详情同款），不靠图片固有尺寸撑行高。
        NSLayoutConstraint.activate([
            timelineLocationIconView.widthAnchor.constraint(equalToConstant: 13),
            timelineLocationIconView.heightAnchor.constraint(equalToConstant: 13),
        ])
        // 无图时把图片条高度约束压到 0（只靠 hidden 不够：显式高度约束仍会撑开 stack）。
        thumbsHeightConstraint = thumbsPlaceholder.heightAnchor.constraint(equalToConstant: BearyImageStrip.height)
        thumbsHeightConstraint?.isActive = true
        thumbsColumnLeading = thumbsScrollView.leadingAnchor.constraint(equalTo: cardStack.leadingAnchor)
        thumbsColumnTrailing = thumbsScrollView.trailingAnchor.constraint(equalTo: cardStack.trailingAnchor)
        thumbsBleedLeading = thumbsScrollView.leadingAnchor.constraint(equalTo: cardView.leadingAnchor)
        thumbsBleedTrailing = thumbsScrollView.trailingAnchor.constraint(equalTo: cardView.trailingAnchor)
        NSLayoutConstraint.activate([
            thumbsScrollView.topAnchor.constraint(equalTo: thumbsPlaceholder.topAnchor),
            thumbsScrollView.bottomAnchor.constraint(equalTo: thumbsPlaceholder.bottomAnchor),
        ])
        updateThumbsBleedConstraints(carousel: false)
        installImageStripPinch()
        // 揭示态退后台清账后在屏卡重新糊上（selector 观察者随 dealloc 自动摘）。
        NotificationCenter.default.addObserver(
            self, selector: #selector(lockRevealCleared),
            name: BearyDiaryLock.revealClearedNotification, object: nil)
    }

    required init?(coder: NSCoder) {
        return nil
    }

    /// 图片条左右约束切换：轮播档贴 cardView 两缘出血，其余档贴
    /// cardStack 两缘。configure 定档时调一次。
    private func updateThumbsBleedConstraints(carousel: Bool) {
        thumbsColumnLeading?.isActive = !carousel
        thumbsColumnTrailing?.isActive = !carousel
        thumbsBleedLeading?.isActive = carousel
        thumbsBleedTrailing?.isActive = carousel
    }

    // 同 cardStack 的左右 16pt，先按目标列宽确定天气是否真的需要第二行。
    override func systemLayoutSizeFitting(_ targetSize: CGSize,
                                          withHorizontalFittingPriority horizontal: UILayoutPriority,
                                          verticalFittingPriority vertical: UILayoutPriority) -> CGSize {
        if horizontal == .required {
            updateDeskInsets(width: targetSize.width)
            updatePaperWidth(targetSize.width)
            let column = targetSize.width - cardLeading.constant + cardTrailing.constant - Geometry.inset - Geometry.trailing(margin: paperMargin) - paperMargin - paperRail(paperMargin) - (reuseIdentifier == "Beary.SelectedPaper" ? 7 : 0)
            dateRow.prepareForWidth(column)
            stampBody?.prepareForWidth(column)
        }
        let size = super.systemLayoutSizeFitting(targetSize, withHorizontalFittingPriority: horizontal,
                                                 verticalFittingPriority: vertical)
        if horizontal == .required, vertical == .fittingSizeLevel, onMeasuredHeight != nil, !isLockFoamActive {
            onMeasuredHeight?.record(targetSize.width, size.height)
        }
        return size
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateBookPaperGeometry()
        updatePaperLipMask()
        applyDeskAngle()
        // 轮播档：条宽变了（旋转／iPad 居中切换）同步槽宽与偏移。
        imageCarousel.syncLayout()
        if isLockFoamActive { return }
        // 内联 GIF 覆盖层：label 宽变或文本重建后跟帧刷新（签名未变时内部短路，不重载）。
        refreshGIFOverlays()
        // 虚线边框不再在此手工重画 path：BearyDashedBorderView 自身按
        // 约束后的 cardView bounds 重画，引用卡进栈后框高自动跟上。
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { removePaperStamps(); releasePaper(); stopPaperPin() }
        else { loadPaperStamps() }
        // 离屏即停播（cell 复用池离树时动画不空转）；入窗后刷新（可见才播）。
        // 上锁泡沫盖着时内联 GIF 不播（糊着动也漏轮廓），揭示后恢复。
        let visible = window != nil && !isLockFoamActive
        if visible { refreshBookPaperStyle() }
        bodyGIFOverlay.setVisible(visible)
        titleGIFOverlay.setVisible(visible)
        bodyMoodOverlay.setVisible(visible)
        titleMoodOverlay.setVisible(visible)
        if visible, let songHost { receiveSongHost(songHost) }
        if visible { refreshGIFOverlays() }
    }

    /// 内联 GIF 覆盖层刷新：正文/标题各配一个，label 宽变或文本重建后
    /// 跟帧刷新；长按回 fullKey（按 rand 在 entry.images 里找回）。
    /// 上次覆盖层刷新时标题/正文是否带记号：无记号的普通日记
    /// layoutSubviews 每轮不再走四覆盖层全文扫描（首页卡修
    /// 2026-12-22）；从带记号切到无记号时清一次残留。
    private var gifOverlaysHadTokens = false

    private func refreshGIFOverlays() {
        if isLockFoamActive {
            bodyGIFOverlay.clear()
            titleGIFOverlay.clear()
            bodyMoodOverlay.clear()
            titleMoodOverlay.clear()
            gifOverlaysHadTokens = false
            return
        }
        guard hasInlineTokens() else {
            if gifOverlaysHadTokens {
                bodyGIFOverlay.clear()
                titleGIFOverlay.clear()
                bodyMoodOverlay.clear()
                titleMoodOverlay.clear()
                gifOverlaysHadTokens = false
            }
            return
        }
        gifOverlaysHadTokens = true
        let keys = currentEntry?.images ?? []
        if let stampBody { bodyGIFOverlay.attach(to: stampBody, gifKeys: keys) }
        else { bodyGIFOverlay.attach(to: contentLabel, gifKeys: keys) }
        titleGIFOverlay.attach(
            to: titleLabel,
            gifKeys: keys
        )
        let dark = traitCollection.userInterfaceStyle == .dark
        if let stampBody { bodyMoodOverlay.attach(to: stampBody, dark: dark) }
        else { bodyMoodOverlay.attach(to: contentLabel, dark: dark) }
        titleMoodOverlay.attach(to: titleLabel, dark: dark)
    }

    /// 标题/正文富文本重建（configure 与字号档/粗体字切换共用一份）：
    /// 字号/字重在建字时定档，attributed 内不随 adjustsFont 重解。
    private func rebuildTitleBodyRichText(entry: Entry, preparedTitle: String? = nil) {
        // 2026-12-14 Li 定收紧：正文行距 pitch = 字号×1.41（17pt 约 24pt），标题→正文
        // 的空须大于正文行间空——旧 1.75 倍（19.1＋14.3＝33.4pt）是为跟
        // 网页版时间线 16.5px/1.75 对齐，现行距已收紧、旧口径作废。
        // lineSpacing 代替 lineHeightMultiple：只加行间距离、不垫首行顶——
        // lineHeightMultiple 会在首行顶上垫约 17pt，是时间行→正文空白三段之一。
        let body = entry.content ?? ""
        let bodyFont = BearyText.effectiveBodyFont(BearyDynamicType.diaryBodyFont(), for: body)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = BearyDynamicType.bodyLineSpacing(for: bodyFont)
        paragraph.lineBreakMode = .byWordWrapping // polish-p2-1
        // 2026-12-05 三套审查 L-02：标点避头尾（卡片 attributedBody 同款）。
        paragraph.lineBreakStrategy = .pushOut
        // 审计 P2-12：标题行（卡片同款，空标题不占位；stack 里隐藏行不占高）。
        let trimmedTitle = preparedTitle ?? (entry.title ?? "").trimmed
        // 标题行距 pitch = 行高 ×1.36（正文同款口径，2026-12-10 Li 定）；段落须自带截断模式，否则默认换行会盖掉 label 的截尾。
        let titleParagraph = NSMutableParagraphStyle()
        let baseTitleFont = BearyDynamicType.cardTitleFont()
        let paperTitleFont: UIFont
        if reuseIdentifier == "Beary.SelectedPaper" {
            paperTitleFont = BearyDynamicType.serifDesign(for: baseTitleFont)
        } else if paperFace != nil {
            paperTitleFont = Geometry.paperTitleFont(today: sheet != nil)
        } else {
            paperTitleFont = baseTitleFont
        }
        titleParagraph.lineSpacing = paperTitleFont.lineHeight * Geometry.titleSpacing
        titleParagraph.lineBreakMode = .byTruncatingTail
        titleLabel.font = paperTitleFont
        titleLabel.attributedText = trimmedTitle.isEmpty ? nil
            : BearyText.inlineAttributedText(from: trimmedTitle, font: paperTitleFont, color: BearyColors.ink, paragraphStyle: titleParagraph, dark: traitCollection.userInterfaceStyle == .dark, gifImageKeys: entry.images)
        titleLabel.isHidden = trimmedTitle.isEmpty
        // 标题隐藏时其后间距置 0，正文直接贴头行间距（卡片／详情同款口径；
        // UIStackView 会把 setCustomSpacing 的值算在隐藏行之后，不归零会多 12pt）。
        cardStackReference?.setCustomSpacing(trimmedTitle.isEmpty ? 0 : BearySpace.sm, after: titleLabel)
        // 正文仅表情放大（2026-11-18 Li 定）：1–3 个纯表情时字号 ×2，与卡片/详情同口径。
        let bodyDark = traitCollection.userInterfaceStyle == .dark
        let bodySource = BearyText.inlineAttributedText(from: body, font: bodyFont, color: BearyColors.ink,
            paragraphStyle: paragraph, dark: bodyDark, gifImageKeys: entry.images)
        contentLabel.attributedText = BearyFusionLayout.label(bodySource, font: bodyFont, dark: bodyDark)
        stampBody?.updateText(contentLabel)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        // 对称分割线式：内容列底色与分割线均走动态色（bg / line），
        // 深浅切换自动跟随，无外框 chrome 可刷。
        // 字号档/粗体字切换：重建标题/正文富文本并撤实测行高缓存
        // （行高 scope 本就含字号档/粗体字，估算随新档走）；上锁未揭示
        // 的 sealed 格不重建，原文不进格。复用换篇由 configure 全量重配。
        guard BearyDynamicType.richTextTraitsChanged(previous: previousTraitCollection,
                                                    current: traitCollection),
              let entry = currentEntry else { return }
        revokeMeasuredHeight()
        paperWeekday.font = BearyDynamicType.secondaryFont()
        paperDay.font = BearyDynamicType.largeTitleFont()
        let sealed = isLockFoamActive || BearyDiaryLock.isLockedUnrevealed(entry: entry)
        renderDateRow(entry, sealed: sealed)
        contentView.invalidateIntrinsicContentSize()
        setNeedsLayout()
        guard !sealed else { return }
        rebuildTitleBodyRichText(entry: entry)
        refreshGIFOverlays()
        setNeedsLayout()
    }

    /// 2026-11-14 Li 定：点按／长按不再给内容列变色——原 U14 的
    /// setHighlighted（高亮时 cardView 改 surface2）已删；点按仍进详情
    /// （didSelectRowAt 不动），定位落点闪一下走 flashHighlight（不动）。

    /// N17 悬停：底色 hov＋卡片与分割线同上移 2pt（减动效只变色）；
    /// 多选态右移占用 cardView.transform，悬停不接管、结束也不复位它
    /// 的 transform，防抹掉批量右移。复用复位在 prepareForReuse。
    @objc private func hoverChanged(_ sender: UIHoverGestureRecognizer) {
        guard BearyBatchSelectController.isAnyActive == false else { return }
        switch sender.state {
        case .began, .changed:
            cardView.backgroundColor = BearyColors.hov
            if UIAccessibility.isReduceMotionEnabled == false {
                let lift = CGAffineTransform(translationX: 0, y: -2)
                cardView.transform = lift
                applyDeskAngle()
                dividerView.transform = lift
            }
        case .ended, .cancelled, .failed:
            cardView.backgroundColor = BearyColors.bg
            cardView.transform = .identity
            applyDeskAngle()
            dividerView.transform = .identity
        default:
            break
        }
    }

    /// E3：天气标播 Lottie（共享 BearyWeatherLottie，卡片／详情同款；
    /// 映射走 BearyText.weatherLottieKey，night→moon）。
    /// 2026-12-08 Li 定全站统一彩色动图：configure 逐行调用，所有带天气的行都播；
    /// 落点时再调一次只重播（同 key 覆盖层不重建）。覆盖层贴在 14px 天气图标上，
    /// 停播摘层即回到底层静态图。
    func playWeatherLottie() {
        guard let iconView = weatherIconView else {
            stopWeatherLottie()
            return
        }
        BearyWeatherLottie.play(weatherKey: currentEntry.flatMap { entry in entry.weather.map { BearyText.weatherArtwork($0, createdAt: entry.createdAt, timeZone: entry.diaryTimeZone) } }, iconView: iconView, overlay: &weatherEmoteView)
    }

    /// E3：停播天气 Lottie 并摘掉覆盖层。复用、重配、滑出可视区
    /// （播放器离窗自停 + 复用/重配摘层）时均走此路。
    func stopWeatherLottie() {
        BearyWeatherLottie.stop(overlay: &weatherEmoteView)
    }

    /// 6A 定位高亮：内容列 surface2 闪一下再回 bg（减动效下只滚动不闪）。
    /// 复用安全：prepareForReuse 已复位 bg；完成时再核对仍是同一篇才复位。
    func flashHighlight() {
        guard UIAccessibility.isReduceMotionEnabled == false else { return }
        let flashedId = currentEntry?.id
        cardView.backgroundColor = BearyColors.surface2
        UIView.animate(withDuration: 0.6, delay: 0.5, options: [], animations: {
            self.cardView.backgroundColor = BearyColors.bg
        }, completion: { _ in
            if self.currentEntry?.id == flashedId {
                self.cardView.backgroundColor = BearyColors.bg
            }
        })
    }

    /// 日期行（含可能折到左下的天气）滚出后再显示吸顶日期。
    var dateRowBottom: CGFloat { dateRow.convert(dateRow.bounds, to: self).maxY }

    /// Sticky-date handoff uses only existing visual date labels. The clock,
    /// weather, lock, menu, layout and combined accessibility label stay put.
    var hasStickyDateSource: Bool {
        if case .day = datePosition {
            return !paperDay.isHidden || !dateRow.dateHeader.isHidden
        }
        return false
    }

    func setStickyDateSourceOpacity(_ opacity: CGFloat) {
        for label in [paperWeekday as UIView, paperDay as UIView, dateRow.dateHeader as UIView] {
            if abs(label.alpha - opacity) > 0.001 { label.alpha = opacity }
        }
    }

    // 插入、删除或置顶后，留在屏上的原首篇可能变成后续篇，反之亦然。
    func updateDatePosition(_ position: DatePosition, paper: Bool) {
        guard let entry = currentEntry else { return }
        let sealed = isLockFoamActive || BearyDiaryLock.isLockedUnrevealed(entry: entry)
        if !sealed, let layout = renderedImageLayout,
           layout != BearyImageLayout.current || timelinePaper != paper {
            configure(entry: entry, datePosition: position, paper: paper, footerSourceOwner: footerRenderedOwner)
            return
        }
        guard position != datePosition || timelinePaper != paper else { return }
        timelinePaper = paper
        revokeMeasuredHeight()
        datePosition = position
        renderDateRow(entry, sealed: sealed)
        applyLockAppearance(entry: entry)
        contentView.invalidateIntrinsicContentSize()
    }

    private func renderDateRow(_ entry: Entry, sealed: Bool) {
        setStickyDateSourceOpacity(1)
        // 即使首行也留够 8pt，菜单上沿的扩展触点才在 cell 内。
        cardTopConstraint?.constant = paperFace == nil ? datePosition.topInset : 1 + foldedOffset
        cardStackTopConstraint?.constant = paperFace == nil ? BearySpace.sm : (sealed ? Geometry.paperTop + BearySpace.sm : PaperMarks.inset)
        var day: String?
        var weekday: String?
        var time = ""
        if let ms = entry.createdAt {
            let date = Date(millisecondsSince1970: ms)
            let zone = entry.diaryTimeZone
            time = BearyLocalizedDate.timeStringPadded(from: date, timeZone: zone)
            switch datePosition {
            case .day(let title):
                day = title
            case .pinned:
                // 密封置顶卡原有完整年月日；普通置顶卡同年省年、跨年带年。
                if sealed {
                    day = BearyLocalizedDate.yearMonthDayString(from: date, timeZone: zone)
                } else if entry.isPinned {
                    let calendar = entry.diaryCalendar
                    day = calendar.component(.year, from: date) == calendar.component(.year, from: Date())
                        ? BearyLocalizedDate.monthDayString(from: date, timeZone: calendar.timeZone)
                        : BearyLocalizedDate.yearMonthDayString(from: date, timeZone: calendar.timeZone)
                }
            case .panelFirst, .timeOnly:
                break
            }
            if day != nil {
                weekday = BearyLocalizedDate.formatter(template: "EEE", zhFormat: "EEE", timeZone: zone).string(from: date)
            }
        }
        if case .panelFirst(let head, let panelWeekday) = datePosition {
            day = head
            weekday = panelWeekday
        }
        updatePaperWidth(bounds.width)
        dividerView.isHidden = timelinePaper
        dateRow.dayInMargin = paperMargin > 0 && day != nil && entry.createdAt != nil
        paperFloor?.isActive = dateRow.dayInMargin
        paperWeekday.isHidden = !dateRow.dayInMargin
        paperDay.isHidden = !dateRow.dayInMargin
        paperWeekday.text = dateRow.dayInMargin ? weekday : nil
        paperDay.text = nil
        if dateRow.dayInMargin, let ms = entry.createdAt {
            let date = Date(millisecondsSince1970: ms)
            paperDay.text = String(entry.diaryCalendar.component(.day, from: date))
        }
        dateRow.configure(date: day, weekday: weekday, time: time, locked: entry.isFaceLocked,
                          marked: !sealed && bookmarkIconView.marked && paperMarks == nil)
        let moreName = NSLocalizedString("detail.more_actions", comment: "")
        moreButton.accessibilityLabel = sealed || time.isEmpty ? moreName : moreName + ", " + time
        moreButton.accessibilityUserInputLabels = [moreName]
    }

    private func clearPhotoStrip() {
        for overlay in thumbLiveViews { overlay?.clear() }
        imageCarousel.deactivate(scrollView: thumbsScrollView)
        for imageView in thumbImageViews {
            imageView.bearySetImage(url: nil)
            imageView.removeFromSuperview()
        }
        thumbImageViews = []
        thumbLiveViews = []
        thumbWidthConstraints = []
        thumbHeightConstraints = []
    }

    private weak var songHost: BearyTimelineViewController?

    func receiveSongHost(_ host: BearyTimelineViewController) {
        songHost = host
        for case let button as BearySongPlaybackButton in footStack.arrangedSubviews {
            host.presentSongButton(button, in: self)
        }
    }

    func cancelSongRequests() {
        songHost = nil
        for case let button as BearySongPlaybackButton in footStack.arrangedSubviews {
            button.retireSongPresentation()
        }
    }

    private var heroBinding = 0
    private var hiddenHeroViews: [ObjectIdentifier: BearyWeakViewBox] = [:]

    private func resetHeroBinding() {
        heroBinding &+= 1
        for box in hiddenHeroViews.values { box.resetForRebinding() }
        hiddenHeroViews.removeAll(keepingCapacity: true)
    }

    override func prepareForReuse() {
        removePaperStamps()
        resetHeroBinding()
        onMeasuredHeight = nil
        BearyBatchOperations.invalidateRowPresentation(self)
        cancelSongRequests()
        super.prepareForReuse()
        setStickyDateSourceOpacity(1)
        #if DEBUG && targetEnvironment(simulator)
        paperAXProbe = nil
        #endif
        setPaperUnfoldPending(false, animated: false)
        layer.removeAnimation(forKey: "paper.edge")
        layer.removeAnimation(forKey: "paper.move")
        layer.removeAnimation(forKey: "paper.lift")
        reservePaperCheck = false
        if deskAngle != 0 { setTodayArrangement(nil) }
        if reuseIdentifier == "Beary.SelectedPaper" {
            setFoldedPaperDepth(0)
            setPaperExposure(nil)
            retirePaperReading()
        }
        releasePaper()
        // 审计-时间线：复用前清全部行回调，防旧回调串到下一行（间接持有链未证实，清回调本身是安全小修）；
        // VC 侧新回调在 cellForRowAt 重设，闭包本身已是 [weak self]（见 cellForRowAt 与日历卡接线）。
        onEditEntry = nil
        onDeleteEntry = nil
        onQuoteEntry = nil
        onMoreEntry = nil
        onTagTapped = nil
        responsePicker = nil
        onResponseTapped = nil
        pinIconView.layer.removeAnimation(forKey: "pinTwist")
        pinIconView.transform = .identity
        pinTiltDegrees = 0
        onTapImages = nil
        inlineGridView.configure(imageKeys: [])
        inlineGridView.isHidden = true
        resetImageStripPinch()
        // 内联 GIF 覆盖层复用时清理（动画停播、图层摘掉，防串位到下一行）。
        bodyGIFOverlay.clear()
        titleGIFOverlay.clear()
        bodyMoodOverlay.clear()
        titleMoodOverlay.clear()
        stopWeatherLottie()
        weatherIconView = nil
        // 80 包 A4/A2-3④：错峰改 cell.alpha/transform，对称复位，防复用残留。
        alpha = 1
        transform = .identity
        // 多选右移在内层（见 BearyBatchShiftable），复用同步复位，
        // 防选中行右移串到下一行。
        cardView.transform = .identity
        dividerView.transform = .identity
        datePosition = .timeOnly
        timelinePaper = false
        renderedImageLayout = nil
        paperFloor?.isActive = false
        paperMargin = 0
        paperLeading?.constant = Geometry.inset
        paperWeekday.text = nil
        paperDay.text = nil
        dividerView.isHidden = false
        activeBookPaper = nil
        bookPaper.apply(style: .none, lineHeight: 30, firstBaseline: 0, miniature: false)
        currentEntry = nil
        footerRenderedOwner = nil
        onFooterNeedsProjection = nil
        applyCommentCount(0)
        titleLabel.text = nil
        titleLabel.isHidden = true
        // 批 E 补漏：位置行复用复位，防上一行位置串到下一行无定位日记（#252 口径保留）。
        timelineLocationStack.isHidden = true
        timelineLocationLabel.text = nil
        // 标签行复用复位，防上一行标签串到下一行无标签日记（与位置行同款口径）。
        timelineTagsScrollView.isHidden = true
        timelineTagsScrollViewHeightConstraint.isActive = false
        for view in timelineTagsStack.arrangedSubviews {
            timelineTagsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        // 对称分割线式复位：内容列回页面底 bg、无实线边；
        // 分割线是静态约束 + 动态线色，无需复位。
        cardView.backgroundColor = BearyColors.bg
        cardView.layer.borderWidth = 0
        quoteCard.clear()
        quoteCard.isHidden = true
        // 视频复用停播清封面，防串位到下一行。
        videoPlayerView.clear()
        // 录音复用停播隐藏，防串位到下一行。
        voicePlayerView.clear()
        voicePlayerView.shouldPlay = nil
        resolvedQuote = nil
        clearPhotoStrip()
        for arranged in footStack.arrangedSubviews {
            footStack.removeArrangedSubview(arranged)
            arranged.removeFromSuperview()
        }
        timeLabel.accessibilityLabel = nil
        timeLabel.onActivate = nil
        // 日记上锁复位：遮罩藏起、锁图标藏起、VoiceOver 隐藏全清（configure 按新篇重设）。
        lockBlurView.resetForReuse()
        lockIconView.isHidden = true
        paperMarks?.reset()
        bookmarkIconView.setMarked(false)
        titleLabel.accessibilityElementsHidden = false
        contentLabel.accessibilityElementsHidden = false
        titleLabel.accessibilityLabel = nil
        contentLabel.accessibilityLabel = nil
        for label in [titleLabel, contentLabel] {
            label.accessibilityTraits = []
            label.accessibilityHint = nil
            label.onActivate = nil
        }
        timeLabel.accessibilityElementsHidden = false
        weatherLabel.accessibilityElementsHidden = false
        thumbsScrollView.accessibilityElementsHidden = false
        carouselDotsView.accessibilityElementsHidden = false
        inlineGridView.accessibilityElementsHidden = false
        quoteCard.accessibilityElementsHidden = false
        voicePlayerView.accessibilityElementsHidden = false
        timelineLocationStack.accessibilityElementsHidden = false
        timelineTagsScrollView.accessibilityElementsHidden = false
        // meta 行天气复位（2026-12-11：天气在 meta 行）：图标清图、文案清文、
        // 组默认藏，configure 有天气时才显。
        metaWeatherIconView.image = nil
        weatherLabel.isHidden = true
        weatherLabel.text = nil
        metaWeatherStack.isHidden = true
        paperWeekday.isHidden = true
        paperDay.isHidden = true
        dateRow.dayInMargin = false
        dateRow.configure(date: nil, weekday: nil, time: "", locked: false, marked: false)
    }

    /// 批 E 补漏：时间线位置行刷新，卡片 refreshLocationRow 同款口径
    /// （display 返回 nil 时整组隐藏，不留空行；公开篇作者本人也只看区级，不再附提示行；
    /// 非公开篇作者本人看精确名；他人只到区级、无区级不显示）。
    /// 位置行刷新走 BearyBottomRow 共享 helper（第十六批第 2 条，卡片／详情同款）；
    /// 时间线是简化变体：无 0.18s 局部过渡（applyResolvedLine 传 animateTransition: false）、
    /// 无底行显隐联动（updateVisibility 只做本行显隐＋间距 0／14 直设）。
    /// 底行只剩位置（2026-12-11 Li 定：天气回 meta 行）；无地址即整组隐藏（间距归零）。
    private func refreshTimelineLocationRow(entry: Entry) {
        guard BearyBottomRow.refreshLocationRow(entry: entry, locationLabel: timelineLocationLabel, updateVisibility: { self.updateTimelineLocationVisibility() }) else { return }
        // 2026-11-14 存经纬度：有坐标时按当前语言重取地名；失败／无坐标时保留原存文本行。
        // 复用守卫以 currentEntry 为准（configure 已先赋值；复用后旧回调凭 id 不符丢弃）。
        let entryId = entry.id
        let binding = lockBlurView.bindingGeneration
        BearyLocationDisplayNames.displayLine(for: entry) { [weak self] resolved in
            guard let self, self.currentEntry?.id == entryId, !self.isLockFoamActive else { return }
            guard self.lockBlurView.bindingGeneration == binding else { return }
            guard let resolved = resolved else {
                BearyBottomRow.retainLocationPlaceholder(locationLabel: self.timelineLocationLabel, updateVisibility: { self.updateTimelineLocationVisibility() })
                return
            }
            BearyBottomRow.applyResolvedLine(resolved, locationLabel: self.timelineLocationLabel, locationLineRow: self.timelineLocationStack, updateVisibility: { self.updateTimelineLocationVisibility() }, animateTransition: false)
        }
    }

    /// 标签行刷新（卡片 refreshTagsRow 同款口径）：无标签（nil 或空组）时
    /// 整行隐藏、不占位；有标签时每枚 chip 显示“#标签”，点按走 onTagTapped。
    private func refreshTagsRow(tags: [String]) {
        for view in timelineTagsStack.arrangedSubviews {
            timelineTagsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        guard !tags.isEmpty else {
            timelineTagsScrollView.isHidden = true
            timelineTagsScrollViewHeightConstraint.isActive = false
            cardStackReference?.setCustomSpacing(0, after: timelineTagsScrollView)
            return
        }
        // 视觉高 28 不动；chip 走 BearyHit44Button 把命中扩到 44，扩区上下
        // 各 8 由 BearyTimelineTagsScrollView 透传，不被 28 高容器截掉。
        let chipHeight = Geometry.tagMinimum
        for tag in tags {
            let chip = BearyTagChip.make(
                tag: tag,
                cornerRadius: chipHeight / 2,
                contentInsets: UIEdgeInsets(top: 0, left: Geometry.tagHorizontalInset, bottom: 0, right: Geometry.tagHorizontalInset),
                target: self,
                action: #selector(timelineTagChipTapped(_:)),
                makeButton: { BearyHit44Button(type: .system) }
            )
            chip.heightAnchor.constraint(greaterThanOrEqualToConstant: chipHeight).isActive = true
            chip.accessibilityLabel = String(format: NSLocalizedString("tag.chip.accessibility_label", comment: ""), tag)
            timelineTagsStack.addArrangedSubview(chip)
        }
        timelineTagsScrollView.isHidden = false
        timelineTagsScrollViewHeightConstraint.isActive = true
        cardStackReference?.setCustomSpacing(Geometry.textGap, after: timelineTagsScrollView)
    }

    @objc private func timelineTagChipTapped(_ sender: UIButton) {
        guard !BearyBatchSelectController.isAnyActive else { return }
        guard let title = sender.title(for: .normal) else { return }
        let tag = title.hasPrefix("#") ? String(title.dropFirst()) : title
        onTagTapped?(tag)
    }

    /// 时间线位置行显隐（共享 helper 的 updateVisibility 闭包）：
    /// 有行文即显、无行文整组隐藏；隐藏时其后间距置 0、可见时恢复 14，直设无过渡。
    /// （与标题行同款口径；不归零会多 14pt，与 :1144 注释「栈自动塌掉不留空行」相左，
    /// 以卡片 126 真机实测为准；14 是 #1250 定版，与卡片/详情对齐。）
    /// 2026-12-11 Li 定：天气回 meta 行，底行只剩位置——无地址即整组隐藏。
    private func updateTimelineLocationVisibility() {
        let hasLocation = !(timelineLocationLabel.text ?? "").isEmpty
        // 空格占位保留行高时图标淡出保宽（与 BearyBottomRow.updateVisibility 同口径）。
        timelineLocationIconView.alpha = timelineLocationLabel.text == " " ? 0 : 1
        timelineLocationIconView.isHidden = !hasLocation
        timelineLocationLabel.isHidden = !hasLocation
        timelineLocationStack.isHidden = !hasLocation
        cardStackReference?.setCustomSpacing(!hasLocation ? 0 : 14, after: timelineLocationStack)
    }

    /// 主图条定宽：广场卡 stripWidth 同口径（网页 stripW）——0.55–2.22 倍高夹取，
    /// 无尺寸老图默认 280。仅时间线主图条用；引用卡 74 小图不走此路。
    private func timelineStripWidth(forKey key: String, dims: [String: [Int]]?, height: CGFloat) -> CGFloat {
        if let dims = dims, let d = dims[key], d.count >= 2, d[0] > 0, d[1] > 0 {
            let raw = height * CGFloat(d[0]) / CGFloat(d[1])
            let low = height * 0.55
            let high = height * 2.22
            return round(max(low, min(high, raw)))
        }
        return 280
    }

    /// 图片条捏合拼图（#429 卡片/详情同款口径）：双指捏合把间距 8 → 0、圆角 12 → 0
    /// （图贴在一起且无圆角），张开恢复 8 / 12。只动 thumbsStack.spacing 与缩略图圆角，
    /// 不动图宽/高，不缩放单张图。状态机见共享 BearyImageStripPinch（BearyDiaryCardCell.swift）。
    private let stripPinch = BearyImageStripPinch()

    private func installImageStripPinch() {
        stripPinch.install(target: self, action: #selector(imageStripPinched(_:)), delegate: self, on: thumbsScrollView)
    }

    /// 捏合跟手圆角（共享状态机入口）。
    private func applyImageStripCornerRadius(progress: CGFloat) {
        stripPinch.applyCornerRadius(thumbImageViews, progress: progress)
    }

    @objc private func imageStripPinched(_ gesture: UIPinchGestureRecognizer) {
        // 轮播档不捏合（整页滚动，间距恒 0；捏合只在横列档）。
        // 日记上锁泡沫盖着时不捏合（图在泡沫下变形漏轮廓）。
        guard !imageCarousel.isActive, !isLockFoamActive else {
            stripPinch.cancelForBlockedPresentation(slots: thumbImageViews, stack: thumbsStack, normalizeRow: !imageCarousel.isActive)
            return
        }
        stripPinch.handle(gesture, slots: thumbImageViews, stack: thumbsStack, scrollView: thumbsScrollView, visibleCount: thumbImageViews.count, settleDuration: BearyMotion.normal)
    }

    private func resetImageStripPinch() {
        imageCarousel.setInteractionBlocked(isLockFoamActive)
        imageCarousel.cancelInteractionForReset()
        stripPinch.reset(slots: thumbImageViews, stack: thumbsStack, scrollView: thumbsScrollView, scrollEnabled: !isLockFoamActive && !imageCarousel.isActive)
    }

    /// C4：时间线引用占位/来源行已并入公共 BearyQuoteCardView（showGone /
    /// configure 来源行）；自绘 timelineSourceTitle / applyTimelinePlaceholder
    /// 一并删除，不再另维护一套。

    func configure(entry: Entry, datePosition: DatePosition = .timeOnly, paper: Bool = false,
                   footerSourceOwner: BearyBookmarkProjection.Owner? = nil) {
        resetHeroBinding()
        setPaperUnfoldPending(false, animated: false)
        removePaperStamps()
        paperConfiguring = true
        defer {
            paperConfiguring = false
            if let makePaperActions, ordinaryPaperReadable { accessibilityCustomActions = makePaperActions() }
        }
        if reuseIdentifier == "Beary.SelectedPaper" {
            accessibilityCustomActions = nil
            accessibilityElements = nil
            contentView.accessibilityElementsHidden = true
            if currentEntry?.id != entry.id || !paper { retirePaperReading() }
        }
        revokeMeasuredHeight()
        BearyBatchOperations.invalidateRowPresentation(self)
        stopWeatherLottie()
        weatherIconView = nil
        timelinePaper = paper
        renderedImageLayout = nil
        self.datePosition = datePosition
        activeBookPaper = nil
        bookPaper.apply(style: .none, lineHeight: 30, firstBaseline: 0, miniature: false)
        bindPaper(entry)
        let previousEntry = currentEntry
        footerRenderedOwner = footerSourceOwner
        // 上锁未揭示：原文原图不渲染。原地重配也要撤掉上一轮的照片。
        if BearyDiaryLock.isLockedUnrevealed(entry: entry) {
            sheetClock?.text = nil
            sheetSky?.image = nil
            sheetSky?.accessibilityLabel = nil
            configureSealedCard(entry.cardCallbackBinding, hasMedia: entry.hasSealedMediaSlot)
            return
        }
        defer {
            finishTodaySheet(entry)
            refreshBookPaperStyle()
            loadPaperStamps()
        }
        currentEntry = entry
        lockBlurView.bind(entry.cardCallbackBinding, host: cardView, fading: [titleLabel, contentLabel, thumbsScrollView])
        cardStackReference?.setCustomSpacing(0, after: dateRow)
        timeLabel.accessibilityLabel = nil
        timeLabel.onActivate = nil
        contentLabel.isHidden = false
        let locked = BearyDiaryLock.isLockedUnrevealed(entry: entry)
        if !thumbImageViews.isEmpty || !inlineGridView.isHidden {
            clearPhotoStrip()
            inlineGridView.configure(imageKeys: [])
        }
        let geometry = Geometry(entry)
        if !geometry.imageKeys.isEmpty { renderedImageLayout = geometry.layout }
        pinRow.isHidden = paperMarks != nil || !entry.isPinned
        // 图钉偏角：FNV 稳定哈希（hashValue 每进程随机不用），同篇恒同角。
        pinIconView.layer.removeAnimation(forKey: "pinTwist")
        var pinHash: UInt32 = 2166136261
        for byte in (entry.id ?? "").utf8 { pinHash = (pinHash ^ UInt32(byte)) &* 16777619 }
        pinTiltDegrees = CGFloat(Int(pinHash % 7) - 3)
        pinIconView.transform = CGAffineTransform(rotationAngle: pinTiltDegrees * .pi / 180)
        // 对称分割线式：内容列无实线边。
        cardView.layer.borderWidth = 0
        // 2026-12-11 Li 定：天气回 meta 行、跟在时间后面（逆转展示审计 G1-06
        // 「天气并回底行」那次搬移）；图标＋温度跟时间同字号、同灰色，组与时间
        // 之间走 dateRow 的 sm 间距；底层静态 icon_wx_* 图作回退，上面盖彩色
        // Lottie 层（2026-12-08 Li 定全站统一彩色动图：逐行播，不再只落点行播）；
        // 心情行整段删除——心情只在正文内联出现，不再单独占一行。
        // 有气温显温度（卡片同款 "18°"），无气温回落天气名；无天气整组隐藏、不占宽。
        if locked {
            metaWeatherIconView.image = nil
            metaWeatherIconView.isHidden = true
            weatherLabel.text = nil
            weatherLabel.isHidden = true
            metaWeatherStack.isHidden = true
        } else {
            // drizzle/hail/overcast 不在 weatherNames 九键里，先归一化到
            // rain/snow/cloudy 再查名、取图，整组不因原 key 查不到名消失。
            // 显隐以归一化后的图标／天气名为准；只有气温（无天气 key 或
            // 图标取不到）时气温单独显，图标藏起不占宽。
            let weatherImage = geometry.weatherKey.flatMap {
                BearyWeatherLottie.image(BearyText.weatherArtwork($0, createdAt: entry.createdAt, timeZone: entry.diaryTimeZone), pointSize: 14)
            }
            weatherLabel.text = geometry.weatherText
            weatherLabel.isHidden = weatherLabel.text == nil
            metaWeatherIconView.image = weatherImage
            metaWeatherIconView.isHidden = weatherImage == nil
            metaWeatherStack.isHidden = weatherImage == nil && weatherLabel.text == nil
            if weatherImage != nil {
                // 本图标即 Lottie 锚点：逐行播彩色动图（同 key 覆盖层只重播、不重建；
                // 解析中／失败时仍显底层静态图，不留空白）。
                if sheet == nil {
                    self.weatherIconView = metaWeatherIconView
                    playWeatherLottie()
                }
            }
        }
        rebuildTitleBodyRichText(entry: entry, preparedTitle: geometry.title)
        // TL-3 引用卡（C4 起复用公共 BearyQuoteCardView，不再自绘）：
        // 引用日记在时间线里必须有痕迹，卡内附 42px 引用缩略图行，无图不占位。
        // B-G2 (privacy, server fields first): Quote.gone/locked ARE decoded
        // (BearyAPI.swift); read them before any heuristic - gone -> deleted state,
        // locked -> locked state, neither leaks body/images, neither is tappable.
        // Missing fields fall back to the old heuristic. A visibility gate also applies:
        // a non-public quote on someone else's entry never shows body, even if the
        // server passed body through (fail-closed, see below).
        // 判定顺序与旧自绘卡一字不动，只把渲染交给公共卡：占位一律 showGone
        // （点按由公共卡 isGoneState 拦住，allowGoneTap 保持 false，与旧禁用按钮
        // 等价）；正常态走 configure（来源行 12、正文 13.5 限 3 行可展开、图标 15、
        // 缩略图池化，均为公共卡口径）。占位文案一字不动。
        renderTimelineQuote(entry: entry, locked: locked)
        // 视频日记区：共用渲染（上锁整区藏、多选态点按只点选不播放，
        // 与图片条 didTapThumb 同口径）；显隐定其后间距，隐藏归零。
        renderVideo(entry: entry)
        if !videoPlayerView.isHidden {
            videoPlayerView.shouldPlay = { !BearyBatchSelectController.isAnyActive }
        }
        cardStackReference?.setCustomSpacing(videoPlayerView.isHidden ? 0 : BearySpace.md, after: videoPlayerView)
        // 录音区：共用渲染（上锁整区清、多选态点按只点选不播放）。
        bearyRenderVoice(entry: entry, into: voicePlayerView)
        if !voicePlayerView.isHidden {
            voicePlayerView.shouldPlay = { !BearyBatchSelectController.isAnyActive }
        }
        cardStackReference?.setCustomSpacing(voicePlayerView.isHidden ? 0 : BearySpace.md, after: voicePlayerView)
        // 内联图不进缩略图条（与卡片/详情同款：已插进正文/标题里播，
        // 再进图条会同一张图出现两次）；图条只放照片。
        let imageKeys = geometry.imageKeys
        resetImageStripPinch()
        // 图片排版（2026-12-07 Li 定全局生效）：设置选九宫格时多图日记直接嵌
        // 3×3 网格，不走横向图片条；选轮播时多图日记一次只显示一张、撑满卡片宽，
        // 左右横滑切图、下方小圆点指示当前页；单图不受影响，仍走图片条。
        let useGrid = !locked && geometry.grid
        let useCarousel = !locked && geometry.carousel
        // 单图跟版式（2026-12-21 Li 反馈旧日记不跟）：九宫格／轮播档单图
        // 完整显示（fit＋暖底＋统一高，与详情同口径），轮播单图撑满出血、
        // 九宫格单图列宽圆角；不出圆点、不分页。横列单图仍图片条。
        let fitSingle = !locked && geometry.single
        let bleedSingle = !locked && geometry.bleedSingle
        inlineGridView.isHidden = !useGrid
        thumbsScrollView.isHidden = useGrid || imageKeys.isEmpty
        thumbsPlaceholder.isHidden = thumbsScrollView.isHidden
        let fullWidth = useCarousel || bleedSingle
        let layoutDims = entry.imgDims
        let imageEntryId = entry.id
        // Fill the actual leaf, not its date rail or the inset text column.
        thumbsBleedLeading?.constant = paperFace == nil ? 0 : (leafLeft?.constant ?? 6)
        thumbsBleedTrailing?.constant = paperFace == nil ? 0 : (leafRight?.constant ?? -6)
        updateThumbsBleedConstraints(carousel: fullWidth)
        // 轮播按纸面宽度等比展示。未知比例先沿用占位高度。
        let carouselPageWidth = thumbsScrollView.bounds.width
        let pair = sheet == nil && timelinePaper && !locked && geometry.paperPair
        let estimateWidth = carouselPageWidth > 0 ? carouselPageWidth : max(0, bounds.width - cardLeading.constant + cardTrailing.constant - (leafLeft?.constant ?? 0) + (leafRight?.constant ?? 0))
        let stripHeight = fullWidth && !imageKeys.isEmpty
            ? BearyImageStrip.fullWidthHeight(forKey: imageKeys[0], dims: entry.imgDims, pageWidth: estimateWidth)
            : (pair ? Geometry.pairHeight : geometry.stripHeight(pageWidth: carouselPageWidth))
        thumbsHeightConstraint?.constant = stripHeight
        thumbsStackHeightConstraint?.constant = (pair || fullWidth) ? stripHeight : max(stripHeight, BearyImageStrip.height)
        // 轮播档：图片条→圆点行 8、圆点行→引用卡 12；其余档图片条→引用卡仍 12。
        cardStackReference?.setCustomSpacing((useGrid || imageKeys.isEmpty) ? 0 : (useCarousel ? BearyImageCarousel.dotsTopSpacing : BearySpace.md), after: thumbsPlaceholder)
        cardStackReference?.setCustomSpacing(BearySpace.md, after: carouselDotsView)
        for (thumbIndex, key) in (useGrid ? [] : imageKeys).enumerated() {
            let imageView = BearyTimelineThumbImageView()
            imageView.translatesAutoresizingMaskIntoConstraints = false
            // 轮播完整显示不裁切（aspect fit＋暖底），横列仍 fill。
            imageView.contentMode = (useCarousel || fitSingle) ? .scaleAspectFit : .scaleAspectFill
            imageView.clipsToBounds = true
            imageView.layer.cornerRadius = (useCarousel || bleedSingle) ? 0 : BearyCorners.single
            imageView.backgroundColor = (useCarousel || fitSingle) ? BearyColors.carouselBackdrop : BearyColors.surface2
            // N7：主图条点按接灯箱（UIImageView 默认不接收触摸，必须显式开启；
            // 手势会截获此次点按，行点按进详情不再触发）。tag 记下标，
            // didTapThumb 再从 currentEntry 重算 keys（与本循环同一过滤口径）。
            imageView.isUserInteractionEnabled = true
            imageView.tag = thumbIndex
            let tap = UITapGestureRecognizer(target: self, action: #selector(didTapThumb(_:)))
            tap.numberOfTapsRequired = fullWidth ? 2 : 1
            if fullWidth {
                // Single tap does not expand the full-width image or fall through to the row.
                let stay = UITapGestureRecognizer(target: self, action: #selector(keepCarouselPage(_:)))
                stay.require(toFail: tap)
                imageView.addGestureRecognizer(stay)
            }
            imageView.addGestureRecognizer(tap)
            // 读屏：整图按钮元素（第几张共几张），双击与点按同路进灯箱；
            // 下标与总数在 configure 时定格，复用重建不残留。
            imageView.isAccessibilityElement = true
            imageView.accessibilityIgnoresInvertColors = true
            imageView.accessibilityTraits = .button
            imageView.accessibilityLabel = String(format: NSLocalizedString("diary.image.accessibility_label_total", comment: ""), thumbIndex + 1, imageKeys.count)
            imageView.accessibilityHint = NSLocalizedString("diary.image.accessibility_hint_view", comment: "")
            imageView.onAccessibilityActivate = { [weak self, weak imageView] in
                guard let self = self, let imageView = imageView else { return }
                self.openThumb(at: imageView.tag, sourceView: imageView)
            }
            thumbsStack.addArrangedSubview(imageView)
            // 216 图片条：宽按原图宽高比定（广场 bearyStripWidth 同口径），高固定 216；
            // 轮播档槽宽＝条宽（未落位先按条宽估，layoutSubviews 里同步）。
            let strip = locked ? BearyImageStrip.height : bearyStripWidth(forKey: key, dims: entry.imgDims, height: BearyImageStrip.height)
            let pageWidth = thumbsScrollView.bounds.width
            let slotWidth = (useCarousel || fitSingle) ? (pageWidth > 0 ? pageWidth : strip) : strip
            let fraction: CGFloat = thumbIndex == 0 ? 0.56 : 0.44
            let widthConstraint = pair
                ? imageView.widthAnchor.constraint(equalTo: thumbsScrollView.frameLayoutGuide.widthAnchor,
                    multiplier: fraction, constant: -BearySpace.sm * fraction)
                : imageView.widthAnchor.constraint(equalToConstant: slotWidth)
            thumbWidthConstraints.append(widthConstraint)
            let thumbHeight = imageView.heightAnchor.constraint(equalToConstant: stripHeight > 0 ? stripHeight : BearyImageStrip.height)
            thumbHeightConstraints.append(thumbHeight)
            NSLayoutConstraint.activate([
                widthConstraint,
                thumbHeight,
            ])
            thumbImageViews.append(imageView)
            // 审计 P2-14：主图条补广场同款失败重试钮（居中 28pt 圆盘，失败时亮；
            // 复用时 imageView 连同重试钮一并移除，无残留）。
            let thumbRetry = bearyFeedRetryButton(target: self, action: #selector(timelineThumbRetryTapped(_:)))
            imageView.retryButton = thumbRetry
            imageView.addSubview(thumbRetry)
            NSLayoutConstraint.activate([
                thumbRetry.centerXAnchor.constraint(equalTo: imageView.centerXAnchor),
                thumbRetry.centerYAnchor.constraint(equalTo: imageView.centerYAnchor),
                thumbRetry.widthAnchor.constraint(equalToConstant: 28),
                thumbRetry.heightAnchor.constraint(equalToConstant: 28),
            ])
            // 实况覆盖层＋长按播放（上锁未揭示不挂：泡沫下不播不漏角标；
            // 多选入口凭覆盖层避让，见 BearyBatchSelect）。
            let lockedNow = entry.isFaceLocked && !BearyDiaryLock.isRevealed(entry: entry)
            if let liveKey = entry.liveVideos?[key].nonBlank, !lockedNow {
                let liveView = BearyLivePhotoView(contentMode: (useCarousel || fitSingle) ? .aspectFit : .aspectFill)
                imageView.addSubview(liveView)
                NSLayoutConstraint.activate([
                    liveView.topAnchor.constraint(equalTo: imageView.topAnchor),
                    liveView.bottomAnchor.constraint(equalTo: imageView.bottomAnchor),
                    liveView.leadingAnchor.constraint(equalTo: imageView.leadingAnchor),
                    liveView.trailingAnchor.constraint(equalTo: imageView.trailingAnchor),
                ])
                liveView.configure(staticKey: key, liveKey: liveKey)
                let press = UILongPressGestureRecognizer(target: self, action: #selector(timelineLiveLongPressed(_:)))
                press.minimumPressDuration = BearyLiveLongPress.minimumPressDuration
                imageView.addGestureRecognizer(press)
                thumbLiveViews.append(liveView)
            } else {
                thumbLiveViews.append(nil)
            }
            // 卡片糊同款：时间线条也是 216 高，直接走全尺寸图（缩略图 480px 在 3× 机上要拉大到 1438px）。
            // 降档只为省流量：本机已有原图字节或蜂窝时走原图；
            // 真要下载的旧图在低数据模式／离线才走缩略图。
            if locked {
                imageView.image = nil
                thumbRetry.isHidden = true
                thumbRetry.retryURL = nil
            } else if let localImage = BearySampleDiaries.bundledImage(forKey: key) {
                // 默认示例日记：bundle: 图直接读本地，不拼服务端 URL
                // （此前漏接本分支，bundle: 被拼成服务器地址请求失败亮重试，
                // 首页示例图恒灰框；卡片／详情／九宫格早已接）。
                imageView.image = localImage
                thumbRetry.isHidden = true
                thumbRetry.retryURL = nil
                BearyStripDimsCache.record(key: key, size: localImage.size)
                if !useCarousel && !fitSingle && !pair {
                    widthConstraint.constant = bearyStripWidth(forImageSize: localImage.size, height: BearyImageStrip.height)
                }
            } else {
                let thumbOnly = BearyImageLoader.shared.shouldUseThumbnailOnly(forKey: key)
                if let url = BearyImageURLs.imageURL(key: key, thumb: thumbOnly) {
                    bearyFeedLoadImage(into: imageView, url: url, retryButton: thumbRetry, downsampleToWidth: slotWidth * UIScreen.main.scale, blurUp: !thumbOnly && !fullWidth, onSuccess: { [weak self, weak imageView] image in
                        guard fullWidth, let self, let imageView, self.currentEntry?.id == imageEntryId,
                              self.thumbImageViews.indices.contains(thumbIndex),
                              self.thumbImageViews[thumbIndex] === imageView,
                              !self.isLockFoamActive else { return }
                        BearyStripDimsCache.record(key: key, size: image.size)
                        self.imageCarousel.refreshCurrentPageGeometry()
                    })
                }
            }
        }
        // 轮播档：条改整页滚动、槽间距 0；横列档：整页滚动关（间距 8 由顶部
        // resetImageStripPinch 恢复）。
        if useCarousel || fitSingle {
            thumbsScrollView.isPagingEnabled = useCarousel
            thumbsStack.spacing = 0
            imageCarousel.activate(scrollView: thumbsScrollView, pageCount: imageKeys.count, dotsView: carouselDotsView, showDots: useCarousel) { [weak self] width in
                guard let self = self else { return }
                guard imageKeys.indices.contains(self.imageCarousel.currentPage) else { return }
                let key = imageKeys[self.imageCarousel.currentPage]
                let height = fullWidth ? BearyImageStrip.fullWidthHeight(forKey: key, dims: layoutDims, pageWidth: width)
                                       : BearyImageStrip.carouselHeight(pageWidth: width)
                let changed = self.thumbsHeightConstraint?.constant != height
                self.revokeMeasuredHeight()
                for constraint in self.thumbWidthConstraints { constraint.constant = width }
                self.thumbsHeightConstraint?.constant = height
                self.thumbsStackHeightConstraint?.constant = height
                for constraint in self.thumbHeightConstraints { constraint.constant = height }
                if changed && fullWidth { self.imageCarousel.scheduleHeightPass(for: self) }
            }
        } else {
            thumbsScrollView.isPagingEnabled = false
            imageCarousel.deactivate(scrollView: thumbsScrollView)
        }
        if useGrid {
            let lockedNow = entry.isFaceLocked && !BearyDiaryLock.isRevealed(entry: entry)
            inlineGridView.configure(imageKeys: imageKeys, liveVideos: lockedNow ? nil : entry.liveVideos)
        }
        // 批 E 补漏：位置行（图片条 → 引用卡 → 位置行 → 足行）；无位置、或他人视角下
        // 无区级时整组隐藏，不留空行（文案与脱敏走 BearyLocationDisplay，
        // 与首页/个人页卡片、详情同一函数，时间线本只列本人日记，故实效为
        // 私密精确、公开精确 + 橙色提示两态，他人态由 display 兜底）。
        refreshTimelineLocationRow(entry: entry)
        refreshTagsRow(tags: geometry.tags)
        // Ordinary in-place refreshes must not detach an equivalent button:
        // didMoveToWindow(nil) revokes the exact preview and artwork task.
        let oldButton = footStack.arrangedSubviews.first { $0 is BearySongPlaybackButton } as? BearySongPlaybackButton
        var retained: BearySongPlaybackButton?
        var replacement: BearySong?
        if !locked, let song = BearySongStore.song(entryId: entry.id) {
            if let oldButton, oldButton.canKeepTimelineSong(previous: previousEntry, next: entry,
                                                            sourceOwner: footerSourceOwner, song: song) {
                retained = oldButton
            } else {
                replacement = song
            }
        }
        for arranged in footStack.arrangedSubviews where arranged !== retained {
            (arranged as? BearySongPlaybackButton)?.retireSongPresentation()
            footStack.removeArrangedSubview(arranged)
            arranged.removeFromSuperview()
        }
        // 小熊回应行（2026-12-15 Li 定）：正文下面一行，单贴——
        // 没贴只显示 +，贴好只显示熊脸 chip（无 +），点按开弹窗。
        footStack.isHidden = false
        if let key = BearyBearResponse.currentKey(entry: entry) {
            let chip = BearyEmoteChipView()
            chip.render(key: key, count: 1, mine: true)
            chip.overlayButton.addTarget(self, action: #selector(responseTapped), for: .touchUpInside)
            chip.overlayButton.bearyAddPressFeedback()
            footStack.insertArrangedSubview(chip, at: 0)
            responseChipView = chip
        } else {
            let add = BearyDiaryCardDashedAddButton.makeEmoteAddButton()
            #if DEBUG
            if let identifier = BearyScreenshotSeed.sheetModalityResponseIdentifier(entry: entry) {
                add.accessibilityIdentifier = identifier
            }
            #endif
            add.addTarget(self, action: #selector(responseTapped), for: .touchUpInside)
            footStack.insertArrangedSubview(add, at: 0)
            responseChipView = add
        }
        if let song = replacement {
            let songButton = BearySongPlaybackButton(type: .system)
            songButton.setTitle(song.title, for: .normal)
            songButton.setTitleColor(BearyColors.gray, for: .normal)
            songButton.titleLabel?.font = BearyDynamicType.captionFont()
            songButton.titleLabel?.lineBreakMode = .byTruncatingTail
            songButton.bind(song: song, entryID: entry.id, showsTransportIcon: false)
            songButton.tag = 0
            songButton.addTarget(self, action: #selector(timelinePrimaryTap(_:)), for: .touchUpInside)
            songButton.installArtworkAction { [weak self] button in self?.songTapped(button, artworkOnly: true) }
            songButton.bearyAddPressFeedback()
            footStack.addArrangedSubview(songButton)
            songHost?.presentSongButton(songButton, in: self)
            let cached = songButton.cachedArtwork()
            songButton.setImage(cached ?? BearyIconImages.image(named: "icon_music", pointSize: 16), for: .normal)
            songButton.tintColor = BearyColors.gray
            songButton.imageView?.layer.cornerRadius = BearyCorners.small
            songButton.imageView?.clipsToBounds = true
        }
        let spacer = UIView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        footStack.addArrangedSubview(spacer)
        let projection = BearyBookmarkStore.currentProjection()
        if !locked {
            paperMarks?.bind(entry, today: sheet != nil, projection: projection, label: pinLabel.text)
        }
        refreshBookmarkProjection(projection)
        renderDateRow(entry, sealed: false)
        // The visible-card coordinator applies the shared, authorized
        // comment projection. Never carry a reused row's count into this row.
        applyCommentCount(0)
        // 日记上锁（2026-12-11）：遮罩＋VoiceOver 同步锁态（放最后：标题／正文／
        // 引用卡都已配好，遮罩盖在它们之上）。
        applyLockAppearance(entry: entry)
        onFooterNeedsProjection?()
    }

    /// In-place numeric reconciliation; preserve the right-end stack,
    /// layout tokens and accessibility text. Zero has no reserved space.
    func applyCommentCount(_ count: Int) {
        // A direct zero is a reset (configure, lock, failure or withdrawal).
        revokeMeasuredHeight()
        renderCommentCount(count)
    }

    private func renderCommentCount(_ count: Int) {
        let attached = commentCountStack.superview === footStack
        if count > 0 {
            let text = NSString.localizedStringWithFormat(
                NSLocalizedString("timeline.comments.count", comment: "") as NSString, count) as String
            if commentCountLabel.text != text {
                commentCountLabel.text = text
                commentCountStack.accessibilityLabel = text
            }
            if !attached { footStack.addArrangedSubview(commentCountStack) }
        } else {
            commentCountLabel.text = nil
            commentCountStack.accessibilityLabel = nil
            if attached {
                footStack.removeArrangedSubview(commentCountStack)
                commentCountStack.removeFromSuperview()
            }
        }
    }

    func bindFooterSourceIfUnproved(_ provenOwner: BearyBookmarkProjection.Owner?) {
        // May fill an initially unproved row only from the accepted corpus.
        // Never relabel a previously bound old-account row.
        if footerRenderedOwner == nil {
            footerRenderedOwner = provenOwner
            loadPaperStamps()
        }
    }

    func refreshCardCommentProjection(_ projection: BearyBookmarkStore.CardCommentProjection,
                                      currentDays: Set<String>, generation: Int) {
        guard !isLockFoamActive else { applyCommentCount(0); return }
        if let entry = currentEntry, footerRenderedOwner == projection.owner,
           let source = BearyBookmarkStore.CardRowSource(entry),
           projection.assetSource?.accountId == projection.owner.accountId,
           projection.verifiedZeros.contains(source), entry.isContentExposable,
           let createdAt = entry.createdAt,
           let day = BearyBeijingDay.dayKey(ofMs: createdAt, tzName: entry.tzName),
           currentDays.contains(day), commentCountStack.superview !== footStack {
            renderCommentCount(0)
            onMeasuredHeight?.row.confirmZero(generation)
            return
        }
        guard let entry = currentEntry, footerRenderedOwner == projection.owner,
              let id = entry.id, let day = projection.entryDays[id],
              currentDays.contains(day) else {
            applyCommentCount(0)
            return
        }
        applyCommentCount(projection.count(for: entry, renderedOwner: footerRenderedOwner))
    }

    /// 收藏变化也可能改变可用宽度。
    func refreshBookmarkProjection(_ projection: BearyBookmarkProjection) {
        guard !isLockFoamActive else {
            paperMarks?.reset()
            return
        }
        if let paperMarks {
            paperMarks.refresh(projection)
            return
        }
        let marked = projection.contains(currentEntry?.id)
        guard marked != bookmarkIconView.marked else { return }
        revokeMeasuredHeight()
        bookmarkIconView.setMarked(marked)
        dateRow.setMarked(marked)
        contentView.invalidateIntrinsicContentSize()
    }

    /// 置顶落位微转（Li 2026-12-16 三方定版）：只在置顶成功落位播一次，
    /// 进时间线/滚动不播；绕偏角 -8°→+2°→偏角，0.3s 停；减动效静态。
    func playCommittedPin(_ receipt: BearyEntrySyncStore.PaperPinReceipt) {
        guard receipt.matchesVisibleCell(id: currentEntry?.id, pinned: currentEntry?.isPinned,
            visible: window != nil && !isHidden && !isLockFoamActive, motion: BearyMotion.animated(true)) else { return }
        playPinTwist(entryId: receipt.id, pinned: receipt.pinned)
    }

    func stopPaperPin() { paperMarks?.stopMotion() }

    func playPinTwist(entryId: String, pinned: Bool = true) {
        guard currentEntry?.id == entryId, currentEntry?.isPinned == pinned,
              !isHidden, !isLockFoamActive,
              BearyMotion.animated(true), window != nil else { return }
        if let paperMarks {
            paperMarks.land(pinned: pinned)
            return
        }
        guard pinned else { return }
        let tilt = pinTiltDegrees * .pi / 180
        let anim = CAKeyframeAnimation(keyPath: "transform.rotation.z")
        anim.values = [tilt, tilt - 8 * .pi / 180, tilt + 2 * .pi / 180, tilt]
        anim.keyTimes = [0, 0.4, 0.75, 1]
        anim.duration = 0.3 // beary-lint: allow（图钉微转定版 0.3s）
        anim.timingFunctions = [CAMediaTimingFunction(name: .easeOut),
                                CAMediaTimingFunction(name: .easeInEaseOut),
                                CAMediaTimingFunction(name: .easeOut)]
        pinIconView.layer.add(anim, forKey: "pinTwist")
    }

    /// 回应变更后 chip 入场：只认当前仍是同一篇的行（复用串篇不播）。
    func popInResponseChip(entryId: String) {
        guard currentEntry?.id == entryId, let chip = responseChipView else { return }
        BearyBearResponse.popIn(chip)
    }

    private func renderVideo(entry: Entry) {
        bearyRenderVideo(entry: entry, into: videoPlayerView) { [weak self] entryId in
            guard let self, self.currentEntry?.id == entryId, !self.isLockFoamActive else { return }
            let binding = self.lockBlurView.bindingGeneration
            BearyDiaryLock.refreshVideoURLs(for: entry) { [weak self] refreshed in
                guard let self, self.window != nil, self.lockBlurView.bindingGeneration == binding,
                      self.currentEntry?.id == entryId, self.currentEntry?.videoKey == refreshed.videoKey,
                      self.currentEntry?.faceLockedAt == refreshed.faceLockedAt, !self.isLockFoamActive else { return }
                self.renderVideo(entry: refreshed)
                self.videoPlayerView.playNow()
            }
        }
    }

    @objc private func responseTapped() {
        guard !BearyBatchSelectController.isAnyActive else { return }
        guard let entry = currentEntry,
              footerRenderedOwner == nil || footerRenderedOwner == BearyBookmarkStore.currentOwner(),
              let intent = responsePicker?.begin(entry) else { return }
        if isLockFoamActive {
            guardLockAccessThen { [weak self] in
                guard let self, let current = self.currentEntry, intent.matches(current) else { return }
                self.onResponseTapped?(intent)
            }
            return
        }
        onResponseTapped?(intent)
    }

    /// 日记上锁（2026-12-11）：遮罩显隐＋VoiceOver 隐藏。遮罩盖住标题／正文／
    /// 图片／引用／位置／标签区（自标题顶至栈底）；meta 行（时间＋小锁＋•••）
    /// 与置顶行露在遮罩之上。模糊只是视觉：锁住的内容同时对 VoiceOver 隐藏，
    /// 否则读屏仍能读出标题正文。
    /// 泡沫是否正盖着：已上锁且未揭示。揭示期内卡片原地露出，
    /// 进详情／灯箱免验（退后台清揭示态后重新糊上）。
    @objc private func lockRevealCleared() {
        guard let entry = currentEntry, entry.isFaceLocked, !lockBlurView.isSealed(entry) else { return }
        // 退后台重新上锁时也必须卸下原图、原文及其在途请求。
        configure(entry: entry, datePosition: datePosition, paper: timelinePaper, footerSourceOwner: footerRenderedOwner)
        BearyLockRowUpdate.scheduleRelockLayout(for: self)
        refreshGIFOverlays()
    }

    var isLockFoamActive: Bool {
        guard let entry = currentEntry else { return false }
        return entry.isFaceLocked && !BearyDiaryLock.isRevealed(entry: entry)
    }

    private func applyLockAppearance(entry: Entry) {
        let locked = entry.isFaceLocked && !BearyDiaryLock.isRevealed(entry: entry)
        let visible = window != nil && !locked
        bodyGIFOverlay.setVisible(visible)
        titleGIFOverlay.setVisible(visible)
        bodyMoodOverlay.setVisible(visible)
        titleMoodOverlay.setVisible(visible)
        // 泡沫盖着时图片条不横滑（图在泡沫下移动漏轮廓），揭示后恢复。
        if locked { paperMarks?.reset() }
        if locked { stripPinch.cancelForBlockedPresentation(slots: thumbImageViews, stack: thumbsStack, normalizeRow: !imageCarousel.isActive) }
        imageCarousel.setInteractionBlocked(locked)
        if !imageCarousel.isActive { thumbsScrollView.isScrollEnabled = !locked && !stripPinch.isTracking }
        titleLabel.accessibilityElementsHidden = locked
        contentLabel.accessibilityElementsHidden = locked
        // VoiceOver 合并：时间＋天气＋标题＋正文合成一个停靠，逐段滑读
        // 上锁时只读时间戳和保护状态。菜单等仍各自停靠。
        let protection = entry.isFaceLocked ? NSLocalizedString("diary.locked.accessibility_label", comment: "") : nil
        if locked {
            dateRow.applySealedAccessibility(protection: protection)
            timeLabel.onActivate = { [weak self] in self?.timeLabel.bearyActivateEnclosingRow() ?? false }
        } else {
            let titleText = (entry.title ?? "").trimmed
            let bodyText = (entry.content ?? "").trimmed
            // 合并朗读不读 [mood:]/[gif:] 记号原文：心情换名、动图去掉。
            let combined = dateRow.activationText(protection: protection, sealed: false,
                                                  title: BearyText.accessibilityPlainText(titleText),
                                                  body: BearyText.accessibilityPlainText(bodyText))
            let host: BearyActivateLabel = !bodyText.isEmpty ? contentLabel : (!titleText.isEmpty ? titleLabel : timeLabel)
            for label in [contentLabel, titleLabel, timeLabel] {
                label.isAccessibilityElement = true
                label.accessibilityLabel = label === host && !combined.isEmpty ? combined : nil
                label.accessibilityElementsHidden = label !== host
                label.accessibilityTraits = label === host ? .button : []
                label.accessibilityHint = label === host
                    ? NSLocalizedString("year_review.fancy.open_entry", comment: "") : nil
                label.onActivate = label === host
                    ? { [weak label] in label?.bearyActivateEnclosingRow() ?? false } : nil
            }
            weatherLabel.accessibilityElementsHidden = true
        }
        thumbsScrollView.accessibilityElementsHidden = locked
        voicePlayerView.accessibilityElementsHidden = locked
        carouselDotsView.accessibilityElementsHidden = locked
        inlineGridView.accessibilityElementsHidden = locked
        quoteCard.accessibilityElementsHidden = locked
        timelineLocationStack.accessibilityElementsHidden = locked
        timelineTagsScrollView.accessibilityElementsHidden = locked
    }

    private func configureSealedCard(_ entry: Entry, hasMedia: Bool) {
        currentEntry = entry
        pinRow.isHidden = true
        cardStackReference?.setCustomSpacing(BearySpace.sm, after: dateRow)
        for label in [titleLabel, contentLabel] {
            label.attributedText = nil
            label.text = nil
            label.isHidden = true
            label.accessibilityLabel = nil
            label.accessibilityHint = nil
            label.onActivate = nil
        }
        refreshGIFOverlays()
        metaWeatherIconView.image = nil
        weatherLabel.text = nil
        metaWeatherIconView.isHidden = true
        weatherLabel.isHidden = true
        metaWeatherStack.isHidden = true
        timelineLocationLabel.text = nil
        timelineLocationStack.isHidden = true
        for view in timelineTagsStack.arrangedSubviews { view.removeFromSuperview() }
        timelineTagsScrollViewHeightConstraint.isActive = false
        timelineTagsScrollView.isHidden = true
        quoteCard.clear()
        quoteCard.isHidden = true
        resolvedQuote = nil
        voicePlayerView.clear()
        voicePlayerView.accessibilityLabel = nil
        voicePlayerView.accessibilityValue = nil
        voicePlayerView.shouldPlay = nil
        videoPlayerView.clear()
        resetImageStripPinch()
        clearPhotoStrip()
        thumbsScrollView.isHidden = true
        thumbsHeightConstraint?.constant = 0
        thumbsPlaceholder.isHidden = true
        carouselDotsView.configure(count: 0, current: 0)
        carouselDotsView.isHidden = true
        inlineGridView.configure(imageKeys: [])
        inlineGridView.isHidden = true
        applyCommentCount(0)
        paperMarks?.reset()
        bookmarkIconView.setMarked(false)
        renderDateRow(entry, sealed: true)
        // Keep the display host for a later in-place unlock, never its old actions.
        let displayedHost = songHost
        cancelSongRequests()
        songHost = displayedHost
        for view in footStack.arrangedSubviews { view.removeFromSuperview() }
        footStack.isHidden = true
        lockBlurView.bind(entry, sealedMedia: hasMedia)
        applyLockAppearance(entry: entry)
        lockBlurView.onMedia = { [weak self] in
            self?.guardLockAccessThen { [weak self] in
                guard let self, let current = self.currentEntry else { return }
                let keys = current.sealedViewerKeys
                guard !keys.isEmpty else { _ = self.timeLabel.bearyActivateEnclosingRow(); return }
                let origin = self.thumbOrigin(at: 0)
                let frame = origin?.frame
                let image = (origin?.element as? UIImageView)?.image
                self.onTapImages?(keys, 0, frame, image, BearyCorners.single)
            }
        }
    }


    /// 上锁入口统一门：已上锁未揭示先验 Face ID，通过后泡沫逐行消散、
    /// 本次只揭示卡片，不接着执行动作；验失败不动。
    /// 未上锁或已揭示直接执行。复用换篇后旧回调作废，防串篇。
    func guardLockAccessThen(_ action: @escaping () -> Void) {
        guard let entry = currentEntry else { return }
        let binding = lockBlurView.bindingGeneration
        BearyDiaryLock.openAfterVerification(entry: entry, sourceView: lockBlurView) { [weak self] in
            guard let self, self.currentEntry?.id == entry.id,
                  self.currentEntry?.faceLockedAt == entry.faceLockedAt,
                  self.lockBlurView.bindingGeneration == binding else { return }
            action()
        }
    }

    /// 展示审计 G7-07：灯箱关场回当前图——按下标取缩略图在 window 下的矩形与焦点视图；
    /// 下标越界（格已复用）或被图片条横向滚出视口时返回 nil，走淡出兜底。
    func thumbOrigin(at index: Int) -> (frame: CGRect, element: UIView?)? {
        guard !isLockFoamActive else { return nil }
        // 九宫格档：原处在内联网格里（图片条已隐藏），走网格的同款回位。
        if !inlineGridView.isHidden {
            return inlineGridView.origin(at: index)
        }
        guard index >= 0, index < thumbImageViews.count else { return nil }
        let thumb = thumbImageViews[index]
        guard !thumb.isHidden else { return nil }
        let frame = thumb.convert(thumb.bounds, to: nil)
        let visible = thumbsScrollView.convert(thumbsScrollView.bounds, to: nil)
        guard frame.intersects(visible) else { return nil }
        return (frame: frame, element: thumb)
    }

    /// 图片条当前位置（轮播页码＋横列偏移）：进详情时传给详情定页／定偏移，
    /// 共享转场源／目标同图同位才飞得起来；九宫格无位置、非本篇回 nil。
    var hasRecoveredPhotoWaiting: Bool {
        guard let entry = currentEntry, !entry.isFaceLocked, !entry.isArchived,
              !isLockFoamActive, window != nil else { return false }
        if !inlineGridView.isHidden { return inlineGridView.hasRecoveredPhotoWaiting }
        guard !thumbsScrollView.isHidden else { return false }
        return thumbImageViews.contains { $0.bearyHasVerifiedLocalPhotoWaiting }
            || thumbLiveViews.contains { $0?.isWaitingForLocalPair == true }
    }

    /// Called only with the fresh ordinary local Entry from the existing
    /// sync-complete refresh. Never renew an authorization for a locked or
    /// archived diary, and never reconfigure/reload other rows.
    func retryRecoveredNormalPhotos(entry: Entry, accountId: Int, revision: Int) {
        guard let id = entry.id, currentEntry?.id == id, currentEntry?.updatedAt == entry.updatedAt,
              !entry.isFaceLocked, !entry.isArchived, !entry.isSample,
              currentEntry?.isFaceLocked == false, currentEntry?.isArchived == false,
              !isLockFoamActive, let window else { return }
        if !inlineGridView.isHidden {
            guard entry.isContentExposable, currentEntry?.isContentExposable == true,
                  BearyEntrySyncStore.archiveRevision(accountId: accountId) == revision,
                  let owner = footerRenderedOwner, owner.accountId == accountId,
                  owner == BearyBookmarkStore.currentOwner(),
                  let proof = BearyEntrySyncStore.RowSnapshot.capture(),
                  let ticket = BearyLocalClearDurableState.captureLocalMutation() else { return }
            let binding = lockBlurView.bindingGeneration
            let keys = Geometry(entry).imageKeys
            inlineGridView.retryRecoveredNormalPhotos(keys: keys, ownerIsCurrent: { [weak self] in
                guard let self, self.footerRenderedOwner == owner,
                      owner == BearyBookmarkStore.currentOwner(),
                      BearyEntrySync.shared.displayAccountId == accountId,
                      (SessionManager.shared.currentUser?.id ?? BearySampleDiaries.guestAccountId) == accountId,
                      self.lockBlurView.bindingGeneration == binding, !self.isLockFoamActive,
                      let current = self.currentEntry, current.id == id, current.updatedAt == entry.updatedAt,
                      current.isContentExposable, !current.isSample,
                      Geometry(current).imageKeys == keys,
                      BearyLocalClearDurableState.acceptsLocalMutation(ticket) else { return false }
                return true
            }, eligible: { [weak self] in
                guard let self, !self.inlineGridView.isHidden, self.window != nil else { return false }
                return proof.current() && BearyEntrySyncStore.archiveRevision(accountId: accountId) == revision
            })
            return
        }
        guard !thumbsScrollView.isHidden else { return }
        let hashes = Set(entry.images ?? [])
        for case let slot as BearyTimelineThumbImageView in thumbImageViews {
            guard let button = slot.retryButton as? BearyFeedRetryButton,
                  let url = button.retryURL,
                  let hash = BearyCloudKitSync.contentHashKey(forImageURL: url), hashes.contains(hash),
                  !slot.isHidden, slot.convert(slot.bounds, to: thumbsScrollView).intersects(thumbsScrollView.bounds),
                  slot.convert(slot.bounds, to: window).intersects(window.bounds) else { continue }
            let ownerIsCurrent = { [weak self, weak slot] () -> Bool in
                guard let self, let slot,
                      (SessionManager.shared.currentUser?.id ?? BearySampleDiaries.guestAccountId) == accountId,
                      let current = self.currentEntry, current.id == id, current.updatedAt == entry.updatedAt,
                      !current.isFaceLocked, !current.isArchived, !current.isSample,
                      current.images?.contains(hash) == true,
                      self.thumbImageViews.contains(where: { $0 === slot }) else { return false }
                return true
            }
            slot.bearyRetryRecoveredLocalPhoto(url: url, width: slot.bounds.width * UIScreen.main.scale,
                ownerIsCurrent: ownerIsCurrent) { [weak self, weak slot] in
                guard let self, let slot, let window = self.window, ownerIsCurrent(),
                      BearyEntrySyncStore.archiveRevision(accountId: accountId) == revision,
                      !self.thumbsScrollView.isHidden, !slot.isHidden,
                      slot.convert(slot.bounds, to: self.thumbsScrollView).intersects(self.thumbsScrollView.bounds),
                      slot.convert(slot.bounds, to: window).intersects(window.bounds) else { return false }
                return true
            }
        }
    }

    /// Retry only the existing visible, non-private, exact local still/MOV
    /// pair from the newly read owner/revision. A completed sync isn't proof
    /// of media bytes: the regular loader still verifies both hashes.
    func retryRecoveredNormalLivePhotos(entry: Entry, owner: BearyBookmarkProjection.Owner, revision: Int) {
        guard let id = entry.id, !entry.isFaceLocked, !entry.isArchived, !entry.isSample,
              footerRenderedOwner == owner, BearyBookmarkStore.currentOwner() == owner,
              BearyEntrySync.shared.displayAccountId == owner.accountId,
              BearyEntrySyncStore.archiveRevision(accountId: owner.accountId) == revision,
              let proof = BearyEntrySyncStore.RowSnapshot.capture(),
              let ticket = BearyLocalClearDurableState.captureLocalMutation(),
              !thumbsScrollView.isHidden, let window else { return }
        let keys = (entry.images ?? []).filter {
            $0.nonBlank != nil && !BearyGIF.isInlineImageKey($0, content: entry.content ?? "", title: entry.title ?? "")
        }
        for (index, overlay) in thumbLiveViews.enumerated() {
            guard let overlay, overlay.isWaitingForLocalPair,
                  keys.indices.contains(index), thumbImageViews.indices.contains(index),
                  let movie = entry.liveVideos?[keys[index]], !movie.isEmpty else { continue }
            let still = keys[index]
            let slot = thumbImageViews[index]
            guard !slot.isHidden,
                  slot.convert(slot.bounds, to: thumbsScrollView).intersects(thumbsScrollView.bounds),
                  slot.convert(slot.bounds, to: window).intersects(window.bounds) else { continue }
            let ownerIsCurrent = { [weak self, weak slot, weak overlay] () -> Bool in
                guard let self, let slot, let overlay,
                      self.footerRenderedOwner == owner, BearyBookmarkStore.currentOwner() == owner,
                      BearyEntrySync.shared.displayAccountId == owner.accountId,
                      let current = self.currentEntry, current.id == id, current.updatedAt == entry.updatedAt,
                      !current.isFaceLocked, !current.isArchived, !current.isSample,
                      current.liveVideos?[still] == movie, current.images?.contains(still) == true,
                      self.thumbImageViews.indices.contains(index), self.thumbImageViews[index] === slot,
                      self.thumbLiveViews.indices.contains(index), self.thumbLiveViews[index] === overlay,
                      let window = self.window, !self.thumbsScrollView.isHidden, !slot.isHidden,
                      slot.convert(slot.bounds, to: self.thumbsScrollView).intersects(self.thumbsScrollView.bounds),
                      slot.convert(slot.bounds, to: window).intersects(window.bounds),
                      BearyLocalClearDurableState.acceptsLocalMutation(ticket),
                      BearyEntrySyncStore.archiveRevision(accountId: owner.accountId) == revision
                else { return false }
                return proof.admitsCommentCallback { true }
            }
            overlay.retryRecoveredLocalPair(staticKey: still, liveKey: movie,
                                            localAdmission: {
                BearyLocalClearDurableState.acceptsLocalMutation(ticket) &&
                BearyEntrySyncStore.matchesCommentSource(entry, accountId: owner.accountId, source: proof)
            }, currentAdmission: {
                BearyLocalClearDurableState.acceptsLocalMutation(ticket) && proof.current()
            }, ownerIsCurrent: ownerIsCurrent)
        }
    }

    func imageStripPosition(entryId: String) -> (page: Int, offset: CGFloat)? {
        guard let entry = currentEntry, entry.id == entryId, inlineGridView.isHidden else { return nil }
        return (page: imageCarousel.isActive ? imageCarousel.currentPage : 0,
                offset: thumbsScrollView.contentOffset.x)
    }

    /// 详情图片位置同步回卡（详情滑到哪张、返回就落哪张，共享转场
    /// 返程源／目标同 key）；非本篇／九宫格不动，横列偏移钳到可滚范围。
    func syncImageStripPosition(entryId: String, page: Int, offset: CGFloat) {
        guard let entry = currentEntry, entry.id == entryId, inlineGridView.isHidden else { return }
        if imageCarousel.isActive {
            if imageCarousel.currentPage != page { imageCarousel.setPage(page) }
        } else if thumbsScrollView.bounds.width > 0, thumbsScrollView.contentSize.width > 0 {
            let maxOffset = max(0, thumbsScrollView.contentSize.width - thumbsScrollView.bounds.width)
            let target = max(0, min(maxOffset, offset))
            if abs(thumbsScrollView.contentOffset.x - target) > 0.5 {
                thumbsScrollView.setContentOffset(CGPoint(x: target, y: 0), animated: false)
            }
        }
    }

    /// 共享转场源元素（2026-12-13 Li 定全做）：卡片上有的元素逐个捕获
    /// （时间／天气／⋯／标题／正文／图片／引用／位置／标签／圆点），
    /// 未上锁、元素可见且与 window 相交才成立，逐元素降级、绝不飞错卡。
    /// 置顶行详情无对应物不捕获（随底页微暗）；锁图标上锁整卡不飞。
    func sharedElementSources(entryId: String) -> [BearySharedHeroSource] {
        guard let entry = currentEntry, entry.id == entryId, !entry.isFaceLocked,
              let window = contentView.window else { return [] }
        let binding = lockBlurView.bindingGeneration
        let revision = heroBinding
        // The optional paper geometry is never a new permission to read the row.
        // Require the same actual paper, binding, owner and clear epoch; do not
        // choose a neighbouring card after asynchronous routing. If this exact
        // paper is partially visible, use only its actual visible area.
        let owner = BearyBookmarkStore.currentOwner()
        let ticket = BearyLocalClearDurableState.captureLocalMutation()
        let origin: BearyPaperTransitionOrigin? = {
            guard let leaf = paperFace, let ticket, entry.canJoinPaperSelection,
                  !entry.isArchived, !entry.isFaceLocked, !isLockFoamActive,
                  !BearyBatchSelectController.isAnyActive else { return nil }
            let frame: () -> CGRect? = { [weak self, weak leaf, weak window] in
                guard let self, let leaf, let window,
                      leaf.window === window, self.paperFace === leaf,
                      self.heroBinding == revision, self.lockBlurView.bindingGeneration == binding,
                      !self.isLockFoamActive, !BearyBatchSelectController.isAnyActive,
                      !BearyAppLockManager.shared.isLocked,
                      BearyBookmarkStore.currentOwner() == owner,
                      BearyLocalClearDurableState.acceptsLocalMutation(ticket),
                      let current = self.currentEntry, current.canJoinPaperSelection,
                      !current.isArchived, !current.isFaceLocked,
                      current.id == entryId, current.updatedAt == entry.updatedAt else { return nil }
                let screen = window.convert(window.bounds.inset(by: window.safeAreaInsets), to: nil)
                var rect = leaf.convert(leaf.bounds, to: nil).intersection(screen)
                var ancestor: UIView? = leaf
                while let node = ancestor {
                    guard !node.isHidden, node.alpha > 0 else { return nil }
                    if node.clipsToBounds, node !== leaf {
                        rect = rect.intersection(node.convert(node.bounds, to: nil))
                    }
                    ancestor = node.superview
                }
                // A sliver off-screen is not a tappable paper. Never invent
                // geometry or snapshot beyond the real clipped source.
                guard !rect.isNull, rect.width >= 44, rect.height >= 44 else { return nil }
                return rect
            }
            guard let rect = frame() else { return nil }
            return BearyPaperTransitionOrigin(entryId: entryId, frameInWindow: rect, currentFrame: frame,
                                             matchesDetail: { value in
                value.id == entryId && value.updatedAt == entry.updatedAt &&
                    value.title == entry.title && value.content == entry.content && value.images == entry.images &&
                    value.isContentExposable && !value.isFaceLocked && !value.isArchived && value.placeholder != true
            })
        }()
        var sources: [BearySharedHeroSource] = []
        func add(key: String, view: UIView, makeFlyView: @escaping () -> UIView, image: UIImage? = nil) {
            guard view.window === window else { return }
            var ancestor: UIView? = view
            while let node = ancestor {
                guard !node.isHidden, node.alpha > 0 else { return }
                ancestor = node.superview
            }
            let frame = view.convert(view.bounds, to: nil)
            guard frame.width > 0, frame.height > 0, frame.intersects(window.bounds) else { return }
            sources.append(BearySharedHeroSource(
                key: key,
                entryId: entryId,
                frameInWindow: frame,
                hideViews: [BearyWeakViewBox(view) { [weak self] box in
                    guard let self, self.heroBinding == revision, let view = box.view else { return }
                    self.hiddenHeroViews[ObjectIdentifier(view)] = box
                }],
                makeFlyView: makeFlyView,
                isStillValid: { [weak self, weak view] in
                    guard let self, self.heroBinding == revision, self.lockBlurView.bindingGeneration == binding,
                          !self.isLockFoamActive, let current = self.currentEntry else { return false }
                    if key == "body" {
                        guard let view, view === self.visiblePaperBody else { return false }
                        if view is PaperStampBody {
                            guard let ticket, current.isContentExposable, !BearyAppLockManager.shared.isLocked,
                                  self.footerRenderedOwner == owner, BearyBookmarkStore.currentOwner() == owner,
                                  BearyLocalClearDurableState.acceptsLocalMutation(ticket) else { return false }
                        }
                    }
                    return current.id == entryId && !current.isFaceLocked
                },
                image: image, paperOrigin: origin
            ))
        }
        func addSnapshot(key: String, view: UIView) {
            let snapshot = bearySharedSnapshot(of: view)
            add(key: key, view: view, makeFlyView: { snapshot })
        }
        if sheet != nil {
            if let clock = sheetClock, !(clock.text ?? "").isEmpty {
                let copy = bearySharedLabelClone(of: clock)
                add(key: "time", view: clock, makeFlyView: { copy })
            }
            if let sky = sheetSky, let icon = sky.image {
                let copy = UIImageView(image: icon)
                copy.contentMode = sky.contentMode
                copy.tintColor = sky.tintColor
                add(key: "weather", view: sky, makeFlyView: { copy })
            }
        } else {
            if !(timeLabel.text ?? "").isEmpty {
                addSnapshot(key: "time", view: timeLabel)
            }
            if !metaWeatherStack.isHidden {
                addSnapshot(key: "weather", view: metaWeatherStack)
            }
        }
        addSnapshot(key: "more", view: moreButton)
        if !titleLabel.isHidden, titleLabel.attributedText != nil {
            let clone = bearySharedLabelClone(of: titleLabel)
            add(key: "title", view: titleLabel, makeFlyView: { clone })
        }
        let allowStampFlight = stampBody == nil || (entry.isContentExposable && footerRenderedOwner == owner &&
            !BearyAppLockManager.shared.isLocked && ticket.map { BearyLocalClearDurableState.acceptsLocalMutation($0) } == true)
        if allowStampFlight, contentLabel.attributedText != nil, !(entry.content ?? "").isEmpty {
            // Keep the original text-only flight. Geometry and hiding must
            // follow the visible body, never snapshot private sticker pixels.
            let clone = bearySharedLabelClone(of: contentLabel)
            add(key: "body", view: visiblePaperBody, makeFlyView: { clone })
        }
        // 图片逐张飞（横列／轮播档）。图条可见区外的图不飞。
        // 九宫格档不逐格飞（Li 2026-12-21）：整格组作元数据项
        // 淡出兜底，详情端同 key 淡入，不随页硬出现。
        if !inlineGridView.isHidden {
            addSnapshot(key: "grid", view: inlineGridView)
        }
        if inlineGridView.isHidden {
            let stripVisible = thumbsScrollView.convert(thumbsScrollView.bounds, to: nil)
            for (index, thumb) in thumbImageViews.enumerated() {
                guard let image = thumb.image else { continue }
                let frame = thumb.convert(thumb.bounds, to: nil)
                guard stripVisible.insetBy(dx: -0.5, dy: -0.5).contains(frame) else { continue }
                // 飞图样式跟源槽走（轮播／单图 fit＋暖底、横列 fill）：
                // 硬编码 fill 会让 fit 档起飞瞬间裁满、暖底消失，落地跳变。
                // 目标端另有目标飞层交叉淡化（见详情 sharedElementTargets）。
                let fly = UIImageView(image: image)
                fly.contentMode = thumb.contentMode
                fly.backgroundColor = thumb.backgroundColor
                fly.clipsToBounds = true
                fly.layer.cornerRadius = thumb.layer.cornerRadius
                fly.isUserInteractionEnabled = false
                add(key: "image-\(index)", view: thumb, makeFlyView: { fly }, image: image)
            }
            if !carouselDotsView.isHidden {
                addSnapshot(key: "dots", view: carouselDotsView)
            }
        }
        if !quoteCard.isHidden {
            addSnapshot(key: "quote", view: quoteCard)
        }
        if !timelineLocationStack.isHidden {
            addSnapshot(key: "location", view: timelineLocationLineRow)
        }
        if !timelineTagsScrollView.isHidden {
            addSnapshot(key: "tags", view: timelineTagsScrollView)
        }
        return sources
    }

    /// N7 主图条点按：下标取自 imageView.tag，keys 从 currentEntry 按
    /// configure 同一过滤口径（去空）重算；复用后手势随旧 imageView 一并移除，
    /// configure 重建时重新挂接，不留跨条目残留回调。
    /// 审计 P2-14：主图条重试（广场同款 bearyFeedPerformRetry）。
    @objc private func timelineThumbRetryTapped(_ sender: BearyFeedRetryButton) {
        guard !BearyBatchSelectController.isAnyActive else { return }
        bearyFeedPerformRetry(sender)
    }

    @objc private func keepCarouselPage(_ sender: UITapGestureRecognizer) {}

    @objc private func didTapThumb(_ sender: UITapGestureRecognizer) {
        guard let sourceView = sender.view as? UIImageView else { return }
        // 多选态点按只点选（多选控制器自己的点选手势处理），不进灯箱；
        // 实况长按抬手压制窗内不进灯箱。
        guard !BearyBatchSelectController.isAnyActive else { return }
        if sourceView.tag >= 0, sourceView.tag < thumbLiveViews.count,
           let until = thumbLiveViews[sourceView.tag]?.suppressTapUntil, until > Date() {
            return
        }
        openThumb(at: sourceView.tag, sourceView: sourceView)
    }

    /// 时间线实况长按：播实况（松手停、轻触感、Reduce Motion 不播，
    /// 见 BearyLiveLongPress）；多选态不播，上锁先验锁。
    @objc private func timelineLiveLongPressed(_ sender: UILongPressGestureRecognizer) {
        guard !BearyBatchSelectController.isAnyActive else { return }
        guard !isLockFoamActive else {
            if sender.state == .began { guardLockAccessThen {} }
            return
        }
        let index = sender.view?.tag ?? -1
        guard index >= 0, index < thumbLiveViews.count, let overlay = thumbLiveViews[index] else { return }
        BearyLiveLongPress.handleLongPress(sender, overlay: overlay)
    }

    /// 图片条打开灯箱（点按手势与读屏双击共用同一路）：下标取自
    /// imageView.tag，keys 从 currentEntry 按 configure 同一过滤口径
    /// （去空、去内联图）重算，复用后不残留跨条目回调。
    private func openThumb(at index: Int, sourceView: UIImageView) {
        guard let entry = currentEntry, !isLockFoamActive else { return }
        let keys = (entry.images ?? []).filter { $0.nonBlank != nil && BearyGIF.isInlineImageKey($0, content: entry.content ?? "", title: entry.title ?? "") == false }
        guard index >= 0 && index < keys.count else { return }
        // 日记上锁：图片条点按先验锁，泡沫消散后才开灯箱。
        guardLockAccessThen { [weak self] in
            guard let self, let current = self.currentEntry else { return }
            let latest = (current.images ?? []).filter {
                $0.nonBlank != nil && !BearyGIF.isInlineImageKey($0, content: current.content ?? "", title: current.title ?? "")
            }
            guard latest.indices.contains(index), latest[index] == keys[index] else { return }
            let origin = self.thumbOrigin(at: index)
            self.onTapImages?(latest, index, origin?.frame, (origin?.element as? UIImageView)?.image,
                              origin?.element?.layer.cornerRadius ?? sourceView.layer.cornerRadius)
        }
    }

    @objc private func moreTapped() {
        guard !BearyBatchSelectController.isAnyActive else { return }
        guard let entry = currentEntry else { return }
        onMoreEntry?(entry, moreButton)
    }

    /// ⋯ 钮扩区认领（2026-12-19 Li 报间歇点不到）：钮帧 28×28 挂在
    /// dateRow 行末，BearyHit44Button 的 point(inside:) 把判定扩到
    /// 44，但 dateRow 首行通常高 28、cardStack 右缘与钮右缘齐平——
    /// hitTest 逐层下钻时先在栈 bounds 处截断，上下/右各 8pt 扩区
    /// 根本到不了钮，实际热区只剩 28×28，手指稍偏就落空（时中时
    /// 不中）。cell 层先认领扩区（同标签 chip 容器 claimingButton
    /// 口径），视觉与布局不动；未 configure/未布局/隐藏时不认领，
    /// 防复用残留帧误吞卡片点按。
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if currentEntry != nil, dateRow.bounds.width > 0, !moreButton.isHidden, moreButton.alpha >= 0.01,
           moreButton.isUserInteractionEnabled, moreButton.bounds.width > 0,
           moreButton.superview != nil {
            let local = moreButton.convert(point, from: self)
            if moreButton.point(inside: local, with: event) {
                return moreButton
            }
        }
        return super.hitTest(point, with: event)
    }

    /// 可见性切换失败的拒绝动效：⋯ 钮摇头 + warning 震动（与卡片
    /// playDenyShake 同口径：减动效只跳视觉抖动，震动照常给；
    /// 原 globe 钮已摘除，摇头目标改为 ⋯ 菜单钮，调用点与音效/震动不变）。
    func playPublishDenyShake() {
        BearyIconMotion.playDenyShake(on: moreButton, key: "bearyDenyShake")
    }

    /// 引用卡渲染（判定顺序与旧内联块一致）：宿主上锁藏卡；被引篇上锁
    /// 占位；有引用体走共享判定表；只有 quoteId 时按 id 查本地回填
    /// （2026-12-21，纯本地后引用不存内容快照），查到落正常卡，
    /// 查不到／暗格上锁才落已删除占位，不再一律判已删除。
    private func renderTimelineQuote(entry: Entry, locked: Bool) {
        quoteCard.clear()
        quoteCard.isHidden = true
        resolvedQuote = nil
        if locked {
            return
        }
        if entry.quote?.gone == true {
            BearyQuoteExpandState.forget(key: BearyQuoteExpandState.key(hostId: entry.id, quoteId: entry.quote?.id ?? entry.quoteId))
            quoteCard.showGone(message: BearyRepeatedCopy.quotedEntryDeleted, iconName: "icon_quote", sourceDeleted: true)
            quoteCard.isHidden = false
            return
        }
        if let quoteId = entry.quote?.id ?? entry.quoteId {
            let localPrivacy = BearyQuoteLocalResolver.localPrivacy(quoteId: quoteId)
            if localPrivacy == .pending {
                quoteCard.showGone(message: NSLocalizedString("diary_card.quote_loading", comment: ""))
                quoteCard.isHidden = false
                let hostId = entry.id
                let renderIdentity = quoteCard.quoteRenderIdentity
                let binding = lockBlurView.bindingGeneration
                let bucket = BearyDiaryCardCell.currentQuoteBucket()
                let generation = BearyDiaryCardCell.quoteFetchGeneration
                BearyQuoteLocalResolver.resolvePrivacy(quoteId: quoteId) { [weak self] state in
                    guard let self, state != .pending, !self.isLockFoamActive,
                          self.quoteCard.quoteRenderIdentity == renderIdentity,
                          self.currentEntry?.id == hostId, self.lockBlurView.bindingGeneration == binding,
                          (self.currentEntry?.quote?.id ?? self.currentEntry?.quoteId) == quoteId,
                          generation == BearyDiaryCardCell.quoteFetchGeneration,
                          bucket == BearyDiaryCardCell.currentQuoteBucket(),
                          let current = self.currentEntry else { return }
                    if state == .retired {
                        self.resolvedQuote = nil
                        self.quoteCard.showGone(message: NSLocalizedString("common.operation_unavailable", comment: ""))
                        self.quoteCard.isHidden = false
                    } else {
                        self.renderTimelineQuote(entry: current, locked: false)
                    }
                    self.notifyQuoteExpanded(animated: false)
                }
                return
            }
            if localPrivacy == .locked || localPrivacy == .hidden {
                resolvedQuote = nil
                BearyQuoteExpandState.forget(key: BearyQuoteExpandState.key(hostId: entry.id, quoteId: quoteId))
                BearyDiaryCardCell.discardReadableQuoteCache(id: quoteId)
                quoteCard.showGone(message: NSLocalizedString(localPrivacy == .locked
                    ? "diary.locked.quote_placeholder" : "common.operation_unavailable", comment: ""),
                    iconName: "icon_lock", localLockTappable: localPrivacy == .locked && entry.quote?.gone != true)
                quoteCard.isHidden = false
                return
            }
        }
        if let quote = entry.quote
            ?? entry.quoteId.flatMap({ BearyQuoteLocalResolver.cachedEntry(for: $0) }).flatMap(Quote.init(localEntry:)) {
            resolvedQuote = quote
            renderTimelineQuoteCard(quote: quote, hostId: entry.id)
            return
        }
        guard let quoteId = entry.quoteId, !quoteId.isEmpty else { return }
        quoteCard.showGone(message: NSLocalizedString("diary_card.quote_loading", comment: ""))
        quoteCard.isHidden = false
        let hostId = entry.id
        let binding = lockBlurView.bindingGeneration
        let bucket = BearyDiaryCardCell.currentQuoteBucket()
        let generation = BearyDiaryCardCell.quoteFetchGeneration
        BearyQuoteLocalResolver.resolve(quoteId: quoteId) { [weak self] result in
            guard let self = self, !self.isLockFoamActive, self.currentEntry?.id == hostId,
                  self.lockBlurView.bindingGeneration == binding,
                  self.currentEntry?.quoteId == quoteId,
                  generation == BearyDiaryCardCell.quoteFetchGeneration,
                  bucket == BearyDiaryCardCell.currentQuoteBucket() else { return }
            if case .found(let local) = result, let filled = Quote(localEntry: local) {
                self.resolvedQuote = filled
                self.renderTimelineQuoteCard(quote: filled, hostId: hostId)
            } else if case .locked = result, self.currentEntry?.quote?.gone != true {
                self.resolvedQuote = nil
                BearyQuoteExpandState.forget(key: BearyQuoteExpandState.key(hostId: hostId, quoteId: quoteId))
                self.quoteCard.showGone(message: NSLocalizedString("diary.locked.quote_placeholder", comment: ""),
                                        iconName: "icon_lock", localLockTappable: true)
                self.quoteCard.isHidden = false
            } else {
                BearyQuoteExpandState.forget(key: BearyQuoteExpandState.key(hostId: hostId, quoteId: quoteId))
                let missing: Bool
                if case .missing = result { missing = true } else { missing = false }
                self.quoteCard.showGone(message: missing ? BearyRepeatedCopy.quotedEntryDeleted
                    : NSLocalizedString("common.operation_unavailable", comment: ""),
                    iconName: "icon_quote", sourceDeleted: missing)
                self.quoteCard.isHidden = false
            }
            self.notifyQuoteExpanded(animated: false)
        }
    }

    private func renderTimelineQuoteCard(quote: Quote, hostId: String?) {
        let expandKey = BearyQuoteExpandState.key(hostId: hostId, quoteId: quote.id)
        // 引用判定走 BearyQuoteGate 共享判定表（详情／卡片同一份顺序）。
        let quoteBody = (quote.content ?? "").trimmed
        switch BearyQuoteGate.quoteVisibility(quote: quote) {
        case .deleted:
            BearyQuoteExpandState.forget(key: expandKey)
            quoteCard.showGone(message: BearyRepeatedCopy.quotedEntryDeleted, iconName: "icon_quote", sourceDeleted: true)
            quoteCard.isHidden = false
        case .lockedPlaceholder(let locked):
            BearyQuoteExpandState.forget(key: expandKey)
            let placeholder = BearyQuoteGate.placeholderTextForQuote(publishedAt: quote.publishedAt, locked: locked, visibility: quote.visibility)
            quoteCard.showGone(message: placeholder.main, iconName: "icon_lock", detail: placeholder.detail)
            quoteCard.isHidden = false
        case .full:
            // 正常态：缩略图门控与旧自绘卡 F2 一致——仅当前有效公开引用或 viewer
            // 是被引作者时出图（allowThumbs），无图不占位；池化由公共卡内做。
            quoteCard.configure(
                authorName: quote.authorName ?? "",
                authorAvatar: quote.authorAvatar,
                content: quoteBody,
                images: quote.images ?? [],
                dims: quote.imgDims,
                createdAt: quote.createdAt,
                allowThumbs: quote.isEffectivelyPublic || BearyQuoteGate.sourceIsMine(quote: quote),
                authorHandle: quote.authorHandle,
                sourceTappable: true,
                quoteId: quote.id,
                hostId: hostId
            )
            quoteCard.isHidden = false
        }
    }

    @objc private func quoteTapped() {
        guard !BearyBatchSelectController.isAnyActive else { return }
        guard let entry = currentEntry,
              let quoteId = resolvedQuote?.id ?? entry.quote?.id ?? entry.quoteId, !quoteId.isEmpty else { return }
        if quoteCard.isLocalLockPlaceholder {
            guard let chrome = SceneDelegate.chrome else { return }
            let hostId = entry.id
            let binding = lockBlurView.bindingGeneration
            chrome.openVerifiedLockedQuote(id: quoteId) { [weak self] in
                guard let self else { return false }
                return self.window != nil && !BearyBatchSelectController.isAnyActive && !self.isLockFoamActive
                    && self.currentEntry?.id == hostId && self.lockBlurView.bindingGeneration == binding
                    && (self.currentEntry?.quote?.id ?? self.currentEntry?.quoteId) == quoteId
                    && self.quoteCard.isLocalLockPlaceholder
            }
            return
        }
        // iCity：gone/locked 卡不导航；其余一律转发 id，容器先 fetchEntry 校验再放行。
        if resolvedQuote?.gone == true || resolvedQuote?.locked == true { return }
        onQuoteEntry?(quoteId)
    }

    /// 引用卡高度变化后通知表格重算行高（审计第十轮第 4 项）：行高归
    /// 表格所有。用户点展开（animated）时 begin/end 与 layoutIfNeeded
    /// 收进同一次 motion.normal事务，卡高与正文逐行露出同拍；
    /// 展开钮显隐翻转传 false，只无动画落终高，滚动/复用不播。减动效
    /// 同样直达终态。找不到表（卡未挂表）时不做事。
    private func notifyQuoteExpanded(animated: Bool) {
        var tableView: UITableView?
        var view = superview
        while let current = view {
            if let table = current as? UITableView { tableView = table; break }
            view = current.superview
        }
        guard let tableView = tableView else { return }
        if !animated, currentEntry?.isFaceLocked == true {
            BearyLockRowUpdate.remeasure(tableView, cell: self)
            return
        }
        if animated, BearyMotion.animated(true) {
            UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState, .allowUserInteraction], animations: {
                tableView.beginUpdates()
                tableView.endUpdates()
                tableView.layoutIfNeeded()
            })
        } else {
            UIView.performWithoutAnimation {
                tableView.beginUpdates()
                tableView.endUpdates()
                tableView.layoutIfNeeded()
            }
        }
    }
}

// UITableViewCell 在新 SDK 下已自带 UIGestureRecognizerDelegate 遵循，
// 故此处不再重复声明协议、方法改 override；行为与卡片 #429 原意一致。
extension BearyTimelineCell {
    override func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        // 只放行本图片条捏合与条自身滚动平移的共存：捏合 began 即禁了条的
        // 滚动，故自家平移本就滑不动；外层列表的竖滑若也放行，两指捏合时
        // 手指稍带竖向漂移就会一边捏合一边滚页。先识别意图者胜。
        return otherGestureRecognizer is UIPanGestureRecognizer
            && otherGestureRecognizer.view === thumbsScrollView
    }

    /// 时间线多图卡片捏合优先于外层列表竖滑：落在图片条上的双指捏合，
    /// 要求外层滚动视图的平移等它先失败——捏合一旦成立，外层平移随之失败；
    /// 单指滑动时捏合无从成立，直接放行，不拖慢列表滚动。只认外层滚动视图
    /// 的平移（UITableView 的竖滑），条自身平移仍走上面的共存口径；详情页
    /// 不走这条，不动。两指同向平移（双指滚页）时捏合始终不成立，外层竖滑
    /// 须等手指抬起、捏合失败后才认，是本修法的已知取舍。
    override func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer.view === thumbsScrollView,
              otherGestureRecognizer is UIPanGestureRecognizer,
              let otherScrollView = otherGestureRecognizer.view as? UIScrollView,
              otherScrollView !== thumbsScrollView,
              gestureRecognizer.numberOfTouches >= 2,
              thumbImageViews.count >= 2 else { return false }
        return true
    }
}


extension BearyTimelineCell: BearyBatchShiftable {
    /// 多选右移落内层：内容列＋分割线同移（与旧整 cell 右移同视觉），
    /// 表格重写 cell.frame 不再抵消。
    var batchShiftViews: [UIView] { [cardView, dividerView] }
}

extension BearyTimelineCell: UIScrollViewDelegate {
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === thumbsScrollView else { return }
        imageCarousel.scrollViewDidScroll(scrollView)
    }
}

@MainActor private final class PaperFeedback: NSObject, UIGestureRecognizerDelegate {
    private weak var page: BearyDiaryLeaf?
    private weak var stack: UIView?
    private weak var strip: UIView?
    private var raised = false
    private var contactInWindow: CGPoint?
    private static let movementLimit: CGFloat = 7
    init(host: UIView, page: BearyDiaryLeaf, stack: UIView?, strip: UIView) {
        super.init()
        self.page = page
        self.stack = stack
        self.strip = strip
        let press = UILongPressGestureRecognizer(target: self, action: #selector(change(_:)))
        press.minimumPressDuration = 0.19
        press.allowableMovement = Self.movementLimit
        press.numberOfTouchesRequired = 1
        press.cancelsTouchesInView = false
        press.delegate = self
        host.addGestureRecognizer(press)
        for name in [UIApplication.willResignActiveNotification, UIAccessibility.reduceMotionStatusDidChangeNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(reset), name: name, object: nil)
        }
    }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard !raised, let page, let window = page.window,
              page.bounds.contains(touch.location(in: page)) else { return false }
        var node = touch.view
        while let view = node, view !== gestureRecognizer.view {
            if view is UIControl || view is UIScrollView { return false }
            node = view.superview
        }
        contactInWindow = touch.location(in: window)
        return true
    }

    private func staysOnPaper(_ press: UILongPressGestureRecognizer) -> Bool {
        guard let contactInWindow, let window = page?.window, press.numberOfTouches == 1 else { return false }
        let p = press.location(in: window)
        return hypot(p.x - contactInWindow.x, p.y - contactInWindow.y) <= Self.movementLimit
    }

    @objc private func change(_ press: UILongPressGestureRecognizer) {
        switch press.state {
        case .began:
            guard staysOnPaper(press) else { return }
            raised = true
            if UIAccessibility.isReduceMotionEnabled {
                page?.backgroundColor = BearyColors.surface1Warm
                return
            }
            animate(raised: true)
        case .changed:
            // allowableMovement applies only before recognition. Follow the
            // original window position, not a transformed or scrolling cell.
            guard raised, !staysOnPaper(press) else { return }
            reset()
        case .ended, .cancelled, .failed:
            contactInWindow = nil
            guard raised else { return }
            raised = false
            if UIAccessibility.isReduceMotionEnabled { reset() } else { animate(raised: false) }
        default: break
        }
    }

    private func animate(raised: Bool) {
        UIView.animate(withDuration: BearyMotion.fast, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut]) {
            self.position(raised: raised)
        }
    }

    private func position(raised: Bool) {
        let y: CGFloat = raised ? -3 : 0
        page?.transform.ty = y
        stack?.transform.ty = y
        strip?.transform.ty = y
        page?.setLifted(raised)
    }

    @objc func reset() {
        contactInWindow = nil
        raised = false
        for view in [page as UIView?, stack, strip] {
            view?.layer.removeAnimation(forKey: "transform")
        }
        for key in ["shadowOpacity", "shadowRadius", "shadowOffset"] {
            page?.layer.removeAnimation(forKey: key)
        }
        position(raised: false)
        page?.backgroundColor = BearyColors.diaryPaper
    }
}
