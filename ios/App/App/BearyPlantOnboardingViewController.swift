import UIKit
import ImageIO
import PhotosUI
import UniformTypeIdentifiers

// ===== 首次引导 · 第一页（2026-12-24 Li 定版） =====
// 欢迎/称呼选填 → 写第一篇（原生六工具）→ 本机与可选同步/导入 → 第一篇回执。
// 只有实际保存成功才展示回执；跳过/导入也先保留已写内容。
// 植物 V2 用于每一屏翻页；素材尚未就绪时才走短原生连续过渡。
// 全新安装同步初值由 BearyImportOnboarding 决定，此处只展示实际开关，
// 不修改初始策略或用户既有设置。

enum BearyLocalDisplayName {
    private static let key = "beary.user.displayName"
    static var value: String { UserDefaults.standard.string(forKey: key) ?? "" }
    static var hasValue: Bool { UserDefaults.standard.object(forKey: key) != nil }

    // Only explicit edits belong here. Never copy a server or credential profile.
    private static let ownerPrefix = key + ".owner."

    static func presenting(_ user: MeUser?, owner: Int?, defaults: UserDefaults = .standard) -> MeUser? {
        guard var local = user, let id = owner, id > 0, local.id == id,
              let name = defaults.string(forKey: ownerPrefix + String(id)) else { return user }
        local.displayName = name
        return local
    }

    static func saveAccountName(_ name: String, owner: Int,
                                ticket: BearyLocalClearDurableState.LocalMutationTicket?,
                                defaults: UserDefaults = .standard) -> Bool {
        guard owner > 0 else { return false }
        let slot = ownerPrefix + String(owner)
        return BearyLocalClearDurableState.withLocalMutation(ticket) {
            defaults.set(name, forKey: slot)
            return defaults.string(forKey: slot) == name
        } == true
    }

    static func removeAccountName(_ owner: Int, defaults: UserDefaults = .standard) {
        guard owner > 0 else { return }
        defaults.removeObject(forKey: ownerPrefix + String(owner))
    }

    static func clearAccountNames(defaults: UserDefaults = .standard) -> Bool {
        let slots = defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix(ownerPrefix) }
        for slot in slots { defaults.removeObject(forKey: slot) }
        return slots.allSatisfy { defaults.object(forKey: $0) == nil }
    }

    @discardableResult
    static func save(_ name: String, ticket: BearyLocalClearDurableState.LocalMutationTicket?) -> Bool {
        BearyLocalClearDurableState.withLocalMutation(ticket) {
            UserDefaults.standard.set(name, forKey: key)
            return UserDefaults.standard.string(forKey: key) == name
        } == true
    }
}

/// 引导草稿（杀进程恢复用）：正文与补齐项的引用，照片只存内容
/// 哈希 key、语音只存 voiceId，字节都在各自的本地库里。
private struct BearyPlantOnboardingDraft: Codable, Equatable {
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
    var displayName: String?
    // Optional for backwards decoding of the five-page draft. Persist only
    // the stable new step; prior snapshots without it safely resume writing.
    var step: Int?
    var savedUpdatedAt: Int?
}

final class BearyPlantOnboardingViewController: UIViewController,
    UITextViewDelegate, PHPickerViewControllerDelegate, UIGestureRecognizerDelegate {

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldReceive touch: UITouch) -> Bool {
        var touched: UIView? = touch.view
        while let current = touched {
            if current is UIControl || current is UITextView || current === voicePlayer { return false }
            touched = current.superview
        }
        return true
    }

    private weak var host: UIViewController?

    // MARK: - 状态

    private enum Stage: Int, CaseIterable { case welcome, write, storage, done }
    private var page = Stage.welcome.rawValue
    private var restoredStep = Stage.welcome.rawValue
    private var transitioning = false
    // Swipe offset and its return animator have a single page owner. They
    // must not outlive the gesture, motion-policy change or page swap.
    private weak var swipeOffsetPage: UIView?
    private var swipeReturnAnimator: UIViewPropertyAnimator?
    private var isSaving = false
    private var isPickingPhoto = false
    private var isFinishing = false
    private var operationInProgress: Bool { transitioning || isSaving || isPickingPhoto || isFinishing || pendingAfterRecording != nil }
    private var savedReceipt: Entry?
    private var lastCommittedDraft: BearyPlantOnboardingDraft?
    private var savedUpdatedAt: Int?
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
    private var voiceStopping = false
    private var voiceGeneration = 0
    private var lastVoiceSecond = -1
    /// 录音中点了继续/跳过：先停录成稿，再执行待办动作，不丢录音。
    private var pendingAfterRecording: (() -> Void)?
    private var restoredTextStorage = ""

    private static let draftKey = "beary.plantOnboarding.draft"
    // Snapshot runners use a unique synthetic draft namespace; never touch a
    // person's existing onboarding draft, even if a test aborts.
    private var draftStorageKey: String {
        #if DEBUG && targetEnvironment(simulator)
        let args = ProcessInfo.processInfo.arguments
        if let index = args.firstIndex(of: "-BearyPlantFixture"),
           index + 1 < args.count, let id = UUID(uuidString: args[index + 1]) {
            return Self.draftKey + ".fixture." + id.uuidString
        }
        #endif
        return Self.draftKey
    }
    private static let pageCount = Stage.allCases.count

    // MARK: - 视图

    private let backButton = BearyGlassButton.navCircle(type: .custom)
    private let skipButton = BearyHit44Button(type: .custom)
    private let contentContainer = UIView()
    private var pageViews: [UIView] = []
    private var pageTitleLabels: [UILabel] = []
    private let primaryButton = BearyButton(style: .primaryPill(.orange))
    private let stepProgress = UIStackView()
    private var stepDots: [UIView] = []
    private var dotWidthConstraints: [NSLayoutConstraint] = []
    private let storageStatusLabel = UILabel()
    private let storedNoteLabel = UILabel()
    private let mediaNoteLabel = UILabel()
    private let photoPreview = UIImageView()
    private var thumbnailKey: String?
    private let voicePlayer = BearyVoicePlayerView()
    private let voiceHolder = UIView()
    private let voiceRemoveButton = BearyHit44Button(type: .custom)
    private let voiceStatusLabel = UILabel()
    private let receiptCard = UIView()
    private let receiptDetailLabel = UILabel()
    private var footerBottomConstraint: NSLayoutConstraint?

    // Original mascot PDF is embedded in the scroll stack; never overlaid on text.
    private let nameField = UITextField()
    private var doneTitleLabel: UILabel?
    private var doneSummaryLabel: UILabel?
    private let nameTicket = BearyLocalClearDurableState.captureLocalMutation()
    private var displayName: String {
        get { BearyLocalDisplayName.value }
        set { BearyLocalDisplayName.save(newValue, ticket: nameTicket) }
    }

    // 第一页
    private let dateLabel = UILabel()
    private let textView = UITextView()
    private let placeholderLabel = UILabel()

    // 第二页
    private let dateChip = BearyHit44Button(type: .custom)
    private let weatherChip = BearyHit44Button(type: .custom)
    private let locationChip = BearyHit44Button(type: .custom)
    private let tagChip = BearyHit44Button(type: .custom)
    private let photoButton = BearyHit44Button(type: .custom)
    private let voiceButton = BearyHit44Button(type: .custom)

    // 第三页
    private let iCloudSwitch = UISwitch()
    private let lanSwitch = UISwitch()

    // 第四页

    // 静止态装饰与转场层（空间同款：角落藤常驻、canopy 盖全屏）
    private var riseGroups: [[UIView]] = []
    private var importOptionsStack: UIStackView?
    private var importChevron: UIImageView?
    private var importExpanded = false
    private let doneMetaLabel = UILabel()
    private let doneBodyLabel = UILabel()
    private let gardenLayer = CALayer()
    private let canopyLayer = CALayer()
    private let washLayer = CALayer()
    private var stemLayers: [(layer: CAShapeLayer, order: Double)] = []
    private var leafLayers: [(layer: CALayer, edge: Double,
                              jitter: Double, rotation: Double)] = []
    private var flowerLayers: [(layer: CALayer, edge: Double,
                                jitter: Double)] = []
    private var gardenBounds: CGRect = .zero
    private var gardenReady = false
    private var gardenPreparing = false
    private var transitionGeneration = 0
    private var debugFreezeProgress: Double?

    init(host: UIViewController) {
        self.host = host
        super.init(nibName: nil, bundle: nil)
        // 跟随系统外观，不继承宿主的深浅覆写，五页深浅一致。
        overrideUserInterfaceStyle = .unspecified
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
        buildStepProgress()
        buildPages()
        buildFooter()
        buildGarden()
        installSwipe()
        refreshAllContent()
        showPage(restoredStep, animated: false)
        NotificationCenter.default.addObserver(
            self, selector: #selector(keyboardWillChangeFrame(_:)),
            name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(gardenReduceMotionChanged(_:)),
            name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(gardenDidEnterBackground(_:)),
            name: UIApplication.didEnterBackgroundNotification, object: nil)
    }

    @objc private func gardenDidEnterBackground(_ notification: Notification) {
        if transitioning { cancelGardenTransition() }
        resetSwipeOffset(animated: false)
    }

    @objc private func gardenReduceMotionChanged(_ notification: Notification) {
        if transitioning { cancelGardenTransition() }
        resetSwipeOffset(animated: false)
        if BearyMotion.animated(true) { prepareGardenIfNeeded() }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layoutGarden()
        stepProgress.isHidden = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        if page < pageTitleLabels.count {
            pageTitleLabels[page].accessibilityValue = stepProgress.isHidden ? stepProgress.accessibilityLabel : nil
        }
        if !BearyMotion.animated(true) { return }
        prepareGardenIfNeeded()
        #if DEBUG
        // Screenshot freeze: -BearyPlantCanopyFreeze <0-1> pins the
        // canopy at one progress value so peak frames are captured
        // deterministically instead of racing the 1.51s transition.
        let args = ProcessInfo.processInfo.arguments
        if let idx = args.firstIndex(of: "-BearyPlantCanopyFreeze"),
           idx + 1 < args.count, let progress = Double(args[idx + 1]),
           view.bounds.width > 0, debugFreezeProgress != progress {
            debugFreezeProgress = progress
            renderVineFrame(progress: progress)
        }
        #endif
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            // The canopy uses fixed, non-dynamic botanical colors; geometry and
            // textures survive a light/dark change. Only the page UI adapts.
            view.setNeedsLayout()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        voicePlayer.stopPlayback()
        // 转场中被收走（锁屏/程序 dismiss）：落稳当前页，不留半遮屏。
        if transitioning { cancelGardenTransition() }
        resetSwipeOffset(animated: false)
        if isRecording {
            // An active recording is stopped into a draft, never discarded.
            // A still-pending permission request has produced no bytes.
            if recorder?.isRecording == true {
                voiceStopping = true
                recorder?.stop()
            } else if !voiceStopping {
                voiceGeneration += 1
                recorder?.cancel()
                recorder = nil
                isRecording = false
                refreshVoiceButton()
            }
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


    private func buildStepProgress() {
        stepProgress.translatesAutoresizingMaskIntoConstraints = false
        stepProgress.axis = .horizontal
        stepProgress.alignment = .center
        stepProgress.spacing = 7 // beary-lint: allow (approved small progression dots)
        stepProgress.isAccessibilityElement = true
        for _ in Stage.allCases {
            let dot = UIView()
            dot.translatesAutoresizingMaskIntoConstraints = false
            dot.layer.cornerRadius = 3 // beary-lint: allow (6 pt dot)
            let width = dot.widthAnchor.constraint(equalToConstant: 7)
            dotWidthConstraints.append(width)
            NSLayoutConstraint.activate([width, dot.heightAnchor.constraint(equalToConstant: 6)])
            stepDots.append(dot)
            stepProgress.addArrangedSubview(dot)
        }
        view.addSubview(stepProgress)
        NSLayoutConstraint.activate([
            stepProgress.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
            stepProgress.centerYAnchor.constraint(equalTo: backButton.centerYAnchor)
        ])
    }

    private func updateStepProgress(_ index: Int) {
        for (offset, dot) in stepDots.enumerated() {
            dotWidthConstraints[offset].constant = offset == index ? 18 : 7
            dot.backgroundColor = offset <= index ? BearyPlantPalette.hex(0x2E9E5B) : BearyColors.surface2
        }
        stepProgress.accessibilityLabel = String(format: NSLocalizedString(
            "onboarding.plant.step_position", comment: ""), index + 1, Self.pageCount)
    }

    private func buildFooter() {
        primaryButton.translatesAutoresizingMaskIntoConstraints = false
        primaryButton.setTitle(NSLocalizedString("onboarding.plant.continue", comment: ""), for: .normal)
        primaryButton.addTarget(self, action: #selector(primaryTapped), for: .touchUpInside)

        // 仅一个橙色原生主按钮，进度放顶栏。
        let footer = UIStackView(arrangedSubviews: [primaryButton])
        footer.translatesAutoresizingMaskIntoConstraints = false
        footer.axis = .vertical
        footer.alignment = .fill
        footer.spacing = 11 // beary-lint: allow
        view.addSubview(footer)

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

    private func installSwipe() {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(swipePanned(_:)))
        pan.delegate = self
        pan.cancelsTouchesInView = false
        contentContainer.addGestureRecognizer(pan)
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard !operationInProgress else { return false }
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        let velocity = pan.velocity(in: view)
        return abs(velocity.x) > abs(velocity.y) * 1.3
    }

    @objc private func swipePanned(_ gesture: UIPanGestureRecognizer) {
        guard !operationInProgress else {
            if !transitioning { resetSwipeOffset(animated: false) }
            return
        }
        let translation = gesture.translation(in: view)
        switch gesture.state {
        case .began:
            resetSwipeOffset(animated: false)
        case .changed:
            // Reduce Motion keeps swipe navigation, not the page translation.
            guard BearyMotion.animated(true) else {
                resetSwipeOffset(animated: false)
                return
            }
            if abs(translation.x) > abs(translation.y), abs(translation.x) > 6 {
                let current = pageViews[page]
                swipeOffsetPage = current
                current.transform = CGAffineTransform(
                    translationX: translation.x * 0.32, y: 0)
            }
        case .ended, .cancelled, .failed:
            let dx = gesture.state == .ended ? translation.x : 0
            resetSwipeOffset(animated: true)
            if dx < -56, page < Self.pageCount - 1 {
                advanceFromSwipe()
            } else if dx > 56, page > 0 {
                goToPage(page - 1)
            }
        default:
            break
        }
    }

    private func resetSwipeOffset(animated: Bool) {
        if swipeReturnAnimator?.state == .active {
            swipeReturnAnimator?.stopAnimation(true)
        }
        swipeReturnAnimator = nil
        guard let current = swipeOffsetPage else { return }
        guard BearyMotion.animated(animated) else {
            swipeOffsetPage = nil
            UIView.performWithoutAnimation { current.transform = .identity }
            return
        }
        // Preserve the approved ordinary swipe rebound; retain its owner so
        // an interrupted gesture or policy change can stop precisely this effect.
        let animator = UIViewPropertyAnimator(duration: 0.35, curve: .easeOut) { // beary-lint: allow preserve existing approved swipe return timing
            current.transform = .identity
        }
        swipeReturnAnimator = animator
        animator.addCompletion { [weak self, weak animator] _ in
            guard let self, let animator, self.swipeReturnAnimator === animator else { return }
            self.swipeReturnAnimator = nil
            self.swipeOffsetPage = nil
        }
        animator.startAnimation()
    }

    private func advanceFromSwipe() { primaryTapped() }

    @objc private func keyboardWillChangeFrame(_ notification: Notification) {
        guard let footerBottomConstraint = footerBottomConstraint,
              let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
        else { return }
        let keyboard = view.window?.screen.coordinateSpace.convert(frame, to: view)
            ?? view.convert(frame, from: nil)
        let overlap = max(0, view.bounds.maxY - keyboard.minY)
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
        _ = makePage(stack: buildIntroPage())
        _ = makePage(stack: buildWritePage())
        _ = makePage(stack: buildStorePage())
        _ = makePage(stack: buildDonePage())
    }

    private func makeMascot(_ name: String, height: CGFloat) -> UIImageView {
        let bear = UIImageView(image: UIImage(named: name)?.withRenderingMode(.alwaysOriginal))
        bear.translatesAutoresizingMaskIntoConstraints = false
        bear.contentMode = .scaleAspectFit
        bear.isUserInteractionEnabled = false
        bear.isAccessibilityElement = false
        bear.heightAnchor.constraint(equalToConstant: height).isActive = true
        return bear
    }

    private func buildIntroPage() -> UIStackView {
        let title = makeTitle("onboarding.plant.title_intro_v2")
        let subtitle = makeSubtitle("onboarding.plant.subtitle_intro_v2")
        let bear = makeMascot("mascot_sit", height: 220)
        let card = makeCard()
        nameField.translatesAutoresizingMaskIntoConstraints = false
        nameField.font = BearyDynamicType.diaryBodyFont()
        nameField.adjustsFontForContentSizeCategory = true
        nameField.textColor = BearyColors.ink
        nameField.tintColor = BearyColors.orange
        nameField.placeholder = NSLocalizedString("onboarding.plant.name_optional_v2", comment: "")
        nameField.accessibilityLabel = nameField.placeholder
        nameField.accessibilityIdentifier = "beary.onboarding.name"
        nameField.returnKeyType = .done
        nameField.addTarget(self, action: #selector(nameChanged), for: .editingChanged)
        nameField.addTarget(self, action: #selector(dismissNameKeyboard), for: .editingDidEndOnExit)
        card.addSubview(nameField)
        NSLayoutConstraint.activate([
            nameField.topAnchor.constraint(equalTo: card.topAnchor, constant: BearySpace.sm),
            nameField.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: BearySpace.cardInset),
            nameField.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -BearySpace.cardInset),
            nameField.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -BearySpace.sm),
            nameField.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
        let stack = UIStackView(arrangedSubviews: [title, subtitle, bear, card])
        stack.setCustomSpacing(BearySpace.xxl, after: subtitle)
        stack.setCustomSpacing(BearySpace.xxl, after: bear)
        registerRise([title, subtitle, bear, card])
        return stack
    }

    @objc private func nameChanged() {
        displayName = (nameField.text ?? "").trimmed
        persistDraft()
    }

    @objc private func dismissNameKeyboard() { nameField.resignFirstResponder() }

    private func registerRise(_ views: [UIView]) {
        riseGroups.append(views)
    }

    // 第一篇就是写作，不再套卡、二级说明或示例按钮。六个已有原生工具
    // 直接挂在输入区后面；未选内容时不占额外空间，权限仅在点按时申请。
    private func buildWritePage() -> UIStackView {
        let title = makeTitle("onboarding.plant.title_write")
        dateLabel.translatesAutoresizingMaskIntoConstraints = false
        dateLabel.font = BearyDynamicType.captionFont()
        dateLabel.adjustsFontForContentSizeCategory = true
        dateLabel.textColor = BearyColors.gray

        let paper = UIView()
        paper.translatesAutoresizingMaskIntoConstraints = false
        textView.translatesAutoresizingMaskIntoConstraints = false
        textView.backgroundColor = .clear
        textView.font = BearyDynamicType.diaryBodyFont()
        textView.adjustsFontForContentSizeCategory = true
        textView.textColor = BearyColors.ink
        textView.tintColor = BearyColors.orange
        textView.delegate = self
        textView.textContainerInset = .zero
        textView.textContainer.lineFragmentPadding = 0
        textView.isScrollEnabled = false
        textView.accessibilityLabel = NSLocalizedString("onboarding.plant.write_label", comment: "")
        textView.accessibilityIdentifier = "beary.onboarding.entry"
        let toolbar = UIToolbar()
        toolbar.sizeToFit()
        toolbar.items = [
            UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil),
            UIBarButtonItem(title: NSLocalizedString("common.done", comment: ""),
                            style: .done, target: self, action: #selector(dismissKeyboard)),
        ]
        textView.inputAccessoryView = toolbar
        placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
        placeholderLabel.text = NSLocalizedString("onboarding.plant.placeholder", comment: "")
        placeholderLabel.font = BearyDynamicType.diaryBodyFont()
        placeholderLabel.adjustsFontForContentSizeCategory = true
        placeholderLabel.textColor = BearyColors.gray
        placeholderLabel.numberOfLines = 0
        placeholderLabel.isUserInteractionEnabled = false
        placeholderLabel.isAccessibilityElement = false
        paper.addSubview(textView)
        paper.addSubview(placeholderLabel)
        NSLayoutConstraint.activate([
            textView.topAnchor.constraint(equalTo: paper.topAnchor),
            textView.bottomAnchor.constraint(equalTo: paper.bottomAnchor),
            textView.leadingAnchor.constraint(equalTo: paper.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: paper.trailingAnchor),
            textView.heightAnchor.constraint(greaterThanOrEqualToConstant: 232),
            placeholderLabel.topAnchor.constraint(equalTo: textView.topAnchor),
            placeholderLabel.leadingAnchor.constraint(equalTo: textView.leadingAnchor),
            placeholderLabel.trailingAnchor.constraint(equalTo: textView.trailingAnchor),
        ])

        configureTool(dateChip, icon: "icon_calendar", label: "onboarding.plant.date_tool_v2", action: #selector(dateChipTapped))
        configureTool(weatherChip, icon: "icon_weather_tool_refined", label: "timeline.composer.add_weather", action: nil)
        weatherChip.menu = makeWeatherMenu()
        weatherChip.showsMenuAsPrimaryAction = true
        configureTool(photoButton, icon: "icon_image", label: "onboarding.plant.add_photo", action: #selector(photoTapped))
        configureTool(voiceButton, icon: "icon_mic", label: "onboarding.plant.record_voice", action: #selector(voiceTapped))
        configureTool(locationChip, icon: "icon_location", label: "onboarding.plant.add_location", action: #selector(locationChipTapped))
        configureTool(tagChip, icon: "icon_tag", label: "timeline.composer.add_tag", action: #selector(tagChipTapped))
        let tools = UIStackView(arrangedSubviews: [dateChip, weatherChip, photoButton, voiceButton, locationChip, tagChip])
        tools.axis = .horizontal
        tools.alignment = .center
        tools.distribution = .fillEqually
        tools.spacing = 2 // beary-lint: allow (6 equal-width tools on narrow phone)
        // AX layouts may scroll horizontally instead of shrinking hit targets.
        let toolScroller = UIScrollView()
        toolScroller.translatesAutoresizingMaskIntoConstraints = false
        toolScroller.showsHorizontalScrollIndicator = false
        tools.translatesAutoresizingMaskIntoConstraints = false
        toolScroller.addSubview(tools)
        let toolWidth = tools.widthAnchor.constraint(equalTo: toolScroller.frameLayoutGuide.widthAnchor)
        toolWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            toolScroller.heightAnchor.constraint(equalToConstant: 48),
            tools.leadingAnchor.constraint(equalTo: toolScroller.contentLayoutGuide.leadingAnchor),
            tools.trailingAnchor.constraint(equalTo: toolScroller.contentLayoutGuide.trailingAnchor),
            tools.topAnchor.constraint(equalTo: toolScroller.contentLayoutGuide.topAnchor),
            tools.bottomAnchor.constraint(equalTo: toolScroller.contentLayoutGuide.bottomAnchor),
            tools.heightAnchor.constraint(equalTo: toolScroller.frameLayoutGuide.heightAnchor),
            tools.widthAnchor.constraint(greaterThanOrEqualToConstant: 274),
            toolWidth,
        ])

        mediaNoteLabel.font = BearyDynamicType.captionFont()
        mediaNoteLabel.adjustsFontForContentSizeCategory = true
        mediaNoteLabel.textColor = BearyColors.gray
        mediaNoteLabel.numberOfLines = 0
        mediaNoteLabel.isHidden = true

        photoPreview.translatesAutoresizingMaskIntoConstraints = false
        photoPreview.contentMode = .scaleAspectFit
        photoPreview.layer.cornerRadius = BearyCorners.single
        photoPreview.clipsToBounds = true
        let photoHeight = photoPreview.heightAnchor.constraint(equalToConstant: 96)
        photoHeight.priority = .defaultHigh
        photoHeight.isActive = true
        photoPreview.isHidden = true
        photoPreview.isAccessibilityElement = false

        voiceStatusLabel.font = BearyDynamicType.captionFont()
        voiceStatusLabel.adjustsFontForContentSizeCategory = true
        voiceStatusLabel.textColor = BearyColors.gray
        voiceStatusLabel.numberOfLines = 0
        voiceStatusLabel.isHidden = true
        voiceRemoveButton.translatesAutoresizingMaskIntoConstraints = false
        voiceRemoveButton.setTitle(NSLocalizedString("onboarding.plant.remove_voice", comment: ""), for: .normal)
        voiceRemoveButton.setTitleColor(BearyColors.gray, for: .normal)
        voiceRemoveButton.titleLabel?.font = BearyDynamicType.secondaryFont()
        voiceRemoveButton.titleLabel?.adjustsFontForContentSizeCategory = true
        voiceRemoveButton.titleLabel?.numberOfLines = 0
        voiceRemoveButton.addTarget(self, action: #selector(removeVoiceTapped), for: .touchUpInside)
        voiceRemoveButton.bearyAddPressFeedback()
        let removeHeight = voiceRemoveButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        removeHeight.priority = .defaultHigh
        removeHeight.isActive = true
        voiceRemoveButton.isHidden = true
        voicePlayer.isHidden = true
        voiceHolder.translatesAutoresizingMaskIntoConstraints = false
        voiceHolder.clipsToBounds = true
        voiceHolder.addSubview(voicePlayer)
        let playerHeight = voiceHolder.heightAnchor.constraint(greaterThanOrEqualTo: voicePlayer.heightAnchor)
        playerHeight.priority = .defaultHigh
        NSLayoutConstraint.activate([
            voicePlayer.topAnchor.constraint(equalTo: voiceHolder.topAnchor),
            voicePlayer.leadingAnchor.constraint(equalTo: voiceHolder.leadingAnchor),
            voicePlayer.trailingAnchor.constraint(equalTo: voiceHolder.trailingAnchor),
            playerHeight,
        ])
        voiceHolder.isHidden = true
        let stack = UIStackView(arrangedSubviews: [title, dateLabel, paper, photoPreview,
                                                   voiceStatusLabel, voiceHolder, voiceRemoveButton,
                                                   mediaNoteLabel, toolScroller])
        stack.setCustomSpacing(BearySpace.xxxl * 3, after: title)
        stack.setCustomSpacing(BearySpace.xxxl, after: dateLabel)
        stack.setCustomSpacing(BearySpace.lg, after: paper)
        registerRise([title, dateLabel, paper, toolScroller])
        return stack
    }

    private func configureTool(_ button: UIButton, icon: String, label: String, action: Selector?) {
        button.translatesAutoresizingMaskIntoConstraints = false
        button.setImage(BearyIconImages.image(named: icon, pointSize: 24), for: .normal)
        button.tintColor = BearyColors.ink
        button.accessibilityLabel = NSLocalizedString(label, comment: "")
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        if let action = action { button.addTarget(self, action: action, for: .touchUpInside) }
        button.bearyAddPressFeedback()
    }

    private func setToolSelected(_ button: UIButton, _ selected: Bool) {
        button.tintColor = selected ? BearyColors.orange : BearyColors.ink
        if selected { button.accessibilityTraits.insert(.selected) }
        else { button.accessibilityTraits.remove(.selected) }
    }

    @objc private func dismissKeyboard() { textView.resignFirstResponder() }

    func textViewDidChange(_ textView: UITextView) {
        placeholderLabel.isHidden = !textView.text.isEmpty
        persistDraft()
        updatePrimaryTitle()
    }

    private func buildStorePage() -> UIStackView {
        let title = makeTitle("onboarding.plant.title_store_v2")
        storageStatusLabel.font = BearyDynamicType.secondarySemiboldFont()
        storageStatusLabel.adjustsFontForContentSizeCategory = true
        storageStatusLabel.textColor = BearyColors.ink
        storageStatusLabel.numberOfLines = 0
        storedNoteLabel.font = BearyDynamicType.captionFont()
        storedNoteLabel.adjustsFontForContentSizeCategory = true
        storedNoteLabel.textColor = BearyColors.gray
        storedNoteLabel.numberOfLines = 0
        let local = UIStackView(arrangedSubviews: [storageStatusLabel, storedNoteLabel])
        local.axis = .vertical
        local.spacing = BearySpace.sm

        let iCloudTitle = makeRowTitle(
            NSLocalizedString("settings.icloud_sync.title", comment: ""))
        let iCloudDesc = makeRowDesc("onboarding.plant.desc_icloud")
        iCloudSwitch.translatesAutoresizingMaskIntoConstraints = false
        BearySwitchStyle.apply(to: iCloudSwitch)
        iCloudSwitch.accessibilityLabel = iCloudTitle.text
        iCloudSwitch.addTarget(self, action: #selector(iCloudSwitchChanged(_:)), for: .valueChanged)
        iCloudTitle.accessibilityLabel = iCloudTitle.text
        let iCloudRow = makeRow([toolIcon("icon_cloud"), makeRowText(iCloudTitle, iCloudDesc),
                                 BearySettingsUI.makeRowSpacer(), iCloudSwitch])

        let lanTitle = makeRowTitle(
            NSLocalizedString("settings.lan_sync.title", comment: ""))
        let lanDesc = makeRowDesc("onboarding.plant.desc_lan")
        lanSwitch.translatesAutoresizingMaskIntoConstraints = false
        BearySwitchStyle.apply(to: lanSwitch)
        lanSwitch.accessibilityLabel = lanTitle.text
        lanSwitch.addTarget(self, action: #selector(lanSwitchChanged(_:)), for: .valueChanged)
        let lanRow = makeRow([toolIcon("icon_wifi"), makeRowText(lanTitle, lanDesc),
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
        let importContent = makeRow([toolIcon("icon_folder_open"), importTitle, BearySettingsUI.makeRowSpacer(), chevron])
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
        let options = UIStackView(arrangedSubviews: [fileOption, appOption])
        options.translatesAutoresizingMaskIntoConstraints = false
        options.axis = .vertical
        options.alignment = .fill
        options.isHidden = true
        importOptionsStack = options

        let cardStack = UIStackView(arrangedSubviews: [iCloudRow, lanRow, importRow, options])
        cardStack.axis = .vertical
        cardStack.alignment = .fill
        cardStack.spacing = BearySpace.lg

        let stack = UIStackView(arrangedSubviews: [title, local, cardStack])
        stack.setCustomSpacing(BearySpace.xxxl * 2, after: title)
        stack.setCustomSpacing(BearySpace.xxl, after: local)
        registerRise([title, local, cardStack])
        return stack
    }

    private func toolIcon(_ name: String) -> UIImageView {
        let image = UIImageView(image: BearyIconImages.image(named: name, pointSize: 24))
        image.translatesAutoresizingMaskIntoConstraints = false
        image.tintColor = BearyColors.ink
        image.contentMode = .scaleAspectFit
        image.isAccessibilityElement = false
        NSLayoutConstraint.activate([
            image.widthAnchor.constraint(equalToConstant: 24),
            image.heightAnchor.constraint(equalToConstant: 24),
        ])
        return image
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
        let optionHeight = button.heightAnchor.constraint(greaterThanOrEqualToConstant: 48)
        optionHeight.priority = .defaultHigh
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: button.topAnchor),
            row.leadingAnchor.constraint(equalTo: button.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: button.trailingAnchor),
            row.bottomAnchor.constraint(equalTo: button.bottomAnchor),
            optionHeight,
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
            storedNoteLabel.text = NSLocalizedString(
                "onboarding.plant.storage_note_v2", comment: "")
        } else {
            storedNoteLabel.text = String(
                format: NSLocalizedString("onboarding.plant.sync_enabled_v2", comment: ""),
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
        let rowHeight = row.heightAnchor.constraint(greaterThanOrEqualToConstant: 64)
        rowHeight.priority = .defaultHigh
        rowHeight.isActive = true
        return row
    }

    private func buildDonePage() -> UIStackView {
        let title = makeTitle("onboarding.plant.title_done_saved_v2")
        doneTitleLabel = title
        let bear = makeMascot("mascot_stand", height: 104)
        receiptCard.translatesAutoresizingMaskIntoConstraints = false
        receiptCard.backgroundColor = BearyColors.surface1
        receiptCard.layer.cornerRadius = BearyCorners.single
        receiptCard.layer.cornerCurve = .continuous
        doneMetaLabel.font = BearyDynamicType.captionFont()
        doneMetaLabel.adjustsFontForContentSizeCategory = true
        doneMetaLabel.textColor = BearyColors.gray
        doneMetaLabel.numberOfLines = 0
        doneBodyLabel.font = BearyDynamicType.diaryBodyFont()
        doneBodyLabel.adjustsFontForContentSizeCategory = true
        doneBodyLabel.textColor = BearyColors.ink
        doneBodyLabel.numberOfLines = 0
        receiptDetailLabel.font = BearyDynamicType.captionFont()
        receiptDetailLabel.adjustsFontForContentSizeCategory = true
        receiptDetailLabel.textColor = BearyColors.gray
        receiptDetailLabel.numberOfLines = 0
        let cardStack = UIStackView(arrangedSubviews: [doneMetaLabel, doneBodyLabel, receiptDetailLabel])
        cardStack.translatesAutoresizingMaskIntoConstraints = false
        cardStack.axis = .vertical
        cardStack.spacing = BearySpace.md
        receiptCard.addSubview(cardStack)
        let receiptBottom = cardStack.bottomAnchor.constraint(equalTo: receiptCard.bottomAnchor, constant: -BearySpace.cardInset)
        receiptBottom.priority = .defaultHigh
        NSLayoutConstraint.activate([
            cardStack.topAnchor.constraint(equalTo: receiptCard.topAnchor, constant: BearySpace.cardInset),
            cardStack.leadingAnchor.constraint(equalTo: receiptCard.leadingAnchor, constant: BearySpace.cardInset),
            cardStack.trailingAnchor.constraint(equalTo: receiptCard.trailingAnchor, constant: -BearySpace.cardInset),
            receiptBottom,
        ])
        let summary = makeSubtitle("onboarding.plant.receipt_saved_v2")
        summary.textAlignment = .center
        doneSummaryLabel = summary
        let stack = UIStackView(arrangedSubviews: [title, bear, receiptCard, summary])
        stack.setCustomSpacing(BearySpace.xxl, after: title)
        stack.setCustomSpacing(BearySpace.xxl, after: bear)
        stack.setCustomSpacing(BearySpace.lg, after: receiptCard)
        registerRise([title, bear, receiptCard, summary])
        return stack
    }

}

// MARK: - 刷新与动作

extension BearyPlantOnboardingViewController {

    private func refreshAllContent() {
        textView.text = restoredText
        placeholderLabel.isHidden = !textView.text.isEmpty
        nameField.text = displayName
        refreshChips()
        refreshPhotoButton()
        refreshVoiceButton()
        iCloudSwitch.isOn = BearyCloudKitSync.isEnabled
        lanSwitch.isOn = BearyLANSyncEnabled.isEnabled
        updateSyncNote()
        refreshDonePage()
        updatePrimaryTitle()
    }

    /// 草稿恢复的正文（restoreDraft 先填，buildPages 后回填输入框）。
    private var restoredText: String {
        get { restoredTextStorage }
        set { restoredTextStorage = newValue }
    }

    private func refreshChips() {
        dateLabel.text = BearyLocalizedDate.slashDateWeekdayString(from: selectedDate)
        dateChip.accessibilityValue = dateLabel.text
        var detail: [String] = []
        let weather = weatherKey.flatMap { BearyText.weatherNames[$0] }
        weatherChip.accessibilityValue = weather
        setToolSelected(weatherChip, weather != nil)
        if let weather = weather { detail.append(weather) }
        let place = location?.name ?? location?.city ?? location?.district
        locationChip.accessibilityValue = place
        setToolSelected(locationChip, place?.trimmed.isEmpty == false)
        if let place = place, !place.trimmed.isEmpty { detail.append(place) }
        tagChip.accessibilityValue = tags.isEmpty ? nil : tags.joined(separator: " ")
        setToolSelected(tagChip, !tags.isEmpty)
        detail.append(contentsOf: tags)
        mediaNoteLabel.text = detail.joined(separator: " · ")
        mediaNoteLabel.isHidden = detail.isEmpty
    }

    private func refreshPhotoButton() {
        setToolSelected(photoButton, photoKey != nil)
        photoButton.accessibilityLabel = NSLocalizedString(
            photoKey != nil ? "onboarding.plant.remove_photo" : "onboarding.plant.add_photo", comment: "")
        guard let key = photoKey else {
            thumbnailKey = nil
            photoPreview.image = nil
            photoPreview.isHidden = true
            updatePrimaryTitle()
            return
        }
        guard thumbnailKey != key else { updatePrimaryTitle(); return }
        thumbnailKey = key
        photoPreview.image = nil
        photoPreview.isHidden = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let thumbnail: CGImage?
            if let url = BearyCloudKitSync.localMediaFileURL(forKey: key),
               let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
                thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: 360,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true,
                ] as CFDictionary)
            } else { thumbnail = nil }
            DispatchQueue.main.async {
                guard let self = self, self.photoKey == key, self.thumbnailKey == key else { return }
                self.photoPreview.image = thumbnail.map { UIImage(cgImage: $0) }
                self.photoPreview.isHidden = thumbnail == nil
                if thumbnail == nil { self.thumbnailKey = nil }
            }
        }
        updatePrimaryTitle()
    }

    private func refreshVoiceButton() {
        setToolSelected(voiceButton, isRecording || voiceId != nil)
        voiceHolder.isHidden = voicePlayer.isHidden || voiceId == nil
        voiceStatusLabel.isHidden = (!isRecording && voiceId == nil) || !voiceHolder.isHidden
        voiceRemoveButton.isHidden = isRecording || voiceId == nil
        if isRecording {
            voiceStatusLabel.text = NSLocalizedString(recorder?.isRecording == true
                ? "onboarding.plant.recording" : "onboarding.plant.voice_preparing_v2", comment: "")
            voiceButton.accessibilityLabel = voiceStatusLabel.text
        } else if voiceId != nil {
            voiceStatusLabel.text = BearyVoiceStore.formattedRecordingTime(TimeInterval(voiceDuration ?? 0))
            voiceButton.accessibilityLabel = NSLocalizedString("composer.voice.play", comment: "")
            voiceButton.accessibilityValue = voiceStatusLabel.text
        } else {
            voiceStatusLabel.text = nil
            voiceButton.accessibilityLabel = NSLocalizedString("onboarding.plant.record_voice", comment: "")
            voiceButton.accessibilityValue = nil
            voicePlayer.stopPlayback()
            voicePlayer.isHidden = true
        }
        updatePrimaryTitle()
    }

    private func refreshDonePage() {
        let entry = savedReceipt.flatMap { $0.isContentExposable ? $0 : nil }
        let hasEntry = entry != nil
        doneTitleLabel?.text = NSLocalizedString(hasEntry
            ? "onboarding.plant.title_done_saved_v2" : "onboarding.plant.title_done_empty_v2", comment: "")
        storageStatusLabel.text = NSLocalizedString(hasEntry
            ? "onboarding.plant.storage_saved_v2" : "onboarding.plant.storage_empty_v2", comment: "")
        updateSyncNote()
        receiptCard.isHidden = !hasEntry
        if let entry = entry {
            doneMetaLabel.text = entry.createdAt.map {
                BearyLocalizedDate.slashDateWeekdayString(from: Date(millisecondsSince1970: $0))
            }
            let body = (entry.content ?? "").trimmed
            doneBodyLabel.text = body
            doneBodyLabel.isHidden = body.isEmpty
            var details: [String] = []
            if let images = entry.images, !images.isEmpty {
                details.append(NSLocalizedString("onboarding.plant.photo_added", comment: ""))
            }
            if entry.voiceKey != nil {
                details.append(NSLocalizedString("onboarding.plant.receipt_voice_v2", comment: ""))
            }
            receiptDetailLabel.text = details.joined(separator: " · ")
            receiptDetailLabel.isHidden = details.isEmpty
        }
        doneSummaryLabel?.text = NSLocalizedString(hasEntry
            ? "onboarding.plant.receipt_saved_v2" : "onboarding.plant.receipt_empty_v2", comment: "")
    }

    private func updatePrimaryTitle() {
        let key: String
        switch Stage(rawValue: page) ?? .welcome {
        case .welcome: key = "onboarding.plant.write_first_v2"
        case .write: key = hasDraftContent ? "onboarding.plant.save_continue_v2" : "onboarding.plant.skip_step"
        case .storage: key = "onboarding.plant.continue"
        case .done: key = "onboarding.plant.enter_home_v2"
        }
        primaryButton.setTitle(NSLocalizedString(key, comment: ""), for: .normal)
    }

    private var hasDraftContent: Bool {
        !((textView.text ?? "").trimmed.isEmpty) || photoKey != nil || voiceId != nil
    }

    // MARK: 翻页与收尾

    @objc private func primaryTapped() {
        guard !operationInProgress else { return }
        view.endEditing(true)
        switch Stage(rawValue: page) ?? .welcome {
        case .welcome:
            displayName = (nameField.text ?? "").trimmed
            persistDraft()
            goToPage(Stage.write.rawValue)
        case .write:
            saveThen { [weak self] in self?.goToPage(Stage.storage.rawValue) }
        case .storage:
            // Existing verified receipt or a skipped empty draft; if an old
            // draft was restored or edited, revalidate before showing success.
            saveThen { [weak self] in self?.goToPage(Stage.done.rawValue) }
        case .done:
            saveThen { [weak self] in self?.finish() }
        }
    }

    @objc private func backTapped() {
        guard !operationInProgress, page > 0 else { return }
        if isRecording {
            stopRecordingThen { [weak self] in self?.goToPage((self?.page ?? 1) - 1) }
            return
        }
        persistDraft()
        goToPage(page - 1)
    }

    @objc private func skipTapped() {
        guard !operationInProgress, page < Stage.done.rawValue else { return }
        displayName = (nameField.text ?? "").trimmed
        view.endEditing(true)
        // Skip skips instruction, NOT the user's diary. A failed save keeps
        // the draft and page; the successful result alone permits finishing.
        saveThen { [weak self] in self?.goToPage(Stage.done.rawValue) }
    }

    private func stopRecordingThen(_ next: @escaping () -> Void) {
        guard pendingAfterRecording == nil else { return }
        if recorder?.isRecording != true && !voiceStopping {
            // Authorization may still be pending; stop() is a no-op in that
            // state. Cancel only the not-yet-started recorder, invalidate its
            // late callback, and continue with the already written draft.
            voiceGeneration += 1
            recorder?.cancel()
            recorder = nil
            isRecording = false
            refreshVoiceButton()
            next()
            return
        }
        pendingAfterRecording = next
        setTransitionLocked(true)
        if !voiceStopping {
            voiceStopping = true
            recorder?.stop()
        }
    }

    private func saveThen(_ next: @escaping () -> Void) {
        guard !isSaving, !isPickingPhoto, !isFinishing else { return }
        if isRecording {
            stopRecordingThen { [weak self] in self?.saveThen(next) }
            return
        }
        voicePlayer.stopPlayback()
        saveEntryIfNeeded { [weak self] ok in
            guard let self = self else { return }
            guard ok else {
                if self.view.window != nil { self.showSaveFailed() }
                return
            }
            // A backgrounded/dismissed session leaves a recoverable draft,
            // not an unsolicited presentation or completion.
            guard self.view.window != nil, !self.isBeingDismissed,
                  UIApplication.shared.applicationState == .active else { return }
            next()
        }
    }

    private func finish() {
        guard !isFinishing else { return }
        isFinishing = true
        setTransitionLocked(true)
        BearyImportOnboarding.markSeen()
        clearDraft()
        let host = self.host
        let entryId = savedEntryId
        dismiss(animated: BearyMotion.animated(true)) {
            let chrome = host as? BearyChromeViewController
            if let entryId = entryId {
                chrome?.timelineVC?.refreshAfterPublish(entryId: entryId)
            } else {
                chrome?.timelineVC?.loadTimelineCachedOrRefresh()
            }
            // 09-N3：引导里写完首篇与编辑器发布同口径——先 refreshAll
            // 让已授权的当晚 21:00 提醒排上，再走首篇 priming 说明卡
            // （授权成功后 requestAuthorizationIfNeeded 内还会再 refresh）。
            // 没写首篇（entryId 为 nil）不问，避免无首篇先要权限。
            let presenter: UIViewController? = (chrome as UIViewController?) ?? host
            guard entryId != nil, let presenter = presenter else { return }
            BearyLocalNotifications.shared.refreshAll(force: true)
            BearyLocalNotifications.shared.promptAfterFirstEntryIfNeeded(from: presenter)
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
            return UIAction(title: name, state: weatherKey == key ? .on : .off) { [weak self] _ in
                guard let self = self else { return }
                self.weatherKey = key
                self.refreshChips()
                self.weatherChip.menu = self.makeWeatherMenu()
                self.persistDraft()
            }
        }
        actions.append(UIAction(
            title: NSLocalizedString("composer.weather_clear", comment: ""),
            attributes: .destructive) { [weak self] _ in
            guard let self = self else { return }
            self.weatherKey = nil
            self.refreshChips()
            self.weatherChip.menu = self.makeWeatherMenu()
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
        guard !operationInProgress else { return }
        if photoKey != nil {
            BearyConfirmSheet.show(from: self,
                title: NSLocalizedString("onboarding.plant.remove_photo", comment: ""),
                message: nil, actions: [
                    BearyConfirmSheet.Action(title: NSLocalizedString("onboarding.plant.remove_photo", comment: ""),
                                             style: .destructive, handler: { [weak self] in
                        guard let self = self, !self.operationInProgress else { return }
                        // Remove only the draft reference. The last saved
                        // entry may still own those original cached bytes.
                        self.photoKey = nil
                        self.photoDims = nil
                        self.refreshPhotoButton()
                        self.persistDraft()
                    }),
                    BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel),
                ])
            return
        }
        var config = PHPickerConfiguration()
        config.selectionLimit = 1
        config.filter = .images
        // 原图口径：钉住原始表示，系统自动模式可能转码丢 HDR。
        config.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = self
        present(picker, animated: BearyMotion.animated(true))
    }

    func picker(_ picker: PHPickerViewController,
                didFinishPicking results: [PHPickerResult]) {
        guard let provider = results.first?.itemProvider else {
            picker.dismiss(animated: BearyMotion.animated(true))
            return
        }
        isPickingPhoto = true
        setTransitionLocked(true)
        picker.dismiss(animated: BearyMotion.animated(true))
        provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { [weak self] data, _ in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = data.flatMap { Self.preparePickedPhoto($0) }
                DispatchQueue.main.async {
                    guard let self = self, self.isPickingPhoto else { return }
                    self.isPickingPhoto = false
                    self.setTransitionLocked(self.operationInProgress)
                    guard let result = result else {
                        if self.view.window != nil { self.showSaveFailed() }
                        return
                    }
                    self.photoKey = result.key
                    self.photoDims = result.dimensions
                    self.refreshPhotoButton()
                    self.persistDraft()
                }
            }
        }
    }

    private static func preparePickedPhoto(_ raw: Data) -> (key: String, dimensions: [Int]?)? {
        // Same original/HDR-preserving path, now off the main thread.
        let stripped = BearyImagePrep.strippedGPSData(raw) ?? raw
        let key = BearyCloudKitSync.cacheMediaData(stripped)
        guard BearyCloudKitSync.localMediaFileURL(forKey: key) != nil,
              BearyCloudKitSync.ensurePersistentMedia(forKey: key) else { return nil }
        let dims = BearyImagePrep.pixelSize(of: stripped).map { [$0.width, $0.height] }
        return (key, dims)
    }

    @objc private func voiceTapped() {
        guard !operationInProgress else { return }
        if isRecording {
            if recorder?.isRecording == true, !voiceStopping {
                voiceStopping = true
                recorder?.stop()
            } else if !voiceStopping {
                voiceGeneration += 1
                recorder?.cancel()
                recorder = nil
                isRecording = false
                refreshVoiceButton()
            }
            return
        }
        if let voiceId = voiceId {
            guard let url = Self.voiceFileURL(voiceId: voiceId, entryId: entryId),
                  voicePlayer.configure(fileURL: url,
                    name: NSLocalizedString("onboarding.plant.receipt_voice_v2", comment: "")) else {
                showSaveFailed()
                return
            }
            refreshVoiceButton()
            return
        }
        // 点行才申请麦克风（录音器内部要权限，被拒回 permissionDenied）。
        let recorder = BearyVoiceRecorder()
        recorder.recoveryOrigin = .init(kind: .onboarding, documentId: nil,
                                        accountId: BearySampleDiaries.guestAccountId, deviceOnly: true)
        self.recorder = recorder
        voiceGeneration += 1
        let generation = voiceGeneration
        voiceStopping = false
        lastVoiceSecond = -1
        recorder.onElapsed = { [weak self] elapsed, _ in
            guard let self = self, self.voiceGeneration == generation, self.isRecording else { return }
            let seconds = Int(elapsed)
            guard seconds != self.lastVoiceSecond else { return }
            self.lastVoiceSecond = seconds
            self.voiceStatusLabel.text = BearyVoiceStore.formattedRecordingTime(elapsed)
            self.voiceButton.accessibilityLabel = NSLocalizedString("onboarding.plant.recording", comment: "")
            self.voiceButton.accessibilityValue = self.voiceStatusLabel.text
        }
        recorder.onFinish = { [weak self] result in
            guard let self = self, self.voiceGeneration == generation else { return }
            self.isRecording = false
            self.voiceStopping = false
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
                } else if self.view.window != nil {
                    let alert = UIAlertController(title: nil,
                        message: NSLocalizedString(failure == .tooShort ? "composer.voice.too_short" : "composer.voice.record_failed", comment: ""),
                        preferredStyle: .alert)
                    alert.addAction(UIAlertAction(title: NSLocalizedString("common.done", comment: ""), style: .default))
                    self.present(alert, animated: BearyMotion.animated(true))
                }
            }
            self.refreshVoiceButton()
            if let pending = self.pendingAfterRecording {
                self.pendingAfterRecording = nil
                self.setTransitionLocked(self.operationInProgress)
                // User's already typed/recorded material remains safe when
                // a permission or recorder error interrupts this operation.
                if case .success = result { pending() }
            }
        }
        isRecording = true
        refreshVoiceButton()
        recorder.start(accountId: BearySampleDiaries.guestAccountId)
    }

    @objc private func removeVoiceTapped() {
        guard !operationInProgress, voiceId != nil, !isRecording else { return }
        BearyConfirmSheet.show(from: self,
            title: NSLocalizedString("onboarding.plant.remove_voice", comment: ""),
            message: nil, actions: [
                BearyConfirmSheet.Action(title: NSLocalizedString("onboarding.plant.remove_voice", comment: ""),
                                         style: .destructive, handler: { [weak self] in
                    guard let self = self, !self.operationInProgress else { return }
                    self.voicePlayer.clear()
                    // No destructive deletion before the new diary version
                    // has been saved. A previously saved recording must survive.
                    self.voiceId = nil
                    self.voiceDuration = nil
                    self.refreshVoiceButton()
                    self.persistDraft()
                }),
                BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel),
            ])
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
        guard !operationInProgress else { return }
        saveThen { [weak self] in
            guard let self = self, !self.isFinishing else { return }
            self.isFinishing = true
            self.setTransitionLocked(true)
            BearyImportOnboarding.markSeen()
            self.clearDraft()
            let host = self.host
            self.dismiss(animated: BearyMotion.animated(true)) {
                guard let host = host else { return }
                BearyDiaryImportCoordinator.startOnboardingImport(from: host)
            }
        }
    }

}

// MARK: - 真存第一篇与草稿

extension BearyPlantOnboardingViewController {

    /// 语音文件落点：未存时按 voiceId，存过 adopt 改名后按 entryId。
    private static func voiceFileURL(voiceId: String, entryId: String) -> URL? {
        if let url = BearyVoiceStore.fileURL(
            forVoiceId: voiceId, fileExtension: "m4a",
            accountId: BearySampleDiaries.guestAccountId),
           FileManager.default.fileExists(atPath: url.path) { return url }
        return BearyVoiceStore.audioURL(
            forEntryId: entryId, accountId: BearySampleDiaries.guestAccountId)
    }

    private enum SaveOutcome {
        case saved(Entry, adoptRevision: Bool)
        case empty
        case failed
    }

    private static func samePayload(_ left: BearyPlantOnboardingDraft,
                                    _ right: BearyPlantOnboardingDraft) -> Bool {
        var lhs = left
        var rhs = right
        lhs.displayName = nil; rhs.displayName = nil
        lhs.savedEntryId = nil; rhs.savedEntryId = nil
        lhs.savedUpdatedAt = nil; rhs.savedUpdatedAt = nil
        lhs.step = nil; rhs.step = nil
        return lhs == rhs
    }

    /// Main thread captures the draft once and locks the UI. Background work
    /// owns file reads/hash/serialization and the real serial diary commit.
    /// Completion is delivered even if the account generation changed.
    private func saveEntryIfNeeded(completion: @escaping (Bool) -> Void) {
        guard !isSaving, !isPickingPhoto else { completion(false); return }
        view.endEditing(true)
        let draft = makeDraftSnapshot()
        let previouslySaved = lastCommittedDraft
        let accountId = BearySampleDiaries.guestAccountId
        let generation = BearyEntrySync.shared.purgeGeneration(forAccountId: accountId)
        persistDraft()
        isSaving = true
        setTransitionLocked(true)
        primaryButton.setTitle(NSLocalizedString("onboarding.plant.saving_v2", comment: ""), for: .normal)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var outcome: SaveOutcome = .failed
            _ = BearyEntrySync.shared.runDiaryDiskWriteSync(accountId: accountId) {
                guard BearyEntrySync.shared.purgeGeneration(forAccountId: accountId) == generation else { return false }
                outcome = Self.commitDraft(draft, unchanged: previouslySaved.map {
                    Self.samePayload($0, draft)
                } ?? false)
                if case .failed = outcome { return false }; return true
            }
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isSaving = false
                self.setTransitionLocked(self.operationInProgress)
                self.updatePrimaryTitle()
                guard BearyEntrySync.shared.purgeGeneration(forAccountId: accountId) == generation else {
                    completion(false); return
                }
                switch outcome {
                case .saved(let entry, let adoptRevision):
                    self.savedReceipt = entry
                    self.savedEntryId = entry.id
                    if adoptRevision { self.savedUpdatedAt = entry.updatedAt }
                    self.lastCommittedDraft = draft
                case .empty:
                    self.savedReceipt = nil
                    self.savedEntryId = nil
                    self.savedUpdatedAt = nil
                    self.lastCommittedDraft = draft
                case .failed:
                    // Keep both the draft and previously committed bytes.
                    completion(false)
                    return
                }
                self.persistDraft()
                self.refreshDonePage()
                completion(true)
            }
        }
    }

    // Runs only on the shared diary queue; no reads of the controller/UI.
    private static func commitDraft(_ draft: BearyPlantOnboardingDraft, unchanged: Bool) -> SaveOutcome {
        let accountId = BearySampleDiaries.guestAccountId
        let text = draft.text.trimmed
        let hasContent = !text.isEmpty || draft.photoKey != nil || draft.voiceId != nil
        if BearyTombstoneStore.ids(.purge, accountId: accountId).contains(draft.entryId) { return .failed }
        if !hasContent && draft.savedEntryId == nil { return .empty }
        guard let found = BearyEntrySyncStore.loadEntries(accountId: accountId, byIds: [draft.entryId]) else { return .failed }
        guard let existing = found.first else {
            // A genuinely new UUID is absent. If an already-saved draft
            // is missing, do not resurrect it.
            if draft.savedEntryId != nil { return .failed }
            return hasContent ? writeDraft(draft, existing: nil) : .empty
        }
        // The user may clear the editor after saving. That is not explicit
        // permission to delete the last successfully published diary.
        guard existing.isContentExposable else { return .failed }
        if !hasContent || unchanged {
            return .saved(existing, adoptRevision: existing.updatedAt == draft.savedUpdatedAt)
        }
        // A prior write may have committed before the receipt callback
        // (interrupted app, old draft). Recognize the exact existing payload
        // rather than writing over it or creating a duplicate.
        if matchesDraft(existing, draft: draft) { return .saved(existing, adoptRevision: true) }
        // Old drafts lack a baseline revision; concurrent changes must not
        // be replaced by stale onboarding text or media.
        guard let revision = draft.savedUpdatedAt, existing.updatedAt == revision else { return .failed }
        return writeDraft(draft, existing: existing)
    }

    private static func matchesDraft(_ existing: Entry, draft: BearyPlantOnboardingDraft) -> Bool {
        guard (existing.content ?? "").trimmed == draft.text.trimmed,
              (existing.images ?? []) == (draft.photoKey.map { [$0] } ?? []),
              existing.weather == draft.weatherKey, (existing.tags ?? []) == draft.tags,
              existing.locationName == draft.locationName,
              existing.locationDistrict == draft.locationDistrict,
              existing.locationCountry == draft.locationCountry,
              existing.locationRegion == draft.locationRegion,
              existing.locationCity == draft.locationCity,
              existing.locationStreet == draft.locationStreet,
              existing.locationLatitude == draft.locationLatitude,
              existing.locationLongitude == draft.locationLongitude,
              existing.createdAt.map({ Calendar.current.isDate(
                Date(millisecondsSince1970: $0), inSameDayAs: Date(millisecondsSince1970: draft.dateMs)
              ) }) == true else { return false }
        guard let voiceId = draft.voiceId else { return existing.voiceKey == nil }
        guard let url = voiceFileURL(voiceId: voiceId, entryId: draft.entryId),
              let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber,
              let hash = try? BearyCloudKitSync.cacheMediaFile(
                  at: url, totalBytes: size.int64Value, progress: nil, isCancelled: { false }) else { return false }
        return existing.voiceKey == hash && existing.voiceDuration == draft.voiceDuration
    }

    private static func writeDraft(_ draft: BearyPlantOnboardingDraft, existing: Entry?) -> SaveOutcome {
        let accountId = BearySampleDiaries.guestAccountId
        let nowMs = Date.nowMs
        let calendar = Calendar.current
        let date = Date(millisecondsSince1970: draft.dateMs)
        var comps = calendar.dateComponents([.year, .month, .day], from: date)
        let time = calendar.dateComponents([.hour, .minute, .second], from: Date())
        comps.hour = time.hour
        comps.minute = time.minute
        comps.second = time.second
        guard let created = calendar.date(from: comps) else { return .failed }
        let createdMs = min(Int((created.timeIntervalSince1970 * 1000).rounded()), nowMs)
        // A first write constructs the entry; a subsequent write patches
        // only the fields edited by onboarding instead of replacing unrelated
        // data (e.g. a bookmark, snapshot, or a lock).
        var entry: Entry
        if let existing = existing {
            guard existing.isContentExposable else { return .failed }
            entry = existing
        } else {
            let dict: [String: Any] = [
                "id": draft.entryId, "author_id": accountId, "created_at": createdMs,
                "publish_at": createdMs, "updated_at": nowMs,
                "tz_name": TimeZone.current.identifier, "visibility": "private", "is_mine": true,
            ]
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            guard let data = try? JSONSerialization.data(withJSONObject: dict),
                  let newEntry = try? decoder.decode(Entry.self, from: data) else { return .failed }
            entry = newEntry
            entry.localOrigin = true
        }
        entry.content = draft.text.trimmed
        // Same date keeps the original timestamp; only an explicit date
        // change moves buckets. Old published date is preserved.
        let oldMs = existing?.createdAt
        if let oldMs = oldMs, calendar.isDate(Date(millisecondsSince1970: oldMs), inSameDayAs: date) {
            entry.createdAt = oldMs
        } else { entry.createdAt = createdMs }
        if existing == nil { entry.publishAt = createdMs }
        entry.updatedAt = max(nowMs, (existing?.updatedAt ?? 0) + 1)
        entry.weather = draft.weatherKey
        entry.tags = draft.tags
        entry.locationName = draft.locationName
        entry.locationDistrict = draft.locationDistrict
        entry.locationCountry = draft.locationCountry
        entry.locationRegion = draft.locationRegion
        entry.locationCity = draft.locationCity
        entry.locationStreet = draft.locationStreet
        entry.locationLatitude = draft.locationLatitude
        entry.locationLongitude = draft.locationLongitude
        if let key = draft.photoKey {
            guard BearyCloudKitSync.ensurePersistentMedia(forKey: key) else { return .failed }
            entry.images = [key]
            entry.imgDims = draft.photoDims.map { [key: $0] }
        } else { entry.images = []; entry.imgDims = nil }
        if let voiceId = draft.voiceId {
            guard let url = voiceFileURL(voiceId: voiceId, entryId: draft.entryId),
                  let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber,
                  let hash = try? BearyCloudKitSync.cacheMediaFile(
                    at: url, totalBytes: size.int64Value, progress: nil, isCancelled: { false }),
                  BearyCloudKitSync.ensurePersistentMedia(forKey: hash) else {
                return .failed
            }
            entry.voiceKey = hash
            entry.voiceDuration = draft.voiceDuration
            entry.voiceFileExtension = "m4a"
        } else {
            entry.voiceKey = nil
            entry.voiceDuration = nil
            entry.voiceFileExtension = nil
        }
        guard let actualDate = entry.createdAt,
              let dayKey = BearyBeijingDay.dayKey(ofMs: actualDate, tzName: entry.tzName) else { return .failed }
        // If the target day has an existing damaged archive, never silently
        // treat a failed read as a truly empty day and overwrite it.
        if BearyEntrySyncStore.loadDay(accountId: accountId, dayKey: dayKey) == nil {
            let main = BearyEntrySyncStore.dayFileURL(accountId: accountId, dayKey: dayKey)
            let backup = BearyEntrySyncStore.backupDir(accountId: accountId)?
                .appendingPathComponent(dayKey + ".json")
            if [main, backup].compactMap({ $0 }).contains(where: {
                FileManager.default.fileExists(atPath: $0.path)
            }) { return .failed }
        }
        guard BearyEntrySyncStore.upsertEntry(accountId: accountId, entry: entry,
                                             removeFromOtherDays: oldMs != nil && oldMs != entry.createdAt),
              let readback = BearyEntrySyncStore.loadEntries(accountId: accountId, byIds: [draft.entryId])?.first,
              readback.id == draft.entryId, readback.updatedAt == entry.updatedAt,
              readback.isContentExposable, readback.content == entry.content,
              (readback.images ?? []) == (entry.images ?? []),
              readback.voiceKey == entry.voiceKey else { return .failed }
        // Cache key is committed; no destructive replacement of any previous
        // recording before the transaction succeeds.
        if let voiceId = draft.voiceId {
            BearyVoiceStore.adopt(voiceId: voiceId, toEntryId: draft.entryId, accountId: accountId)
        }
        return .saved(readback, adoptRevision: true)
    }

    private func makeDraftSnapshot() -> BearyPlantOnboardingDraft {
        BearyPlantOnboardingDraft(
            entryId: entryId, text: textView.text ?? "",
            dateMs: Int(selectedDate.timeIntervalSince1970 * 1000),
            weatherKey: weatherKey,
            locationName: location?.name, locationDistrict: location?.district,
            locationCountry: location?.country, locationRegion: location?.region,
            locationCity: location?.city, locationStreet: location?.street,
            locationLatitude: location?.latitude, locationLongitude: location?.longitude,
            tags: tags, photoKey: photoKey, photoDims: photoDims,
            voiceId: voiceId, voiceDuration: voiceDuration, savedEntryId: savedEntryId,
            displayName: nil, step: page, savedUpdatedAt: savedUpdatedAt)
    }

    private func persistDraft() {
        if let data = try? JSONEncoder().encode(makeDraftSnapshot()) {
            UserDefaults.standard.set(data, forKey: draftStorageKey)
        }
    }

    private func restoreDraft() {
        guard let data = UserDefaults.standard.data(forKey: draftStorageKey),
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
        savedUpdatedAt = draft.savedUpdatedAt
        if !BearyLocalDisplayName.hasValue, let name = draft.displayName { displayName = name }
        if !draft.text.trimmed.isEmpty || draft.photoKey != nil || draft.voiceId != nil
            || draft.savedEntryId != nil || (draft.step ?? 0) > 0 {
            restoredStep = Stage.write.rawValue
        }
    }

    private func clearDraft() {
        UserDefaults.standard.removeObject(forKey: draftStorageKey)
    }
}

// MARK: - 藤蔓转场（空间源码 1:1：15 藤 + 110 叶 + 14 花 + 绿幕）

extension BearyPlantOnboardingViewController {

    private enum GardenTiming {
        static let grow: CFTimeInterval = 0.78
        static let hold: CFTimeInterval = 0.08
        static let recede: CFTimeInterval = 0.65
        static let cover = grow + hold
    }

    // Fixed 400×800 geometry and immutable textures. Only the container's
    // transform changes with screen size. No image rasterization on a tap.
    private struct GardenArtwork {
        static let leafColors: [UInt32] = [0x2E9E5B, 0x3CB36B, 0x57C47E,
                                           0x27854F, 0x6FCE8F, 0x1F7A45, 0x45B96F]
        static let petalColors: [UInt32] = [0xF97316, 0xF6A5C0, 0xFB923C, 0xF9C6D8]
        let leaves: [UInt32: CGImage]
        let flowers: [UInt32: CGImage]
        let wash: CGImage?
        static func render() -> GardenArtwork {
            var leaves: [UInt32: CGImage] = [:]
            var flowers: [UInt32: CGImage] = [:]
            for color in leafColors {
                leaves[color] = BearyPlantPalette.canopyLeafImage(
                    color: BearyPlantPalette.hex(color))?.cgImage
            }
            for color in petalColors {
                flowers[color] = BearyPlantPalette.canopyFlowerImage(
                    petal: BearyPlantPalette.hex(color))?.cgImage
            }
            // A soft gradient needs only a small texture, not a screen-sized
            // @3x bitmap. The wash is opaque at coverage, even if rendering fails.
            let wash = BearyPlantPalette.washImage(
                size: CGSize(width: 216, height: 432))?.cgImage
            return GardenArtwork(leaves: leaves, flowers: flowers, wash: wash)
        }
    }

    private func buildGarden() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gardenLayer.opacity = 0
        gardenLayer.masksToBounds = true
        gardenLayer.addSublayer(canopyLayer)
        canopyLayer.bounds = CGRect(x: 0, y: 0, width: 400, height: 800)
        view.layer.addSublayer(gardenLayer)
        CATransaction.commit()
    }

    private func layoutGarden() {
        let bounds = view.bounds
        guard bounds.width > 0, bounds.height > 0, bounds != gardenBounds else { return }
        if transitioning { cancelGardenTransition() }
        gardenBounds = bounds
        let scale = max(bounds.width / 400, bounds.height / 800)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gardenLayer.frame = bounds
        canopyLayer.position = CGPoint(x: bounds.width / 2, y: bounds.height / 2)
        canopyLayer.transform = CATransform3DMakeScale(scale, scale, 1)
        CATransaction.commit()
    }

    private func prepareGardenIfNeeded() {
        guard !gardenReady, !gardenPreparing else { return }
        gardenPreparing = true
        // All drawing is into private image contexts; UIKit view and CALayer
        // creation/attachment stay on the main thread.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let artwork = GardenArtwork.render()
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.gardenPreparing = false
                guard !self.gardenReady else { return }
                self.installGarden(artwork)
            }
        }
    }

    /// 空间同款 mulberry 种子 RNG（20261222）：同调用顺序逐片复现布局。
    private struct PlantRNG {
        var state: UInt32
        mutating func next() -> Double {
            state &+= 0x6D2B79F5
            var t = state
            t = (t ^ (t >> 15)) &* (t | 1)
            t ^= t &+ ((t ^ (t >> 7)) &* (t | 61))
            return Double(t ^ (t >> 14)) / 4294967296.0
        }
    }

    /// Build once in normalized coordinates, preserving the approved seed.
    private func installGarden(_ artwork: GardenArtwork) {
        guard !gardenReady else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let bounds = canopyLayer.bounds
        let scale: CGFloat = 1
        func pt(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: CGFloat(x), y: CGFloat(y))
        }
        var rng = PlantRNG(state: 20261222)

        // 绿幕 wash：inset -4%，峰值不透明整页铺满。
        washLayer.frame = CGRect(x: -bounds.width * 0.04,
                                 y: -bounds.height * 0.04,
                                 width: bounds.width * 1.08,
                                 height: bounds.height * 1.08)
        washLayer.backgroundColor = BearyPlantPalette.hex(0x175C33).cgColor
        washLayer.contents = artwork.wash
        washLayer.opacity = 0
        canopyLayer.addSublayer(washLayer)

        // 藤：主藤环 1 条（宽 6 #1F7A45）+ 支藤 14 条（宽 3.6 奇偶色）。
        func stemPath(_ segments: [(Double, Double, Double, Double,
                                    Double, Double, Double, Double)]) -> UIBezierPath {
            let path = UIBezierPath()
            for (index, seg) in segments.enumerated() {
                if index == 0 { path.move(to: pt(seg.0, seg.1)) }
                path.addCurve(to: pt(seg.6, seg.7),
                              controlPoint1: pt(seg.2, seg.3),
                              controlPoint2: pt(seg.4, seg.5))
            }
            return path
        }
        let mainPath = UIBezierPath()
        mainPath.move(to: pt(26, 774))
        mainPath.addCurve(to: pt(30, 90), controlPoint1: pt(14, 560),
                          controlPoint2: pt(16, 300))
        mainPath.addCurve(to: pt(150, 16), controlPoint1: pt(36, 34),
                          controlPoint2: pt(70, 18))
        mainPath.addLine(to: pt(300, 14))
        mainPath.addCurve(to: pt(390, 120), controlPoint1: pt(366, 14),
                          controlPoint2: pt(388, 40))
        mainPath.addCurve(to: pt(378, 716), controlPoint1: pt(394, 330),
                          controlPoint2: pt(392, 560))
        mainPath.addCurve(to: pt(268, 790), controlPoint1: pt(372, 772),
                          controlPoint2: pt(340, 788))
        mainPath.addLine(to: pt(120, 792))
        mainPath.addCurve(to: pt(26, 774), controlPoint1: pt(62, 792),
                          controlPoint2: pt(32, 788))
        mainPath.close()
        let branchPaths: [(Double, Double, Double, Double,
                           Double, Double, Double, Double)] = [
            (18, 150, 110, 190, 160, 260, 196, 360),
            (382, 120, 300, 180, 252, 250, 216, 352),
            (14, 430, 100, 420, 158, 392, 198, 404),
            (388, 452, 302, 438, 252, 414, 210, 406),
            (30, 700, 116, 650, 162, 570, 192, 470),
            (374, 706, 292, 652, 246, 566, 218, 468),
            (120, 16, 150, 120, 176, 220, 196, 330),
            (292, 14, 262, 118, 240, 224, 220, 332),
            (110, 790, 140, 690, 168, 580, 190, 486),
            (300, 790, 268, 688, 242, 580, 220, 486),
            (16, 300, 90, 320, 150, 356, 196, 392),
            (386, 300, 312, 322, 256, 358, 214, 394),
            (20, 580, 94, 556, 150, 500, 190, 448),
            (384, 584, 310, 558, 258, 502, 218, 450),
        ]
        func addStem(_ path: UIBezierPath, width: CGFloat,
                     color: UInt32, order: Double) {
            let layer = CAShapeLayer()
            layer.frame = bounds
            layer.path = path.cgPath
            layer.fillColor = UIColor.clear.cgColor
            layer.strokeColor = BearyPlantPalette.hex(color).cgColor
            layer.lineWidth = width * scale
            layer.lineCap = .round
            layer.lineJoin = .round
            layer.strokeEnd = 0
            canopyLayer.addSublayer(layer)
            stemLayers.append((layer, order))
        }
        addStem(mainPath, width: 6, color: 0x1F7A45, order: 0)
        for (index, seg) in branchPaths.enumerated() {
            addStem(stemPath([seg]), width: 3.6,
                    color: index % 2 == 0 ? 0x27854F : 0x1F7A45,
                    order: 0.25 + Double(index % 5) * 0.09)
        }

        // 叶位：周边 44（每点 rand 内缩、size）+ 网格 66（x/y 抖动、size）。
        var leafPoints: [(x: Double, y: Double, size: Double)] = []
        for index in 0..<44 {
            let inset = 6 + rng.next() * 46
            let size = 74 + rng.next() * 58
            let distance = Double(index) / 44 * 2400
            let x: Double
            let y: Double
            if distance < 400 {
                x = distance; y = inset
            } else if distance < 1200 {
                x = 400 - inset; y = distance - 400
            } else if distance < 1600 {
                x = 400 - (distance - 1200); y = 800 - inset
            } else {
                x = inset; y = 800 - (distance - 1600)
            }
            leafPoints.append((x, y, size))
        }
        for gy in 0..<11 {
            for gx in 0..<6 {
                let x = 34 + Double(gx) * 66 + (rng.next() * 44 - 22)
                let y = 36 + Double(gy) * 72 + (rng.next() * 46 - 23)
                let size = 66 + rng.next() * 62
                leafPoints.append((x, y, size))
            }
        }
        // 逐叶取色/旋转/jitter（每叶 3 次 rand，顺序同空间）。
        let leafColors = GardenArtwork.leafColors
        for point in leafPoints {
            let color = leafColors[Int(rng.next() * 7) % 7]
            let rotation = Double(Int(rng.next() * 360)) * .pi / 180
            let jitter = rng.next()
            let edge = max(0, min(min(point.x, 400 - point.x) / 200,
                                  min(point.y, 800 - point.y) / 400))
            let layer = CALayer()
            let leafScale = CGFloat(point.size / 62) * scale
            layer.bounds = CGRect(x: 0, y: 0, width: 46 * leafScale,
                                  height: 64 * leafScale)
            layer.anchorPoint = CGPoint(x: 0.5, y: 31.0 / 64.0)
            layer.position = pt(point.x, point.y)
            layer.contents = artwork.leaves[color]
            layer.contentsScale = 2
            layer.opacity = 0
            layer.transform = Self.gardenTransform(scale: 0.001, rotation: rotation)
            canopyLayer.addSublayer(layer)
            leafLayers.append((layer, edge, jitter, rotation))
        }

        // 花 14 朵：逐花 fx/fy/size/jitter，瓣色 i%4 循环，无旋转。
        let petalColors = GardenArtwork.petalColors
        for index in 0..<14 {
            let fx = 30 + rng.next() * 340
            let fy = 30 + rng.next() * 740
            let size = 26 + rng.next() * 22
            let jitter = rng.next()
            let edge = max(0, min(min(fx, 400 - fx) / 200,
                                  min(fy, 800 - fy) / 400))
            let color = petalColors[index % 4]
            let layer = CALayer()
            let diameter = CGFloat(39 * size / 30) * scale
            layer.bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
            layer.position = pt(fx, fy)
            layer.contents = artwork.flowers[color]
            layer.contentsScale = 2
            layer.opacity = 0
            layer.transform = Self.gardenTransform(scale: 0.001)
            canopyLayer.addSublayer(layer)
            flowerLayers.append((layer, edge, jitter))
        }
        gardenReady = true
    }

    // Every animated property has exactly one owner per phase. Keyframe
    // slices contain the delay and hold explicitly; no backwards fill from
    // a future retreat can override a currently growing leaf or stem.
    private static func gardenTransform(scale: Double, rotation: Double = 0) -> CATransform3D {
        CATransform3DScale(CATransform3DMakeRotation(CGFloat(rotation), 0, 0, 1),
                           CGFloat(scale), CGFloat(scale), 1)
    }

    private static func gardenKeys(_ path: String, values: [Any],
                                   times: [Double], duration: Double) -> CAKeyframeAnimation {
        let animation = CAKeyframeAnimation(keyPath: path)
        animation.values = values
        animation.keyTimes = times.map { NSNumber(value: min(1, max(0, $0 / duration))) }
        animation.duration = duration
        // Delay/hold segments have identical endpoints; easing applies only
        // to actual movement, never a second animation on the same property.
        animation.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut),
                                          count: max(0, values.count - 1))
        return animation
    }

    private static func phaseKeys(_ path: String, delay: Double, span: Double,
                                  middle: (Any, Double)? = nil,
                                  from: Any, to: Any, duration: Double) -> CAKeyframeAnimation {
        var times = [0.0]
        var values = [from]
        if delay > 0 { times.append(delay); values.append(from) }
        if let middle = middle {
            times.append(delay + span * middle.1); values.append(middle.0)
        }
        times.append(delay + span); values.append(to)
        if delay + span < duration { times.append(duration); values.append(to) }
        return gardenKeys(path, values: values, times: times, duration: duration)
    }

    private func addPhase(to layer: CALayer, animations: [CAAnimation], duration: Double) {
        let group = CAAnimationGroup()
        group.animations = animations
        group.duration = duration
        // beginTime 0 is assigned at the same transaction commit. Children
        // have relative times. Model values are already set with actions off.
        layer.add(group, forKey: "garden.phase")
    }

    private func setGardenPose(covered: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for child in canopyLayer.sublayers ?? [] { child.removeAllAnimations() }
        washLayer.opacity = covered ? 1 : 0
        for stem in stemLayers { stem.layer.strokeEnd = covered ? 1 : 0 }
        for leaf in leafLayers {
            leaf.layer.transform = Self.gardenTransform(
                scale: covered ? 1 : 0.001, rotation: leaf.rotation)
            leaf.layer.opacity = covered ? 1 : 0
        }
        for flower in flowerLayers {
            flower.layer.transform = Self.gardenTransform(scale: covered ? 1 : 0.001)
            flower.layer.opacity = covered ? 1 : 0
        }
        gardenLayer.opacity = covered ? 1 : 0
        CATransaction.commit()
    }

    #if DEBUG
    /// Screenshot test: same normalized geometry and phase schedule. Only
    /// debug freeze may synchronously prepare artwork, never the tap path.
    func renderVineFrame(progress: Double) {
        if !gardenReady { installGarden(GardenArtwork.render()) }
        layoutGarden()
        let time = min(1, max(0, progress)) * (GardenTiming.cover + GardenTiming.recede)
        let retreat = time >= GardenTiming.cover
        if retreat, page == Stage.welcome.rawValue { showPage(Stage.write.rawValue, animated: false) }
        let t = retreat ? time - GardenTiming.cover : time
        func eased(_ value: Double) -> Double {
            let x = min(1, max(0, value))
            return x * x * (3 - 2 * x)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gardenLayer.opacity = 1
        washLayer.opacity = Float(retreat ? 1 - eased((t - 0.16) / 0.43)
                                         : eased((t - 0.10) / 0.49))
        for stem in stemLayers {
            let local = retreat ? eased((t - 0.10 - (1 - stem.order) * 0.10) / 0.44)
                                : eased((t - stem.order * 0.24) / 0.46)
            stem.layer.strokeEnd = CGFloat(retreat ? 1 - local : local)
        }
        for leaf in leafLayers {
            let delay = retreat ? (1 - leaf.edge) * 0.23 + leaf.jitter * 0.05
                                : leaf.edge * 0.25 + leaf.jitter * 0.07
            let elapsed = t - delay
            let local = eased(elapsed / (retreat ? 0.34 : 0.39))
            let scale = retreat ? 1 - 0.999 * local : (local < 0.72
                ? 0.001 + 1.059 * local / 0.72 : 1.06 - 0.06 * (local - 0.72) / 0.28)
            let rotation = leaf.rotation + (retreat ? local * 26
                : (local < 0.72 ? -24 + 28 * local / 0.72 : 4 - 4 * (local - 0.72) / 0.28)) * .pi / 180
            leaf.layer.transform = Self.gardenTransform(scale: scale, rotation: rotation)
            leaf.layer.opacity = Float(retreat ? 1 - eased((elapsed - 0.19) / 0.15)
                                               : eased(elapsed / 0.08))
        }
        for flower in flowerLayers {
            let delay = retreat ? (1 - flower.edge) * 0.15 : 0.29 + flower.jitter * 0.13
            let elapsed = t - delay
            let local = eased(elapsed / (retreat ? 0.26 : 0.32))
            let scale = retreat ? 1 - 0.999 * local : (local < 0.7
                ? 0.001 + 1.119 * local / 0.7 : 1.12 - 0.12 * (local - 0.7) / 0.3)
            flower.layer.transform = Self.gardenTransform(scale: scale)
            flower.layer.opacity = Float(retreat ? 1 - eased((elapsed - 0.12) / 0.14)
                                                 : eased(elapsed / 0.09))
        }
        CATransaction.commit()
    }
    #endif

    private func showPage(_ index: Int, animated: Bool) {
        resetSwipeOffset(animated: false)
        page = index
        for (offset, pageView) in pageViews.enumerated() {
            pageView.isHidden = offset != index
            pageView.alpha = 1
            pageView.transform = .identity
        }
        for item in riseGroups[index] { item.alpha = 1; item.transform = .identity }
        backButton.isHidden = index == Stage.welcome.rawValue
        skipButton.isHidden = index >= Self.pageCount - 1
        primaryButton.isHidden = false
        updateStepProgress(index)
        persistDraft()
        updatePrimaryTitle()
        if animated, index < riseGroups.count, BearyMotion.animated(true) {
            let delays: [TimeInterval] = [0.00, 0.04, 0.08, 0.12]
            for (offset, item) in riseGroups[index].enumerated() {
                item.alpha = 0
                item.transform = CGAffineTransform(translationX: 0, y: 8)
                UIView.animate(withDuration: 0.30, // beary-lint: allow
                               delay: delays[min(offset, delays.count - 1)],
                               options: [.curveEaseOut, .allowUserInteraction]) {
                    item.alpha = 1
                    item.transform = .identity
                }
            }
        }
    }

    private func setTransitionLocked(_ locked: Bool) {
        primaryButton.isEnabled = !locked
        backButton.isEnabled = !locked
        skipButton.isEnabled = !locked
        contentContainer.isUserInteractionEnabled = !locked
    }

    private func goToPage(_ index: Int) {
        guard !operationInProgress, index != page,
              index >= 0, index < Self.pageCount else { return }
        transitioning = true
        transitionGeneration += 1
        let generation = transitionGeneration
        setTransitionLocked(true)
        textView.resignFirstResponder()
        // If the user advances before the one-time warmup finishes, never
        // block the main thread waiting for artwork. Use a short native fade.
        guard BearyMotion.animated(true) else {
            fadeToPage(index, generation: generation)
            return
        }
        // Artwork is prepared once. Every later page change reuses the same
        // canopy grow/cover/recede; slide is only the warmup fallback.
        guard gardenReady else {
            slideToPage(index, generation: generation)
            return
        }

        setGardenPose(covered: false)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gardenLayer.opacity = 1
        CATransaction.setCompletionBlock { [weak self] in
            DispatchQueue.main.async {
                guard let self = self, self.transitioning,
                      self.transitionGeneration == generation else { return }
                // Coverage is actually complete. Hold the opaque wash while
                // the new page lays out; NEVER schedule uncover in advance.
                self.showPage(index, animated: true)
                self.view.layoutIfNeeded()
                guard self.transitioning, self.transitionGeneration == generation else { return }
                // Page navigation uses the existing visual press/gesture feedback only.
                self.recedeGarden(generation: generation)
            }
        }
        let duration = GardenTiming.cover
        washLayer.opacity = 1
        addPhase(to: washLayer, animations: [
            Self.phaseKeys("opacity", delay: 0.10, span: 0.49,
                           from: 0.0, to: 1.0, duration: duration)
        ], duration: duration)
        for stem in stemLayers {
            stem.layer.strokeEnd = 1
            addPhase(to: stem.layer, animations: [
                Self.phaseKeys("strokeEnd", delay: stem.order * 0.24, span: 0.46,
                               from: 0.0, to: 1.0, duration: duration)
            ], duration: duration)
        }
        for leaf in leafLayers {
            let delay = leaf.edge * 0.25 + leaf.jitter * 0.07
            let initial = Self.gardenTransform(scale: 0.001, rotation: leaf.rotation - 24 * .pi / 180)
            let peak = Self.gardenTransform(scale: 1.06, rotation: leaf.rotation + 4 * .pi / 180)
            let final = Self.gardenTransform(scale: 1, rotation: leaf.rotation)
            leaf.layer.transform = final
            leaf.layer.opacity = 1
            addPhase(to: leaf.layer, animations: [
                Self.phaseKeys("transform", delay: delay, span: 0.39,
                               middle: (NSValue(caTransform3D: peak), 0.72),
                               from: NSValue(caTransform3D: initial), to: NSValue(caTransform3D: final),
                               duration: duration),
                Self.phaseKeys("opacity", delay: delay, span: 0.08,
                               from: 0.0, to: 1.0, duration: duration)
            ], duration: duration)
        }
        for flower in flowerLayers {
            let delay = 0.29 + flower.jitter * 0.13
            let final = Self.gardenTransform(scale: 1)
            flower.layer.transform = final
            flower.layer.opacity = 1
            addPhase(to: flower.layer, animations: [
                Self.phaseKeys("transform", delay: delay, span: 0.32,
                               middle: (NSValue(caTransform3D: Self.gardenTransform(scale: 1.12)), 0.7),
                               from: NSValue(caTransform3D: Self.gardenTransform(scale: 0.001)),
                               to: NSValue(caTransform3D: final), duration: duration),
                Self.phaseKeys("opacity", delay: delay, span: 0.09,
                               from: 0.0, to: 1.0, duration: duration)
            ], duration: duration)
        }
        CATransaction.commit()
    }

    private func recedeGarden(generation: Int) {
        guard transitioning, transitionGeneration == generation else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self] in
            DispatchQueue.main.async {
                guard let self = self, self.transitioning,
                      self.transitionGeneration == generation else { return }
                self.finishGardenTransition()
                self.announcePageAndFocus()
            }
        }
        let duration = GardenTiming.recede
        for leaf in leafLayers {
            let delay = (1 - leaf.edge) * 0.23 + leaf.jitter * 0.05
            let from = Self.gardenTransform(scale: 1, rotation: leaf.rotation)
            let to = Self.gardenTransform(scale: 0.001, rotation: leaf.rotation + 26 * .pi / 180)
            leaf.layer.transform = to
            leaf.layer.opacity = 0
            addPhase(to: leaf.layer, animations: [
                Self.phaseKeys("transform", delay: delay, span: 0.34,
                               from: NSValue(caTransform3D: from), to: NSValue(caTransform3D: to),
                               duration: duration),
                Self.phaseKeys("opacity", delay: delay + 0.19, span: 0.15,
                               from: 1.0, to: 0.0, duration: duration)
            ], duration: duration)
        }
        for flower in flowerLayers {
            let delay = (1 - flower.edge) * 0.15
            let to = Self.gardenTransform(scale: 0.001)
            flower.layer.transform = to
            flower.layer.opacity = 0
            addPhase(to: flower.layer, animations: [
                Self.phaseKeys("transform", delay: delay, span: 0.26,
                               from: NSValue(caTransform3D: Self.gardenTransform(scale: 1)),
                               to: NSValue(caTransform3D: to), duration: duration),
                Self.phaseKeys("opacity", delay: delay + 0.12, span: 0.14,
                               from: 1.0, to: 0.0, duration: duration)
            ], duration: duration)
        }
        for stem in stemLayers {
            stem.layer.strokeEnd = 0
            addPhase(to: stem.layer, animations: [
                Self.phaseKeys("strokeEnd", delay: 0.10 + (1 - stem.order) * 0.10,
                               span: 0.44, from: 1.0, to: 0.0, duration: duration)
            ], duration: duration)
        }
        washLayer.opacity = 0
        addPhase(to: washLayer, animations: [
            Self.phaseKeys("opacity", delay: 0.16, span: 0.43,
                           from: 1.0, to: 0.0, duration: duration)
        ], duration: duration)
        CATransaction.commit()
    }

    private func slideToPage(_ index: Int, generation: Int) {
        let from = page
        let outgoing = pageViews[from]
        let direction: CGFloat = index > from ? 1 : -1
        showPage(index, animated: false)
        let incoming = pageViews[index]
        // Same container and fixed header/footer, so both pages move a short
        // distance on the same axis. No layout bounce or new modal.
        outgoing.isHidden = false
        contentContainer.bringSubviewToFront(incoming)
        incoming.alpha = 0
        incoming.transform = CGAffineTransform(translationX: 14 * direction, y: 0)
        UIView.animate(withDuration: 0.28, delay: 0, // beary-lint: allow
                       options: [.curveEaseInOut, .beginFromCurrentState]) {
            outgoing.alpha = 0
            outgoing.transform = CGAffineTransform(translationX: -14 * direction, y: 0)
            incoming.alpha = 1
            incoming.transform = .identity
        } completion: { [weak self] _ in
            guard let self = self, self.transitioning, self.transitionGeneration == generation else { return }
            outgoing.isHidden = true
            outgoing.alpha = 1
            outgoing.transform = .identity
            self.finishGardenTransition()
            self.announcePageAndFocus()
        }
    }

    private func announcePageAndFocus() {
        if page == Stage.write.rawValue, view.window != nil, !UIAccessibility.isVoiceOverRunning {
            textView.becomeFirstResponder()
        }
        if UIAccessibility.isVoiceOverRunning, page < pageTitleLabels.count {
            UIAccessibility.post(notification: .screenChanged, argument: pageTitleLabels[page])
        }
    }

    private func fadeToPage(_ index: Int, generation: Int) {
        UIView.animate(withDuration: 0.14, delay: 0, // beary-lint: allow
                       options: [.curveEaseIn, .beginFromCurrentState]) {
            self.pageViews[self.page].alpha = 0
        } completion: { [weak self] _ in
            guard let self = self, self.transitioning,
                  self.transitionGeneration == generation else { return }
            self.showPage(index, animated: false)
            self.pageViews[index].alpha = 0
            UIView.animate(withDuration: 0.2, delay: 0, // beary-lint: allow
                           options: [.curveEaseOut, .beginFromCurrentState]) {
                self.pageViews[index].alpha = 1
            } completion: { [weak self] _ in
                guard let self = self, self.transitioning,
                      self.transitionGeneration == generation else { return }
                self.finishGardenTransition()
                self.announcePageAndFocus()
            }
        }
    }

    private func finishGardenTransition() {
        setGardenPose(covered: false)
        transitioning = false
        setTransitionLocked(operationInProgress)
    }

    private func cancelGardenTransition() {
        transitionGeneration += 1
        for pageView in pageViews { pageView.layer.removeAllAnimations() }
        for group in riseGroups { for item in group { item.layer.removeAllAnimations() } }
        UIView.performWithoutAnimation {
            showPage(page, animated: false)
            if page < riseGroups.count {
                for item in riseGroups[page] { item.alpha = 1; item.transform = .identity }
            }
        }
        finishGardenTransition()
    }

}

/// 植物装饰色板与精灵：只供 canopy 转场，
/// 静态模块一律走 BearyColors/BearyDynamicType 现行 token。
enum BearyPlantPalette {
    static func hex(_ value: UInt32) -> UIColor {
        UIColor(red: CGFloat((value >> 16) & 0xFF) / 255,
                green: CGFloat((value >> 8) & 0xFF) / 255,
                blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }

    /// 空间叶形原文：M0,-31 C19,-19 23,9 0,33 C-23,9 -19,-19 0,-31，
    /// 叶脉 M0,-26 C1,-8 1,12 0,29，白 55% 线宽 2.2（此处 2 倍绘制）。
    static func canopyLeafImage(color: UIColor) -> UIImage? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = false
        return UIGraphicsImageRenderer(
            size: CGSize(width: 92, height: 128), format: format).image { _ in
            let path = UIBezierPath()
            path.move(to: CGPoint(x: 46, y: 0))
            path.addCurve(to: CGPoint(x: 46, y: 128),
                          controlPoint1: CGPoint(x: 84, y: 24),
                          controlPoint2: CGPoint(x: 92, y: 80))
            path.addCurve(to: CGPoint(x: 46, y: 0),
                          controlPoint1: CGPoint(x: 0, y: 80),
                          controlPoint2: CGPoint(x: 8, y: 24))
            path.close()
            color.setFill()
            path.fill()
            UIColor.white.withAlphaComponent(0.55).setStroke()
            let vein = UIBezierPath()
            vein.move(to: CGPoint(x: 46, y: 10))
            vein.addCurve(to: CGPoint(x: 46, y: 120),
                          controlPoint1: CGPoint(x: 48, y: 46),
                          controlPoint2: CGPoint(x: 48, y: 86))
            vein.lineWidth = 4.4
            vein.lineCapStyle = .round
            vein.stroke()
        }
    }

    /// 空间花原文：5 瓣圆环布半径 10、瓣 r=9.5，花心 r=6 #FFD166
    /// （此处 2 倍绘制，画布 78）。
    static func canopyFlowerImage(petal: UIColor) -> UIImage? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = false
        return UIGraphicsImageRenderer(
            size: CGSize(width: 78, height: 78), format: format).image { _ in
            let center = CGPoint(x: 39, y: 39)
            petal.setFill()
            for index in 0..<5 {
                let angle = CGFloat(index) / 5 * .pi * 2
                let petalCenter = CGPoint(
                    x: center.x + cos(angle) * 20,
                    y: center.y + sin(angle) * 20)
                UIBezierPath(ovalIn: CGRect(
                    x: petalCenter.x - 19, y: petalCenter.y - 19,
                    width: 38, height: 38)).fill()
            }
            hex(0xFFD166).setFill()
            UIBezierPath(ovalIn: CGRect(
                x: center.x - 12, y: center.y - 12,
                width: 24, height: 24)).fill()
        }
    }

    /// 空间绿幕原文：5 层 radial + linear 160deg，峰值不透明。
    static func washImage(size: CGSize) -> UIImage? {
        guard size.width > 0, size.height > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let cg = context.cgContext
            let colors = [hex(0x175C33).cgColor, hex(0x0F4A29).cgColor,
                          hex(0x14532D).cgColor] as CFArray
            if let gradient = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors,
                locations: [0, 0.55, 1]) {
                // CSS linear-gradient(160deg)：自上顺时针 160 度方向。
                let angle = 160 * CGFloat.pi / 180
                let direction = CGPoint(x: sin(angle), y: -cos(angle))
                let length = abs(size.width * direction.x)
                    + abs(size.height * direction.y)
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                cg.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: center.x - direction.x * length / 2,
                                   y: center.y - direction.y * length / 2),
                    end: CGPoint(x: center.x + direction.x * length / 2,
                                 y: center.y + direction.y * length / 2),
                    options: [.drawsBeforeStartLocation,
                              .drawsAfterEndLocation])
            }
            // (色, cx%, cy%, rx, ry, 透明止点) 照空间 radial-gradient 原文，
            // px 按 400×800 基准随画布缩放，椭圆用坐标变换绘制。
            let blobs: [(UInt32, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat)] = [
                (0x2F9E5F, 0.12, 0.08, 420, 320, 0.62),
                (0x27854F, 0.88, 0.14, 460, 360, 0.64),
                (0x1D7040, 0.50, 0.52, 520, 420, 0.70),
                (0x256F45, 0.10, 0.92, 460, 380, 0.64),
                (0x2B8A52, 0.92, 0.90, 440, 360, 0.62),
            ]
            for blob in blobs {
                let center = CGPoint(x: size.width * blob.1,
                                     y: size.height * blob.2)
                let radiusX = blob.3 * size.width / 432
                let radiusY = blob.4 * size.height / 864
                let blobColors = [hex(blob.0).cgColor,
                                  hex(blob.0).withAlphaComponent(0).cgColor]
                    as CFArray
                guard let gradient = CGGradient(
                    colorsSpace: CGColorSpaceCreateDeviceRGB(),
                    colors: blobColors,
                    locations: [0, blob.5]) else { continue }
                cg.saveGState()
                cg.translateBy(x: center.x, y: center.y)
                cg.scaleBy(x: radiusX, y: radiusY)
                cg.drawRadialGradient(
                    gradient, startCenter: .zero, startRadius: 0,
                    endCenter: .zero, endRadius: 1,
                    options: [.drawsAfterEndLocation])
                cg.restoreGState()
            }
        }
    }
}
