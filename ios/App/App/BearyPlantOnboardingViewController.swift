import UIKit
import PhotosUI
import UniformTypeIdentifiers

// ===== 植物生长首次引导（2026-12-22 按空间预览逐帧重做）=====
// 四页写完第一篇 + 完成页：今天先写一句 → 写完再补齐（日期/天气/
// 地点/照片/语音/标签，权限只在点对应行时申请）→ 先存在这台手机上
// （同步默认关、导入旧日记）→ 这篇已在时间线 + Plus 双钮 → 完成页。
// 转场/页脚藤/角落藤照空间预览；静态模块按 App 内现行风格
// （2026-12-22 Li 定版）：bg 底、surface1 分组卡圆角 single、
// largeTitleFont 大标题、heroInk/primaryPill(.orange) 主钮、
// 编辑器 meta pill 选中态、BearySwitchStyle 开关、Plus 嵌块、
// 编辑器附件/语音行、回顾热力色阶、BearyTopBar 返回玻璃圆。
// 转场 canopy：深绿 wash + 主藤绕边 + 14 分枝 + 110 大叶 + 14 花
// 边缘长入满屏遮盖、全遮停 110ms 换页、中心先开向边缘退开，
// 总约 1.85s；减动效交叉淡化（140ms 出 + 200ms 入）。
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
    UITextViewDelegate, PHPickerViewControllerDelegate, UIGestureRecognizerDelegate {

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldReceive touch: UITouch) -> Bool {
        var touched: UIView? = touch.view
        while let current = touched {
            if current is UIControl || current is UITextView { return false }
            touched = current.superview
        }
        return true
    }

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
    private static let pageCount = 5

    // MARK: - 视图

    private let backButton = BearyGlassButton.navCircle(type: .custom)
    private let skipButton = BearyHit44Button(type: .custom)
    private let contentContainer = UIView()
    private var pageViews: [UIView] = []
    private var pageTitleLabels: [UILabel] = []
    private let progressView = BearyPlantVineProgressView()
    private let primaryButton = BearyButton(style: .heroInk)
    private let trialButton = BearyButton(style: .primaryPill(.orange), minimumHeight: BearyButtonStyle.heroInk.height)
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

    // 静止态装饰与转场层（空间同款：角落藤常驻、canopy 盖全屏）
    private let cornerVineBottom = BearyPlantCornerVineView(seed: 700)
    private let cornerVineTop = BearyPlantCornerVineView(seed: 831)
    private let sproutView = BearyPlantSproutView()
    private var riseGroups: [[UIView]] = []
    private var starterChips: [UIButton] = []
    private var selectedStarter: UIButton?
    private let photoTagLabel = UILabel()
    private let photoIconView = UIImageView()
    private let voiceWaveView = BearyPlantWaveView()
    private let voiceTimeLabel = UILabel()
    private let voiceSubLabel = UILabel()
    private let syncNoteLabel = UILabel()
    private var importOptionsStack: UIStackView?
    private var importChevron: UIImageView?
    private var importExpanded = false
    private var plusCardButton: BearyHit44Button?
    private var plusCheckLabel: UILabel?
    private var plusSelected = false
    private let doneMetaLabel = UILabel()
    private let doneBodyLabel = UILabel()
    private let doneDateLabel = UILabel()
    private let gardenLayer = CALayer()
    private let washLayer = CALayer()
    private var stemLayer = CAShapeLayer()
    private var branchLayers: [(layer: CAShapeLayer, order: Double)] = []
    private var leafLayers: [(layer: CALayer, edge: Double, jitter: Double, rotation: Double)] = []
    private var flowerLayers: [(layer: CALayer, edge: Double, jitter: Double)] = []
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
        buildCornerVines()
        buildGarden()
        installSwipe()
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
            gardenLayer.sublayers?.forEach { $0.removeAllAnimations() }
            gardenLayer.removeAllAnimations()
            gardenLayer.opacity = 0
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
        // 返回照 BearyTopBar：navCircle 玻璃圆 44×44、icon_back 24
        // 墨色、左 lg；跳过照顶栏次要钮 secondaryFont 灰字、热区 44。
        backButton.translatesAutoresizingMaskIntoConstraints = false
        backButton.setImage(BearyIconImages.image(named: "icon_back", pointSize: 24), for: .normal)
        backButton.tintColor = BearyColors.ink
        backButton.accessibilityLabel = NSLocalizedString("topbar.back", comment: "")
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
                equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: BearySpace.lg),
            backButton.widthAnchor.constraint(equalToConstant: 44),
            backButton.heightAnchor.constraint(equalToConstant: 44),
            skipButton.centerYAnchor.constraint(equalTo: backButton.centerYAnchor),
            skipButton.trailingAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -BearySpace.lg),
            skipButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            skipButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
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

        // 主钮不覆写工厂样式：heroInk（56 高、圆角 single、ink 底
        // bg 字）与 primaryPill(.orange)（橙底 onBrand 字）同高并排。
        let footer = UIStackView(arrangedSubviews: [
            progressView, trialButton, primaryButton, freeButton,
        ])
        footer.translatesAutoresizingMaskIntoConstraints = false
        footer.axis = .vertical
        footer.alignment = .fill
        footer.spacing = 11 // beary-lint: allow
        footer.setCustomSpacing(BearySpace.lg, after: progressView)
        view.addSubview(footer)

        progressView.heightAnchor.constraint(equalToConstant: 34).isActive = true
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
                constant: BearySpace.lg),
            footer.trailingAnchor.constraint(
                lessThanOrEqualTo: view.safeAreaLayoutGuide.trailingAnchor,
                constant: -BearySpace.lg),
            footer.widthAnchor.constraint(lessThanOrEqualToConstant: 480),
            footer.widthAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.widthAnchor,
                constant: -BearySpace.lg * 2).withPriority(.defaultHigh),
            bottom,
        ])

        contentContainer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(contentContainer)
        NSLayoutConstraint.activate([
            contentContainer.topAnchor.constraint(
                equalTo: backButton.bottomAnchor, constant: BearySpace.lg),
            contentContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            contentContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            contentContainer.bottomAnchor.constraint(
                equalTo: footer.topAnchor, constant: -BearySpace.md),
        ])
        // 页脚与内容都在藤层之下：藤层最后加，盖住全屏做转场。
        view.bringSubviewToFront(footer)
    }

    private func buildCornerVines() {
        for vine in [cornerVineBottom, cornerVineTop] {
            vine.translatesAutoresizingMaskIntoConstraints = false
            vine.isUserInteractionEnabled = false
            vine.isAccessibilityElement = false
            view.addSubview(vine)
        }
        cornerVineTop.alpha = 0.9
        cornerVineTop.transform = CGAffineTransform(scaleX: -1, y: -1)
        view.sendSubviewToBack(cornerVineBottom)
        view.sendSubviewToBack(cornerVineTop)
        NSLayoutConstraint.activate([
            cornerVineBottom.widthAnchor.constraint(equalToConstant: 128),
            cornerVineBottom.heightAnchor.constraint(equalToConstant: 104),
            cornerVineBottom.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: 6),
            cornerVineBottom.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            cornerVineTop.widthAnchor.constraint(equalToConstant: 96),
            cornerVineTop.heightAnchor.constraint(equalToConstant: 80),
            cornerVineTop.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: -14),
            cornerVineTop.topAnchor.constraint(equalTo: view.topAnchor, constant: -8),
        ])
    }

    private var swipeStart: CGPoint?
    private func installSwipe() {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(swipePanned(_:)))
        pan.delegate = self
        pan.cancelsTouchesInView = false
        contentContainer.addGestureRecognizer(pan)
    }

    @objc private func swipePanned(_ gesture: UIPanGestureRecognizer) {
        guard !transitioning else { return }
        let translation = gesture.translation(in: view)
        switch gesture.state {
        case .changed:
            if abs(translation.x) > abs(translation.y), abs(translation.x) > 6 {
                pageViews[page].transform = CGAffineTransform(
                    translationX: translation.x * 0.32, y: 0)
            }
        case .ended, .cancelled:
            let dx = translation.x
            let current = pageViews[page]
            UIView.animate(withDuration: 0.35, delay: 0, // beary-lint: allow
                           options: [.curveEaseOut]) {
                current.transform = .identity
            }
            if dx < -56, page < Self.pageCount - 1 {
                advanceFromSwipe()
            } else if dx > 56, page > 0, page < Self.pageCount - 1 {
                goToPage(page - 1)
            }
        default:
            break
        }
    }

    private func advanceFromSwipe() {
        if page == 0 {
            textView.resignFirstResponder()
            goToPage(1)
        } else if page == 1 {
            continueFromFillPage()
        } else if page == 2 {
            refreshTimelinePage()
            goToPage(3)
        } else if page == 3 {
            goToPage(4)
        }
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

    /// 分组卡照设置页：surface1 底、页面圆角 single、无描边。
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
        stack.spacing = 9 // beary-lint: allow
        scrollView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(
                equalTo: scrollView.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(
                equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -BearySpace.md),
            stack.centerXAnchor.constraint(equalTo: scrollView.frameLayoutGuide.centerXAnchor),
            stack.leadingAnchor.constraint(
                greaterThanOrEqualTo: scrollView.frameLayoutGuide.leadingAnchor,
                constant: BearySpace.lg),
            stack.trailingAnchor.constraint(
                lessThanOrEqualTo: scrollView.frameLayoutGuide.trailingAnchor,
                constant: -BearySpace.lg),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 480),
            stack.widthAnchor.constraint(
                equalTo: scrollView.frameLayoutGuide.widthAnchor,
                constant: -BearySpace.lg * 2).withPriority(.defaultHigh),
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
        _ = makePage(stack: buildDonePage())
    }

    private func registerRise(_ views: [UIView]) {
        riseGroups.append(views)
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
        chipRow.spacing = 9 // beary-lint: allow
        starterChips = chipRow.arrangedSubviews.compactMap { $0 as? UIButton }

        let cardStack = UIStackView(arrangedSubviews: [dateLabel, textView, chipRow])
        cardStack.translatesAutoresizingMaskIntoConstraints = false
        cardStack.axis = .vertical
        cardStack.alignment = .fill
        cardStack.spacing = BearySpace.md
        cardStack.setCustomSpacing(6, after: textView)
        card.addSubview(cardStack)
        card.addSubview(placeholderLabel)
        sproutView.translatesAutoresizingMaskIntoConstraints = false
        sproutView.isUserInteractionEnabled = false
        sproutView.isAccessibilityElement = false
        card.addSubview(sproutView)
        NSLayoutConstraint.activate([
            cardStack.topAnchor.constraint(equalTo: card.topAnchor, constant: BearySpace.cardInset),
            cardStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: BearySpace.cardInset),
            cardStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -BearySpace.cardInset),
            cardStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -BearySpace.cardInset),
            textView.heightAnchor.constraint(greaterThanOrEqualToConstant: 96),
            placeholderLabel.topAnchor.constraint(equalTo: textView.topAnchor),
            placeholderLabel.leadingAnchor.constraint(equalTo: textView.leadingAnchor),
            placeholderLabel.trailingAnchor.constraint(equalTo: textView.trailingAnchor),
            sproutView.widthAnchor.constraint(equalToConstant: 64),
            sproutView.heightAnchor.constraint(equalToConstant: 64),
            sproutView.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            sproutView.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -4),
        ])
        updateSprout(animated: false)

        let stack = UIStackView(arrangedSubviews: [title, subtitle, card])
        stack.setCustomSpacing(BearySpace.xxl, after: subtitle)
        registerRise([title, subtitle, card])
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
        // 编辑器 meta pill 现行规格（configureDisplay）：surface2 底、
        // 全圆、chipInsets、secondaryFont；选中态走 applySelected
        // 的 ink 底 bg 字，未选因卡面 surface1 保留 surface2 嵌块。
        BearyPillButton.configureDisplay(chip)
        // 999 全圆在本页不渲染（模拟器实证 chips 整枚消失），改最小高
        // 32 的半高 16，视觉同 meta pill。
        chip.layer.cornerRadius = 16 // beary-lint: allow（chip 最小高 32 半高）
        chip.titleLabel?.numberOfLines = 0
        chip.titleLabel?.lineBreakMode = .byWordWrapping
        applyChip(chip, selected: false)
        chip.heightAnchor.constraint(greaterThanOrEqualToConstant: 32).isActive = true // beary-lint: allow（编辑器 meta chip 最小高 32 同值）
    }

    private func applyChip(_ chip: UIButton, selected: Bool) {
        chip.backgroundColor = selected ? BearyColors.ink : BearyColors.surface2
        chip.setTitleColor(selected ? BearyColors.bg : BearyColors.ink, for: .normal)
        if selected {
            chip.accessibilityTraits.insert(.selected)
        } else {
            chip.accessibilityTraits.remove(.selected)
        }
    }

    private func updateSprout(animated: Bool = true) {
        let count = min(textView.text.trimmed.count, 40)
        let fraction = CGFloat(count) / 40
        let scale = 0.55 + fraction * 0.75
        let rotation = (-3 + fraction * 6) * .pi / 180
        let transform = CGAffineTransform(rotationAngle: rotation)
            .scaledBy(x: scale, y: scale)
        if animated, BearyMotion.animated(true) {
            UIView.animate(withDuration: 0.5, delay: 0, // beary-lint: allow
                           usingSpringWithDamping: 0.55, initialSpringVelocity: 0.4,
                           options: [.allowUserInteraction]) {
                self.sproutView.transform = transform
            }
        } else {
            sproutView.transform = transform
        }
    }

    @objc private func starterChipTapped(_ sender: UIButton) {
        guard let title = sender.title(for: .normal) else { return }
        // chip 文案带省略号，插入的是去掉省略号的开头，可继续改。
        let starter = title.replacingOccurrences(of: "…", with: "")
        if textView.text.trimmed.count < 6 {
            textView.text = starter
        } else if !textView.text.hasPrefix(starter) {
            textView.text = starter + textView.text.trimmed
        }
        selectedStarter = sender
        for chip in starterChips { applyChip(chip, selected: chip === sender) }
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
        updateSprout()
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
        previewLabel.font = BearyDynamicType.diaryBodyFont()
        previewLabel.adjustsFontForContentSizeCategory = true
        previewLabel.textColor = BearyColors.ink
        previewLabel.numberOfLines = 0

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
        photoButton.layer.cornerRadius = BearyCorners.single
        photoButton.backgroundColor = BearyColors.surface2
        photoButton.layer.cornerCurve = .continuous
        photoButton.clipsToBounds = true
        photoButton.imageView?.contentMode = .scaleAspectFill
        photoButton.accessibilityLabel = NSLocalizedString(
            "onboarding.plant.add_photo", comment: "")
        photoButton.addTarget(self, action: #selector(photoTapped), for: .touchUpInside)
        photoButton.bearyAddPressFeedback()
        photoTagLabel.translatesAutoresizingMaskIntoConstraints = false
        photoTagLabel.font = BearyDynamicType.captionSemiboldFont()
        photoTagLabel.adjustsFontForContentSizeCategory = true
        photoTagLabel.textColor = .white
        photoTagLabel.backgroundColor = BearyColors.imageScrim
        photoTagLabel.layer.cornerRadius = BearyCorners.small
        photoTagLabel.clipsToBounds = true
        photoTagLabel.textAlignment = .center
        // 空态照编辑器附件块：surface2 底 + 官方 icon_image_add 居中，
        // 不自画插画；选了照片后图标隐藏、照片铺满。
        photoIconView.translatesAutoresizingMaskIntoConstraints = false
        photoIconView.image = BearyIconImages.image(named: "icon_image_add", pointSize: 24)
        photoIconView.tintColor = BearyColors.gray
        photoIconView.contentMode = .scaleAspectFit
        photoIconView.isUserInteractionEnabled = false
        photoButton.addSubview(photoIconView)
        photoButton.addSubview(photoTagLabel)
        NSLayoutConstraint.activate([
            photoIconView.centerXAnchor.constraint(equalTo: photoButton.centerXAnchor),
            photoIconView.centerYAnchor.constraint(equalTo: photoButton.centerYAnchor, constant: -BearySpace.sm),
            photoIconView.widthAnchor.constraint(equalToConstant: 24),
            photoIconView.heightAnchor.constraint(equalToConstant: 24),
        ])
        NSLayoutConstraint.activate([
            photoButton.widthAnchor.constraint(equalToConstant: 104),
            photoButton.heightAnchor.constraint(equalToConstant: 88),
            photoTagLabel.leadingAnchor.constraint(equalTo: photoButton.leadingAnchor, constant: BearySpace.sm),
            photoTagLabel.bottomAnchor.constraint(equalTo: photoButton.bottomAnchor, constant: -BearySpace.sm),
            photoTagLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 20),
            photoTagLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 52),
            photoTagLabel.trailingAnchor.constraint(lessThanOrEqualTo: photoButton.trailingAnchor, constant: -BearySpace.sm),
        ])

        voiceButton.translatesAutoresizingMaskIntoConstraints = false
        // 语音行照编辑器/详情语音播放行：surface2 底、圆角 single、无描边。
        voiceButton.backgroundColor = BearyColors.surface2
        voiceButton.layer.cornerRadius = BearyCorners.single
        voiceButton.layer.cornerCurve = .continuous
        voiceButton.addTarget(self, action: #selector(voiceTapped), for: .touchUpInside)
        voiceButton.bearyAddPressFeedback()
        voiceWaveView.translatesAutoresizingMaskIntoConstraints = false
        voiceWaveView.isUserInteractionEnabled = false
        voiceTimeLabel.translatesAutoresizingMaskIntoConstraints = false
        voiceTimeLabel.font = BearyDynamicType.secondarySemiboldFont()
        voiceTimeLabel.adjustsFontForContentSizeCategory = true
        voiceTimeLabel.textColor = BearyColors.ink
        voiceTimeLabel.numberOfLines = 0
        voiceSubLabel.translatesAutoresizingMaskIntoConstraints = false
        voiceSubLabel.font = BearyDynamicType.captionFont()
        voiceSubLabel.adjustsFontForContentSizeCategory = true
        voiceSubLabel.textColor = BearyColors.gray
        voiceSubLabel.numberOfLines = 0
        let voiceTextStack = UIStackView(arrangedSubviews: [voiceTimeLabel, voiceSubLabel])
        voiceTextStack.translatesAutoresizingMaskIntoConstraints = false
        voiceTextStack.axis = .vertical
        voiceTextStack.alignment = .leading
        voiceTextStack.isUserInteractionEnabled = false
        voiceButton.addSubview(voiceWaveView)
        voiceButton.addSubview(voiceTextStack)
        NSLayoutConstraint.activate([
            voiceButton.heightAnchor.constraint(equalToConstant: 88),
            voiceWaveView.leadingAnchor.constraint(equalTo: voiceButton.leadingAnchor, constant: BearySpace.lg),
            voiceWaveView.centerYAnchor.constraint(equalTo: voiceButton.centerYAnchor),
            voiceWaveView.widthAnchor.constraint(equalToConstant: 46),
            voiceWaveView.heightAnchor.constraint(equalToConstant: 30),
            voiceTextStack.leadingAnchor.constraint(equalTo: voiceWaveView.trailingAnchor, constant: BearySpace.md),
            voiceTextStack.centerYAnchor.constraint(equalTo: voiceButton.centerYAnchor),
            voiceTextStack.trailingAnchor.constraint(lessThanOrEqualTo: voiceButton.trailingAnchor, constant: -BearySpace.md),
        ])

        let mediaRow = UIStackView(arrangedSubviews: [photoButton, voiceButton])
        mediaRow.translatesAutoresizingMaskIntoConstraints = false
        mediaRow.axis = .horizontal
        mediaRow.alignment = .fill
        mediaRow.spacing = BearySpace.md

        let footnote = makeSubtitle("onboarding.plant.meta_footnote")
        footnote.font = BearyDynamicType.captionFont()

        let cardStack = UIStackView(arrangedSubviews: [
            previewLabel, chipScroll, mediaRow, footnote,
        ])
        cardStack.translatesAutoresizingMaskIntoConstraints = false
        cardStack.axis = .vertical
        cardStack.alignment = .fill
        cardStack.spacing = BearySpace.lg
        cardStack.setCustomSpacing(BearySpace.lg, after: mediaRow)
        card.addSubview(cardStack)
        NSLayoutConstraint.activate([
            cardStack.topAnchor.constraint(equalTo: card.topAnchor, constant: BearySpace.cardInset),
            cardStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: BearySpace.cardInset),
            cardStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -BearySpace.cardInset),
            cardStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -BearySpace.cardInset),
        ])

        let stack = UIStackView(arrangedSubviews: [title, subtitle, card])
        stack.setCustomSpacing(BearySpace.xxl, after: subtitle)
        registerRise([title, subtitle, card])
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
        let deviceDesc = makeRowDesc("onboarding.plant.desc_saved")
        savedLabel.translatesAutoresizingMaskIntoConstraints = false
        savedLabel.font = BearyDynamicType.secondarySemiboldFont()
        savedLabel.adjustsFontForContentSizeCategory = true
        savedLabel.textColor = BearyColors.gray
        savedLabel.numberOfLines = 0
        let deviceRow = makeRow([makeRowText(deviceTitle, deviceDesc),
                                 BearySettingsUI.makeRowSpacer(), savedLabel])

        let iCloudTitle = makeRowTitle(
            NSLocalizedString("settings.icloud_sync.title", comment: ""))
        let iCloudDesc = makeRowDesc("onboarding.plant.desc_icloud")
        iCloudSwitch.translatesAutoresizingMaskIntoConstraints = false
        BearySwitchStyle.apply(to: iCloudSwitch)
        iCloudSwitch.accessibilityLabel = iCloudTitle.text
        iCloudSwitch.addTarget(self, action: #selector(iCloudSwitchChanged(_:)), for: .valueChanged)
        iCloudTitle.accessibilityLabel = iCloudTitle.text
        let iCloudRow = makeRow([makeRowText(iCloudTitle, iCloudDesc),
                                 BearySettingsUI.makeRowSpacer(), iCloudSwitch])

        let lanTitle = makeRowTitle(
            NSLocalizedString("settings.lan_sync.title", comment: ""))
        let lanDesc = makeRowDesc("onboarding.plant.desc_lan")
        lanSwitch.translatesAutoresizingMaskIntoConstraints = false
        BearySwitchStyle.apply(to: lanSwitch)
        lanSwitch.accessibilityLabel = lanTitle.text
        lanSwitch.addTarget(self, action: #selector(lanSwitchChanged(_:)), for: .valueChanged)
        let lanRow = makeRow([makeRowText(lanTitle, lanDesc),
                              BearySettingsUI.makeRowSpacer(), lanSwitch])

        let importTitle = makeRowTitle(
            NSLocalizedString("onboarding.plant.import_row", comment: ""))
        let chevron = BearySettingsUI.makeRowChevron()
        importChevron = chevron
        let importRow = BearyHit44Button(type: .custom)
        importRow.translatesAutoresizingMaskIntoConstraints = false
        importRow.accessibilityLabel = importTitle.text
        importRow.addTarget(self, action: #selector(importRowTapped), for: .touchUpInside)
        importRow.bearyAddPressFeedback()
        let importContent = makeRow([importTitle, BearySettingsUI.makeRowSpacer(), chevron])
        importContent.isUserInteractionEnabled = false
        importRow.addSubview(importContent)
        NSLayoutConstraint.activate([
            importContent.topAnchor.constraint(equalTo: importRow.topAnchor),
            importContent.leadingAnchor.constraint(equalTo: importRow.leadingAnchor),
            importContent.trailingAnchor.constraint(equalTo: importRow.trailingAnchor),
            importContent.bottomAnchor.constraint(equalTo: importRow.bottomAnchor),
        ])

        let fileOption = makeImportOption("onboarding.plant.import_file",
                                          "onboarding.plant.import_file_detail")
        let appOption = makeImportOption("onboarding.plant.import_app",
                                         "onboarding.plant.import_app_detail")
        let options = UIStackView(arrangedSubviews: [
            BearyDividerView.make(), fileOption,
            BearyDividerView.make(), appOption,
        ])
        options.translatesAutoresizingMaskIntoConstraints = false
        options.axis = .vertical
        options.alignment = .fill
        options.isHidden = true
        importOptionsStack = options

        let cardStack = UIStackView(arrangedSubviews: [
            deviceRow, BearyDividerView.make(), iCloudRow,
            BearyDividerView.make(), lanRow,
            BearyDividerView.make(), importRow, options,
        ])
        cardStack.translatesAutoresizingMaskIntoConstraints = false
        cardStack.axis = .vertical
        cardStack.alignment = .fill
        cardStack.spacing = 0
        card.addSubview(cardStack)
        NSLayoutConstraint.activate([
            cardStack.topAnchor.constraint(equalTo: card.topAnchor, constant: 6),
            cardStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: BearySpace.cardInset),
            cardStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -BearySpace.cardInset),
            cardStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -6),
        ])

        syncNoteLabel.translatesAutoresizingMaskIntoConstraints = false
        syncNoteLabel.font = BearyDynamicType.captionFont()
        syncNoteLabel.adjustsFontForContentSizeCategory = true
        syncNoteLabel.textColor = BearyColors.gray
        syncNoteLabel.numberOfLines = 0
        syncNoteLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 21).isActive = true

        let stack = UIStackView(arrangedSubviews: [title, subtitle, card, syncNoteLabel])
        stack.setCustomSpacing(BearySpace.xxl, after: subtitle)
        stack.setCustomSpacing(BearySpace.lg, after: card)
        registerRise([title, subtitle, card, syncNoteLabel])
        return stack
    }

    private func makeRowDesc(_ key: String) -> UILabel {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.text = NSLocalizedString(key, comment: "")
        label.font = BearyDynamicType.captionFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.gray
        label.numberOfLines = 0
        return label
    }

    private func makeRowText(_ title: UILabel, _ desc: UILabel) -> UIStackView {
        let stack = UIStackView(arrangedSubviews: [title, desc])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.alignment = .leading
        stack.spacing = 3 // beary-lint: allow
        return stack
    }

    private func makeImportOption(_ titleKey: String, _ detailKey: String) -> UIButton {
        let button = BearyHit44Button(type: .custom)
        button.translatesAutoresizingMaskIntoConstraints = false
        let title = makeRowTitle(NSLocalizedString(titleKey, comment: ""))
        title.font = BearyDynamicType.secondarySemiboldFont()
        let detail = makeRowDesc(detailKey)
        let row = makeRow([title, BearySettingsUI.makeRowSpacer(), detail])
        row.isUserInteractionEnabled = false
        button.addSubview(row)
        button.accessibilityLabel = title.text
        button.addTarget(self, action: #selector(importTapped), for: .touchUpInside)
        button.bearyAddPressFeedback()
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: button.topAnchor),
            row.leadingAnchor.constraint(equalTo: button.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: button.trailingAnchor),
            row.bottomAnchor.constraint(equalTo: button.bottomAnchor),
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 48),
        ])
        return button
    }

    @objc private func importRowTapped() {
        importExpanded.toggle()
        let options = importOptionsStack
        UIView.animate(withDuration: 0.38, delay: 0, // beary-lint: allow
                       options: [.curveEaseOut]) {
            options?.isHidden = !self.importExpanded
            self.importChevron?.transform = self.importExpanded
                ? CGAffineTransform(rotationAngle: .pi / 2) : .identity
            self.view.layoutIfNeeded()
        }
    }

    private func updateSyncNote() {
        var names: [String] = []
        if iCloudSwitch.isOn {
            names.append(NSLocalizedString("settings.icloud_sync.title", comment: ""))
        }
        if lanSwitch.isOn {
            names.append(NSLocalizedString("settings.lan_sync.title", comment: ""))
        }
        if names.isEmpty {
            syncNoteLabel.text = NSLocalizedString(
                "onboarding.plant.sync_note_off", comment: "")
        } else {
            syncNoteLabel.text = String(
                format: NSLocalizedString("onboarding.plant.sync_note_on_format", comment: ""),
                names.joined(separator: NSLocalizedString(
                    "onboarding.plant.sync_note_joiner", comment: "")))
        }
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
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: 64).isActive = true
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
        timelineBodyLabel.font = BearyDynamicType.diaryBodyFont()
        timelineBodyLabel.adjustsFontForContentSizeCategory = true
        timelineBodyLabel.textColor = BearyColors.ink
        timelineBodyLabel.numberOfLines = 0

        let plusCard = BearyHit44Button(type: .custom)
        plusCard.translatesAutoresizingMaskIntoConstraints = false
        // Plus 嵌块照 surface2 嵌块口径（卡内不染色，避米色感）；
        // 橙只留皇冠/Plus 字/选中描边与勾，圆角 single 不用价格卡 25。
        plusCard.backgroundColor = BearyColors.surface2
        plusCard.layer.cornerRadius = BearyCorners.single
        plusCard.layer.cornerCurve = .continuous
        plusCard.layer.borderWidth = 1.5
        plusCard.layer.borderColor = UIColor.clear.cgColor
        plusCard.addTarget(self, action: #selector(plusCardTapped), for: .touchUpInside)
        plusCard.bearyAddPressFeedback()
        plusCardButton = plusCard
        let plusTitle = UILabel()
        plusTitle.translatesAutoresizingMaskIntoConstraints = false
        plusTitle.font = BearyDynamicType.secondarySemiboldFont()
        plusTitle.adjustsFontForContentSizeCategory = true
        plusTitle.textColor = BearyColors.ink
        plusTitle.numberOfLines = 0
        let plusFull = NSLocalizedString("onboarding.plant.plus_card_title", comment: "")
        let plusAttr = NSMutableAttributedString(string: plusFull)
        if let range = plusFull.range(of: "Plus") {
            plusAttr.addAttribute(.foregroundColor, value: BearyColors.deepOrangeText,
                                  range: NSRange(range, in: plusFull))
        }
        plusTitle.attributedText = plusAttr
        plusCard.accessibilityLabel = plusFull
        let plusDetail = makeSubtitle("onboarding.plant.plus_card_detail")
        plusDetail.font = BearyDynamicType.captionFont()
        let crown = BearyCrownView.makeStaticImageView()
        crown.translatesAutoresizingMaskIntoConstraints = false
        crown.isUserInteractionEnabled = false
        let plusTitleRow = UIStackView(arrangedSubviews: [crown, plusTitle])
        plusTitleRow.translatesAutoresizingMaskIntoConstraints = false
        plusTitleRow.axis = .horizontal
        plusTitleRow.alignment = .center
        plusTitleRow.spacing = BearySpace.sm
        crown.widthAnchor.constraint(equalToConstant: 20).isActive = true
        crown.heightAnchor.constraint(equalToConstant: 20).isActive = true
        let plusStack = UIStackView(arrangedSubviews: [plusTitleRow, plusDetail])
        plusStack.translatesAutoresizingMaskIntoConstraints = false
        plusStack.axis = .vertical
        plusStack.alignment = .fill
        plusStack.spacing = BearySpace.xs
        plusStack.isUserInteractionEnabled = false
        plusCard.addSubview(plusStack)
        let check = UILabel()
        check.translatesAutoresizingMaskIntoConstraints = false
        check.backgroundColor = BearyColors.orange
        check.layer.cornerRadius = 12 // beary-lint: allow（24 圆半高）
        check.clipsToBounds = true
        let checkIcon = UIImageView(image: BearyIconImages.image(named: "icon_check", pointSize: 14))
        checkIcon.translatesAutoresizingMaskIntoConstraints = false
        checkIcon.tintColor = BearyColors.onBrand
        checkIcon.contentMode = .scaleAspectFit
        checkIcon.isUserInteractionEnabled = false
        check.addSubview(checkIcon)
        NSLayoutConstraint.activate([
            checkIcon.centerXAnchor.constraint(equalTo: check.centerXAnchor),
            checkIcon.centerYAnchor.constraint(equalTo: check.centerYAnchor),
            checkIcon.widthAnchor.constraint(equalToConstant: 14),
            checkIcon.heightAnchor.constraint(equalToConstant: 14),
        ])
        check.transform = CGAffineTransform(scaleX: 0.01, y: 0.01)
        check.isUserInteractionEnabled = false
        plusCard.addSubview(check)
        plusCheckLabel = check
        NSLayoutConstraint.activate([
            plusStack.topAnchor.constraint(equalTo: plusCard.topAnchor, constant: BearySpace.cardInset),
            plusStack.leadingAnchor.constraint(equalTo: plusCard.leadingAnchor, constant: BearySpace.cardInset),
            plusStack.trailingAnchor.constraint(equalTo: plusCard.trailingAnchor, constant: -BearySpace.cardInset),
            plusStack.bottomAnchor.constraint(equalTo: plusCard.bottomAnchor, constant: -BearySpace.cardInset),
            check.widthAnchor.constraint(equalToConstant: 24),
            check.heightAnchor.constraint(equalToConstant: 24),
            check.topAnchor.constraint(equalTo: plusCard.topAnchor, constant: 14),
            check.trailingAnchor.constraint(equalTo: plusCard.trailingAnchor, constant: -14),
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
        cardStack.setCustomSpacing(9, after: timelineMetaLabel)
        cardStack.setCustomSpacing(BearySpace.lg, after: timelineBodyLabel)
        cardStack.setCustomSpacing(BearySpace.lg, after: plusCard)
        cardStack.setCustomSpacing(5, after: freeLine)
        card.addSubview(cardStack)
        NSLayoutConstraint.activate([
            cardStack.topAnchor.constraint(equalTo: card.topAnchor, constant: BearySpace.cardInset),
            cardStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: BearySpace.cardInset),
            cardStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -BearySpace.cardInset),
            cardStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -BearySpace.cardInset),
        ])

        let stack = UIStackView(arrangedSubviews: [
            timelineTitleLabel, timelineSubtitleLabel, card,
        ])
        stack.setCustomSpacing(BearySpace.xxl, after: timelineSubtitleLabel)
        registerRise([timelineTitleLabel, timelineSubtitleLabel, card])
        return stack
    }

    @objc private func plusCardTapped() {
        plusSelected.toggle()
        plusCardButton?.layer.borderColor = (plusSelected
            ? BearyColors.orange : UIColor.clear).cgColor
        if plusSelected {
            plusCardButton?.accessibilityTraits.insert(.selected)
        } else {
            plusCardButton?.accessibilityTraits.remove(.selected)
        }
        UIView.animate(withDuration: 0.3, delay: 0, // beary-lint: allow
                       usingSpringWithDamping: 0.55, initialSpringVelocity: 0.4,
                       options: [.allowUserInteraction]) {
            self.plusCheckLabel?.transform = self.plusSelected
                ? .identity : CGAffineTransform(scaleX: 0.01, y: 0.01)
        }
    }

    // 完成页：时间线卡 + 热力格（空间第 5 屏）。
    private func buildDonePage() -> UIStackView {
        let title = makeTitle("onboarding.plant.title_done")
        let subtitle = makeSubtitle("onboarding.plant.subtitle_done")
        doneDateLabel.translatesAutoresizingMaskIntoConstraints = false
        doneDateLabel.font = BearyDynamicType.daySectionHeaderFont()
        doneDateLabel.adjustsFontForContentSizeCategory = true
        doneDateLabel.textColor = BearyColors.ink
        doneDateLabel.numberOfLines = 0
        let card = makeCard()
        doneMetaLabel.translatesAutoresizingMaskIntoConstraints = false
        doneMetaLabel.font = BearyDynamicType.captionFont()
        doneMetaLabel.adjustsFontForContentSizeCategory = true
        doneMetaLabel.textColor = BearyColors.gray
        doneMetaLabel.numberOfLines = 0
        doneBodyLabel.translatesAutoresizingMaskIntoConstraints = false
        doneBodyLabel.font = BearyDynamicType.diaryBodyFont()
        doneBodyLabel.adjustsFontForContentSizeCategory = true
        doneBodyLabel.textColor = BearyColors.ink
        doneBodyLabel.numberOfLines = 0
        let cardStack = UIStackView(arrangedSubviews: [doneMetaLabel, doneBodyLabel])
        cardStack.translatesAutoresizingMaskIntoConstraints = false
        cardStack.axis = .vertical
        cardStack.alignment = .fill
        cardStack.spacing = 9 // beary-lint: allow
        card.addSubview(cardStack)
        NSLayoutConstraint.activate([
            cardStack.topAnchor.constraint(equalTo: card.topAnchor, constant: BearySpace.cardInset),
            cardStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: BearySpace.cardInset),
            cardStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -BearySpace.cardInset),
            cardStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -BearySpace.cardInset),
        ])
        let heat = BearyPlantHeatView()
        heat.translatesAutoresizingMaskIntoConstraints = false
        heat.isAccessibilityElement = false
        heat.heightAnchor.constraint(equalToConstant: 24).isActive = true
        let stack = UIStackView(arrangedSubviews: [title, subtitle, doneDateLabel, card, heat])
        stack.setCustomSpacing(6, after: subtitle)
        stack.setCustomSpacing(14, after: doneDateLabel)
        stack.setCustomSpacing(BearySpace.xxl, after: card)
        registerRise([title, subtitle, card])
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
        updateSprout(animated: false)
        refreshStorePage()
        updateSyncNote()
        refreshTimelinePage()
        refreshDonePage()
    }

    /// 草稿恢复的正文（restoreDraft 先填，buildPages 后回填输入框）。
    private var restoredText: String {
        get { restoredTextStorage }
        set { restoredTextStorage = newValue }
    }

    private func refreshChips() {
        dateChip.setTitle(BearyLocalizedDate.slashDateString(from: selectedDate), for: .normal)
        applyChip(dateChip, selected: true)
        if let weatherKey = weatherKey, let name = BearyText.weatherNames[weatherKey] {
            weatherChip.setTitle(name, for: .normal)
            applyChip(weatherChip, selected: true)
        } else {
            weatherChip.setTitle(
                NSLocalizedString("timeline.composer.add_weather", comment: ""), for: .normal)
            applyChip(weatherChip, selected: false)
        }
        let place = location?.name ?? location?.city ?? location?.district
        if let place = place, !place.trimmed.isEmpty {
            locationChip.setTitle(place, for: .normal)
            applyChip(locationChip, selected: true)
        } else {
            locationChip.setTitle(
                NSLocalizedString("onboarding.plant.add_location", comment: ""), for: .normal)
            applyChip(locationChip, selected: false)
        }
        if tags.isEmpty {
            tagChip.setTitle(
                NSLocalizedString("timeline.composer.add_tag", comment: ""), for: .normal)
            applyChip(tagChip, selected: false)
        } else {
            tagChip.setTitle(tags.joined(separator: " "), for: .normal)
            applyChip(tagChip, selected: true)
        }
    }

    private func refreshPhotoButton() {
        if let photoKey = photoKey,
           let url = BearyCloudKitSync.localMediaFileURL(forKey: photoKey),
           let image = UIImage(contentsOfFile: url.path) {
            photoButton.setBackgroundImage(image, for: .normal)
            photoIconView.isHidden = true
            photoTagLabel.text = "  " + NSLocalizedString(
                "onboarding.plant.photo_added", comment: "") + "  "
            photoTagLabel.isHidden = false
            photoButton.accessibilityLabel = NSLocalizedString(
                "onboarding.plant.remove_photo", comment: "")
        } else {
            photoButton.setBackgroundImage(nil, for: .normal)
            photoIconView.isHidden = false
            photoTagLabel.text = "  " + NSLocalizedString(
                "onboarding.plant.add_photo", comment: "") + "  "
            photoTagLabel.isHidden = false
            photoButton.accessibilityLabel = NSLocalizedString(
                "onboarding.plant.add_photo", comment: "")
        }
    }

    private func refreshVoiceButton() {
        voiceButton.setTitle(nil, for: .normal)
        if isRecording {
            voiceTimeLabel.text = NSLocalizedString(
                "onboarding.plant.recording", comment: "")
            voiceSubLabel.text = NSLocalizedString(
                "onboarding.plant.voice_recording_sub", comment: "")
            voiceWaveView.isRecording = true
        } else if let voiceDuration = voiceDuration, voiceId != nil {
            voiceTimeLabel.text = BearyVoiceStore.formattedRecordingTime(
                TimeInterval(voiceDuration))
            voiceSubLabel.text = NSLocalizedString(
                "onboarding.plant.voice_done_sub", comment: "")
            voiceWaveView.isRecording = false
            voiceButton.accessibilityLabel = NSLocalizedString(
                "onboarding.plant.remove_voice", comment: "")
        } else {
            voiceTimeLabel.text = NSLocalizedString(
                "onboarding.plant.record_voice", comment: "")
            voiceSubLabel.text = NSLocalizedString(
                "onboarding.plant.voice_sub", comment: "")
            voiceWaveView.isRecording = false
            voiceButton.accessibilityLabel = NSLocalizedString(
                "onboarding.plant.record_voice", comment: "")
        }
    }

    private func refreshStorePage() {
        if savedEntryId != nil {
            savedLabel.text = NSLocalizedString(
                "onboarding.plant.saved", comment: "")
            savedLabel.textColor = BearyColors.ink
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
        refreshDonePage()
    }

    private func refreshDonePage() {
        doneDateLabel.text = BearyLocalizedDate.slashDateWeekdayString(from: selectedDate)
        doneMetaLabel.text = timelineMetaLabel.text
        doneBodyLabel.text = previewText()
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
        } else if page == 3 {
            refreshDonePage()
            goToPage(4)
        } else if page == 4 {
            finish(openPlus: false)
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
        // 跳过照空间去第 4 页：写了的先真存，存不下不走。
        guard saveEntryIfNeeded() else {
            showSaveFailed()
            return
        }
        if page < 3 {
            refreshTimelinePage()
            goToPage(3)
        } else if page == 3 {
            refreshDonePage()
            goToPage(4)
        }
    }

    @objc private func trialTapped() {
        guard !transitioning else { return }
        finish(openPlus: true)
    }

    @objc private func freeTapped() {
        guard !transitioning else { return }
        refreshDonePage()
        goToPage(4)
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
        updateSyncNote()
    }

    @objc private func lanSwitchChanged(_ sender: UISwitch) {
        BearyLANSyncEnabled.setEnabled(sender.isOn)
        if !sender.isOn {
            BearySyncRouter.stopLANTransport(
                for: BearySampleDiaries.guestAccountId)
        }
        BearyEntrySync.shared.kickForCurrentUser()
        updateSyncNote()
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

// MARK: - 藤蔓转场（canopy：wash + 主藤 + 分枝 + 110 叶 + 14 花）

extension BearyPlantOnboardingViewController {

    private enum GardenTiming {
        static let growEnd: CFTimeInterval = 0.97
        static let hold: CFTimeInterval = 0.11
        static let revealEnd: CFTimeInterval = 0.77
    }

    private func buildGarden() {
        gardenLayer.opacity = 0
        washLayer.opacity = 0
        gardenLayer.addSublayer(washLayer)
        view.layer.addSublayer(gardenLayer)
    }

    private struct PlantRNG {
        var state: UInt32
        mutating func next() -> Double {
            state &+= 0x6D2B79F5
            var t = state
            t = (t ^ (t >> 15)) &* (t | 1)
            t ^= t &+ ((t ^ (t >> 7)) &* (t | 61))
            return Double(t ^ (t >> 14)) / 4294967296.0
        }
        mutating func range(_ low: Double, _ high: Double) -> Double {
            low + next() * (high - low)
        }
    }

    private func designPoint(_ x: Double, _ y: Double, scale: CGFloat,
                             offset: CGPoint) -> CGPoint {
        CGPoint(x: offset.x + CGFloat(x) * scale, y: offset.y + CGFloat(y) * scale)
    }

    /// 按 400×800 设计坐标 slice 映射重建 canopy（静止隐藏，转场才显）。
    private func rebuildGardenPaths() {
        gardenBounds = view.bounds
        gardenLayer.frame = view.bounds
        gardenLayer.sublayers?.forEach { $0.removeFromSuperlayer() }
        branchLayers = []
        leafLayers = []
        flowerLayers = []
        let bounds = view.bounds
        guard bounds.width > 0, bounds.height > 0 else { return }
        let scale = max(bounds.width / 400, bounds.height / 800)
        let offset = CGPoint(x: (bounds.width - 400 * scale) / 2,
                             y: (bounds.height - 800 * scale) / 2)
        var rng = PlantRNG(state: 20261222)

        washLayer.frame = bounds
        washLayer.contents = BearyPlantPalette.washImage(size: bounds.size)?.cgImage
        washLayer.opacity = 0
        gardenLayer.addSublayer(washLayer)

        // 主藤闭合环：绕边波浪一周，宽 6，#1F7A45。
        stemLayer = CAShapeLayer()
        stemLayer.frame = bounds
        let stem = UIBezierPath()
        let ring: [(Double, Double)] = [
            (24, 776), (110, 758), (200, 780), (292, 760), (376, 776),
            (382, 640), (364, 520), (384, 400), (366, 272), (380, 128),
            (374, 24), (288, 40), (198, 20), (108, 42), (26, 24),
            (18, 150), (36, 286), (16, 420), (34, 548), (20, 668),
        ]
        for (index, point) in ring.enumerated() {
            let mapped = designPoint(point.0, point.1, scale: scale, offset: offset)
            if index == 0 { stem.move(to: mapped) } else { stem.addLine(to: mapped) }
        }
        stem.close()
        stemLayer.path = stem.cgPath
        stemLayer.fillColor = UIColor.clear.cgColor
        stemLayer.strokeColor = BearyPlantPalette.hex(0x1F7A45).cgColor
        stemLayer.lineWidth = 6 * scale
        stemLayer.lineCap = .round
        stemLayer.lineJoin = .round
        stemLayer.strokeEnd = 0
        gardenLayer.addSublayer(stemLayer)

        // 14 分枝：从周界伸向中心，宽 3.6。
        for index in 0..<14 {
            let angle = Double(index) / 14 * .pi * 2 + rng.range(-0.12, 0.12)
            let startX = 200 + cos(angle) * rng.range(178, 198)
            let startY = 400 + sin(angle) * rng.range(360, 392)
            let reach = rng.range(0.42, 0.68)
            let endX = startX + (200 - startX) * reach
            let endY = startY + (400 - startY) * reach
            let controlX = (startX + endX) / 2 + rng.range(-34, 34)
            let controlY = (startY + endY) / 2 + rng.range(-34, 34)
            let path = UIBezierPath()
            path.move(to: designPoint(startX, startY, scale: scale, offset: offset))
            path.addQuadCurve(
                to: designPoint(endX, endY, scale: scale, offset: offset),
                controlPoint: designPoint(controlX, controlY, scale: scale, offset: offset))
            let branch = CAShapeLayer()
            branch.frame = bounds
            branch.path = path.cgPath
            branch.fillColor = UIColor.clear.cgColor
            branch.strokeColor = BearyPlantPalette.hex(0x27854F).cgColor
            branch.lineWidth = 3.6 * scale
            branch.lineCap = .round
            branch.strokeEnd = 0
            gardenLayer.addSublayer(branch)
            branchLayers.append((branch, Double(index) / 13))
        }

        // 110 大叶：44 周界 + 66 内格（6×11），尺寸 66–132，7 种绿。
        let greens: [UInt32] = [0x2F9E5F, 0x27854F, 0x1D7040, 0x3CB36B,
                                0x57C47E, 0x256F45, 0x2B8A52]
        var leafSpecs: [(x: Double, y: Double)] = []
        for index in 0..<44 {
            let t = Double(index) / 44
            let perimeter = t * 2400
            var x = 0.0
            var y = 0.0
            if perimeter < 400 { x = perimeter; y = rng.range(-10, 26) }
            else if perimeter < 1200 { x = 400 - rng.range(-10, 26); y = perimeter - 400 }
            else if perimeter < 1600 { x = 1600 - perimeter; y = 800 - rng.range(-10, 26) }
            else { x = rng.range(-10, 26); y = 2400 - perimeter }
            leafSpecs.append((x + rng.range(-16, 16), y + rng.range(-16, 16)))
        }
        for row in 0..<11 {
            for column in 0..<6 {
                leafSpecs.append((
                    34 + Double(column) * 66.4 + rng.range(-20, 20),
                    42 + Double(row) * 71.6 + rng.range(-20, 20)))
            }
        }
        for spec in leafSpecs {
            let size = rng.range(66, 132)
            let rotation = rng.range(0, .pi * 2)
            let color = greens[Int(rng.next() * 7) % 7]
            let layer = CALayer()
            let side = CGFloat(size) * scale
            layer.bounds = CGRect(x: 0, y: 0, width: side, height: side)
            layer.position = designPoint(spec.x, spec.y, scale: scale, offset: offset)
            layer.contents = BearyPlantPalette.leafImage(
                size: side, color: BearyPlantPalette.hex(color))?.cgImage
            layer.opacity = 0
            layer.transform = CATransform3DMakeRotation(CGFloat(rotation), 0, 0, 1)
            layer.setValue(0.001, forKeyPath: "transform.scale")
            let edgeDistance = min(spec.x, 400 - spec.x, spec.y, 800 - spec.y)
            let edge = min(1, max(0, edgeDistance / 200))
            gardenLayer.addSublayer(layer)
            leafLayers.append((layer, edge, rng.next(), rotation))
        }

        // 14 花：26–48，粉/橙瓣 + 黄心。
        for _ in 0..<14 {
            let x = rng.range(28, 372)
            let y = rng.range(36, 764)
            let size = rng.range(26, 48)
            let pink = rng.next() > 0.45
            let layer = CALayer()
            let side = CGFloat(size) * scale
            layer.bounds = CGRect(x: 0, y: 0, width: side, height: side)
            layer.position = designPoint(x, y, scale: scale, offset: offset)
            layer.contents = BearyPlantPalette.flowerImage(
                size: side,
                petal: BearyPlantPalette.hex(pink ? 0xF6A5C0 : 0xFB923C))?.cgImage
            layer.opacity = 0
            layer.setValue(0.001, forKeyPath: "transform.scale")
            let edgeDistance = min(x, 400 - x, y, 800 - y)
            let edge = min(1, max(0, edgeDistance / 200))
            gardenLayer.addSublayer(layer)
            flowerLayers.append((layer, edge, rng.next()))
        }
        gardenLayer.opacity = 0
    }

    private func showPage(_ index: Int, animated: Bool) {
        page = index
        for (offset, pageView) in pageViews.enumerated() {
            pageView.isHidden = offset != index
            pageView.alpha = 1
            pageView.transform = .identity
        }
        backButton.isHidden = index == 0 || index == Self.pageCount - 1
        skipButton.isHidden = index >= 3
        primaryButton.isHidden = index == 3
        primaryButton.setTitle(NSLocalizedString(
            index == Self.pageCount - 1
                ? "onboarding.plant.enter_timeline"
                : "onboarding.plant.continue", comment: ""), for: .normal)
        trialButton.isHidden = index != 3
        freeButton.isHidden = index != 3
        let progressIndex = min(index, 3)
        progressView.currentPage = progressIndex
        progressView.accessibilityLabel = String(
            format: NSLocalizedString("onboarding.plant.page_format", comment: ""),
            progressIndex + 1, 4)
        if animated, index < riseGroups.count, BearyMotion.animated(true) {
            let delays: [TimeInterval] = [0.02, 0.08, 0.16, 0.22]
            for (offset, item) in riseGroups[index].enumerated() {
                item.alpha = 0
                item.transform = CGAffineTransform(translationX: 0, y: 16)
                UIView.animate(withDuration: 0.55, // beary-lint: allow
                               delay: delays[min(offset, delays.count - 1)],
                               options: [.curveEaseOut, .allowUserInteraction]) {
                    item.alpha = 1
                    item.transform = .identity
                }
            }
        }
        if animated, UIAccessibility.isVoiceOverRunning,
           index < pageTitleLabels.count {
            UIAccessibility.post(
                notification: .screenChanged, argument: pageTitleLabels[index])
        }
    }

    private func setTransitionLocked(_ locked: Bool) {
        primaryButton.isEnabled = !locked
        trialButton.isEnabled = !locked
        freeButton.isEnabled = !locked
        backButton.isEnabled = !locked
        skipButton.isEnabled = !locked
        contentContainer.isUserInteractionEnabled = !locked
    }

    private func goToPage(_ index: Int) {
        guard !transitioning, index != page,
              index >= 0, index < Self.pageCount else { return }
        // 减动效：140ms 淡出 + 200ms 淡入交叉，不建 canopy 动画。
        guard BearyMotion.animated(true) else {
            transitioning = true
            setTransitionLocked(true)
            UIView.animate(withDuration: 0.14, delay: 0, // beary-lint: allow
                           options: [.curveEaseOut]) {
                self.pageViews[self.page].alpha = 0
            } completion: { _ in
                self.showPage(index, animated: true)
                self.pageViews[index].alpha = 0
                UIView.animate(withDuration: 0.2, delay: 0, // beary-lint: allow
                               options: [.curveEaseOut]) {
                    self.pageViews[index].alpha = 1
                } completion: { _ in
                    self.transitioning = false
                    self.setTransitionLocked(false)
                }
            }
            return
        }
        transitioning = true
        setTransitionLocked(true)
        textView.resignFirstResponder()
        rebuildGardenPaths()
        let now = CACurrentMediaTime()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gardenLayer.opacity = 1
        CATransaction.commit()

        // 生长：wash 先漫、主藤绕边、分枝伸、叶边缘先长中心后长、花后开。
        addAnimation(to: washLayer, keyPath: "opacity", from: 0, to: 1,
                     begin: now + 0.14, duration: 0.52,
                     timing: CAMediaTimingFunction(name: .easeOut))
        addAnimation(to: stemLayer, keyPath: "strokeEnd", from: 0, to: 1,
                     begin: now, duration: 0.9,
                     timing: CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1))
        for branch in branchLayers {
            addAnimation(to: branch.layer, keyPath: "strokeEnd", from: 0, to: 1,
                         begin: now + 0.075 + branch.order * 0.108, duration: 0.56,
                         timing: CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1))
        }
        let leafTiming = CAMediaTimingFunction(controlPoints: 0.34, 1.45, 0.64, 1)
        for leaf in leafLayers {
            let begin = now + leaf.edge * 0.33 + leaf.jitter * 0.09
            addKeyAnimation(to: leaf.layer, keyPath: "transform.scale",
                            values: [0.001, 1.06, 1], keyTimes: [0, 0.72, 1],
                            begin: begin, duration: 0.46, timing: leafTiming)
            addKeyAnimation(to: leaf.layer, keyPath: "transform.rotation.z",
                            values: [leaf.rotation - 0.454, leaf.rotation + 0.07, leaf.rotation],
                            keyTimes: [0, 0.72, 1],
                            begin: begin, duration: 0.46, timing: leafTiming)
            addAnimation(to: leaf.layer, keyPath: "opacity", from: 0, to: 1,
                         begin: begin, duration: 0.18,
                         timing: CAMediaTimingFunction(name: .easeOut))
        }
        for flower in flowerLayers {
            let begin = now + 0.43 + flower.jitter * 0.16
            addKeyAnimation(to: flower.layer, keyPath: "transform.scale",
                            values: [0.001, 1.15, 1], keyTimes: [0, 0.7, 1],
                            begin: begin, duration: 0.38, timing: leafTiming)
            addAnimation(to: flower.layer, keyPath: "opacity", from: 0, to: 1,
                         begin: begin, duration: 0.16,
                         timing: CAMediaTimingFunction(name: .easeOut))
        }

        // 全遮停 110ms 换页，退开中心先开向边缘。
        let swapDelay = GardenTiming.growEnd + GardenTiming.hold
        DispatchQueue.main.asyncAfter(deadline: .now() + swapDelay) { [weak self] in
            guard let self = self, self.transitioning else { return }
            self.showPage(index, animated: true)
            let reveal = CACurrentMediaTime()
            let easeIn = CAMediaTimingFunction(controlPoints: 0.55, 0, 0.85, 0.4)
            for leaf in self.leafLayers {
                let begin = reveal + (1 - leaf.edge) * 0.3 + leaf.jitter * 0.07
                self.addAnimation(to: leaf.layer, keyPath: "transform.scale",
                                  from: 1, to: 0.001, begin: begin, duration: 0.4,
                                  timing: easeIn)
                self.addAnimation(to: leaf.layer, keyPath: "transform.rotation.z",
                                  from: CGFloat(leaf.rotation),
                                  to: CGFloat(leaf.rotation + 0.524),
                                  begin: begin, duration: 0.4, timing: easeIn)
                self.addAnimation(to: leaf.layer, keyPath: "opacity",
                                  from: 1, to: 0, begin: begin + 0.18, duration: 0.22,
                                  timing: easeIn)
            }
            for flower in self.flowerLayers {
                let begin = reveal + (1 - flower.edge) * 0.24 + flower.jitter * 0.06
                self.addAnimation(to: flower.layer, keyPath: "transform.scale",
                                  from: 1, to: 0.001, begin: begin, duration: 0.34,
                                  timing: easeIn)
                self.addAnimation(to: flower.layer, keyPath: "opacity",
                                  from: 1, to: 0, begin: begin + 0.14, duration: 0.2,
                                  timing: easeIn)
            }
            for branch in self.branchLayers {
                self.addAnimation(to: branch.layer, keyPath: "opacity",
                                  from: 1, to: 0,
                                  begin: reveal + 0.2 + branch.order * 0.12,
                                  duration: 0.3, timing: easeIn)
            }
            self.addAnimation(to: self.stemLayer, keyPath: "opacity",
                              from: 1, to: 0, begin: reveal + 0.28, duration: 0.34,
                              timing: easeIn)
            self.addAnimation(to: self.washLayer, keyPath: "opacity",
                              from: 1, to: 0, begin: reveal + 0.15, duration: 0.5,
                              timing: CAMediaTimingFunction(name: .easeOut))
            DispatchQueue.main.asyncAfter(
                deadline: .now() + GardenTiming.revealEnd + 0.03) { [weak self] in
                guard let self = self else { return }
                self.gardenLayer.sublayers?.forEach { $0.removeAllAnimations() }
                self.gardenLayer.removeAllAnimations()
                self.gardenLayer.opacity = 0
                self.transitioning = false
                self.setTransitionLocked(false)
            }
        }
    }

    private func addAnimation(to layer: CALayer, keyPath: String,
                              from: CGFloat, to: CGFloat,
                              begin: CFTimeInterval, duration: CFTimeInterval,
                              timing: CAMediaTimingFunction) {
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.fromValue = from
        animation.toValue = to
        animation.beginTime = begin
        animation.duration = duration
        animation.timingFunction = timing
        animation.fillMode = .both
        animation.isRemovedOnCompletion = false
        layer.add(animation, forKey: keyPath + "-\(begin)")
        layer.setValue(to, forKeyPath: keyPath)
    }

    private func addKeyAnimation(to layer: CALayer, keyPath: String,
                                 values: [Double], keyTimes: [NSNumber],
                                 begin: CFTimeInterval, duration: CFTimeInterval,
                                 timing: CAMediaTimingFunction) {
        let animation = CAKeyframeAnimation(keyPath: keyPath)
        animation.values = values
        animation.keyTimes = keyTimes
        animation.beginTime = begin
        animation.duration = duration
        animation.timingFunction = timing
        animation.fillMode = .both
        animation.isRemovedOnCompletion = false
        layer.add(animation, forKey: keyPath + "-key-\(begin)")
        if let last = values.last {
            layer.setValue(last, forKeyPath: keyPath)
        }
    }
}

/// 植物装饰色板与精灵：只供 canopy 转场/角落藤/页脚藤/卡内芽，
/// 静态模块一律走 BearyColors/BearyDynamicType 现行 token。
enum BearyPlantPalette {
    static func hex(_ value: UInt32) -> UIColor {
        UIColor(red: CGFloat((value >> 16) & 0xFF) / 255,
                green: CGFloat((value >> 8) & 0xFF) / 255,
                blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }

    static func leafImage(size: CGFloat, color: UIColor) -> UIImage? {
        let side = max(8, size)
        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        return UIGraphicsImageRenderer(
            size: CGSize(width: side, height: side), format: format).image { context in
            let cg = context.cgContext
            cg.translateBy(x: side / 2, y: side / 2)
            let length = side * 0.96
            let width = side * 0.42
            let path = UIBezierPath()
            path.move(to: CGPoint(x: -length / 2, y: 0))
            path.addQuadCurve(to: CGPoint(x: length / 2, y: 0),
                              controlPoint: CGPoint(x: 0, y: -width))
            path.addQuadCurve(to: CGPoint(x: -length / 2, y: 0),
                              controlPoint: CGPoint(x: 0, y: width))
            path.close()
            color.setFill()
            path.fill()
            UIColor.white.withAlphaComponent(0.35).setStroke()
            let vein = UIBezierPath()
            vein.move(to: CGPoint(x: -length / 2 + 3, y: 0))
            vein.addLine(to: CGPoint(x: length / 2 - 3, y: 0))
            vein.lineWidth = max(1, side * 0.025)
            vein.lineCapStyle = .round
            vein.stroke()
        }
    }

    static func flowerImage(size: CGFloat, petal: UIColor) -> UIImage? {
        let side = max(8, size)
        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        return UIGraphicsImageRenderer(
            size: CGSize(width: side, height: side), format: format).image { _ in
            let center = CGPoint(x: side / 2, y: side / 2)
            petal.setFill()
            for index in 0..<5 {
                let angle = CGFloat(index) / 5 * .pi * 2 - .pi / 2
                let petalCenter = CGPoint(
                    x: center.x + cos(angle) * side * 0.27,
                    y: center.y + sin(angle) * side * 0.27)
                UIBezierPath(ovalIn: CGRect(
                    x: petalCenter.x - side * 0.23, y: petalCenter.y - side * 0.23,
                    width: side * 0.46, height: side * 0.46)).fill()
            }
            hex(0xF6C453).setFill()
            UIBezierPath(ovalIn: CGRect(
                x: center.x - side * 0.16, y: center.y - side * 0.16,
                width: side * 0.32, height: side * 0.32)).fill()
        }
    }

    static func washImage(size: CGSize) -> UIImage? {
        guard size.width > 0, size.height > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let cg = context.cgContext
            let colors = [hex(0x175C33).cgColor, hex(0x0F4A29).cgColor,
                          hex(0x14532D).cgColor] as CFArray
            if let gradient = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors,
                locations: [0, 0.55, 1]) {
                cg.drawLinearGradient(
                    gradient, start: .zero,
                    end: CGPoint(x: size.width, y: size.height), options: [])
            }
            let blobs: [(UInt32, CGFloat, CGFloat, CGFloat)] = [
                (0x2F9E5F, 0.18, 0.12, 0.55), (0x27854F, 0.85, 0.2, 0.5),
                (0x1D7040, 0.5, 0.48, 0.62), (0x256F45, 0.15, 0.85, 0.55),
                (0x2B8A52, 0.88, 0.88, 0.52),
            ]
            for blob in blobs {
                let center = CGPoint(x: size.width * blob.1, y: size.height * blob.2)
                let radius = max(size.width, size.height) * blob.3
                let blobColors = [hex(blob.0).withAlphaComponent(0.85).cgColor,
                                  hex(blob.0).withAlphaComponent(0).cgColor] as CFArray
                if let gradient = CGGradient(
                    colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: blobColors,
                    locations: [0, 1]) {
                    cg.drawRadialGradient(
                        gradient, startCenter: center, startRadius: 0,
                        endCenter: center, endRadius: radius, options: [])
                }
            }
        }
    }

}

/// 角落藤：静止态常驻，6 叶 + 1 粉花，种子固定形状。
final class BearyPlantCornerVineView: UIView {
    private let seed: UInt32
    init(seed: UInt32) {
        self.seed = seed
        super.init(frame: .zero)
        backgroundColor = .clear
        isOpaque = false
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func draw(_ rect: CGRect) {
        var state = seed
        func next() -> CGFloat {
            state &+= 0x6D2B79F5
            var t = state
            t = (t ^ (t >> 15)) &* (t | 1)
            t ^= t &+ ((t ^ (t >> 7)) &* (t | 61))
            return CGFloat(t ^ (t >> 14)) / 4294967296
        }
        let stem = UIBezierPath()
        stem.move(to: CGPoint(x: rect.width, y: rect.height))
        stem.addCurve(to: CGPoint(x: rect.width * 0.18, y: rect.height * 0.2),
                      controlPoint1: CGPoint(x: rect.width * 0.72, y: rect.height * 0.92),
                      controlPoint2: CGPoint(x: rect.width * 0.3, y: rect.height * 0.55))
        BearyPlantPalette.hex(0x1F7A45).setStroke()
        stem.lineWidth = 3
        stem.lineCapStyle = .round
        stem.stroke()
        let greens: [UInt32] = [0x2E9E5B, 0x3CB36B, 0x27854F, 0x57C47E, 0x1D7040, 0x2B8A52]
        for index in 0..<6 {
            let t = CGFloat(index) / 5
            let center = CGPoint(
                x: rect.width * (0.92 - t * 0.68) + (next() - 0.5) * 14,
                y: rect.height * (0.94 - t * 0.66) + (next() - 0.5) * 12)
            let size = 30 + next() * 22
            guard let leaf = BearyPlantPalette.leafImage(
                size: size, color: BearyPlantPalette.hex(greens[index])) else { continue }
            let context = UIGraphicsGetCurrentContext()
            context?.saveGState()
            context?.translateBy(x: center.x, y: center.y)
            context?.rotate(by: -0.7 + next() * 1.4)
            leaf.draw(in: CGRect(x: -size / 2, y: -size / 2, width: size, height: size))
            context?.restoreGState()
        }
        if let flower = BearyPlantPalette.flowerImage(
            size: 26, petal: BearyPlantPalette.hex(0xF6A5C0)) {
            flower.draw(in: CGRect(x: rect.width * 0.12, y: rect.height * 0.08,
                                   width: 26, height: 26))
        }
    }
}

/// 卡内芽：随字数长大（scale/rotation 由控制器驱动）。
final class BearyPlantSproutView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func draw(_ rect: CGRect) {
        let stem = UIBezierPath()
        stem.move(to: CGPoint(x: rect.midX, y: rect.maxY - 4))
        stem.addQuadCurve(to: CGPoint(x: rect.midX, y: rect.midY),
                          controlPoint: CGPoint(x: rect.midX + 4, y: rect.height * 0.72))
        BearyPlantPalette.hex(0x1F7A45).setStroke()
        stem.lineWidth = 3.5
        stem.lineCapStyle = .round
        stem.stroke()
        for (angle, color, size) in [(-0.85, UInt32(0x2E9E5B), CGFloat(42)),
                                     (0.55, UInt32(0x57C47E), CGFloat(36))] {
            guard let leaf = BearyPlantPalette.leafImage(
                size: size, color: BearyPlantPalette.hex(color)) else { continue }
            let context = UIGraphicsGetCurrentContext()
            context?.saveGState()
            context?.translateBy(x: rect.midX, y: rect.midY + 2)
            context?.rotate(by: CGFloat(angle))
            leaf.draw(in: CGRect(x: -size / 2, y: -size / 2, width: size, height: size))
            context?.restoreGState()
        }
    }
}

/// 语音波形：7 柱橙条。
final class BearyPlantWaveView: UIView {
    var isRecording = false { didSet { setNeedsDisplay() } }
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func draw(_ rect: CGRect) {
        let heights: [CGFloat] = [10, 18, 26, 14, 22, 12, 8]
        BearyColors.orange.setFill()
        let barWidth: CGFloat = 4
        let gap = (rect.width - barWidth * 7) / 6
        for (index, height) in heights.enumerated() {
            let x = CGFloat(index) * (barWidth + gap)
            UIBezierPath(roundedRect: CGRect(
                x: x, y: (rect.height - height) / 2, width: barWidth, height: height),
                cornerRadius: 2).fill()
        }
    }
}

/// 完成页热力格：色阶照回顾热力图 BearyHeatmapView.color(forLevel:)。
final class BearyPlantHeatView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            setNeedsDisplay()
        }
    }
    override func draw(_ rect: CGRect) {
        let levels = [0, 1, 0, 2, 0, 1, 3, 0, 2, 0, 1, 0, 4]
        let cell: CGFloat = 14
        let gap: CGFloat = 5
        let total = cell * CGFloat(levels.count) + gap * CGFloat(levels.count - 1)
        var x = (rect.width - total) / 2
        for level in levels {
            BearyHeatmapView.color(forLevel: level).setFill()
            UIBezierPath(roundedRect: CGRect(
                x: x, y: (rect.height - cell) / 2, width: cell, height: cell),
                cornerRadius: 4).fill() // beary-lint: allow
            x += cell + gap
        }
    }
}

/// 页脚藤进度：280×34，节点 x=26/102/178/254 y=20，轨 + 绿填充
/// dash 动画，当前叶 30 旋转 38° 弹性移动（末页仍叶）。
final class BearyPlantVineProgressView: UIView {
    var currentPage: Int = 0 {
        didSet { update(animated: window != nil) }
    }
    private let trackLayer = CAShapeLayer()
    private let fillLayer = CAShapeLayer()
    private let leafLayer = CALayer()
    private var nodeLayers: [CAShapeLayer] = []
    private let nodeXs: [CGFloat] = [26, 102, 178, 254]

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        for layer in [trackLayer, fillLayer] {
            layer.fillColor = UIColor.clear.cgColor
            layer.lineWidth = 3
            layer.lineCap = .round
            self.layer.addSublayer(layer)
        }
        trackLayer.strokeColor = BearyPlantPalette.hex(0xCFE6D6).cgColor
        fillLayer.strokeColor = BearyPlantPalette.hex(0x2E9E5B).cgColor
        for _ in 0..<4 {
            let node = CAShapeLayer()
            node.fillColor = BearyPlantPalette.hex(0xBCDCC6).cgColor
            layer.addSublayer(node)
            nodeLayers.append(node)
        }
        leafLayer.bounds = CGRect(x: 0, y: 0, width: 30, height: 30)
        leafLayer.contents = BearyPlantPalette.leafImage(
            size: 30, color: BearyPlantPalette.hex(0x2E9E5B))?.cgImage
        leafLayer.transform = CATransform3DMakeRotation(38 * .pi / 180, 0, 0, 1)
        layer.addSublayer(leafLayer)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let originX = (bounds.width - 280) / 2
        let path = UIBezierPath()
        path.move(to: CGPoint(x: originX + nodeXs[0], y: 20))
        for x in nodeXs.dropFirst() {
            path.addLine(to: CGPoint(x: originX + x, y: 20))
        }
        trackLayer.frame = bounds
        fillLayer.frame = bounds
        trackLayer.path = path.cgPath
        fillLayer.path = path.cgPath
        for (index, node) in nodeLayers.enumerated() {
            node.path = UIBezierPath(ovalIn: CGRect(
                x: originX + nodeXs[index] - 4, y: 16, width: 8, height: 8)).cgPath
        }
        update(animated: false)
    }

    private func update(animated: Bool) {
        let originX = (bounds.width - 280) / 2
        let fraction = CGFloat(min(max(currentPage, 0), 3)) / 3
        let leafPosition = CGPoint(x: originX + nodeXs[min(max(currentPage, 0), 3)], y: 14)
        if animated, BearyMotion.animated(true) {
            let fill = CABasicAnimation(keyPath: "strokeEnd")
            fill.fromValue = fillLayer.presentation()?.strokeEnd ?? fillLayer.strokeEnd
            fill.toValue = fraction
            fill.duration = 0.7
            fill.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
            fillLayer.add(fill, forKey: "fill")
            let move = CASpringAnimation(keyPath: "position")
            move.fromValue = leafLayer.presentation()?.position ?? leafLayer.position
            move.toValue = leafPosition
            move.damping = 14
            move.stiffness = 120
            move.mass = 1
            move.duration = move.settlingDuration
            leafLayer.add(move, forKey: "move")
        }
        fillLayer.strokeEnd = fraction
        leafLayer.position = leafPosition
    }
}
