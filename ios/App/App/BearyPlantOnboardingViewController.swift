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
// 转场 canopy 按空间「Beary 植物生长引导预览」源码 1:1 移植
// （2026-12-23 Li 定）：400×800 slice 铺满，1 主藤环 + 14 支藤
// + 110 叶 + 14 花 + 整页不透明绿幕，种子 20261222 同生成顺序；
// 生长约 0.97s、停留 0.11s 换页、退去约 0.8s，总约 1.88s；
// 减动效 140ms 淡出 + 200ms 淡入。动效 skill：rossark-motion
// （种子错峰/变换只动 transform+opacity）、choreograph（重叠
// 编排不排队）、animate（弹簧曲线原值）。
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
    var displayName: String?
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
    private let primaryButton = BearyButton(style: .heroInk)
    private let vineProgress = BearyPlantVineProgressView()
    private var footerBottomConstraint: NSLayoutConstraint?

    // 五页熊（poses-1to1 SVG 原样转 PDF 矢量资产，禁止重描）
    private var bearViews: [UIImageView] = []
    private let nameField = UITextField()
    private var writeTitleLabel: UILabel?
    private var storeTitleLabel: UILabel?
    private var doneTitleLabel: UILabel?
    private var doneSummaryLabel: UILabel?
    private var displayName: String {
        get { UserDefaults.standard.string(forKey: "beary.user.displayName") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "beary.user.displayName") }
    }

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
    private var stemLayers: [(layer: CAShapeLayer, order: Double)] = []
    private var leafLayers: [(layer: CALayer, edge: Double,
                              jitter: Double, rotation: Double)] = []
    private var flowerLayers: [(layer: CALayer, edge: Double,
                                jitter: Double)] = []
        private var gardenBounds: CGRect = .zero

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
        buildPages()
        buildBears()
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
            rebuildGardenPaths(from: page, to: min(page + 1, Self.pageCount - 1))
        }
        #if DEBUG
        // Screenshot freeze: -BearyPlantCanopyFreeze <0-1> pins the
        // canopy at one progress value so peak frames are captured
        // deterministically instead of racing the 1.88s transition.
        let args = ProcessInfo.processInfo.arguments
        if let idx = args.firstIndex(of: "-BearyPlantCanopyFreeze"),
           idx + 1 < args.count, let progress = Double(args[idx + 1]),
           view.bounds.width > 0 {
            renderVineFrame(progress: progress)
        }
        #endif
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
        primaryButton.translatesAutoresizingMaskIntoConstraints = false
        primaryButton.setTitle(NSLocalizedString("onboarding.plant.continue", comment: ""), for: .normal)
        primaryButton.addTarget(self, action: #selector(primaryTapped), for: .touchUpInside)

        // 主钮不覆写工厂样式：heroInk（56 高、圆角 single、ink 底
        // bg 字）与 primaryPill(.orange)（橙底 onBrand 字）同高并排。
        vineProgress.translatesAutoresizingMaskIntoConstraints = false
        vineProgress.heightAnchor.constraint(equalToConstant: 34).isActive = true // beary-lint: allow（页脚藤进度 280×34 规格）
        let footer = UIStackView(arrangedSubviews: [vineProgress, primaryButton])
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

    private func advanceFromSwipe() { primaryTapped() }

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
        _ = makePage(stack: buildIntroPage())
        _ = makePage(stack: buildNamePage())
        _ = makePage(stack: buildWritePage())
        _ = makePage(stack: buildStorePage())
        _ = makePage(stack: buildDonePage())
    }

    /// 熊原样矢量资产：探头卡推屏外、趴姿标题右上、坐姿右下、站姿居中；
    /// 第 3/4 页熊缩小避开内容与按钮（Li 2026-12-23 真机截图指出）。
    private func buildBears() {
        // 探头姿态图里熊在深色卡一侧：右探头要用 peek_left
        // （熊在卡左侧），把卡推到屏外只露一截，熊完整露在屏内；
        // 左探头反之。此前名字与锚边同向，熊被推出屏、只剩灰块。
        let names = ["mascot_peek_left", "mascot_sit", "mascot_lean",
                     "mascot_peek_right", "mascot_stand"]
        // 五姿态原图宽高比（poses-1to1），禁止拉成正方形。
        let ratios: [CGFloat] = [313.0 / 318.0, 306.0 / 274.0, 303.0 / 348.0,
                                 313.0 / 318.0, 408.0 / 242.0]
        for (index, name) in names.enumerated() {
            let bear = UIImageView(image: UIImage(named: name)?.withRenderingMode(.alwaysOriginal))
            bear.translatesAutoresizingMaskIntoConstraints = false
            bear.contentMode = .scaleAspectFit
            bear.isUserInteractionEnabled = false
            bear.isAccessibilityElement = false
            contentContainer.addSubview(bear)
            bearViews.append(bear)
            let width: CGFloat = [210, 170, 92, 110, 150][index] // beary-lint: allow（熊姿态定宽）
            var constraints = [
                bear.widthAnchor.constraint(equalToConstant: width),
                bear.heightAnchor.constraint(equalTo: bear.widthAnchor, multiplier: ratios[index]),
            ]
            switch index {
            case 0: // 右探头：卡在屏外右侧只露一截，熊在屏内
                constraints += [
                    bear.trailingAnchor.constraint(
                        equalTo: contentContainer.trailingAnchor, constant: 104),
                    bear.topAnchor.constraint(
                        equalTo: contentContainer.topAnchor, constant: BearySpace.xxl),
                ]
            case 1: // 坐姿输入卡右下
                constraints += [
                    bear.trailingAnchor.constraint(
                        equalTo: contentContainer.trailingAnchor, constant: -BearySpace.lg),
                    bear.bottomAnchor.constraint(
                        equalTo: contentContainer.bottomAnchor, constant: -BearySpace.lg),
                ]
            case 2: // 趴姿缩小贴标题右上空位，不压书写卡与按钮
                constraints += [
                    bear.trailingAnchor.constraint(
                        equalTo: contentContainer.trailingAnchor, constant: -BearySpace.lg),
                    bear.topAnchor.constraint(
                        equalTo: contentContainer.topAnchor),
                ]
            case 3: // 左探头缩小贴左下空位：卡在屏外只露熊脸，
                    // 不压副标题与同步行，页脚按钮在其下方不被挡
                constraints += [
                    bear.leadingAnchor.constraint(
                        equalTo: contentContainer.leadingAnchor, constant: -60),
                    bear.bottomAnchor.constraint(
                        equalTo: contentContainer.bottomAnchor, constant: -BearySpace.lg),
                ]
            default: // 站姿居中
                constraints += [
                    bear.centerXAnchor.constraint(equalTo: contentContainer.centerXAnchor),
                    bear.bottomAnchor.constraint(
                        equalTo: contentContainer.bottomAnchor, constant: -BearySpace.lg),
                ]
            }
            NSLayoutConstraint.activate(constraints)
        }
    }

    private func buildIntroPage() -> UIStackView {
        let title = makeTitle("onboarding.plant.title_intro")
        let subtitle = makeSubtitle("onboarding.plant.subtitle_intro")
        let stack = UIStackView(arrangedSubviews: [title, subtitle])
        stack.setCustomSpacing(BearySpace.md, after: title)
        registerRise([title, subtitle])
        return stack
    }

    private func buildNamePage() -> UIStackView {
        let title = makeTitle("onboarding.plant.title_name")
        let subtitle = makeSubtitle("onboarding.plant.subtitle_name")
        let card = makeCard()
        nameField.translatesAutoresizingMaskIntoConstraints = false
        nameField.font = BearyDynamicType.diaryBodyFont()
        nameField.adjustsFontForContentSizeCategory = true
        nameField.textColor = BearyColors.ink
        nameField.tintColor = BearyColors.orange
        nameField.placeholder = NSLocalizedString(
            "onboarding.plant.name_placeholder", comment: "")
        nameField.accessibilityLabel = NSLocalizedString(
            "onboarding.plant.name_label", comment: "")
        nameField.returnKeyType = .done
        nameField.addTarget(self, action: #selector(nameChanged), for: .editingChanged)
        nameField.addTarget(self, action: #selector(dismissKeyboard), for: .editingDidEndOnExit)
        card.addSubview(nameField)
        NSLayoutConstraint.activate([
            nameField.topAnchor.constraint(
                equalTo: card.topAnchor, constant: BearySpace.cardInset),
            nameField.leadingAnchor.constraint(
                equalTo: card.leadingAnchor, constant: BearySpace.cardInset),
            nameField.trailingAnchor.constraint(
                equalTo: card.trailingAnchor, constant: -BearySpace.cardInset),
            nameField.bottomAnchor.constraint(
                equalTo: card.bottomAnchor, constant: -BearySpace.cardInset),
            nameField.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
        let stack = UIStackView(arrangedSubviews: [title, subtitle, card])
        stack.setCustomSpacing(BearySpace.xxl, after: subtitle)
        registerRise([title, subtitle, card])
        return stack
    }

    @objc private func nameChanged() { updatePrimaryTitle() }


    private func registerRise(_ views: [UIView]) {
        riseGroups.append(views)
    }

    // 第一页：今天，先写一句。输入卡 + 开头 chips，点卡才起键盘。
    private func buildWritePage() -> UIStackView {
        let title = makeTitle("onboarding.plant.title_write")
        writeTitleLabel = title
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


        let cardStack = UIStackView(arrangedSubviews: [dateLabel, textView])
        cardStack.translatesAutoresizingMaskIntoConstraints = false
        cardStack.axis = .vertical
        cardStack.alignment = .fill
        cardStack.spacing = BearySpace.md
        cardStack.setCustomSpacing(6, after: textView)
        card.addSubview(cardStack)
        card.addSubview(placeholderLabel)
        // 此前 cardStack/placeholder 零约束：文字叠在卡外左上角、
        // 输入区没有可点面积。钉回卡内，整卡点按聚焦弹键盘。
        NSLayoutConstraint.activate([
            cardStack.topAnchor.constraint(
                equalTo: card.topAnchor, constant: BearySpace.cardInset),
            cardStack.leadingAnchor.constraint(
                equalTo: card.leadingAnchor, constant: BearySpace.cardInset),
            cardStack.trailingAnchor.constraint(
                equalTo: card.trailingAnchor, constant: -BearySpace.cardInset),
            cardStack.bottomAnchor.constraint(
                equalTo: card.bottomAnchor, constant: -BearySpace.cardInset),
            textView.heightAnchor.constraint(greaterThanOrEqualToConstant: 132),
            placeholderLabel.topAnchor.constraint(equalTo: textView.topAnchor),
            placeholderLabel.leadingAnchor.constraint(equalTo: textView.leadingAnchor),
            placeholderLabel.trailingAnchor.constraint(equalTo: textView.trailingAnchor),
        ])
        card.isUserInteractionEnabled = true
        card.addGestureRecognizer(UITapGestureRecognizer(
            target: self, action: #selector(writeCardTapped)))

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

    @objc private func writeCardTapped() {
        textView.becomeFirstResponder()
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
        updatePrimaryTitle()
    }

    private func previewText() -> String {
        let text = textView.text.trimmed
        if !text.isEmpty { return text }
        return NSLocalizedString("onboarding.plant.empty_preview", comment: "")
    }

    private func buildStorePage() -> UIStackView {
        let title = makeTitle("onboarding.plant.title_store")
        storeTitleLabel = title
        let subtitle = makeSubtitle("onboarding.plant.subtitle_store")
        let card = makeCard()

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
            iCloudRow,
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

    private func buildDonePage() -> UIStackView {
        let title = makeTitle("onboarding.plant.title_done")
        doneTitleLabel = title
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
        let summary = makeSubtitle("onboarding.plant.subtitle_done")
        doneSummaryLabel = summary
        let heat = BearyPlantHeatView()
        heat.translatesAutoresizingMaskIntoConstraints = false
        heat.isAccessibilityElement = false
        heat.heightAnchor.constraint(equalToConstant: 24).isActive = true
        let stack = UIStackView(arrangedSubviews: [title, subtitle, summary, doneDateLabel, card, heat])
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
        updateSyncNote()
        nameField.text = displayName
        refreshDonePage()
        updatePrimaryTitle()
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
        let name = displayName.trimmed
        // Re-project each title from the current committed name on every
        // refresh. Returning to the name page and clearing it must restore
        // the original localized titles, not retain a previous personalized one.
        func currentTitle(_ plain: String, namedFormat: String) -> String {
            name.isEmpty ? plain : String(format: namedFormat, name)
        }
        writeTitleLabel?.text = currentTitle(
            NSLocalizedString("onboarding.plant.title_write", comment: ""),
            namedFormat: NSLocalizedString("onboarding.plant.title_write_named_format", comment: ""))
        storeTitleLabel?.text = currentTitle(
            NSLocalizedString("onboarding.plant.title_store", comment: ""),
            namedFormat: NSLocalizedString("onboarding.plant.title_store_named_format", comment: ""))
        doneTitleLabel?.text = currentTitle(
            NSLocalizedString("onboarding.plant.title_done", comment: ""),
            namedFormat: NSLocalizedString("onboarding.plant.title_done_named_format", comment: ""))
        var parts: [String] = []
        if !name.isEmpty {
            parts.append(String(
                format: NSLocalizedString("onboarding.plant.summary_name_format", comment: ""), name))
        }
        parts.append(NSLocalizedString(
            savedEntryId != nil ? "onboarding.plant.summary_entry_saved"
                : "onboarding.plant.summary_entry_none", comment: ""))
        var syncNames: [String] = []
        if iCloudSwitch.isOn {
            syncNames.append(NSLocalizedString("settings.icloud_sync.title", comment: ""))
        }
        if lanSwitch.isOn {
            syncNames.append(NSLocalizedString("settings.lan_sync.title", comment: ""))
        }
        parts.append(syncNames.isEmpty
            ? NSLocalizedString("onboarding.plant.summary_sync_off", comment: "")
            : String(format: NSLocalizedString(
                "onboarding.plant.summary_sync_on_format", comment: ""),
                syncNames.joined(separator: NSLocalizedString(
                    "onboarding.plant.sync_note_joiner", comment: ""))))
        doneSummaryLabel?.text = parts.joined(separator: "\n")
    }

    /// 全部可跳过：填了「下一步」、没填「先跳过」，完成页「开始写日记」。
    private func updatePrimaryTitle() {
        let key: String
        switch page {
        case 0: key = "onboarding.plant.next"
        case 1: key = (nameField.text ?? "").trimmed.isEmpty
            ? "onboarding.plant.skip_step" : "onboarding.plant.next"
        case 2: key = textView.text.trimmed.isEmpty && photoKey == nil && voiceId == nil
            ? "onboarding.plant.skip_step" : "onboarding.plant.next"
        case 3: key = "onboarding.plant.next"
        default: key = "onboarding.plant.enter_timeline"
        }
        primaryButton.setTitle(NSLocalizedString(key, comment: ""), for: .normal)
    }

    // MARK: 翻页与收尾

    @objc private func primaryTapped() {
        guard !transitioning else { return }
        view.endEditing(true)
        switch page {
        case 0:
            goToPage(1)
        case 1:
            displayName = (nameField.text ?? "").trimmed
            persistDraft()
            refreshDonePage()
            goToPage(2)
        case 2:
            continueFromFillPage()
        case 3:
            refreshDonePage()
            goToPage(4)
        default:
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
        goToPage(3)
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
        if page < 4 {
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
            savedEntryId: savedEntryId,
            displayName: displayName)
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
        if let name = draft.displayName, !name.isEmpty { displayName = name }
    }

    private func clearDraft() {
        UserDefaults.standard.removeObject(forKey: Self.draftKey)
    }
}

// MARK: - 藤蔓转场（空间源码 1:1：15 藤 + 110 叶 + 14 花 + 绿幕）

extension BearyPlantOnboardingViewController {

    private enum GardenTiming {
        static let grow: CFTimeInterval = 0.97
        static let hold: CFTimeInterval = 0.11
        static let recede: CFTimeInterval = 0.8
    }

    private func buildGarden() {
        gardenLayer.opacity = 0
        gardenLayer.masksToBounds = true
        washLayer.opacity = 0
        gardenLayer.addSublayer(washLayer)
        view.layer.addSublayer(gardenLayer)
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

    /// 按空间 buildCanopy 原文重建：400×800 slice 居中裁切铺满整屏。
    private func rebuildGardenPaths(from: Int, to: Int) {
        gardenBounds = view.bounds
        gardenLayer.frame = view.bounds
        gardenLayer.sublayers?.forEach { $0.removeFromSuperlayer() }
        stemLayers = []
        leafLayers = []
        flowerLayers = []
        let bounds = view.bounds
        guard bounds.width > 0, bounds.height > 0 else { return }
        let scale = max(bounds.width / 400, bounds.height / 800)
        let originX = (bounds.width - 400 * scale) / 2
        let originY = (bounds.height - 800 * scale) / 2
        func pt(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: originX + CGFloat(x) * scale,
                    y: originY + CGFloat(y) * scale)
        }
        var rng = PlantRNG(state: 20261222)

        // 绿幕 wash：inset -4%，峰值不透明整页铺满。
        washLayer.frame = CGRect(x: -bounds.width * 0.04,
                                 y: -bounds.height * 0.04,
                                 width: bounds.width * 1.08,
                                 height: bounds.height * 1.08)
        washLayer.contents = BearyPlantPalette.washImage(
            size: washLayer.frame.size)?.cgImage
        washLayer.opacity = 0
        gardenLayer.addSublayer(washLayer)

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
            gardenLayer.addSublayer(layer)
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
        let leafColors: [UInt32] = [0x2E9E5B, 0x3CB36B, 0x57C47E,
                                    0x27854F, 0x6FCE8F, 0x1F7A45, 0x45B96F]
        var leafImages: [UInt32: CGImage?] = [:]
        for point in leafPoints {
            let color = leafColors[Int(rng.next() * 7) % 7]
            let rotation = Double(Int(rng.next() * 360)) * .pi / 180
            let jitter = rng.next()
            let edge = min(min(point.x, 400 - point.x) / 200,
                           min(point.y, 800 - point.y) / 400)
            let layer = CALayer()
            let leafScale = CGFloat(point.size / 62) * scale
            layer.bounds = CGRect(x: 0, y: 0, width: 46 * leafScale,
                                  height: 64 * leafScale)
            layer.anchorPoint = CGPoint(x: 0.5, y: 31.0 / 64.0)
            layer.position = pt(point.x, point.y)
            if leafImages[color] == nil {
                leafImages[color] = BearyPlantPalette
                    .canopyLeafImage(color: BearyPlantPalette.hex(color))?.cgImage
            }
            layer.contents = leafImages[color] ?? nil
            layer.contentsScale = UIScreen.main.scale
            layer.opacity = 0
            layer.transform = CATransform3DMakeRotation(
                CGFloat(rotation), 0, 0, 1)
            layer.setValue(0.001, forKeyPath: "transform.scale")
            gardenLayer.addSublayer(layer)
            leafLayers.append((layer, edge, jitter, rotation))
        }

        // 花 14 朵：逐花 fx/fy/size/jitter，瓣色 i%4 循环，无旋转。
        let petalColors: [UInt32] = [0xF97316, 0xF6A5C0, 0xFB923C, 0xF9C6D8]
        var flowerImages: [UInt32: CGImage?] = [:]
        for index in 0..<14 {
            let fx = 30 + rng.next() * 340
            let fy = 30 + rng.next() * 740
            let size = 26 + rng.next() * 22
            let jitter = rng.next()
            let edge = min(min(fx, 400 - fx) / 200,
                           min(fy, 800 - fy) / 400)
            let color = petalColors[index % 4]
            let layer = CALayer()
            let diameter = CGFloat(39 * size / 30) * scale
            layer.bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter)
            layer.position = pt(fx, fy)
            if flowerImages[color] == nil {
                flowerImages[color] = BearyPlantPalette
                    .canopyFlowerImage(petal: BearyPlantPalette.hex(color))?.cgImage
            }
            layer.contents = flowerImages[color] ?? nil
            layer.contentsScale = UIScreen.main.scale
            layer.opacity = 0
            layer.setValue(0.001, forKeyPath: "transform.scale")
            gardenLayer.addSublayer(layer)
            flowerLayers.append((layer, edge, jitter))
        }
        gardenLayer.opacity = 0
    }

    #if DEBUG
    /// 定格渲染任意进度帧（0–1 对应生长→停留→退去），截图比对用。
    func renderVineFrame(progress: Double) {
        rebuildGardenPaths(from: page, to: min(page + 1, Self.pageCount - 1))
        gardenLayer.opacity = 1
        let total = GardenTiming.grow + GardenTiming.hold + GardenTiming.recede
        let time = progress * total
        let retreatStart = GardenTiming.grow + GardenTiming.hold
        func clamp01(_ value: Double) -> Double { min(1, max(0, value)) }
        if time < retreatStart {
            washLayer.opacity = Float(clamp01((time - 0.14) / 0.52))
            for stem in stemLayers {
                stem.layer.strokeEnd = CGFloat(
                    clamp01((time - stem.order * 0.3) / 0.56))
            }
            for leaf in leafLayers {
                let local = clamp01(
                    (time - leaf.edge * 0.33 - leaf.jitter * 0.09) / 0.46)
                let scale = local < 0.72
                    ? 1.06 * local / 0.72
                    : 1.06 - 0.06 * (local - 0.72) / 0.28
                let rot = leaf.rotation + (local < 0.72
                    ? -26 + 30 * local / 0.72
                    : 4 - 4 * (local - 0.72) / 0.28) * .pi / 180
                leaf.layer.opacity = local > 0 ? 1 : 0
                leaf.layer.transform = CATransform3DMakeRotation(
                    CGFloat(rot), 0, 0, 1)
                leaf.layer.setValue(max(0.001, scale),
                                    forKeyPath: "transform.scale")
            }
            for flower in flowerLayers {
                let local = clamp01((time - 0.43 - flower.jitter * 0.16) / 0.38)
                let scale = local < 0.7
                    ? 1.15 * local / 0.7
                    : 1.15 - 0.15 * (local - 0.7) / 0.3
                flower.layer.opacity = local > 0 ? 1 : 0
                flower.layer.setValue(max(0.001, scale),
                                      forKeyPath: "transform.scale")
            }
        } else {
            let t = time - retreatStart
            washLayer.opacity = Float(1 - clamp01((t - 0.2) / 0.52))
            for stem in stemLayers {
                stem.layer.strokeEnd = CGFloat(
                    1 - clamp01((t - 0.16 - (1 - stem.order) * 0.12) / 0.52))
            }
            for leaf in leafLayers {
                let local = clamp01(
                    (t - (1 - leaf.edge) * 0.3 - leaf.jitter * 0.07) / 0.4)
                leaf.layer.opacity = local < 1 ? 1 : 0
                leaf.layer.transform = CATransform3DMakeRotation(
                    CGFloat(leaf.rotation + local * 30 * .pi / 180), 0, 0, 1)
                leaf.layer.setValue(max(0.001, 1 - local),
                                    forKeyPath: "transform.scale")
            }
            for flower in flowerLayers {
                let local = clamp01((t - (1 - flower.edge) * 0.2) / 0.3)
                flower.layer.opacity = local < 1 ? 1 : 0
                flower.layer.setValue(max(0.001, 1 - local),
                                      forKeyPath: "transform.scale")
            }
        }
    }
    #endif

    private func showPage(_ index: Int, animated: Bool) {
        page = index
        for (offset, pageView) in pageViews.enumerated() {
            pageView.isHidden = offset != index
            pageView.alpha = 1
            pageView.transform = .identity
        }
        backButton.isHidden = index == 0 || index == Self.pageCount - 1
        skipButton.isHidden = index >= Self.pageCount - 1
        primaryButton.isHidden = false
        for (offset, bear) in bearViews.enumerated() {
            bear.isHidden = offset != index
        }
        vineProgress.currentPage = index
        updatePrimaryTitle()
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
        if animated, index == 2 {
            DispatchQueue.main.async { [weak self] in
                self?.textView.becomeFirstResponder()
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
        backButton.isEnabled = !locked
        skipButton.isEnabled = !locked
        contentContainer.isUserInteractionEnabled = !locked
    }

    private func goToPage(_ index: Int) {
        guard !transitioning, index != page,
              index >= 0, index < Self.pageCount else { return }
        // 减动效照空间：140ms 淡出、换页、200ms 淡入，无植物无触觉。
        guard BearyMotion.animated(true) else {
            transitioning = true
            setTransitionLocked(true)
            UIView.animate(withDuration: 0.14, delay: 0, // beary-lint: allow
                           options: [.curveEaseIn]) {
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
        rebuildGardenPaths(from: page, to: index)
        let now = CACurrentMediaTime()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gardenLayer.opacity = 1
        CATransaction.commit()

        // 生长照空间 growCanopy：藤 560ms、叶 460ms 弹簧、花 380ms、
        // 绿幕 520ms 延迟 140ms 铺满；全部重叠编排不排队。
        let stemTiming = CAMediaTimingFunction(
            controlPoints: 0.22, 1, 0.36, 1)
        let springTiming = CAMediaTimingFunction(
            controlPoints: 0.34, 1.45, 0.64, 1)
        let retreatTiming = CAMediaTimingFunction(
            controlPoints: 0.55, 0, 0.85, 0.4)
        addAnimation(to: washLayer, keyPath: "opacity", from: 0, to: 1,
                     begin: now + 0.14, duration: 0.52,
                     timing: CAMediaTimingFunction(name: .easeOut))
        for stem in stemLayers {
            addAnimation(to: stem.layer, keyPath: "strokeEnd",
                         from: 0, to: 1, begin: now + stem.order * 0.3,
                         duration: 0.56, timing: stemTiming)
        }
        for leaf in leafLayers {
            let begin = now + leaf.edge * 0.33 + leaf.jitter * 0.09
            addKeyAnimation(to: leaf.layer, keyPath: "transform.scale",
                            values: [0.001, 1.06, 1], keyTimes: [0, 0.72, 1],
                            begin: begin, duration: 0.46, timing: springTiming)
            addKeyAnimation(
                to: leaf.layer, keyPath: "transform.rotation.z",
                values: [leaf.rotation - 26 * .pi / 180,
                         leaf.rotation + 4 * .pi / 180, leaf.rotation],
                keyTimes: [0, 0.72, 1],
                begin: begin, duration: 0.46, timing: springTiming)
            addAnimation(to: leaf.layer, keyPath: "opacity", from: 0, to: 1,
                         begin: begin, duration: 0.01, timing: stemTiming)
        }
        for flower in flowerLayers {
            let begin = now + 0.43 + flower.jitter * 0.16
            addKeyAnimation(to: flower.layer, keyPath: "transform.scale",
                            values: [0.001, 1.15, 1], keyTimes: [0, 0.7, 1],
                            begin: begin, duration: 0.38, timing: springTiming)
            addAnimation(to: flower.layer, keyPath: "opacity",
                         from: 0, to: 1, begin: begin, duration: 0.01,
                         timing: stemTiming)
        }

        // 绿幕铺满停留 110ms 后换页（看不见换页瞬间），随后退去。
        let swapDelay = GardenTiming.grow + GardenTiming.hold
        DispatchQueue.main.asyncAfter(deadline: .now() + swapDelay) { [weak self] in
            guard let self = self, self.transitioning else { return }
            self.showPage(index, animated: true)
            UIImpactFeedbackGenerator(style: .light)
                .impactOccurred(intensity: 0.5)
        }
        // 退去照空间 retreatCanopy：中心叶花先收、藤与绿幕随后。
        let reveal = now + swapDelay
        for leaf in leafLayers {
            let begin = reveal + (1 - leaf.edge) * 0.3 + leaf.jitter * 0.07
            addAnimation(to: leaf.layer, keyPath: "transform.scale",
                         from: 1, to: 0.001, begin: begin, duration: 0.4,
                         timing: retreatTiming)
            addAnimation(to: leaf.layer, keyPath: "transform.rotation.z",
                         from: CGFloat(leaf.rotation),
                         to: CGFloat(leaf.rotation + 30 * .pi / 180),
                         begin: begin, duration: 0.4, timing: retreatTiming)
        }
        for flower in flowerLayers {
            addAnimation(to: flower.layer, keyPath: "transform.scale",
                         from: 1, to: 0.001,
                         begin: reveal + (1 - flower.edge) * 0.2,
                         duration: 0.3, timing: retreatTiming)
        }
        for stem in stemLayers {
            addAnimation(to: stem.layer, keyPath: "strokeEnd",
                         from: 1, to: 0,
                         begin: reveal + 0.16 + (1 - stem.order) * 0.12,
                         duration: 0.52, timing: retreatTiming)
        }
        addAnimation(to: washLayer, keyPath: "opacity", from: 1, to: 0,
                     begin: reveal + 0.2, duration: 0.52,
                     timing: CAMediaTimingFunction(name: .easeIn))
        DispatchQueue.main.asyncAfter(
            deadline: .now() + swapDelay + GardenTiming.recede + 0.03) {
            [weak self] in
            guard let self = self else { return }
            self.gardenLayer.sublayers?.forEach { $0.removeAllAnimations() }
            self.gardenLayer.removeAllAnimations()
            self.gardenLayer.opacity = 0
            self.transitioning = false
            self.setTransitionLocked(false)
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

    static func leafImage(size: CGFloat, color: UIColor,
                          variant: Int = 0) -> UIImage? {
        let side = max(8, size)
        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        return UIGraphicsImageRenderer(
            size: CGSize(width: side, height: side), format: format).image { context in
            let cg = context.cgContext
            cg.translateBy(x: side / 2, y: side / 2)
            // 不对称手绘叶：叶尖偏移、叶脊弯曲、边缘种子噪声。
            var state = UInt64(7000 + variant * 131)
            func noise() -> CGFloat {
                state &+= 0x9E3779B97F4A7C15
                var z = state
                z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
                z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
                return CGFloat((z ^ (z >> 31)) >> 11) / 9007199254740992.0
            }
            let length = side * 0.96
            let width = side * 0.27
            let tipOffset = (noise() - 0.5) * side * 0.08
            let path = UIBezierPath()
            path.move(to: CGPoint(x: -length / 2, y: 0))
            path.addCurve(
                to: CGPoint(x: length / 2, y: tipOffset),
                controlPoint1: CGPoint(
                    x: -length * 0.18,
                    y: -width * (0.9 + noise() * 0.35)),
                controlPoint2: CGPoint(
                    x: length * 0.22,
                    y: -width * (0.62 + noise() * 0.3)))
            path.addCurve(
                to: CGPoint(x: -length / 2, y: 0),
                controlPoint1: CGPoint(
                    x: length * 0.2,
                    y: width * (0.55 + noise() * 0.3)),
                controlPoint2: CGPoint(
                    x: -length * 0.2,
                    y: width * (0.85 + noise() * 0.35)))
            path.close()
            color.setFill()
            path.fill()
            // 中央弯脊叶脉 + 每侧 3 条斜脉，白 35%。
            UIColor.white.withAlphaComponent(0.35).setStroke()
            let vein = UIBezierPath()
            vein.move(to: CGPoint(x: -length / 2 + 3, y: 0))
            vein.addQuadCurve(
                to: CGPoint(x: length / 2 - 3, y: tipOffset),
                controlPoint: CGPoint(x: 0, y: tipOffset * 0.4 - side * 0.02))
            vein.lineWidth = max(1, side * 0.018)
            vein.lineCapStyle = .round
            vein.stroke()
            for index in 1...3 {
                let t = CGFloat(index) / 4
                let baseX = -length / 2 + length * t
                let baseY = tipOffset * t
                for sign: CGFloat in [-1, 1] {
                    let rib = UIBezierPath()
                    rib.move(to: CGPoint(x: baseX, y: baseY))
                    rib.addLine(to: CGPoint(
                        x: baseX + length * 0.14,
                        y: baseY + sign * width * (0.85 - t * 0.4)))
                    rib.lineWidth = max(0.8, side * 0.012)
                    rib.lineCapStyle = .round
                    rib.stroke()
                }
            }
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


    /// 空间叶形原文：M0,-31 C19,-19 23,9 0,33 C-23,9 -19,-19 0,-31，
    /// 叶脉 M0,-26 C1,-8 1,12 0,29，白 55% 线宽 2.2（此处 2 倍绘制）。
    static func canopyLeafImage(color: UIColor) -> UIImage? {
        let format = UIGraphicsImageRendererFormat()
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
    private let nodeXs: [CGFloat] = [26, 83, 140, 197, 254]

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
        for _ in 0..<5 {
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
        let fraction = CGFloat(min(max(currentPage, 0), 4)) / 4
        let leafPosition = CGPoint(x: originX + nodeXs[min(max(currentPage, 0), 4)], y: 14)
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
