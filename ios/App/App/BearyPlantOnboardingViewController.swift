import UIKit
import PhotosUI
import UniformTypeIdentifiers

// ===== 植物生长首次引导（2026-12-22 Li 批准 v8 预览）=====
// 四页写完第一篇：今天先写一句 → 写完再补齐（日期/天气/地点/
// 照片/语音/标签，权限只在点对应行时申请）→ 先存在这台手机上
// （同步默认关、导入旧日记）→ 这篇已在时间线 + Plus 双钮。
// 转场：共享 gardenLayer 一根主藤绕边生长、分枝叶花围合遮屏、
// 中心开孔退开露下一页；页脚藤是唯一进度；顶栏只有返回/跳过；
// 减动效直达（交叉淡化，不建藤层动画）。
// 数据：第二页继续时真存第一篇到本地日记（-1 单桶、localOrigin，
// 与游客本地发布同口径）；跳过先存再走、不写不存空篇；草稿落
// UserDefaults，杀进程重进恢复。游客零外联：本页不发任何网络
// 请求，天气只手动选，地点/照片/语音/导入/Plus 都是点行才进
// 现有入口。首开触发与只一次判定在 BearyImportOnboarding。
// 部署目标 iOS 16.0、Swift 5.0——只用闭包回调，不用 async/await、
// 不用 if-let 简写。

/// 引导草稿（杀进程恢复用）：正文与补齐项的引用，照片只存内容
/// 哈希 key、语音只存 voiceId，字节都在各自的本地库里。
private struct BearyPlantOnboardingDraft: Codable {
    var entryId: String
    var text: String
    var dateMs: Int
    var weatherKey: String?
    var locationName: String?
    var locationDistrict: String?
    var locationCountry: String?
    var locationRegion: String?
    var locationCity: String?
    var locationStreet: String?
    var locationLatitude: Double?
    var locationLongitude: Double?
    var tags: [String]
    var photoKey: String?
    var photoDims: [Int]?
    var voiceId: String?
    var voiceDuration: Int?
    var savedEntryId: String?
}

final class BearyPlantOnboardingViewController: UIViewController,
    UITextViewDelegate, PHPickerViewControllerDelegate {

    private weak var host: UIViewController?

    // MARK: - 状态

    private var page = 0
    private var transitioning = false
    private var entryId = UUID().uuidString
    private var selectedDate = Date()
    private var weatherKey: String?
    private var location: DiaryLocation?
    private var tags: [String] = []
    private var photoKey: String?
    private var photoDims: [Int]?
    private var voiceId: String?
    private var voiceDuration: Int?
    /// 已真存进本地日记的篇 id（nil = 还没存/什么都没写）。
    private var savedEntryId: String?
    private var recorder: BearyVoiceRecorder?
    private var isRecording = false
    /// 录音中点了继续/跳过：先停录成稿，再执行待办动作，不丢录音。
    private var pendingAfterRecording: (() -> Void)?
    private var restoredTextStorage = ""

    private static let draftKey = "beary.plantOnboarding.draft"
    private static let pageCount = 4

    // MARK: - 视图

    private let backButton = BearyHit44Button(type: .custom)
    private let skipButton = BearyHit44Button(type: .custom)
    private let contentContainer = UIView()
    private var pageViews: [UIView] = []
    private var pageTitleLabels: [UILabel] = []
    private let progressView = BearyPlantVineProgressView()
    private let primaryButton = BearyButton(style: .heroInk)
    private let trialButton = BearyButton(style: .primaryPill(.orange), minimumHeight: 56)
    private let freeButton = BearyButton(style: .heroInk)
    private var footerBottomConstraint: NSLayoutConstraint?

    // 第一页
    private let dateLabel = UILabel()
    private let textView = UITextView()
    private let placeholderLabel = UILabel()

    // 第二页
    private let previewLabel = UILabel()
    private let dateChip = BearyHit44Button(type: .custom)
    private let weatherChip = BearyHit44Button(type: .custom)
    private let locationChip = BearyHit44Button(type: .custom)
    private let tagChip = BearyHit44Button(type: .custom)
    private let photoButton = BearyHit44Button(type: .custom)
    private let voiceButton = BearyHit44Button(type: .custom)

    // 第三页
    private let savedLabel = UILabel()
    private let iCloudSwitch = UISwitch()
    private let lanSwitch = UISwitch()

    // 第四页
    private let timelineTitleLabel = UILabel()
    private let timelineSubtitleLabel = UILabel()
    private let timelineMetaLabel = UILabel()
    private let timelineBodyLabel = UILabel()

    // 藤蔓转场层（共享一份，四页同一根藤）
    private let gardenLayer = CALayer()
    private let coverLayer = CAShapeLayer()
    private var stemLayer = CAShapeLayer()
    private var branchLayers: [CAShapeLayer] = []
    private var leafLayers: [CAShapeLayer] = []
    private var flowerLayers: [CAShapeLayer] = []
    private var gardenBounds: CGRect = .zero

    init(host: UIViewController) {
        self.host = host
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
        modalTransitionStyle = .crossDissolve
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - 生命周期

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyColors.bg
        restoreDraft()
        buildTopBar()
        buildPages()
        buildFooter()
        buildGarden()
        refreshAllContent()
        showPage(0, animated: false)
        NotificationCenter.default.addObserver(
            self, selector: #selector(keyboardWillChangeFrame(_:)),
            name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if !transitioning, gardenBounds != view.bounds {
            rebuildGardenPaths()
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            gardenBounds = .zero
            view.setNeedsLayout()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        // 转场中被收走（锁屏/程序 dismiss）：落稳当前页，不留半遮屏。
        if transitioning {
            gardenLayer.removeAllAnimations()
            coverLayer.removeAllAnimations()
            gardenLayer.opacity = 0
            coverLayer.opacity = 0
            transitioning = false
        }
        if isRecording {
            // 停录成稿不取消：onFinish 落 voiceId、存草稿并执行
            // pendingAfterRecording（继续/跳过待办），不丢已录的。
            recorder?.stop()
        }
    }

    // MARK: - 顶栏与页脚

    private func buildTopBar() {
        backButton.translatesAutoresizingMaskIntoConstraints = false
        backButton.setTitle(NSLocalizedString("topbar.back", comment: ""), for: .normal)
        backButton.setTitleColor(BearyColors.ink, for: .normal)
        backButton.titleLabel?.font = BearyDynamicType.secondaryFont()
        backButton.titleLabel?.adjustsFontForContentSizeCategory = true
        backButton.contentHorizontalAlignment = .left
        backButton.addTarget(self, action: #selector(backTapped), for: .touchUpInside)
        backButton.bearyAddPressFeedback()

        skipButton.translatesAutoresizingMaskIntoConstraints = false
        skipButton.setTitle(NSLocalizedString("onboarding.plant.skip", comment: ""), for: .normal)
        skipButton.setTitleColor(BearyColors.gray, for: .normal)
        skipButton.titleLabel?.font = BearyDynamicType.secondaryFont()
        skipButton.titleLabel?.adjustsFontForContentSizeCategory = true
        skipButton.contentHorizontalAlignment = .right
        skipButton.addTarget(self, action: #selector(skipTapped), for: .touchUpInside)
        skipButton.bearyAddPressFeedback()

        view.addSubview(backButton)
        view.addSubview(skipButton)
        NSLayoutConstraint.activate([
            backButton.topAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.topAnchor, constant: BearySpace.sm),
            backButton.leadingAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: BearySpace.xxl),
            backButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            skipButton.topAnchor.constraint(equalTo: backButton.topAnchor),
            skipButton.trailingAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -BearySpace.xxl),
            skipButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
    }

    private func buildFooter() {
        progressView.translatesAutoresizingMaskIntoConstraints = false
        progressView.isAccessibilityElement = true
        progressView.accessibilityTraits = .staticText

        primaryButton.translatesAutoresizingMaskIntoConstraints = false
        primaryButton.setTitle(NSLocalizedString("onboarding.plant.continue", comment: ""), for: .normal)
        primaryButton.addTarget(self, action: #selector(primaryTapped), for: .touchUpInside)

        trialButton.translatesAutoresizingMaskIntoConstraints = false
        trialButton.setTitle(NSLocalizedString("onboarding.plant.trial_button", comment: ""), for: .normal)
        trialButton.addTarget(self, action: #selector(trialTapped), for: .touchUpInside)
        trialButton.isHidden = true

        freeButton.translatesAutoresizingMaskIntoConstraints = false
        freeButton.setTitle(NSLocalizedString("onboarding.plant.free_button", comment: ""), for: .normal)
        freeButton.addTarget(self, action: #selector(freeTapped), for: .touchUpInside)
        freeButton.isHidden = true

        let footer = UIStackView(arrangedSubviews: [
            progressView, primaryButton, trialButton, freeButton,
        ])
        footer.translatesAutoresizingMaskIntoConstraints = false
        footer.axis = .vertical
        footer.alignment = .fill
        footer.spacing = BearySpace.md
        footer.setCustomSpacing(BearySpace.lg, after: progressView)
        view.addSubview(footer)

        progressView.heightAnchor.constraint(equalToConstant: 24).isActive = true
        // 锚安全区底：viewDidLoad 时 safeAreaInsets 还是 0，读它算常数
        // 会让页脚落进安全区（压小横条）；键盘避让在下面按相对安全区算。
        let bottom = footer.bottomAnchor.constraint(
            equalTo: view.safeAreaLayoutGuide.bottomAnchor,
            constant: -BearySpace.lg)
        footerBottomConstraint = bottom
        NSLayoutConstraint.activate([
            footer.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            footer.leadingAnchor.constraint(
                greaterThanOrEqualTo: view.safeAreaLayoutGuide.leadingAnchor,
                constant: BearySpace.xxl),
            footer.trailingAnchor.constraint(
                lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor,
                constant: -BearySpace.xxl),
            footer.widthAnchor.constraint(lessThanOrEqualToConstant: 480),
            footer.widthAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.widthAnchor,
                constant: -BearySpace.xxl * 2).withPriority(.defaultHigh),
            bottom,
        ])

        contentContainer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(contentContainer)
        NSLayoutConstraint.activate([
            contentContainer.topAnchor.constraint(
                equalTo: backButton.bottomAnchor, constant: BearySpace.sm),
            contentContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            contentContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            contentContainer.bottomAnchor.constraint(
                equalTo: footer.topAnchor, constant: -BearySpace.md),
        ])
        // 页脚与内容都在藤层之下：藤层最后加，盖住全屏做转场。
        view.bringSubviewToFront(footer)
    }

    @objc private func keyboardWillChangeFrame(_ notification: Notification) {
        guard let footerBottomConstraint = footerBottomConstraint,
              let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
        else { return }
        let overlap = max(0, view.bounds.height - frame.minY)
        // 页脚锚在安全区底，键盘只需补超出安全区的那截；键盘收起 overlap=0，
        // 回到安全区上方 BearySpace.lg。
        let inset = max(0, overlap - view.safeAreaInsets.bottom) + BearySpace.lg
        let duration = notification.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey]
            as? TimeInterval ?? BearyMotion.normal
        footerBottomConstraint.constant = -inset
        UIView.animate(withDuration: duration) {
            self.view.layoutIfNeeded()
        }
    }
}

// MARK: - 四页内容

extension BearyPlantOnboardingViewController {

    private func makeTitle(_ key: String) -> UILabel {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.text = NSLocalizedString(key, comment: "")
        label.font = BearyDynamicType.largeTitleFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.ink
        label.numberOfLines = 0
        label.accessibilityTraits.insert(.header)
        pageTitleLabels.append(label)
        return label
    }

    private func makeSubtitle(_ key: String) -> UILabel {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.text = NSLocalizedString(key, comment: "")
        label.font = BearyDynamicType.secondaryFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.gray
        label.numberOfLines = 0
        return label
    }

    private func makeCard() -> UIView {
        let card = UIView()
        card.translatesAutoresizingMaskIntoConstraints = false
        card.backgroundColor = BearyColors.surface1
        card.layer.cornerRadius = BearyCorners.single
        card.layer.cornerCurve = .continuous
        return card
    }

    /// 每页一个滚动容器：大字号下内容可滚，页脚按钮吸底不动。
    private func makePage(stack: UIStackView) -> UIView {
        let scrollView = UIScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.alwaysBounceVertical = false
        scrollView.showsVerticalScrollIndicator = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.alignment = .fill
        stack.spacing = BearySpace.sm
        scrollView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(
                equalTo: scrollView.contentLayoutGuide.topAnchor, constant: BearySpace.md),
            stack.bottomAnchor.constraint(
                equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -BearySpace.md),
            stack.centerXAnchor.constraint(equalTo: scrollView.frameLayoutGuide.centerXAnchor),
            stack.leadingAnchor.constraint(
                greaterThanOrEqualTo: scrollView.frameLayoutGuide.leadingAnchor,
                constant: BearySpace.xxl),
            stack.trailingAnchor.constraint(
                lessThanOrEqualTo: scrollView.frameLayoutGuide.trailingAnchor,
                constant: -BearySpace.xxl),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 480),
            stack.widthAnchor.constraint(
                equalTo: scrollView.frameLayoutGuide.widthAnchor,
                constant: -BearySpace.xxl * 2).withPriority(.defaultHigh),
        ])
        contentContainer.addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: contentContainer.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),
        ])
        pageViews.append(scrollView)
        return scrollView
    }

    private func buildPages() {
        _ = makePage(stack: buildWritePage())
        _ = makePage(stack: buildFillPage())
        _ = makePage(stack: buildStorePage())
        _ = makePage(stack: buildTimelinePage())
    }

    // 第一页：今天，先写一句。输入卡 + 开头 chips，点卡才起键盘。
    private func buildWritePage() -> UIStackView {
        let title = makeTitle("onboarding.plant.title_write")
        let subtitle = makeSubtitle("onboarding.plant.subtitle_write")
        let card = makeCard()

        dateLabel.translatesAutoresizingMaskIntoConstraints = false
        dateLabel.font = BearyDynamicType.captionFont()
        dateLabel.adjustsFontForContentSizeCategory = true
        dateLabel.textColor = BearyColors.gray

        textView.translatesAutoresizingMaskIntoConstraints = false
        textView.backgroundColor = .clear
        textView.font = BearyDynamicType.diaryBodyFont()
        textView.adjustsFontForContentSizeCategory = true
        textView.textColor = BearyColors.ink
        textView.tintColor = BearyColors.orange
        textView.delegate = self
        textView.textContainerInset = UIEdgeInsets(
            top: 0, left: 0, bottom: 0, right: 0)
        textView.textContainer.lineFragmentPadding = 0
        textView.isScrollEnabled = false
        // 独立标签：别拿页标题当输入框名，VoiceOver 会连读两遍标题。
        textView.accessibilityLabel = NSLocalizedString(
            "onboarding.plant.write_label", comment: "")
        let toolbar = UIToolbar()
        toolbar.sizeToFit()
        toolbar.items = [
            UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil),
            UIBarButtonItem(
                title: NSLocalizedString("common.done", comment: ""), style: .done,
                target: self, action: #selector(dismissKeyboard)),
        ]
        textView.inputAccessoryView = toolbar

        placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
        placeholderLabel.text = NSLocalizedString("onboarding.plant.placeholder", comment: "")
        placeholderLabel.font = BearyDynamicType.diaryBodyFont()
        placeholderLabel.adjustsFontForContentSizeCategory = true
        placeholderLabel.textColor = BearyColors.gray
        placeholderLabel.numberOfLines = 0
        placeholderLabel.isUserInteractionEnabled = false

        let chipRow = UIStackView(arrangedSubviews: [
            makeStarterChip("onboarding.plant.chip_today"),
            makeStarterChip("onboarding.plant.chip_ate"),
            makeStarterChip("onboarding.plant.chip_tired"),
            BearySettingsUI.makeRowSpacer(),
        ])
        chipRow.translatesAutoresizingMaskIntoConstraints = false
        chipRow.axis = .horizontal
        chipRow.alignment = .center
        chipRow.spacing = BearySpace.sm

        let cardStack = UIStackView(arrangedSubviews: [dateLabel, textView, chipRow])
        cardStack.translatesAutoresizingMaskIntoConstraints = false
        cardStack.axis = .vertical
        cardStack.alignment = .fill
        cardStack.spacing = BearySpace.md
        card.addSubview(cardStack)
        card.addSubview(placeholderLabel)
        NSLayoutConstraint.activate([
            cardStack.topAnchor.constraint(equalTo: card.topAnchor, constant: BearySpace.lg),
            cardStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: BearySpace.lg),
            cardStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -BearySpace.lg),
            cardStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -BearySpace.lg),
            textView.heightAnchor.constraint(greaterThanOrEqualToConstant: 96),
            placeholderLabel.topAnchor.constraint(equalTo: textView.topAnchor),
            placeholderLabel.leadingAnchor.constraint(equalTo: textView.leadingAnchor),
            placeholderLabel.trailingAnchor.constraint(equalTo: textView.trailingAnchor),
        ])

        let stack = UIStackView(arrangedSubviews: [title, subtitle, card])
        stack.setCustomSpacing(BearySpace.xxl, after: subtitle)
        return stack
    }

    private func makeStarterChip(_ key: String) -> UIButton {
        let chip = BearyHit44Button(type: .custom)
        chip.translatesAutoresizingMaskIntoConstraints = false
        chip.setTitle(NSLocalizedString(key, comment: ""), for: .normal)
        styleChip(chip)
        chip.addTarget(self, action: #selector(starterChipTapped(_:)), for: .touchUpInside)
        chip.bearyAddPressFeedback()
        return chip
    }

    private func styleChip(_ chip: UIButton) {
        chip.backgroundColor = BearyColors.surface2
        chip.layer.cornerRadius = 999
        chip.setTitleColor(BearyColors.ink, for: .normal)
        chip.titleLabel?.font = BearyDynamicType.captionSemiboldFont()
        chip.titleLabel?.adjustsFontForContentSizeCategory = true
        chip.titleLabel?.lineBreakMode = .byTruncatingTail
        chip.contentEdgeInsets = UIEdgeInsets(
            top: BearySpace.sm, left: BearySpace.md,
            bottom: BearySpace.sm, right: BearySpace.md)
    }

    @objc private func starterChipTapped(_ sender: UIButton) {
        guard let title = sender.title(for: .normal) else { return }
        // chip 文案带省略号，插入的是去掉省略号的开头，可继续改。
        let starter = title.replacingOccurrences(of: "…", with: "")
        if textView.text.trimmed.isEmpty {
            textView.text = starter
        } else {
            textView.text = textView.text + starter
        }
        textView.becomeFirstResponder()
        textView.selectedRange = NSRange(location: (textView.text as NSString).length, length: 0)
        textDidChange()
    }

    @objc private func dismissKeyboard() {
        textView.resignFirstResponder()
    }

    func textViewDidChange(_ textView: UITextView) {
        textDidChange()
    }

    private func textDidChange() {
        placeholderLabel.isHidden = !textView.text.isEmpty
        previewLabel.text = previewText()
        persistDraft()
    }

    private func previewText() -> String {
        let text = textView.text.trimmed
        if !text.isEmpty { return text }
        return NSLocalizedString("onboarding.plant.empty_preview", comment: "")
    }

    // 第二页：写完，再补齐。chips 与照片/语音都点行才动权限。
    private func buildFillPage() -> UIStackView {
        let title = makeTitle("onboarding.plant.title_fill")
        let subtitle = makeSubtitle("onboarding.plant.subtitle_fill")
        let card = makeCard()

        previewLabel.translatesAutoresizingMaskIntoConstraints = false
        previewLabel.font = BearyDynamicType.draftRowTitleFont()
        previewLabel.adjustsFontForContentSizeCategory = true
        previewLabel.textColor = BearyColors.ink
        previewLabel.numberOfLines = 3

        for chip in [dateChip, weatherChip, locationChip, tagChip] {
            chip.translatesAutoresizingMaskIntoConstraints = false
            styleChip(chip)
            chip.bearyAddPressFeedback()
        }
        dateChip.addTarget(self, action: #selector(dateChipTapped), for: .touchUpInside)
        locationChip.addTarget(self, action: #selector(locationChipTapped), for: .touchUpInside)
        tagChip.addTarget(self, action: #selector(tagChipTapped), for: .touchUpInside)
        weatherChip.showsMenuAsPrimaryAction = true
        weatherChip.menu = makeWeatherMenu()

        let chipScroll = UIScrollView()
        chipScroll.translatesAutoresizingMaskIntoConstraints = false
        chipScroll.showsHorizontalScrollIndicator = false
        let chipRow = UIStackView(arrangedSubviews: [
            dateChip, weatherChip, locationChip, tagChip,
        ])
        chipRow.translatesAutoresizingMaskIntoConstraints = false
        chipRow.axis = .horizontal
        chipRow.alignment = .center
        chipRow.spacing = BearySpace.sm
        chipScroll.addSubview(chipRow)
        NSLayoutConstraint.activate([
            chipRow.topAnchor.constraint(equalTo: chipScroll.contentLayoutGuide.topAnchor),
            chipRow.bottomAnchor.constraint(equalTo: chipScroll.contentLayoutGuide.bottomAnchor),
            chipRow.leadingAnchor.constraint(equalTo: chipScroll.contentLayoutGuide.leadingAnchor),
            chipRow.trailingAnchor.constraint(equalTo: chipScroll.contentLayoutGuide.trailingAnchor),
            chipRow.heightAnchor.constraint(equalTo: chipScroll.frameLayoutGuide.heightAnchor),
        ])

        photoButton.translatesAutoresizingMaskIntoConstraints = false
        photoButton.backgroundColor = BearyColors.surface2
        photoButton.layer.cornerRadius = BearyCorners.single
        photoButton.layer.cornerCurve = .continuous
        photoButton.clipsToBounds = true
        photoButton.imageView?.contentMode = .scaleAspectFill
        photoButton.accessibilityLabel = NSLocalizedString(
            "onboarding.plant.add_photo", comment: "")
        photoButton.addTarget(self, action: #selector(photoTapped), for: .touchUpInside)
        photoButton.bearyAddPressFeedback()
        NSLayoutConstraint.activate([
            photoButton.widthAnchor.constraint(equalToConstant: 72),
            photoButton.heightAnchor.constraint(equalToConstant: 72),
        ])

        voiceButton.translatesAutoresizingMaskIntoConstraints = false
        styleChip(voiceButton)
        voiceButton.addTarget(self, action: #selector(voiceTapped), for: .touchUpInside)
        voiceButton.bearyAddPressFeedback()

        let mediaRow = UIStackView(arrangedSubviews: [
            photoButton, voiceButton, BearySettingsUI.makeRowSpacer(),
        ])
        mediaRow.translatesAutoresizingMaskIntoConstraints = false
        mediaRow.axis = .horizontal
        mediaRow.alignment = .center
        mediaRow.spacing = BearySpace.md

        let footnote = makeSubtitle("onboarding.plant.meta_footnote")
        footnote.font = BearyDynamicType.captionFont()

        let cardStack = UIStackView(arrangedSubviews: [
            previewLabel, chipScroll, mediaRow, footnote,
        ])
        cardStack.translatesAutoresizingMaskIntoConstraints = false
        cardStack.axis = .vertical
        cardStack.alignment = .fill
        cardStack.spacing = BearySpace.md
        card.addSubview(cardStack)
        NSLayoutConstraint.activate([
            cardStack.topAnchor.constraint(equalTo: card.topAnchor, constant: BearySpace.lg),
            cardStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: BearySpace.lg),
            cardStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -BearySpace.lg),
            cardStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -BearySpace.lg),
        ])

        let stack = UIStackView(arrangedSubviews: [title, subtitle, card])
        stack.setCustomSpacing(BearySpace.xxl, after: subtitle)
        return stack
    }

    // 第三页：先存在这台手机上。同步开关是真开关，状态读现有口径。
    private func buildStorePage() -> UIStackView {
        let title = makeTitle("onboarding.plant.title_store")
        let subtitle = makeSubtitle("onboarding.plant.subtitle_store")
        let card = makeCard()

        let deviceTitle = makeRowTitle(String(
            format: NSLocalizedString("onboarding.plant.this_device_format", comment: ""),
            UIDevice.current.model))
        savedLabel.translatesAutoresizingMaskIntoConstraints = false
        savedLabel.font = BearyDynamicType.secondarySemiboldFont()
        savedLabel.adjustsFontForContentSizeCategory = true
        savedLabel.textColor = BearyColors.deepGreenText
        let deviceRow = makeRow([deviceTitle, BearySettingsUI.makeRowSpacer(), savedLabel])

        let iCloudTitle = makeRowTitle(
            NSLocalizedString("settings.icloud_sync.title", comment: ""))
        iCloudSwitch.translatesAutoresizingMaskIntoConstraints = false
        iCloudSwitch.addTarget(self, action: #selector(iCloudSwitchChanged(_:)), for: .valueChanged)
        iCloudTitle.accessibilityLabel = iCloudTitle.text
        let iCloudRow = makeRow([iCloudTitle, BearySettingsUI.makeRowSpacer(), iCloudSwitch])

        let lanTitle = makeRowTitle(
            NSLocalizedString("settings.lan_sync.title", comment: ""))
        lanSwitch.translatesAutoresizingMaskIntoConstraints = false
        lanSwitch.addTarget(self, action: #selector(lanSwitchChanged(_:)), for: .valueChanged)
        let lanRow = makeRow([lanTitle, BearySettingsUI.makeRowSpacer(), lanSwitch])

        let importTitle = makeRowTitle(
            NSLocalizedString("onboarding.plant.import_row", comment: ""))
        let chevron = UIImageView(image: UIImage(systemName: "chevron.right"))
        chevron.translatesAutoresizingMaskIntoConstraints = false
        chevron.tintColor = BearyColors.gray
        chevron.contentMode = .scaleAspectFit
        let importRow = BearyHit44Button(type: .custom)
        importRow.translatesAutoresizingMaskIntoConstraints = false
        importRow.accessibilityLabel = importTitle.text
        importRow.addTarget(self, action: #selector(importTapped), for: .touchUpInside)
        importRow.bearyAddPressFeedback()
        let importContent = makeRow([importTitle, BearySettingsUI.makeRowSpacer(), chevron])
        importRow.addSubview(importContent)
        NSLayoutConstraint.activate([
            importContent.topAnchor.constraint(equalTo: importRow.topAnchor),
            importContent.leadingAnchor.constraint(equalTo: importRow.leadingAnchor),
            importContent.trailingAnchor.constraint(equalTo: importRow.trailingAnchor),
            importContent.bottomAnchor.constraint(equalTo: importRow.bottomAnchor),
            chevron.widthAnchor.constraint(equalToConstant: 14),
            chevron.heightAnchor.constraint(equalToConstant: 14),
        ])

        let cardStack = UIStackView(arrangedSubviews: [
            deviceRow, BearyDividerView.make(), iCloudRow,
            BearyDividerView.make(), lanRow,
            BearyDividerView.make(), importRow,
        ])
        cardStack.translatesAutoresizingMaskIntoConstraints = false
        cardStack.axis = .vertical
        cardStack.alignment = .fill
        cardStack.spacing = 0
        card.addSubview(cardStack)
        NSLayoutConstraint.activate([
            cardStack.topAnchor.constraint(equalTo: card.topAnchor, constant: BearySpace.sm),
            cardStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: BearySpace.lg),
            cardStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -BearySpace.lg),
            cardStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -BearySpace.sm),
        ])

        let stack = UIStackView(arrangedSubviews: [title, subtitle, card])
        stack.setCustomSpacing(BearySpace.xxl, after: subtitle)
        return stack
    }

    private func makeRowTitle(_ text: String) -> UILabel {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.text = text
        label.font = BearyDynamicType.secondaryFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.ink
        label.numberOfLines = 0
        return label
    }

    private func makeRow(_ views: [UIView]) -> UIStackView {
        let row = UIStackView(arrangedSubviews: views)
        row.translatesAutoresizingMaskIntoConstraints = false
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = BearySpace.md
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: 56).isActive = true
        return row
    }

    // 第四页：这篇已在时间线 + Plus 卡（双钮在页脚）。
    private func buildTimelinePage() -> UIStackView {
        timelineTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        timelineTitleLabel.font = BearyDynamicType.largeTitleFont()
        timelineTitleLabel.adjustsFontForContentSizeCategory = true
        timelineTitleLabel.textColor = BearyColors.ink
        timelineTitleLabel.numberOfLines = 0
        timelineTitleLabel.accessibilityTraits.insert(.header)
        pageTitleLabels.append(timelineTitleLabel)

        timelineSubtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        timelineSubtitleLabel.font = BearyDynamicType.secondaryFont()
        timelineSubtitleLabel.adjustsFontForContentSizeCategory = true
        timelineSubtitleLabel.textColor = BearyColors.gray
        timelineSubtitleLabel.numberOfLines = 0

        let card = makeCard()
        timelineMetaLabel.translatesAutoresizingMaskIntoConstraints = false
        timelineMetaLabel.font = BearyDynamicType.captionFont()
        timelineMetaLabel.adjustsFontForContentSizeCategory = true
        timelineMetaLabel.textColor = BearyColors.gray
        timelineMetaLabel.numberOfLines = 0

        timelineBodyLabel.translatesAutoresizingMaskIntoConstraints = false
        timelineBodyLabel.font = BearyDynamicType.draftRowTitleFont()
        timelineBodyLabel.adjustsFontForContentSizeCategory = true
        timelineBodyLabel.textColor = BearyColors.ink
        timelineBodyLabel.numberOfLines = 3

        let plusCard = UIView()
        plusCard.translatesAutoresizingMaskIntoConstraints = false
        plusCard.backgroundColor = BearyColors.orange.withAlphaComponent(0.12)
        plusCard.layer.cornerRadius = BearyCorners.single
        plusCard.layer.cornerCurve = .continuous
        let plusTitle = makeRowTitle(
            NSLocalizedString("onboarding.plant.plus_card_title", comment: ""))
        plusTitle.font = BearyDynamicType.secondarySemiboldFont()
        let plusDetail = makeSubtitle("onboarding.plant.plus_card_detail")
        plusDetail.font = BearyDynamicType.captionFont()
        let plusStack = UIStackView(arrangedSubviews: [plusTitle, plusDetail])
        plusStack.translatesAutoresizingMaskIntoConstraints = false
        plusStack.axis = .vertical
        plusStack.alignment = .fill
        plusStack.spacing = BearySpace.xs
        plusCard.addSubview(plusStack)
        NSLayoutConstraint.activate([
            plusStack.topAnchor.constraint(equalTo: plusCard.topAnchor, constant: BearySpace.md),
            plusStack.leadingAnchor.constraint(equalTo: plusCard.leadingAnchor, constant: BearySpace.md),
            plusStack.trailingAnchor.constraint(equalTo: plusCard.trailingAnchor, constant: -BearySpace.md),
            plusStack.bottomAnchor.constraint(equalTo: plusCard.bottomAnchor, constant: -BearySpace.md),
        ])

        let freeLine = makeRowTitle(
            NSLocalizedString("onboarding.plant.free_line", comment: ""))
        freeLine.font = BearyDynamicType.secondarySemiboldFont()
        let plusLine = makeSubtitle("onboarding.plant.plus_line")
        plusLine.font = BearyDynamicType.captionFont()

        let cardStack = UIStackView(arrangedSubviews: [
            timelineMetaLabel, timelineBodyLabel, plusCard, freeLine, plusLine,
        ])
        cardStack.translatesAutoresizingMaskIntoConstraints = false
        cardStack.axis = .vertical
        cardStack.alignment = .fill
        cardStack.spacing = BearySpace.md
        card.addSubview(cardStack)
        NSLayoutConstraint.activate([
            cardStack.topAnchor.constraint(equalTo: card.topAnchor, constant: BearySpace.lg),
            cardStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: BearySpace.lg),
            cardStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -BearySpace.lg),
            cardStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -BearySpace.lg),
        ])

        let stack = UIStackView(arrangedSubviews: [
            timelineTitleLabel, timelineSubtitleLabel, card,
        ])
        stack.setCustomSpacing(BearySpace.xxl, after: timelineSubtitleLabel)
        return stack
    }
}

// MARK: - 刷新与动作

extension BearyPlantOnboardingViewController {

    private func refreshAllContent() {
        dateLabel.text = BearyLocalizedDate.slashDateWeekdayString(from: selectedDate)
        textView.text = restoredText
        placeholderLabel.isHidden = !textView.text.isEmpty
        previewLabel.text = previewText()
        refreshChips()
        refreshPhotoButton()
        refreshVoiceButton()
        iCloudSwitch.isOn = BearyCloudKitSync.isEnabled
        lanSwitch.isOn = BearyLANSyncEnabled.isEnabled
        refreshStorePage()
        refreshTimelinePage()
    }

    /// 草稿恢复的正文（restoreDraft 先填，buildPages 后回填输入框）。
    private var restoredText: String {
        get { restoredTextStorage }
        set { restoredTextStorage = newValue }
    }

    private func refreshChips() {
        dateChip.setTitle(BearyLocalizedDate.slashDateString(from: selectedDate), for: .normal)
        if let weatherKey = weatherKey, let name = BearyText.weatherNames[weatherKey] {
            weatherChip.setTitle(name, for: .normal)
        } else {
            weatherChip.setTitle(
                NSLocalizedString("timeline.composer.add_weather", comment: ""), for: .normal)
        }
        let place = location?.name ?? location?.city ?? location?.district
        if let place = place, !place.trimmed.isEmpty {
            locationChip.setTitle(place, for: .normal)
        } else {
            locationChip.setTitle(
                NSLocalizedString("onboarding.plant.add_location", comment: ""), for: .normal)
        }
        if tags.isEmpty {
            tagChip.setTitle(
                NSLocalizedString("timeline.composer.add_tag", comment: ""), for: .normal)
        } else {
            tagChip.setTitle(tags.joined(separator: " "), for: .normal)
        }
    }

    private func refreshPhotoButton() {
        if let photoKey = photoKey,
           let url = BearyCloudKitSync.localMediaFileURL(forKey: photoKey),
           let image = UIImage(contentsOfFile: url.path) {
            photoButton.setImage(image, for: .normal)
            photoButton.accessibilityLabel = NSLocalizedString(
                "onboarding.plant.remove_photo", comment: "")
        } else {
            photoButton.setImage(UIImage(systemName: "photo"), for: .normal)
            photoButton.tintColor = BearyColors.gray
            photoButton.accessibilityLabel = NSLocalizedString(
                "onboarding.plant.add_photo", comment: "")
        }
    }

    private func refreshVoiceButton() {
        if isRecording {
            voiceButton.setTitle(
                NSLocalizedString("onboarding.plant.recording", comment: ""), for: .normal)
        } else if let voiceDuration = voiceDuration, voiceId != nil {
            voiceButton.setTitle(String(
                format: NSLocalizedString("onboarding.plant.voice_format", comment: ""),
                BearyVoiceStore.formattedRecordingTime(TimeInterval(voiceDuration))),
                for: .normal)
            voiceButton.accessibilityLabel = NSLocalizedString(
                "onboarding.plant.remove_voice", comment: "")
        } else {
            voiceButton.setTitle(
                NSLocalizedString("onboarding.plant.record_voice", comment: ""), for: .normal)
            voiceButton.accessibilityLabel = nil
        }
    }

    private func refreshStorePage() {
        if savedEntryId != nil {
            savedLabel.text = NSLocalizedString("onboarding.plant.saved", comment: "")
            savedLabel.textColor = BearyColors.deepGreenText
        } else {
            savedLabel.text = NSLocalizedString("onboarding.plant.not_saved_yet", comment: "")
            savedLabel.textColor = BearyColors.gray
        }
    }

    private func refreshTimelinePage() {
        let hasEntry = savedEntryId != nil
        timelineTitleLabel.text = NSLocalizedString(
            hasEntry ? "onboarding.plant.title_timeline"
                : "onboarding.plant.title_timeline_empty", comment: "")
        timelineSubtitleLabel.text = NSLocalizedString(
            hasEntry ? "onboarding.plant.subtitle_timeline"
                : "onboarding.plant.subtitle_timeline_empty", comment: "")
        var metaParts: [String] = []
        if Calendar.current.isDateInToday(selectedDate) {
            metaParts.append(NSLocalizedString("date.relative.today", comment: ""))
            if hasEntry {
                metaParts.append(NSLocalizedString("date.relative.justNow", comment: ""))
            }
        } else {
            metaParts.append(BearyLocalizedDate.slashDateString(from: selectedDate))
        }
        if let weatherKey = weatherKey, let name = BearyText.weatherNames[weatherKey] {
            metaParts.append(name)
        }
        if let place = location?.name ?? location?.city, !place.trimmed.isEmpty {
            metaParts.append(place)
        }
        timelineMetaLabel.text = metaParts.joined(separator: " · ")
        timelineBodyLabel.text = previewText()
    }

    // MARK: 翻页与收尾

    @objc private func primaryTapped() {
        guard !transitioning else { return }
        if page == 0 {
            textView.resignFirstResponder()
            goToPage(1)
        } else if page == 1 {
            continueFromFillPage()
        } else if page == 2 {
            refreshTimelinePage()
            goToPage(3)
        }
    }

    private func continueFromFillPage() {
        if isRecording {
            pendingAfterRecording = { [weak self] in
                guard let self = self else { return }
                self.continueFromFillPage()
            }
            recorder?.stop()
            return
        }
        guard saveEntryIfNeeded() else {
            showSaveFailed()
            return
        }
        refreshStorePage()
        goToPage(2)
    }

    @objc private func backTapped() {
        guard !transitioning, page > 0 else { return }
        goToPage(page - 1)
    }

    @objc private func skipTapped() {
        guard !transitioning else { return }
        if isRecording {
            pendingAfterRecording = { [weak self] in
                guard let self = self else { return }
                self.skipTapped()
            }
            recorder?.stop()
            return
        }
        // 跳过不丢：写了的先真存，存不下不走，留在本页可重试。
        guard saveEntryIfNeeded() else {
            showSaveFailed()
            return
        }
        finish(openPlus: false)
    }

    @objc private func trialTapped() {
        guard !transitioning else { return }
        finish(openPlus: true)
    }

    @objc private func freeTapped() {
        guard !transitioning else { return }
        finish(openPlus: false)
    }

    private func finish(openPlus: Bool) {
        BearyImportOnboarding.markSeen()
        clearDraft()
        let host = self.host
        let entryId = savedEntryId
        dismiss(animated: BearyMotion.animated(true)) {
            guard let host = host else { return }
            if let chrome = host as? BearyChromeViewController {
                if let entryId = entryId {
                    chrome.timelineVC?.refreshAfterPublish(entryId: entryId)
                } else {
                    chrome.timelineVC?.loadTimelineCachedOrRefresh()
                }
            }
            if openPlus {
                // Plus 页自带登录优先与真实价格/试用口径，引导不自画付款。
                let plus = BearyPlusPageViewController(
                    isPlus: BearyPlusGate.isRealPlus(user: SessionManager.shared.currentUser))
                plus.modalPresentationStyle = .fullScreen
                host.present(plus, animated: BearyMotion.animated(true))
            }
        }
    }

    private func showSaveFailed() {
        let alert = UIAlertController(
            title: nil,
            message: NSLocalizedString("composer.save_failed_retry", comment: ""),
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(
            title: NSLocalizedString("common.done", comment: ""), style: .default))
        present(alert, animated: BearyMotion.animated(true))
    }

    // MARK: 第二页补齐项（点行才申请权限）

    @objc private func dateChipTapped() {
        let picker = UIDatePicker()
        picker.datePickerMode = .date
        picker.preferredDatePickerStyle = .inline
        picker.date = selectedDate
        picker.maximumDate = Date()
        let sheet = UIViewController()
        sheet.view.backgroundColor = BearyColors.sheetBackground
        picker.translatesAutoresizingMaskIntoConstraints = false
        sheet.view.addSubview(picker)
        NSLayoutConstraint.activate([
            picker.topAnchor.constraint(
                equalTo: sheet.view.safeAreaLayoutGuide.topAnchor, constant: BearySpace.md),
            picker.leadingAnchor.constraint(
                equalTo: sheet.view.leadingAnchor, constant: BearySpace.md),
            picker.trailingAnchor.constraint(
                equalTo: sheet.view.trailingAnchor, constant: -BearySpace.md),
            picker.bottomAnchor.constraint(
                equalTo: sheet.view.safeAreaLayoutGuide.bottomAnchor, constant: -BearySpace.md),
        ])
        picker.addTarget(self, action: #selector(datePickerChanged(_:)), for: .valueChanged)
        if let presentation = sheet.sheetPresentationController {
            presentation.detents = [.medium()]
            presentation.prefersGrabberVisible = true
        }
        present(sheet, animated: BearyMotion.animated(true))
    }

    @objc private func datePickerChanged(_ picker: UIDatePicker) {
        selectedDate = picker.date
        dateLabel.text = BearyLocalizedDate.slashDateWeekdayString(from: selectedDate)
        refreshChips()
        persistDraft()
    }

    private func makeWeatherMenu() -> UIMenu {
        // 天气只手动选：游客零外联，不为天气查定位/联网。
        let keys = ["sun", "cloud", "cloudy", "rain", "snow", "fog", "thunder", "wind"]
        var actions: [UIAction] = keys.compactMap { key in
            guard let name = BearyText.weatherNames[key] else { return nil }
            return UIAction(title: name) { [weak self] _ in
                guard let self = self else { return }
                self.weatherKey = key
                self.refreshChips()
                self.persistDraft()
            }
        }
        actions.append(UIAction(
            title: NSLocalizedString("composer.weather_clear", comment: ""),
            attributes: .destructive) { [weak self] _ in
            guard let self = self else { return }
            self.weatherKey = nil
            self.refreshChips()
            self.persistDraft()
        })
        return UIMenu(children: actions)
    }

    @objc private func locationChipTapped() {
        // 现有选地点面板：打开才定位/搜地点，手输地名不依赖权限。
        BearyLocationPicker.show(
            from: self, currentLocation: location,
            onSelect: { [weak self] picked in
                guard let self = self else { return }
                self.location = picked
                self.refreshChips()
                self.persistDraft()
            },
            onClear: { [weak self] in
                guard let self = self else { return }
                self.location = nil
                self.refreshChips()
                self.persistDraft()
            })
    }

    @objc private func tagChipTapped() {
        let alert = UIAlertController(
            title: NSLocalizedString("onboarding.plant.tag_prompt_title", comment: ""),
            message: nil, preferredStyle: .alert)
        alert.addTextField { [weak self] field in
            field.placeholder = NSLocalizedString(
                "onboarding.plant.tag_placeholder", comment: "")
            field.text = self?.tags.joined(separator: " ")
            field.autocapitalizationType = .none
        }
        alert.addAction(UIAlertAction(
            title: NSLocalizedString("common.cancel", comment: ""), style: .cancel))
        alert.addAction(UIAlertAction(
            title: NSLocalizedString("common.done", comment: ""), style: .default
        ) { [weak self] _ in
            guard let self = self else { return }
            let raw = alert.textFields?.first?.text ?? ""
            self.tags = raw
                .split(whereSeparator: { $0 == " " || $0 == "," || $0 == "，" })
                .map { String($0).trimmed }
                .filter { !$0.isEmpty }
            self.refreshChips()
            self.persistDraft()
        })
        present(alert, animated: BearyMotion.animated(true))
    }

    @objc private func photoTapped() {
        if photoKey != nil {
            photoKey = nil
            photoDims = nil
            refreshPhotoButton()
            persistDraft()
            return
        }
        // PHPicker 不需要相册权限，点行才打开。
        var config = PHPickerConfiguration()
        config.selectionLimit = 1
        config.filter = .images
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        present(picker, animated: BearyMotion.animated(true))
    }

    func picker(_ picker: PHPickerViewController,
                didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: BearyMotion.animated(true))
        guard let provider = results.first?.itemProvider else { return }
        // 取原始字节不重编码：原图/HDR 照本地发布口径进缓存。
        provider.loadDataRepresentation(
            forTypeIdentifier: UTType.image.identifier) { [weak self] data, _ in
            guard let data = data else { return }
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.adoptPickedPhoto(data)
            }
        }
    }

    private func adoptPickedPhoto(_ raw: Data) {
        // 与本地发布同口径：剥 GPS 后原图字节进内容哈希缓存，
        // 条目只引用哈希；进不了缓存就不收这张，不假装已加。
        let stripped = BearyImagePrep.strippedGPSData(raw) ?? raw
        let key = BearyCloudKitSync.cacheMediaData(stripped)
        guard BearyCloudKitSync.localMediaFileURL(forKey: key) != nil,
              BearyCloudKitSync.ensurePersistentMedia(forKey: key) else {
            showSaveFailed()
            return
        }
        photoKey = key
        if let size = BearyImagePrep.pixelSize(of: stripped) {
            photoDims = [size.width, size.height]
        } else {
            photoDims = nil
        }
        refreshPhotoButton()
        persistDraft()
    }

    @objc private func voiceTapped() {
        if isRecording {
            recorder?.stop()
            return
        }
        if voiceId != nil {
            if let voiceId = voiceId {
                BearyVoiceStore.deleteVoiceId(
                    voiceId, accountId: BearySampleDiaries.guestAccountId)
                BearyVoiceStore.deleteVoice(
                    forEntryId: entryId, accountId: BearySampleDiaries.guestAccountId)
            }
            voiceId = nil
            voiceDuration = nil
            refreshVoiceButton()
            persistDraft()
            return
        }
        // 点行才申请麦克风（录音器内部要权限，被拒回 permissionDenied）。
        let recorder = BearyVoiceRecorder()
        self.recorder = recorder
        recorder.onFinish = { [weak self] result in
            guard let self = self else { return }
            self.isRecording = false
            switch result {
            case .success(let recorded):
                self.voiceId = recorded.voiceId
                self.voiceDuration = recorded.duration
                self.persistDraft()
            case .failure(let failure):
                // 麦克风被拒不静默：明说并给去系统设置的路。
                if failure == .permissionDenied {
                    BearyConfirmSheet.show(
                        from: self,
                        title: NSLocalizedString("composer.voice.mic_denied", comment: ""),
                        message: nil,
                        actions: [
                            BearyConfirmSheet.Action(
                                title: NSLocalizedString("settings.privacy.open_system_settings", comment: ""),
                                style: .default, handler: { BearySystemSettings.open() }),
                            BearyConfirmSheet.Action(
                                title: NSLocalizedString("common.cancel", comment: ""),
                                style: .cancel),
                        ])
                }
            }
            self.refreshVoiceButton()
            if let pending = self.pendingAfterRecording {
                self.pendingAfterRecording = nil
                pending()
            }
        }
        isRecording = true
        refreshVoiceButton()
        recorder.start(accountId: BearySampleDiaries.guestAccountId)
    }

    // MARK: 第三页开关与导入

    @objc private func iCloudSwitchChanged(_ sender: UISwitch) {
        // 与同步设置页同一套动作：写开关、作废在途轮次、关时丢
        // transport、再 kick 一轮按新状态选路。
        BearyCloudKitSync.isEnabled = sender.isOn
        BearySyncRouter.invalidateICloudRuns()
        if !sender.isOn {
            BearySyncRouter.dropAllICloudTransports()
        }
        BearyEntrySync.shared.kickForCurrentUser()
    }

    @objc private func lanSwitchChanged(_ sender: UISwitch) {
        BearyLANSyncEnabled.setEnabled(sender.isOn)
        if !sender.isOn {
            BearySyncRouter.stopLANTransport(
                for: BearySampleDiaries.guestAccountId)
        }
        BearyEntrySync.shared.kickForCurrentUser()
    }

    @objc private func importTapped() {
        guard saveEntryIfNeeded() else {
            showSaveFailed()
            return
        }
        BearyImportOnboarding.markSeen()
        clearDraft()
        let host = self.host
        dismiss(animated: BearyMotion.animated(true)) {
            guard let host = host else { return }
            BearyDiaryImportCoordinator.startOnboardingImport(from: host)
        }
    }
}

// MARK: - 真存第一篇与草稿

extension BearyPlantOnboardingViewController {

    /// 语音文件落点：未存时按 voiceId，存过 adopt 改名后按 entryId。
    private func voiceFileURL(voiceId: String) -> URL? {
        if let url = BearyVoiceStore.fileURL(
                forVoiceId: voiceId, fileExtension: "m4a",
                accountId: BearySampleDiaries.guestAccountId),
           FileManager.default.fileExists(atPath: url.path) {
            return url
        }
        return BearyVoiceStore.audioURL(
            forEntryId: entryId, accountId: BearySampleDiaries.guestAccountId)
    }

    /// 有内容才存、空篇不存；已存过再改走同 id upsert 不重复。
    /// 返回 false 只在写盘/组装失败，调用方留在本页提示重试。
    private func saveEntryIfNeeded() -> Bool {
        let text = textView.text.trimmed
        let hasContent = !text.isEmpty || photoKey != nil || voiceId != nil
        guard hasContent else {
            // 写了又全删掉：已存的那篇一并撤下，不留空篇在时间线。
            if let savedEntryId = savedEntryId {
                _ = BearyEntrySyncStore.removeEntry(
                    accountId: BearySampleDiaries.guestAccountId, entryId: savedEntryId)
                self.savedEntryId = nil
                persistDraft()
            }
            return true
        }
        let nowMs = Date.nowMs
        // 选定日期 + 现在的时分秒（篇时区=设备时区），与编辑器
        // 改日期同口径；选今天即现在。
        let calendar = Calendar.current
        var comps = calendar.dateComponents([.year, .month, .day], from: selectedDate)
        let time = calendar.dateComponents([.hour, .minute, .second], from: Date())
        comps.hour = time.hour
        comps.minute = time.minute
        comps.second = time.second
        guard let created = calendar.date(from: comps) else { return false }
        let createdMs = min(Int((created.timeIntervalSince1970 * 1000).rounded()), nowMs)

        var dict: [String: Any] = [
            "id": entryId,
            "author_id": BearySampleDiaries.guestAccountId,
            "content": text,
            "created_at": createdMs,
            "publish_at": createdMs,
            "updated_at": nowMs,
            "tz_name": TimeZone.current.identifier,
            "visibility": "private",
            "is_mine": true,
        ]
        if let weatherKey = weatherKey { dict["weather"] = weatherKey }
        if !tags.isEmpty { dict["tags"] = tags }
        if let location = location {
            if let value = location.name { dict["location_name"] = value }
            if let value = location.district { dict["location_district"] = value }
            if let value = location.country { dict["location_country"] = value }
            if let value = location.region { dict["location_region"] = value }
            if let value = location.city { dict["location_city"] = value }
            if let value = location.street { dict["location_street"] = value }
            if let value = location.latitude { dict["location_latitude"] = value }
            if let value = location.longitude { dict["location_longitude"] = value }
        }
        if let photoKey = photoKey {
            dict["images"] = [photoKey]
            if let photoDims = photoDims {
                dict["img_dims"] = [photoKey: photoDims]
            }
        }
        if let voiceId = voiceId {
            // 语音字节进内容哈希缓存随条目走（与编辑保存同口径）；
            // 进不了缓存整篇不存，不发一篇没录音的假成功。
            guard let voiceURL = voiceFileURL(voiceId: voiceId),
                  let size = (try? FileManager.default.attributesOfItem(
                    atPath: voiceURL.path))?[.size] as? NSNumber,
                  let voiceHash = try? BearyCloudKitSync.cacheMediaFile(
                    at: voiceURL, totalBytes: size.int64Value, progress: nil,
                    isCancelled: { false }) else {
                return false
            }
            dict["voice_key"] = voiceHash
            dict["voice_duration"] = voiceDuration
            dict["voice_file_extension"] = "m4a"
        }
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              var entry = try? BearyJSON.decoder.decode(Entry.self, from: data) else {
            return false
        }
        // 本地独有：同步收尾不删、将来开同步照常带走，不经服务器。
        entry.localOrigin = true
        guard BearyEntrySyncStore.upsertEntry(
            accountId: BearySampleDiaries.guestAccountId,
            entry: entry, removeFromOtherDays: true) else {
            return false
        }
        savedEntryId = entryId
        if let voiceId = voiceId {
            BearyVoiceStore.adopt(
                voiceId: voiceId, toEntryId: entryId,
                accountId: BearySampleDiaries.guestAccountId)
        }
        persistDraft()
        return true
    }

    private func persistDraft() {
        let draft = BearyPlantOnboardingDraft(
            entryId: entryId,
            text: textView.text ?? "",
            dateMs: Int(selectedDate.timeIntervalSince1970 * 1000),
            weatherKey: weatherKey,
            locationName: location?.name,
            locationDistrict: location?.district,
            locationCountry: location?.country,
            locationRegion: location?.region,
            locationCity: location?.city,
            locationStreet: location?.street,
            locationLatitude: location?.latitude,
            locationLongitude: location?.longitude,
            tags: tags,
            photoKey: photoKey,
            photoDims: photoDims,
            voiceId: voiceId,
            voiceDuration: voiceDuration,
            savedEntryId: savedEntryId)
        if let data = try? JSONEncoder().encode(draft) {
            UserDefaults.standard.set(data, forKey: Self.draftKey)
        }
    }

    private func restoreDraft() {
        guard let data = UserDefaults.standard.data(forKey: Self.draftKey),
              let draft = try? JSONDecoder().decode(
                BearyPlantOnboardingDraft.self, from: data) else {
            return
        }
        entryId = draft.entryId
        restoredText = draft.text
        selectedDate = Date(millisecondsSince1970: draft.dateMs)
        weatherKey = draft.weatherKey
        let restoredLocation = DiaryLocation(
            name: draft.locationName, district: draft.locationDistrict,
            latitude: draft.locationLatitude, longitude: draft.locationLongitude,
            country: draft.locationCountry, region: draft.locationRegion,
            city: draft.locationCity, street: draft.locationStreet)
        location = restoredLocation.isEmpty ? nil : restoredLocation
        tags = draft.tags
        photoKey = draft.photoKey
        photoDims = draft.photoDims
        voiceId = draft.voiceId
        voiceDuration = draft.voiceDuration
        savedEntryId = draft.savedEntryId
    }

    private func clearDraft() {
        UserDefaults.standard.removeObject(forKey: Self.draftKey)
    }
}

// MARK: - 藤蔓转场（共享 gardenLayer）

extension BearyPlantOnboardingViewController {

    private enum GardenTiming {
        static let grow: CFTimeInterval = 0.42
        static let coverClose: CFTimeInterval = 0.24
        static let hold: CFTimeInterval = 0.06
        static let reveal: CFTimeInterval = 0.34
    }

    private func buildGarden() {
        coverLayer.fillRule = .evenOdd
        coverLayer.opacity = 0
        gardenLayer.opacity = 0
        gardenLayer.addSublayer(coverLayer)
        view.layer.addSublayer(gardenLayer)
    }

    private func plantColors() -> (stem: CGColor, leaf: CGColor, leafLight: CGColor, flower: CGColor) {
        let dark = traitCollection.userInterfaceStyle == .dark
        let stem = dark
            ? UIColor(red: 0.36, green: 0.62, blue: 0.42, alpha: 1)
            : UIColor(red: 0.13, green: 0.42, blue: 0.26, alpha: 1)
        let leaf = dark
            ? UIColor(red: 0.30, green: 0.58, blue: 0.38, alpha: 1)
            : UIColor(red: 0.20, green: 0.55, blue: 0.33, alpha: 1)
        let leafLight = dark
            ? UIColor(red: 0.55, green: 0.78, blue: 0.52, alpha: 1)
            : UIColor(red: 0.45, green: 0.72, blue: 0.42, alpha: 1)
        let flower = dark
            ? UIColor(red: 0.92, green: 0.70, blue: 0.38, alpha: 1)
            : UIColor(red: 0.96, green: 0.62, blue: 0.25, alpha: 1)
        return (stem.cgColor, leaf.cgColor, leafLight.cgColor, flower.cgColor)
    }

    /// 主藤绕边一周的波浪路径：底→右→顶→左，控制点交替内外偏，
    /// 固定种子形状（同一根藤每次长得一样）。forward 决定生长方向。
    private func stemPath(in bounds: CGRect, forward: Bool) -> CGPath {
        let inset: CGFloat = 14
        let rect = bounds.insetBy(dx: inset, dy: inset)
        let path = UIBezierPath()
        // 沿四边取锚点（每边 4 段），波浪偏移交替 ±7。
        var points: [CGPoint] = []
        let steps = 4
        for i in 0...steps {
            let t = CGFloat(i) / CGFloat(steps)
            points.append(CGPoint(x: rect.minX + rect.width * t, y: rect.maxY))
        }
        for i in 1...steps {
            let t = CGFloat(i) / CGFloat(steps)
            points.append(CGPoint(x: rect.maxX, y: rect.maxY - rect.height * t))
        }
        for i in 1...steps {
            let t = CGFloat(i) / CGFloat(steps)
            points.append(CGPoint(x: rect.maxX - rect.width * t, y: rect.minY))
        }
        for i in 1..<steps {
            let t = CGFloat(i) / CGFloat(steps)
            points.append(CGPoint(x: rect.minX, y: rect.minY + rect.height * t))
        }
        if !forward { points.reverse() }
        guard let first = points.first else { return path.cgPath }
        path.move(to: first)
        for index in 1..<points.count {
            let previous = points[index - 1]
            let current = points[index]
            let mid = CGPoint(
                x: (previous.x + current.x) / 2, y: (previous.y + current.y) / 2)
            let wave: CGFloat = index % 2 == 0 ? 7 : -7
            let dx = current.x - previous.x
            let dy = current.y - previous.y
            let length = max(1, hypot(dx, dy))
            let control = CGPoint(
                x: mid.x - dy / length * wave, y: mid.y + dx / length * wave)
            path.addQuadCurve(to: current, controlPoint: control)
        }
        return path.cgPath
    }

    private func leafPath(length: CGFloat, width: CGFloat) -> CGPath {
        let path = UIBezierPath()
        path.move(to: .zero)
        path.addQuadCurve(
            to: CGPoint(x: length, y: 0),
            controlPoint: CGPoint(x: length * 0.45, y: -width))
        path.addQuadCurve(
            to: .zero,
            controlPoint: CGPoint(x: length * 0.45, y: width))
        path.close()
        return path.cgPath
    }

    private func flowerPath(radius: CGFloat) -> CGPath {
        let path = UIBezierPath()
        for petal in 0..<5 {
            let angle = CGFloat(petal) / 5 * .pi * 2
            let center = CGPoint(
                x: cos(angle) * radius * 0.62, y: sin(angle) * radius * 0.62)
            path.append(UIBezierPath(
                arcCenter: center, radius: radius * 0.55,
                startAngle: 0, endAngle: .pi * 2, clockwise: true))
        }
        path.append(UIBezierPath(
            arcCenter: .zero, radius: radius * 0.34,
            startAngle: 0, endAngle: .pi * 2, clockwise: true))
        return path.cgPath
    }

    /// 按当前 bounds 重建藤/枝/叶/花图层（静止时隐藏，转场才显）。
    private func rebuildGardenPaths() {
        gardenBounds = view.bounds
        gardenLayer.frame = view.bounds
        coverLayer.frame = view.bounds
        coverLayer.fillColor = BearyColors.bg
            .resolvedColor(with: traitCollection).cgColor
        stemLayer.removeFromSuperlayer()
        branchLayers.forEach { $0.removeFromSuperlayer() }
        leafLayers.forEach { $0.removeFromSuperlayer() }
        flowerLayers.forEach { $0.removeFromSuperlayer() }
        branchLayers = []
        leafLayers = []
        flowerLayers = []

        let colors = plantColors()
        let bounds = view.bounds
        stemLayer = CAShapeLayer()
        stemLayer.frame = bounds
        stemLayer.path = stemPath(in: bounds, forward: true)
        stemLayer.fillColor = UIColor.clear.cgColor
        stemLayer.strokeColor = colors.stem
        stemLayer.lineWidth = 3
        stemLayer.lineCap = .round
        stemLayer.strokeEnd = 0
        gardenLayer.addSublayer(stemLayer)

        // 分枝：从四边节点向中心斜长，叶沿枝交替展开，花只开三朵。
        let rect = bounds.insetBy(dx: 14, dy: 14)
        let anchors: [(point: CGPoint, angle: CGFloat)] = [
            (CGPoint(x: rect.minX + rect.width * 0.22, y: rect.maxY), -0.9),
            (CGPoint(x: rect.minX + rect.width * 0.78, y: rect.maxY), -2.2),
            (CGPoint(x: rect.maxX, y: rect.minY + rect.height * 0.30), 2.6),
            (CGPoint(x: rect.maxX, y: rect.minY + rect.height * 0.72), 3.6),
            (CGPoint(x: rect.minX + rect.width * 0.70, y: rect.minY), 0.8),
            (CGPoint(x: rect.minX + rect.width * 0.28, y: rect.minY), 2.3),
            (CGPoint(x: rect.minX, y: rect.minY + rect.height * 0.68), -0.5),
            (CGPoint(x: rect.minX, y: rect.minY + rect.height * 0.26), 0.5),
        ]
        for (index, anchor) in anchors.enumerated() {
            let length: CGFloat = 120 + CGFloat(index % 3) * 34
            let end = CGPoint(
                x: anchor.point.x + cos(anchor.angle) * length,
                y: anchor.point.y + sin(anchor.angle) * length)
            let control = CGPoint(
                x: (anchor.point.x + end.x) / 2 - sin(anchor.angle) * 22,
                y: (anchor.point.y + end.y) / 2 + cos(anchor.angle) * 22)
            let branchPath = UIBezierPath()
            branchPath.move(to: anchor.point)
            branchPath.addQuadCurve(to: end, controlPoint: control)
            let branch = CAShapeLayer()
            branch.frame = bounds
            branch.path = branchPath.cgPath
            branch.fillColor = UIColor.clear.cgColor
            branch.strokeColor = colors.stem
            branch.lineWidth = 1.6
            branch.lineCap = .round
            branch.strokeEnd = 0
            gardenLayer.addSublayer(branch)
            branchLayers.append(branch)

            for leafIndex in 0..<3 {
                let t = 0.35 + CGFloat(leafIndex) * 0.3
                let base = CGPoint(
                    x: anchor.point.x + (end.x - anchor.point.x) * t,
                    y: anchor.point.y + (end.y - anchor.point.y) * t)
                let side: CGFloat = leafIndex % 2 == 0 ? 1 : -1
                let leaf = CAShapeLayer()
                leaf.path = leafPath(length: 44 - CGFloat(leafIndex) * 7,
                                     width: 15 - CGFloat(leafIndex) * 2)
                leaf.fillColor = leafIndex == 2 ? colors.leafLight : colors.leaf
                leaf.position = base
                leaf.anchorPoint = CGPoint(x: 0, y: 0.5)
                leaf.setAffineTransform(CGAffineTransform(
                    rotationAngle: anchor.angle + side * 0.65))
                leaf.opacity = 0
                gardenLayer.addSublayer(leaf)
                leafLayers.append(leaf)
            }
            if index % 3 == 0 {
                let flower = CAShapeLayer()
                flower.path = flowerPath(radius: 13)
                flower.fillColor = colors.flower
                flower.position = end
                flower.opacity = 0
                gardenLayer.addSublayer(flower)
                flowerLayers.append(flower)
            }
        }
        gardenLayer.opacity = 0
        coverLayer.opacity = 0
    }

    private func coverPath(holeRadius: CGFloat) -> CGPath {
        let path = UIBezierPath(rect: view.bounds)
        let center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        path.append(UIBezierPath(
            arcCenter: center, radius: max(0.1, holeRadius),
            startAngle: 0, endAngle: .pi * 2, clockwise: true))
        return path.cgPath
    }

    private func showPage(_ index: Int, animated: Bool) {
        page = index
        for (offset, pageView) in pageViews.enumerated() {
            pageView.isHidden = offset != index
            pageView.alpha = 1
        }
        backButton.isHidden = index == 0
        skipButton.isHidden = index == Self.pageCount - 1
        primaryButton.isHidden = index == Self.pageCount - 1
        trialButton.isHidden = index != Self.pageCount - 1
        freeButton.isHidden = index != Self.pageCount - 1
        progressView.currentPage = index
        progressView.accessibilityLabel = String(
            format: NSLocalizedString("onboarding.plant.page_format", comment: ""),
            index + 1, Self.pageCount)
        if animated, UIAccessibility.isVoiceOverRunning,
           index < pageTitleLabels.count {
            UIAccessibility.post(
                notification: .screenChanged, argument: pageTitleLabels[index])
        }
    }

    private func goToPage(_ index: Int) {
        guard !transitioning, index != page,
              index >= 0, index < Self.pageCount else { return }
        let forward = index > page
        // 减动效直达：不长藤，交叉淡化落稳。
        guard BearyMotion.animated(true) else {
            UIView.animate(withDuration: BearyMotion.micro) {
                self.pageViews[self.page].alpha = 0
            } completion: { _ in
                self.showPage(index, animated: true)
            }
            return
        }
        transitioning = true
        primaryButton.isEnabled = false
        backButton.isEnabled = false
        skipButton.isEnabled = false
        rebuildGardenPaths()
        stemLayer.path = stemPath(in: view.bounds, forward: forward)
        let now = CACurrentMediaTime()
        let fullHole = hypot(view.bounds.width, view.bounds.height)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gardenLayer.opacity = 1
        coverLayer.opacity = 1
        coverLayer.path = coverPath(holeRadius: fullHole)
        CATransaction.commit()

        // 生长：主藤绕边 → 分枝 → 叶展开 → 花开；遮罩中心孔收缩闭合。
        addAnimation(to: stemLayer, keyPath: "strokeEnd",
                     from: 0, to: 1, begin: now, duration: GardenTiming.grow)
        for (index, branch) in branchLayers.enumerated() {
            let order = forward ? index : branchLayers.count - 1 - index
            addAnimation(to: branch, keyPath: "strokeEnd",
                         from: 0, to: 1,
                         begin: now + GardenTiming.grow * CGFloat(order) / 10,
                         duration: GardenTiming.grow * 0.55)
        }
        for (index, leaf) in leafLayers.enumerated() {
            let order = forward ? index : leafLayers.count - 1 - index
            let begin = now + 0.10 + GardenTiming.grow * CGFloat(order)
                / CGFloat(max(1, leafLayers.count))
            addAnimation(to: leaf, keyPath: "opacity",
                         from: 0, to: 1, begin: begin, duration: 0.16)
            addAnimation(to: leaf, keyPath: "transform.scale",
                         from: 0.2, to: 1, begin: begin, duration: 0.22)
        }
        for flower in flowerLayers {
            let begin = now + GardenTiming.grow * 0.82
            addAnimation(to: flower, keyPath: "opacity",
                         from: 0, to: 1, begin: begin, duration: 0.16)
            addAnimation(to: flower, keyPath: "transform.scale",
                         from: 0.2, to: 1, begin: begin, duration: 0.20)
        }
        let closeBegin = now + GardenTiming.grow - GardenTiming.coverClose
        let close = CABasicAnimation(keyPath: "path")
        close.fromValue = coverPath(holeRadius: fullHole)
        close.toValue = coverPath(holeRadius: 0.1)
        close.beginTime = closeBegin
        close.duration = GardenTiming.coverClose
        close.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        close.fillMode = .both
        close.isRemovedOnCompletion = false
        coverLayer.add(close, forKey: "coverClose")

        // 遮屏峰值只停一瞬：换页后中心先开孔，叶花退开露新页。
        let swapDelay = GardenTiming.grow + GardenTiming.hold
        DispatchQueue.main.asyncAfter(deadline: .now() + swapDelay) { [weak self] in
            guard let self = self, self.transitioning else { return }
            self.showPage(index, animated: true)
            let revealBegin = CACurrentMediaTime()
            let open = CABasicAnimation(keyPath: "path")
            open.fromValue = self.coverPath(holeRadius: 0.1)
            open.toValue = self.coverPath(holeRadius: fullHole)
            open.beginTime = revealBegin
            open.duration = GardenTiming.reveal
            open.timingFunction = CAMediaTimingFunction(name: .easeOut)
            open.fillMode = .both
            open.isRemovedOnCompletion = false
            self.coverLayer.add(open, forKey: "coverOpen")
            for leaf in self.leafLayers {
                self.addAnimation(to: leaf, keyPath: "opacity",
                                  from: 1, to: 0, begin: revealBegin,
                                  duration: GardenTiming.reveal)
            }
            for flower in self.flowerLayers {
                self.addAnimation(to: flower, keyPath: "opacity",
                                  from: 1, to: 0, begin: revealBegin,
                                  duration: GardenTiming.reveal)
            }
            self.addAnimation(to: self.gardenLayer, keyPath: "opacity",
                              from: 1, to: 0,
                              begin: revealBegin + GardenTiming.reveal * 0.55,
                              duration: GardenTiming.reveal * 0.45)
            DispatchQueue.main.asyncAfter(
                deadline: .now() + GardenTiming.reveal + 0.05) { [weak self] in
                guard let self = self else { return }
                self.gardenLayer.removeAllAnimations()
                self.coverLayer.removeAllAnimations()
                self.gardenLayer.opacity = 0
                self.coverLayer.opacity = 0
                self.transitioning = false
                self.primaryButton.isEnabled = true
                self.backButton.isEnabled = true
                self.skipButton.isEnabled = true
            }
        }
    }

    private func addAnimation(to layer: CALayer, keyPath: String,
                              from: CGFloat, to: CGFloat,
                              begin: CFTimeInterval, duration: CFTimeInterval) {
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.fromValue = from
        animation.toValue = to
        animation.beginTime = begin
        animation.duration = duration
        animation.timingFunction = CAMediaTimingFunction(
            controlPoints: 0.16, 1.0, 0.3, 1.0)
        animation.fillMode = .both
        animation.isRemovedOnCompletion = false
        layer.add(animation, forKey: keyPath + "-\(begin)")
        // 模型值落终值，动画摘掉后不回跳。
        layer.setValue(to, forKeyPath: keyPath)
    }
}

/// 页脚藤进度：一条细藤穿过四个节点，当前节点一片叶、末页一朵花。
/// 全引导唯一进度，顶栏不放进度段。
final class BearyPlantVineProgressView: UIView {

    var currentPage: Int = 0 {
        didSet { setNeedsDisplay() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            setNeedsDisplay()
        }
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let dark = traitCollection.userInterfaceStyle == .dark
        let stem = dark
            ? UIColor(red: 0.36, green: 0.62, blue: 0.42, alpha: 1)
            : UIColor(red: 0.20, green: 0.55, blue: 0.33, alpha: 1)
        let nodeColor = BearyColors.gray
        let width: CGFloat = 132
        let startX = (rect.width - width) / 2
        let y = rect.height - 6
        let nodeXs = (0..<4).map { startX + width * CGFloat($0) / 3 }

        context.setStrokeColor(stem.cgColor)
        context.setLineWidth(2)
        context.setLineCap(.round)
        context.move(to: CGPoint(x: startX, y: y))
        for index in 1..<nodeXs.count {
            let previous = nodeXs[index - 1]
            let current = nodeXs[index]
            context.addQuadCurve(
                to: CGPoint(x: current, y: y),
                control: CGPoint(x: (previous + current) / 2, y: y - 5))
        }
        context.strokePath()

        for (index, x) in nodeXs.enumerated() {
            if index == currentPage {
                if index == nodeXs.count - 1 {
                    drawFlower(context: context, center: CGPoint(x: x, y: y - 7),
                               color: BearyColors.orange)
                } else {
                    drawLeaf(context: context, base: CGPoint(x: x, y: y),
                             color: stem)
                }
            } else {
                context.setFillColor(
                    (index < currentPage ? stem : nodeColor).cgColor)
                context.fillEllipse(in: CGRect(
                    x: x - 3, y: y - 3, width: 6, height: 6))
            }
        }
    }

    private func drawLeaf(context: CGContext, base: CGPoint, color: UIColor) {
        context.saveGState()
        context.translateBy(x: base.x, y: base.y)
        context.rotate(by: -0.7)
        let path = UIBezierPath()
        path.move(to: .zero)
        path.addQuadCurve(to: CGPoint(x: 17, y: 0),
                          controlPoint: CGPoint(x: 8, y: -7))
        path.addQuadCurve(to: .zero, controlPoint: CGPoint(x: 8, y: 7))
        path.close()
        context.setFillColor(color.cgColor)
        context.addPath(path.cgPath)
        context.fillPath()
        context.restoreGState()
    }

    private func drawFlower(context: CGContext, center: CGPoint, color: UIColor) {
        context.setFillColor(color.cgColor)
        for petal in 0..<5 {
            let angle = CGFloat(petal) / 5 * .pi * 2
            let petalCenter = CGPoint(
                x: center.x + cos(angle) * 4.5, y: center.y + sin(angle) * 4.5)
            context.fillEllipse(in: CGRect(
                x: petalCenter.x - 4, y: petalCenter.y - 4, width: 8, height: 8))
        }
    }
}
