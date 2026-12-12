import StoreKit
import UIKit

// ===== Plus 开通页（2026-12-11 截图版 paywall）=====
// 设计稿：Li 2026-12-11 12:35 定的截图，1:1 还原。
// 结构（自上而下）：顶行（左 X＋右恢复购买）→ 左对齐大标题＋副标题 →
// 三档切换（包月／包年／永久，默认包年）→ 价格卡（气泡＋皇冠＋Beary Plus＋
// 大价＋划线＋日均行＋省钱行，右虚线分隔＋自动续费）→ 6 格权益 →
// “全部 12 项权益 ›”（进展开页）→ “把这一年，好好留下来。” →
// 橙色 CTA（价格跟档位）→ 续费行 → 隐私政策 · 服务条款 · 恢复购买。
// 免费版那行按 Li 2026-12-11 决定去掉（截图里有，本页不要）。
// 来源明细区与包月升级行随截图版去掉（前者 2026-11-22 曾定放 Plus 页，
// 以最新截图为准；后者功能被 CTA 覆盖）。永久档无划线原价（#3228）。
// 购买与恢复走 RevenueCat 默认 Offering；拉不到时回落到按商品 ID 拉
// （loadProducts）。价格取自 StoreKit 商品，未拉到时先显示 Li 定价
// （月 ¥6／年 ¥25／永久 ¥68）作兜底，不留空。
// 1.0 藏 Plus：本页只做页面与接线，不加任何可见入口。
// 解锁动效同 v32（皇冠轻跳＋星星飘散＋呼吸光晕），锚点改到价格卡皇冠图。

final class BearyPlusPageViewController: UIViewController {

    private var isPlusValue: Bool
    /// 子页（Plus 权益明细／法律文字）的 EdgeDismiss 强持有
    /// （transitioningDelegate 弱引用；全页视差过渡，2026-11-30 Li 定
    /// 所有页都这样改，此前两处是 fadeRise、无左边缘右滑）。
    private var subpageEdgeDismiss: BearyEdgeDismissController?
    /// 撞门直跳时过渡代理的强持有（BearyPlusGate.presentPlusPage 注入）。
    var plusGateEdgeDismiss: BearyEdgeDismissController?
    /// A2：设置页的 Plus 共享加载结果（同会话在途结果共用）。截图版
    /// 去掉了来源明细区，本页不再使用它；参数保留，只为调用方签名不变。
    private var sharedLoad: BearySharedLoad<BearyPlusDetailResponse>?

    /// 默认选中包年（截图版定版）。
    private var selectedPlan: BearyPlusProduct = .yearly
    private var isPurchasing = false
    private var isRestoring = false
    private var unlockGlowView: UIView?

    /// 价格卡皇冠图（解锁动效锚点）。
    private weak var priceCrownImageView: UIImageView?
    /// 三档切换按钮（选中态刷新用）。
    private var segmentButtons: [BearyPlusProduct: UIButton] = [:]
    /// 购买成功后藏起三档切换；价格卡留着，显示已购档位。
    private weak var segmentWrap: UIView?
    /// 价格卡各行（商品拉到后刷新用）。
    private weak var priceMainLabel: UILabel?
    private weak var priceStruckLabel: UILabel?
    private weak var pricePerDayLabel: UILabel?
    private weak var priceSaveLabel: UILabel?
    private weak var priceRenewColumn: UIView?
    private weak var priceDivider: UIView?
    /// 大标题（已开通时改文案用）。
    private weak var heroTitleLabel: UILabel?
    /// 顶行 X 钮（圆角按半高算，见 viewDidLayoutSubviews）。
    private weak var closeButton: UIButton?
    /// 顶行恢复购买（已开通时隐藏，与页底恢复按钮同步）。
    private weak var topRestoreButton: UIButton?

    init(isPlus: Bool, sharedLoad: BearySharedLoad<BearyPlusDetailResponse>? = nil) {
        self.isPlusValue = isPlus
        self.sharedLoad = sharedLoad
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        return nil
    }

    private let scrollView: UIScrollView = {
        let scrollValue = UIScrollView()
        scrollValue.translatesAutoresizingMaskIntoConstraints = false
        scrollValue.delaysContentTouches = false
        return scrollValue
    }()

    private let contentStack: UIStackView = {
        let stackValue = UIStackView()
        stackValue.translatesAutoresizingMaskIntoConstraints = false
        stackValue.axis = .vertical
        stackValue.spacing = 0
        stackValue.alignment = .fill
        return stackValue
    }()

    /// 页尾 CTA：橙底白字（截图版）；已开通按 v32 定版置灰“已开通”（不可点）。
    /// 标题带皇冠附件，走 attributedTitle；字号与 plain 标题同为 17 bold。
    private lazy var mainButton: UIButton = {
        let buttonValue = UIButton(type: .custom)
        buttonValue.translatesAutoresizingMaskIntoConstraints = false
        buttonValue.titleLabel?.font = BearyDynamicType.pageTitleFont()
        buttonValue.titleLabel?.adjustsFontForContentSizeCategory = true
        buttonValue.layer.cornerRadius = BearyCorners.single
        buttonValue.clipsToBounds = true
        buttonValue.addTarget(self, action: #selector(purchaseButtonTapped), for: .touchUpInside)
        buttonValue.bearyAddPressFeedback()
        return buttonValue
    }()

    /// CTA 下的续费行（跟选中套餐变；已开通只留取消提示）。
    private let renewNoteLabel: UILabel = {
        let labelValue = UILabel()
        labelValue.translatesAutoresizingMaskIntoConstraints = false
        labelValue.font = BearyDynamicType.captionFont()
        labelValue.adjustsFontForContentSizeCategory = true
        labelValue.textColor = BearyColors.gray
        labelValue.textAlignment = .center
        labelValue.numberOfLines = 0
        return labelValue
    }()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyColors.bg
        view.addSubview(scrollView)
        scrollView.addSubview(contentStack)

        buildTopRow()
        buildHero()
        buildSegment()
        buildPriceCard()
        // 权益清单服务端刷新落地时重建权益区（有缓存先画缓存、后台再刷新）。
        NotificationCenter.default.addObserver(self, selector: #selector(benefitsConfigDidUpdate), name: BearyPlusBenefitsStore.didUpdateNotification, object: nil)
        // 权益区锚点：权益全隐藏时首次不建区，刷新回来后按此位插回。
        benefitSectionAnchorView = contentStack.arrangedSubviews.last
        buildBenefitSection()
        buildKeepLine()
        buildFoot()
        preloadProducts()
        updatePriceCard()
        updateCTA()
        updateRenewNote()
        applyMainButtonState()

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            contentNarrowLeading,
            contentNarrowTrailing,
            contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            contentNarrowWidth,
            // 内容不足一屏时把栈撑满可视高，按钮沉底（预览 margin-top:auto 的等效布局）；
            // 内容超一屏时栈自然伸长、整页可滚。
            contentStack.heightAnchor.constraint(greaterThanOrEqualTo: scrollView.frameLayoutGuide.heightAnchor),
        ])
    }

    deinit {
        NotificationCenter.default.removeObserver(self, name: BearyPlusBenefitsStore.didUpdateNotification, object: nil)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopUnlockGlow()
    }

    // MARK: - 内容列（详情页同款两分支互斥）
    /// 宽 ≤820：现行全宽约束原样；宽 ≥821：600 居中。两组只激活一组，
    /// 切换在 viewDidLayoutSubviews 里整组开关，状态不变不开关，避免布局循环。
    private lazy var contentNarrowLeading: NSLayoutConstraint = contentStack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor)
    private lazy var contentNarrowTrailing: NSLayoutConstraint = contentStack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor)
    private lazy var contentNarrowWidth: NSLayoutConstraint = contentStack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor)
    private lazy var contentWideWidth: NSLayoutConstraint = contentStack.widthAnchor.constraint(equalToConstant: 600)
    private lazy var contentWideCenterX: NSLayoutConstraint = contentStack.centerXAnchor.constraint(equalTo: scrollView.frameLayoutGuide.centerXAnchor)
    private var contentIsWide = false

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // 仅 iPad 且宽 ≥821 用 600 居中，其余用现行全宽；切换时重算一次。
        let wantWide = BearyDesktop.isWide(view.bounds.width)
        if wantWide != contentIsWide {
            contentIsWide = wantWide
            contentNarrowLeading.isActive = !wantWide
            contentNarrowTrailing.isActive = !wantWide
            contentNarrowWidth.isActive = !wantWide
            contentWideWidth.isActive = wantWide
            contentWideCenterX.isActive = wantWide
        }
        // X 钮半高圆角：创建时 frame 未定，布局落定后按半高算。
        if let closeButton {
            closeButton.layer.cornerRadius = closeButton.bounds.height / 2
        }
    }

    /// 页边距（截图版：标题／卡片／CTA 左右各 20pt）。
    private var pageMargin: CGFloat { BearySpace.xl }

    private func hairline() -> UIView {
        let line = UIView()
        line.translatesAutoresizingMaskIntoConstraints = false
        line.backgroundColor = BearyColors.line
        NSLayoutConstraint.activate([
            line.heightAnchor.constraint(equalToConstant: 0.5),
        ])
        return line
    }

    /// 文案里的 {crown} 占位换成皇冠附件。tinted 为 true 时皇冠染成
    /// 指定色（CTA 白字上的白皇冠，截图版）；否则用原图（黑线＋橙宝石）。
    private func attributedWithCrown(_ text: String, font: UIFont, color: UIColor, crownSize: CGFloat, crownTint: UIColor? = nil) -> NSAttributedString {
        let attributed = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        guard let range = text.range(of: "{crown}") else { return attributed }
        guard var crownImage = UIImage(named: "crown") else { return attributed }
        if let crownTint {
            crownImage = crownImage.withTintColor(crownTint)
        }
        let attachment = NSTextAttachment()
        attachment.image = crownImage
        // 附件比字高：下沉约 1/8 高，让皇冠中心贴着字高中心。
        attachment.bounds = CGRect(x: 0, y: -crownSize / 8, width: crownSize, height: crownSize)
        attributed.replaceCharacters(in: NSRange(range, in: text), with: NSAttributedString(attachment: attachment))
        return attributed
    }

    // MARK: - 顶行

    private func buildTopRow() {
        let wrap = UIView()
        wrap.translatesAutoresizingMaskIntoConstraints = false
        // 关闭玻璃圆（2026-12-11 Li 定）：整页任务页叉在右上，恢复购买挪左上。
        let close = BearyGlassButton.navCircle(type: .custom)
        close.translatesAutoresizingMaskIntoConstraints = false
        close.setImage(BearyIconImages.image(named: "icon_close", pointSize: 16), for: .normal)
        close.tintColor = BearyColors.ink
        close.addTarget(self, action: #selector(backButtonTapped), for: .touchUpInside)
        close.accessibilityLabel = NSLocalizedString("common.close", comment: "")
        close.bearyAddPressFeedback()
        let restore = UIButton(type: .custom)
        restore.translatesAutoresizingMaskIntoConstraints = false
        restore.setTitle(NSLocalizedString("plus.restore", comment: ""), for: .normal)
        restore.setTitleColor(BearyColors.gray, for: .normal)
        restore.titleLabel?.font = BearyDynamicType.secondaryFont()
        restore.titleLabel?.adjustsFontForContentSizeCategory = true
        restore.addTarget(self, action: #selector(restoreButtonTapped), for: .touchUpInside)
        restore.bearyAddPressFeedback()
        wrap.addSubview(close)
        wrap.addSubview(restore)
        NSLayoutConstraint.activate([
            wrap.heightAnchor.constraint(equalToConstant: 44),
            close.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -pageMargin),
            close.centerYAnchor.constraint(equalTo: wrap.centerYAnchor),
            close.widthAnchor.constraint(equalToConstant: 44),
            close.heightAnchor.constraint(equalToConstant: 44),
            restore.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: pageMargin),
            restore.centerYAnchor.constraint(equalTo: wrap.centerYAnchor),
            restore.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
        closeButton = close
        topRestoreButton = restore
        contentStack.addArrangedSubview(wrap)
    }

    // MARK: - Hero（左对齐大标题＋副标题）

    private func buildHero() {
        let wrap = UIView()
        wrap.translatesAutoresizingMaskIntoConstraints = false
        let titleLabel = UILabel()
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = BearyDynamicType.plusPaywallTitleFont()
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.ink
        titleLabel.numberOfLines = 0
        titleLabel.attributedText = heroTitleAttributed()
        let subtitleLabel = UILabel()
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        subtitleLabel.font = BearyDynamicType.smallBodyFont()
        subtitleLabel.adjustsFontForContentSizeCategory = true
        subtitleLabel.textColor = BearyColors.gray
        subtitleLabel.numberOfLines = 0
        subtitleLabel.text = NSLocalizedString("plus.paywall.hero_subtitle", comment: "")
        wrap.addSubview(titleLabel)
        wrap.addSubview(subtitleLabel)
        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: wrap.topAnchor, constant: BearySpace.xxxl),
            titleLabel.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: pageMargin),
            titleLabel.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -pageMargin),
            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: BearySpace.xl),
            subtitleLabel.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: pageMargin),
            subtitleLabel.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -pageMargin),
            subtitleLabel.bottomAnchor.constraint(equalTo: wrap.bottomAnchor),
        ])
        heroTitleLabel = titleLabel
        contentStack.addArrangedSubview(wrap)
    }

    /// Hero 标题：未开通是截图版大标题（皇冠附件＋两行），已开通是“已开通”。
    private func heroTitleAttributed() -> NSAttributedString {
        if isPlusValue {
            return NSAttributedString(
                string: NSLocalizedString("plus.status.subscribed", comment: ""),
                attributes: [.font: BearyDynamicType.plusPaywallTitleFont(), .foregroundColor: BearyColors.ink]
            )
        }
        let text = NSLocalizedString("plus.paywall.hero_title", comment: "")
        return attributedWithCrown(text, font: BearyDynamicType.plusPaywallTitleFont(), color: BearyColors.ink, crownSize: 28)
    }

    // MARK: - 三档切换（包月／包年／永久，默认包年）

    private func buildSegment() {
        // 已开通不选套餐；未开通才显切换。
        guard !isPlusValue else { return }
        let wrap = UIView()
        wrap.translatesAutoresizingMaskIntoConstraints = false
        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.backgroundColor = BearyColors.surface1
        container.layer.cornerRadius = BearyCorners.single
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .horizontal
        stack.spacing = BearySpace.xs
        stack.alignment = .fill
        stack.distribution = .fillEqually
        for plan in BearyPlusProduct.allCases {
            let button = UIButton(type: .custom)
            button.translatesAutoresizingMaskIntoConstraints = false
            button.setTitle(NSLocalizedString(planNameKey(plan), comment: ""), for: .normal)
            button.titleLabel?.font = BearyDynamicType.smallSemiboldFont()
            button.titleLabel?.adjustsFontForContentSizeCategory = true
            button.layer.cornerRadius = BearyCorners.single
            button.addTarget(self, action: #selector(segmentTapped(_:)), for: .touchUpInside)
            button.bearyAddPressFeedback()
            segmentButtons[plan] = button
            stack.addArrangedSubview(button)
        }
        container.addSubview(stack)
        wrap.addSubview(container)
        NSLayoutConstraint.activate([
            container.topAnchor.constraint(equalTo: wrap.topAnchor, constant: BearySpace.xxxl),
            container.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: pageMargin),
            container.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -pageMargin),
            container.heightAnchor.constraint(equalToConstant: 52),
            container.bottomAnchor.constraint(equalTo: wrap.bottomAnchor),
            stack.topAnchor.constraint(equalTo: container.topAnchor, constant: BearySpace.xs),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: BearySpace.xs),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -BearySpace.xs),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -BearySpace.xs),
        ])
        applySegmentSelection()
        segmentWrap = wrap
        contentStack.addArrangedSubview(wrap)
    }

    private func planNameKey(_ plan: BearyPlusProduct) -> String {
        switch plan {
        case .monthly: return "plus.plan.monthly"
        case .yearly: return "plus.plan.yearly"
        case .lifetime: return "plus.plan.lifetime"
        }
    }

    @objc private func segmentTapped(_ sender: UIButton) {
        guard !isPurchasing, !isRestoring else { return }
        guard let plan = segmentButtons.first(where: { $0.value == sender })?.key else { return }
        selectPlan(plan)
    }

    private func selectPlan(_ plan: BearyPlusProduct) {
        guard plan != selectedPlan else { return }
        selectedPlan = plan
        UISelectionFeedbackGenerator().selectionChanged()
        applySegmentSelection()
        updatePriceCard()
        updateCTA()
        updateRenewNote()
    }

    /// 选中档白 pill＋阴影＋墨字，其余档透明底＋灰字。
    private func applySegmentSelection() {
        for plan in BearyPlusProduct.allCases {
            guard let button = segmentButtons[plan] else { continue }
            let selected = plan == selectedPlan
            button.backgroundColor = selected ? BearyColors.bg : .clear
            button.setTitleColor(selected ? BearyColors.ink : BearyColors.gray, for: .normal)
            button.accessibilityTraits = selected ? [.button, .selected] : .button
            if selected {
                button.layer.shadowColor = UIColor.black.cgColor
                button.layer.shadowOpacity = 0.08
                button.layer.shadowOffset = CGSize(width: 0, height: 1)
                button.layer.shadowRadius = 4
            } else {
                button.layer.shadowOpacity = 0
            }
        }
    }

    // MARK: - 价格卡

    private func buildPriceCard() {
        // 已开通不显价格卡（购买区隐藏，现行行为）：进页已是 Plus 时
        // 不知道已购档位，留着卡会错显示默认包年价；刚买完那次不走这里，
        // 卡留着显示刚买的档位，解锁动效也锚在它上面。
        guard !isPlusValue else { return }
        let wrap = UIView()
        wrap.translatesAutoresizingMaskIntoConstraints = false
        let card = UIView()
        card.translatesAutoresizingMaskIntoConstraints = false
        card.backgroundColor = BearyColors.bg
        card.layer.borderWidth = 1
        card.layer.borderColor = BearyColors.line.cgColor
        card.layer.cornerRadius = 20
        // 气泡：白底描边、微倾、压卡片顶边，横向约在卡片 1/3 处。
        let bubble = UIButton(type: .custom)
        bubble.translatesAutoresizingMaskIntoConstraints = false
        bubble.isUserInteractionEnabled = false
        bubble.setTitle(NSLocalizedString("plus.paywall.bubble", comment: ""), for: .normal)
        bubble.setTitleColor(BearyColors.ink, for: .normal)
        bubble.titleLabel?.font = BearyDynamicType.secondarySemiboldFont()
        bubble.titleLabel?.adjustsFontForContentSizeCategory = true
        bubble.backgroundColor = BearyColors.bg
        bubble.layer.borderWidth = 1
        bubble.layer.borderColor = BearyColors.line.cgColor
        bubble.layer.cornerRadius = BearyCorners.badge
        bubble.contentEdgeInsets = UIEdgeInsets(top: 0, left: BearySpace.sm, bottom: 0, right: BearySpace.sm)
        bubble.transform = CGAffineTransform(rotationAngle: -0.06)
        bubble.isAccessibilityElement = false
        // 小熊涂鸦：右上，半个身子压在卡片顶边外。
        let bear = UIImageView(image: UIImage(named: "emote_happy"))
        bear.translatesAutoresizingMaskIntoConstraints = false
        bear.contentMode = .scaleAspectFit
        bear.isAccessibilityElement = false
        wrap.addSubview(card)
        wrap.addSubview(bubble)
        wrap.addSubview(bear)
        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: wrap.topAnchor, constant: BearySpace.xxxl + 11),
            card.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: pageMargin),
            card.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -pageMargin),
            card.bottomAnchor.constraint(equalTo: wrap.bottomAnchor),
            bubble.centerXAnchor.constraint(equalTo: card.centerXAnchor, constant: 16),
            bubble.centerYAnchor.constraint(equalTo: card.topAnchor),
            bubble.heightAnchor.constraint(equalToConstant: 22),
            bear.centerXAnchor.constraint(equalTo: card.trailingAnchor, constant: -48),
            bear.topAnchor.constraint(equalTo: card.topAnchor, constant: -28),
            bear.widthAnchor.constraint(equalToConstant: 56),
            bear.heightAnchor.constraint(equalToConstant: 56),
        ])
        buildPriceCardContent(in: card)
        contentStack.addArrangedSubview(wrap)
    }

    /// 价格卡内：左列（皇冠＋Beary Plus／大价＋划线／日均行／省钱行）＋
    /// 中间虚线分隔＋右列（自动续费／可随时取消，订阅档才有）。
    private func buildPriceCardContent(in card: UIView) {
        let content = UIView()
        content.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(content)
        let leftStack = UIStackView()
        leftStack.translatesAutoresizingMaskIntoConstraints = false
        leftStack.axis = .vertical
        leftStack.spacing = BearySpace.xs
        leftStack.alignment = .leading
        let titleRow = UIStackView()
        titleRow.translatesAutoresizingMaskIntoConstraints = false
        titleRow.axis = .horizontal
        titleRow.spacing = BearySpace.sm
        titleRow.alignment = .center
        let crownImageView = UIImageView(image: UIImage(named: "crown"))
        crownImageView.translatesAutoresizingMaskIntoConstraints = false
        crownImageView.contentMode = .scaleAspectFit
        crownImageView.isAccessibilityElement = false
        NSLayoutConstraint.activate([
            crownImageView.widthAnchor.constraint(equalToConstant: 24),
            crownImageView.heightAnchor.constraint(equalToConstant: 24),
        ])
        let titleLabel = UILabel()
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = BearyDynamicType.pageTitleFont()
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.ink
        titleLabel.text = NSLocalizedString("plus.paywall.card_title", comment: "")
        titleRow.addArrangedSubview(crownImageView)
        titleRow.addArrangedSubview(titleLabel)
        let priceRow = UIStackView()
        priceRow.translatesAutoresizingMaskIntoConstraints = false
        priceRow.axis = .horizontal
        priceRow.spacing = BearySpace.sm
        priceRow.alignment = .center
        let mainPriceLabel = UILabel()
        mainPriceLabel.translatesAutoresizingMaskIntoConstraints = false
        mainPriceLabel.adjustsFontForContentSizeCategory = true
        mainPriceLabel.textColor = BearyColors.ink
        let struckPriceLabel = UILabel()
        struckPriceLabel.translatesAutoresizingMaskIntoConstraints = false
        struckPriceLabel.adjustsFontForContentSizeCategory = true
        struckPriceLabel.textColor = BearyColors.gray
        priceRow.addArrangedSubview(mainPriceLabel)
        priceRow.addArrangedSubview(struckPriceLabel)
        let perDayLabel = UILabel()
        perDayLabel.translatesAutoresizingMaskIntoConstraints = false
        perDayLabel.font = BearyDynamicType.secondarySemiboldFont()
        perDayLabel.adjustsFontForContentSizeCategory = true
        perDayLabel.textColor = BearyColors.deepOrangeText
        perDayLabel.numberOfLines = 1
        let saveLabel = UILabel()
        saveLabel.translatesAutoresizingMaskIntoConstraints = false
        saveLabel.font = BearyDynamicType.secondaryFont()
        saveLabel.adjustsFontForContentSizeCategory = true
        saveLabel.textColor = BearyColors.gray
        saveLabel.numberOfLines = 1
        leftStack.addArrangedSubview(titleRow)
        leftStack.addArrangedSubview(priceRow)
        leftStack.addArrangedSubview(perDayLabel)
        leftStack.addArrangedSubview(saveLabel)
        let divider = DashedVerticalLineView()
        divider.translatesAutoresizingMaskIntoConstraints = false
        let renewColumn = UIStackView()
        renewColumn.translatesAutoresizingMaskIntoConstraints = false
        renewColumn.axis = .vertical
        renewColumn.spacing = BearySpace.xs
        renewColumn.alignment = .center
        let autoRenewLabel = UILabel()
        autoRenewLabel.translatesAutoresizingMaskIntoConstraints = false
        autoRenewLabel.font = BearyDynamicType.captionSemiboldFont()
        autoRenewLabel.adjustsFontForContentSizeCategory = true
        autoRenewLabel.textColor = BearyColors.ink
        autoRenewLabel.textAlignment = .center
        autoRenewLabel.text = NSLocalizedString("plus.plan.auto_renew", comment: "")
        let cancelLabel = UILabel()
        cancelLabel.translatesAutoresizingMaskIntoConstraints = false
        cancelLabel.font = BearyDynamicType.captionFont()
        cancelLabel.adjustsFontForContentSizeCategory = true
        cancelLabel.textColor = BearyColors.gray
        cancelLabel.textAlignment = .center
        cancelLabel.text = NSLocalizedString("plus.paywall.cancel_anytime", comment: "")
        renewColumn.addArrangedSubview(autoRenewLabel)
        renewColumn.addArrangedSubview(cancelLabel)
        content.addSubview(leftStack)
        content.addSubview(divider)
        content.addSubview(renewColumn)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: card.topAnchor, constant: BearySpace.lg),
            content.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: BearySpace.lg),
            content.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -BearySpace.lg),
            content.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -BearySpace.lg),
            leftStack.topAnchor.constraint(equalTo: content.topAnchor),
            leftStack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            leftStack.trailingAnchor.constraint(equalTo: divider.leadingAnchor, constant: -BearySpace.md),
            leftStack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            divider.topAnchor.constraint(equalTo: content.topAnchor),
            divider.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            divider.widthAnchor.constraint(equalToConstant: 1),
            renewColumn.leadingAnchor.constraint(equalTo: divider.trailingAnchor, constant: BearySpace.md),
            renewColumn.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            renewColumn.centerYAnchor.constraint(equalTo: content.centerYAnchor),
        ])
        priceCrownImageView = crownImageView
        self.priceMainLabel = mainPriceLabel
        self.priceStruckLabel = struckPriceLabel
        pricePerDayLabel = perDayLabel
        priceSaveLabel = saveLabel
        priceDivider = divider
        priceRenewColumn = renewColumn
    }

    /// 套餐价行（主价＋小字后缀）：主价 22 加粗墨色，后缀 13 灰
    /// （“/月”“/年”）；主价不带颜色属性，走 label 的墨色。
    private func planPriceAttributed(main: String, suffix: String) -> NSAttributedString {
        let attributed = NSMutableAttributedString(string: main, attributes: [.font: BearyDynamicType.plusPlanPriceFont()])
        if !suffix.isEmpty {
            attributed.append(NSAttributedString(string: suffix, attributes: [.font: BearyDynamicType.secondaryFont(), .foregroundColor: BearyColors.gray]))
        }
        return attributed
    }

    private func struckAttributed(_ text: String) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [
            .font: BearyDynamicType.secondaryFont(),
            .foregroundColor: BearyColors.gray,
            .strikethroughStyle: NSUnderlineStyle.single.rawValue,
        ])
    }

    /// 档位当前售价（显示串＋数值）：有首年优惠时按首年价卖；
    /// 商品未拉到时回落 Li 定价（月 ¥6／年 ¥25／永久 ¥68）。
    private func effectivePrice(for plan: BearyPlusProduct) -> (display: String, value: Decimal) {
        if let product = BearyRevenueCat.shared.product(for: plan) {
            if let intro = product.subscription?.introductoryOffer {
                return (intro.displayPrice, intro.price)
            }
            return (product.displayPrice, product.price)
        }
        return (fallbackDisplayPrice(for: plan), fallbackValue(for: plan))
    }

    /// 档位常规价（续费价）：首年优惠不影响续费，续费永远按常规价。
    private func regularPrice(for plan: BearyPlusProduct) -> (display: String, value: Decimal) {
        if let product = BearyRevenueCat.shared.product(for: plan) {
            return (product.displayPrice, product.price)
        }
        return (fallbackDisplayPrice(for: plan), fallbackValue(for: plan))
    }

    private func fallbackDisplayPrice(for plan: BearyPlusProduct) -> String {
        switch plan {
        case .monthly: return "¥6"
        case .yearly: return "¥25"
        case .lifetime: return "¥68"
        }
    }

    private func fallbackValue(for plan: BearyPlusProduct) -> Decimal {
        switch plan {
        case .monthly: return 6
        case .yearly: return 25
        case .lifetime: return 68
        }
    }

    /// 金额格式化：有商品时走商品的本地化格式，否则走人民币格式。
    private func formatPrice(_ value: Decimal, for plan: BearyPlusProduct) -> String {
        if let product = BearyRevenueCat.shared.product(for: plan) {
            return product.priceFormatStyle.format(value)
        }
        return value.formatted(.currency(code: "CNY"))
    }

    /// 价格卡整卡刷新（跟选中档位变；商品拉到后重刷一次）。
    private func updatePriceCard() {
        guard let priceMainLabel, let priceStruckLabel else { return }
        let (display, _) = effectivePrice(for: selectedPlan)
        let suffix: String
        switch selectedPlan {
        case .monthly: suffix = NSLocalizedString("plus.plan.per_month", comment: "")
        case .yearly: suffix = NSLocalizedString("plus.plan.per_year", comment: "")
        case .lifetime: suffix = ""
        }
        priceMainLabel.attributedText = planPriceAttributed(main: display, suffix: suffix)
        // 划线原价：只有包年有（包月价 ×12）；永久档不写划线原价（#3228）。
        if selectedPlan == .yearly {
            let struck = effectivePrice(for: .monthly).value * 12
            priceStruckLabel.isHidden = false
            priceStruckLabel.attributedText = struckAttributed(formatPrice(struck, for: .yearly))
        } else {
            priceStruckLabel.isHidden = true
        }
        updatePerDayLine()
        updateSaveLine()
        // 右列（自动续费／可随时取消）只订阅档有；永久买断没有续费。
        let isSubscription = selectedPlan != .lifetime
        priceRenewColumn?.isHidden = !isSubscription
        priceDivider?.isHidden = !isSubscription
    }

    /// 日均行：包月按 30 天、包年按 365 天；日均不到 0.1 主币单位时
    /// 走“不到 1 毛钱”那句（不写数字）；永久档显示“一次买断”。
    private func updatePerDayLine() {
        guard let pricePerDayLabel else { return }
        switch selectedPlan {
        case .lifetime:
            pricePerDayLabel.text = NSLocalizedString("plus.plan.one_time", comment: "")
        case .monthly, .yearly:
            let (_, value) = effectivePrice(for: selectedPlan)
            let days: Decimal = selectedPlan == .monthly ? 30 : 365
            let daily = value / days
            let dailyText: String
            if (daily as NSDecimalNumber).doubleValue < 0.1 {
                dailyText = NSLocalizedString("plus.paywall.per_day_under_dime", comment: "")
            } else {
                dailyText = String(format: NSLocalizedString("plus.paywall.per_day", comment: ""), formatPrice(daily, for: selectedPlan))
            }
            if selectedPlan == .yearly {
                pricePerDayLabel.text = dailyText + " · " + NSLocalizedString("plus.plan.best_value", comment: "")
            } else {
                pricePerDayLabel.text = dailyText
            }
        }
    }

    /// 省钱行：只包年有（包月价 ×12 − 包年价）；省出 0 或负数时不显示。
    private func updateSaveLine() {
        guard let priceSaveLabel else { return }
        guard selectedPlan == .yearly else {
            priceSaveLabel.isHidden = true
            return
        }
        let savings = effectivePrice(for: .monthly).value * 12 - effectivePrice(for: .yearly).value
        guard savings > 0 else {
            priceSaveLabel.isHidden = true
            return
        }
        priceSaveLabel.isHidden = false
        priceSaveLabel.text = String(format: NSLocalizedString("plus.paywall.save_yearly", comment: ""), formatPrice(savings, for: .yearly))
    }

    // MARK: - 权益区（白底 6 格＋“全部 12 项权益 ›”居中入口）

    /// 权益区视图（服务端刷新时按原位重建用）。
    private var benefitSectionViews: [UIView] = []
    /// 权益区锚点（权益卡上方最后一块视图）：权益全隐藏时首次不建区，刷新回来后插到它后面。
    private weak var benefitSectionAnchorView: UIView?

    @objc private func benefitsConfigDidUpdate() {
        guard isViewLoaded else { return }
        rebuildBenefitSection()
    }

    private func rebuildBenefitSection() {
        let index = benefitSectionViews.first.flatMap { contentStack.arrangedSubviews.firstIndex(of: $0) }
            ?? benefitSectionAnchorView.flatMap { contentStack.arrangedSubviews.firstIndex(of: $0) }.map { $0 + 1 }
        for view in benefitSectionViews {
            contentStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        benefitSectionViews.removeAll()
        buildBenefitSection(insertIndex: index)
    }

    private func buildBenefitSection(insertIndex: Int? = nil) {
        // 取可见权益前 6 条（3×2）；不足 6 条有几条画几条，全隐藏时整区不建。
        let visibleBenefits = Array(BearyPlusBenefitsStore.shared.visibleBenefits.prefix(6))
        guard !visibleBenefits.isEmpty else { return }
        let wrap = UIView()
        wrap.translatesAutoresizingMaskIntoConstraints = false
        let grid = UIStackView()
        grid.translatesAutoresizingMaskIntoConstraints = false
        grid.axis = .vertical
        grid.spacing = BearySpace.lg
        grid.alignment = .fill
        let firstRowItems = Array(visibleBenefits.prefix(3)).map { (icon: $0.icon, name: $0.title) }
        let secondRowItems = Array(visibleBenefits.dropFirst(3).prefix(3)).map { (icon: $0.icon, name: $0.title) }
        grid.addArrangedSubview(benefitGridRow(items: firstRowItems))
        if !secondRowItems.isEmpty {
            grid.addArrangedSubview(benefitGridRow(items: secondRowItems))
        }
        let entry = benefitsEntryRow()
        wrap.addSubview(grid)
        wrap.addSubview(entry)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: wrap.topAnchor, constant: BearySpace.xxl),
            grid.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: pageMargin),
            grid.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -pageMargin),
            entry.topAnchor.constraint(equalTo: grid.bottomAnchor, constant: BearySpace.xl),
            entry.leadingAnchor.constraint(equalTo: wrap.leadingAnchor),
            entry.trailingAnchor.constraint(equalTo: wrap.trailingAnchor),
            entry.bottomAnchor.constraint(equalTo: wrap.bottomAnchor),
        ])
        if let insertIndex {
            contentStack.insertArrangedSubview(wrap, at: insertIndex)
        } else {
            contentStack.addArrangedSubview(wrap)
        }
        benefitSectionViews = [wrap]
    }

    private func benefitGridRow(items: [(icon: String, name: String)]) -> UIStackView {
        let row = UIStackView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.axis = .horizontal
        row.spacing = BearySpace.sm
        row.alignment = .fill
        row.distribution = .fillEqually
        for item in items {
            row.addArrangedSubview(benefitGridItem(icon: item.icon, name: item.name))
        }
        // 不满 3 格的行用空位补齐 3 列，格宽与满行一致。
        while row.arrangedSubviews.count < 3 {
            row.addArrangedSubview(UIView())
        }
        return row
    }

    private func benefitGridItem(icon: String, name: String) -> UIView {
        let item = UIStackView()
        item.translatesAutoresizingMaskIntoConstraints = false
        item.axis = .vertical
        item.spacing = BearySpace.xs
        item.alignment = .center
        // 图标取不到（admin 填错名）时退到 icon_star，不留空位。
        let iconView = UIImageView(image: BearyIconImages.image(named: icon, pointSize: 26) ?? BearyIconImages.image(named: "icon_star", pointSize: 26))
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.tintColor = BearyColors.ink
        iconView.contentMode = .scaleAspectFit
        iconView.isAccessibilityElement = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 26),
            iconView.heightAnchor.constraint(equalToConstant: 26),
        ])
        let nameLabel = UILabel()
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.font = BearyDynamicType.smallBodyFont()
        nameLabel.adjustsFontForContentSizeCategory = true
        nameLabel.textColor = BearyColors.ink
        nameLabel.textAlignment = .center
        nameLabel.numberOfLines = 0
        nameLabel.text = name
        nameLabel.isAccessibilityElement = false
        item.addArrangedSubview(iconView)
        item.addArrangedSubview(nameLabel)
        item.isAccessibilityElement = true
        item.accessibilityLabel = name
        return item
    }

    /// “全部 N 项权益 ›”居中入口行（点进全屏权益清单）。
    private func benefitsEntryRow() -> UIView {
        let content = UIView()
        content.translatesAutoresizingMaskIntoConstraints = false
        let row = UIStackView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.axis = .horizontal
        row.spacing = BearySpace.xs
        row.alignment = .center
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = BearyDynamicType.secondaryFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.gray
        label.text = String(format: NSLocalizedString("plus.benefits.all_count", comment: ""), BearyPlusBenefitsStore.shared.visibleBenefits.count)
        let chevron = UIImageView(image: BearyIconImages.image(named: "icon_chevron_right", pointSize: 14))
        chevron.translatesAutoresizingMaskIntoConstraints = false
        chevron.tintColor = BearyColors.gray
        chevron.contentMode = .scaleAspectFit
        NSLayoutConstraint.activate([
            chevron.widthAnchor.constraint(equalToConstant: 14),
            chevron.heightAnchor.constraint(equalToConstant: 14),
        ])
        row.addArrangedSubview(label)
        row.addArrangedSubview(chevron)
        content.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: content.topAnchor),
            row.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            row.centerXAnchor.constraint(equalTo: content.centerXAnchor),
        ])
        let button = UIButton(type: .custom)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.addTarget(self, action: #selector(benefitsEntryTapped), for: .touchUpInside)
        button.accessibilityLabel = label.text
        button.bearyAddPressFeedback()
        let rowWrap = tappableRow(content: content, button: button)
        rowWrap.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        return rowWrap
    }

    /// 可点行（设置页 makeSettingsTappableRow 同款）：内容视图＋覆盖整行的
    /// 透明按钮，行级按压反馈挂在外层。
    private func tappableRow(content: UIView, button: UIButton) -> UIView {
        let wrap = UIView()
        wrap.translatesAutoresizingMaskIntoConstraints = false
        content.translatesAutoresizingMaskIntoConstraints = false
        wrap.addSubview(content)
        button.translatesAutoresizingMaskIntoConstraints = false
        wrap.addSubview(button)
        wrap.bearyAddRowPressFeedback()
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: wrap.topAnchor),
            content.leadingAnchor.constraint(equalTo: wrap.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: wrap.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: wrap.bottomAnchor),
            button.topAnchor.constraint(equalTo: wrap.topAnchor),
            button.leadingAnchor.constraint(equalTo: wrap.leadingAnchor),
            button.trailingAnchor.constraint(equalTo: wrap.trailingAnchor),
            button.bottomAnchor.constraint(equalTo: wrap.bottomAnchor),
        ])
        return wrap
    }

    @objc private func benefitsEntryTapped() {
        guard presentedViewController == nil else { return }
        let vc = BearyPlusBenefitsViewController()
        vc.modalPresentationStyle = .fullScreen
        // 全页视差过渡：此前是 fadeRise、无左边缘右滑；改走 EdgeDismiss。
        let subpageEdgeDismiss = BearyEdgeDismissController()
        subpageEdgeDismiss.attach(to: vc)
        vc.transitioningDelegate = subpageEdgeDismiss
        self.subpageEdgeDismiss = subpageEdgeDismiss
        present(vc, animated: BearyMotion.animated(true))
    }

    // MARK: - 把这一年，好好留下来。

    private func buildKeepLine() {
        let wrap = UIView()
        wrap.translatesAutoresizingMaskIntoConstraints = false
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = BearyDynamicType.smallBodyFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.ink
        label.textAlignment = .center
        label.numberOfLines = 0
        label.text = NSLocalizedString("plus.paywall.keep_line", comment: "")
        wrap.addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: wrap.topAnchor, constant: BearySpace.xl),
            label.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: pageMargin),
            label.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -pageMargin),
            label.bottomAnchor.constraint(equalTo: wrap.bottomAnchor),
        ])
        contentStack.addArrangedSubview(wrap)
    }

    // MARK: - 页尾（CTA＋续费行＋法律行）

    /// 恢复购买入口（3.1.1：终身是非消耗品，须有恢复入口）；已开通时隐藏。
    private lazy var restoreButton: UIButton = {
        let buttonValue = UIButton(type: .custom)
        buttonValue.translatesAutoresizingMaskIntoConstraints = false
        buttonValue.setTitle(NSLocalizedString("plus.restore", comment: ""), for: .normal)
        buttonValue.setTitleColor(BearyColors.gray, for: .normal)
        buttonValue.titleLabel?.font = BearyDynamicType.captionFont()
        buttonValue.titleLabel?.adjustsFontForContentSizeCategory = true
        buttonValue.addTarget(self, action: #selector(restoreButtonTapped), for: .touchUpInside)
        buttonValue.bearyAddPressFeedback()
        return buttonValue
    }()

    private let privacyTermsSeparator: UILabel = {
        let separator = UILabel()
        separator.translatesAutoresizingMaskIntoConstraints = false
        separator.font = BearyDynamicType.captionFont()
        separator.adjustsFontForContentSizeCategory = true
        separator.textColor = BearyColors.gray
        separator.text = "·"
        return separator
    }()

    private let termsRestoreSeparator: UILabel = {
        let separator = UILabel()
        separator.translatesAutoresizingMaskIntoConstraints = false
        separator.font = BearyDynamicType.captionFont()
        separator.adjustsFontForContentSizeCategory = true
        separator.textColor = BearyColors.gray
        separator.text = "·"
        return separator
    }()

    /// 页底法律链接行（2026-11-27 1.0 审核合规）：小字灰链，三段各自可点；
    /// 使用条款→苹果标准 EULA（外跳 Safari），隐私政策→设置页同款原生法律页。
    /// 顺序按截图版：隐私政策 · 服务条款 · 恢复购买；已开通时恢复与
    /// 其前一个分隔符一并隐藏。
    private lazy var legalTermsButton: UIButton = {
        let buttonValue = UIButton(type: .system)
        buttonValue.translatesAutoresizingMaskIntoConstraints = false
        buttonValue.setTitle(NSLocalizedString("plus.paywall.terms", comment: ""), for: .normal)
        buttonValue.setTitleColor(BearyColors.gray, for: .normal)
        buttonValue.titleLabel?.font = BearyDynamicType.captionFont()
        buttonValue.titleLabel?.adjustsFontForContentSizeCategory = true
        buttonValue.addTarget(self, action: #selector(legalTermsTapped), for: .touchUpInside)
        buttonValue.bearyAddPressFeedback()
        return buttonValue
    }()

    private lazy var legalPrivacyButton: UIButton = {
        let buttonValue = UIButton(type: .system)
        buttonValue.translatesAutoresizingMaskIntoConstraints = false
        buttonValue.setTitle(NSLocalizedString("plus.legal_privacy", comment: ""), for: .normal)
        buttonValue.setTitleColor(BearyColors.gray, for: .normal)
        buttonValue.titleLabel?.font = BearyDynamicType.captionFont()
        buttonValue.titleLabel?.adjustsFontForContentSizeCategory = true
        buttonValue.addTarget(self, action: #selector(legalPrivacyTapped), for: .touchUpInside)
        buttonValue.bearyAddPressFeedback()
        return buttonValue
    }()

    private lazy var legalLinksRow: UIStackView = {
        let row = UIStackView(arrangedSubviews: [legalPrivacyButton, privacyTermsSeparator, legalTermsButton, termsRestoreSeparator, restoreButton])
        row.translatesAutoresizingMaskIntoConstraints = false
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = BearySpace.sm
        return row
    }()

    private func buildFoot() {
        // 吸底占位：内容不足一屏时撑开，把按钮沉底；内容超一屏时压为 0、跟内容走。
        let spacer = UIView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.setContentHuggingPriority(.defaultLow, for: .vertical)
        spacer.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        contentStack.addArrangedSubview(spacer)

        let foot = UIView()
        foot.translatesAutoresizingMaskIntoConstraints = false
        foot.addSubview(mainButton)
        foot.addSubview(renewNoteLabel)
        foot.addSubview(legalLinksRow)
        NSLayoutConstraint.activate([
            mainButton.topAnchor.constraint(equalTo: foot.topAnchor, constant: BearySpace.xxl),
            mainButton.leadingAnchor.constraint(equalTo: foot.leadingAnchor, constant: pageMargin),
            mainButton.trailingAnchor.constraint(equalTo: foot.trailingAnchor, constant: -pageMargin),
            mainButton.heightAnchor.constraint(equalToConstant: 56),
            renewNoteLabel.topAnchor.constraint(equalTo: mainButton.bottomAnchor, constant: BearySpace.md),
            renewNoteLabel.centerXAnchor.constraint(equalTo: foot.centerXAnchor),
            renewNoteLabel.leadingAnchor.constraint(greaterThanOrEqualTo: foot.leadingAnchor, constant: pageMargin),
            renewNoteLabel.trailingAnchor.constraint(lessThanOrEqualTo: foot.trailingAnchor, constant: -pageMargin),
            legalLinksRow.topAnchor.constraint(equalTo: renewNoteLabel.bottomAnchor, constant: BearySpace.sm),
            legalLinksRow.centerXAnchor.constraint(equalTo: foot.centerXAnchor),
            legalLinksRow.bottomAnchor.constraint(equalTo: foot.bottomAnchor, constant: -30),
            legalPrivacyButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            legalTermsButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            restoreButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
        contentStack.addArrangedSubview(foot)
    }

    /// 购买/恢复在途忙碌态（polish-p3-15/opt-B16）：CTA 与恢复钮降透明，
    /// 切档、恢复、关闭一并禁用，档位与所付一致、回调不落空页。
    private func applyBusyState() {
        let busy = isPurchasing || isRestoring
        mainButton.alpha = busy ? 0.6 : 1
        restoreButton.alpha = busy ? 0.6 : 1
        restoreButton.isEnabled = !busy
        topRestoreButton?.alpha = busy ? 0.6 : 1
        topRestoreButton?.isEnabled = !busy
        closeButton?.alpha = busy ? 0.6 : 1
        closeButton?.isEnabled = !busy
        for button in segmentButtons.values { button.isEnabled = !busy }
        isModalInPresentation = busy
    }

    private func applyMainButtonState() {
        applyBusyState()
        if isPlusValue {
            mainButton.setAttributedTitle(nil, for: .normal)
            mainButton.setTitle(NSLocalizedString("plus.cta.subscribed", comment: ""), for: .normal)
            mainButton.setTitleColor(BearyColors.disabledCTAButtonText, for: .normal)
            mainButton.backgroundColor = BearyColors.disabledCTAButtonBackground
            mainButton.isEnabled = false
        } else {
            mainButton.setTitleColor(.white, for: .normal)
            mainButton.backgroundColor = BearyColors.orange
            mainButton.isEnabled = !isPurchasing && !isRestoring
            updateCTA()
        }
        restoreButton.isHidden = isPlusValue
        termsRestoreSeparator.isHidden = isPlusValue
        topRestoreButton?.isHidden = isPlusValue
    }

    /// CTA 标题：戴上 👑Plus · 价／期（价格跟选中档位走；商品未拉到时回落 Li 定价）。
    private func updateCTA() {
        guard !isPlusValue else { return }
        let priceText = priceText(for: selectedPlan, useEffective: true)
        let text = String(format: NSLocalizedString("plus.paywall.cta", comment: ""), priceText)
        // 截图版 CTA 是橙底白字，皇冠也染白（与 onBrand 黑字口径不同，以截图为准）。
        mainButton.setAttributedTitle(
            attributedWithCrown(text, font: BearyDynamicType.pageTitleFont(), color: .white, crownSize: 20, crownTint: .white),
            for: .normal
        )
    }

    /// 档位价格串（价＋周期后缀）：包月“¥6/月”、包年“¥25/年”、永久“¥68”。
    /// useEffective 为 true 时取当前售价（含首年优惠），否则取常规价（续费价）。
    private func priceText(for plan: BearyPlusProduct, useEffective: Bool) -> String {
        let (display, _) = useEffective ? effectivePrice(for: plan) : regularPrice(for: plan)
        switch plan {
        case .monthly: return display + NSLocalizedString("plus.plan.per_month", comment: "")
        case .yearly: return display + NSLocalizedString("plus.plan.per_year", comment: "")
        case .lifetime: return display
        }
    }

    /// CTA 下的续费行（跟选中套餐变；已开通只留取消提示；
    /// 商品未拉到时先按 Li 定价写）。
    private func updateRenewNote() {
        guard !isPlusValue else {
            renewNoteLabel.text = NSLocalizedString("plus.cancel_note", comment: "")
            return
        }
        switch selectedPlan {
        case .monthly, .yearly:
            renewNoteLabel.text = String(format: NSLocalizedString("plus.paywall.renew_note", comment: ""), priceText(for: selectedPlan, useEffective: false))
        case .lifetime:
            let (display, _) = regularPrice(for: .lifetime)
            let price = NSLocalizedString(planNameKey(.lifetime), comment: "") + " " + display
            renewNoteLabel.text = String(format: NSLocalizedString("plus.cta.note_one_time", comment: ""), price)
        }
    }

    // MARK: - 内购（RevenueCat，2026-12-11 全替）

    /// 进页先拉商品（默认 Offering，拉不到回落按商品 ID 拉），点 CTA 时
    /// 大概率已就绪；拉不到购买时再拉一次。拉到后刷新价格卡、CTA 与续费行。
    private func preloadProducts() {
        reloadProducts { [weak self] in
            self?.updatePriceCard()
            self?.updateCTA()
            self?.updateRenewNote()
        }
    }

    /// 拉商品：先走 RevenueCat 默认 Offering，失败回落 loadProducts。
    /// 完成回调一律在主线程。
    private func reloadProducts(completion: @escaping () -> Void) {
        BearyRevenueCat.shared.loadOfferingPackages { result in
            switch result {
            case .success:
                completion()
            case .failure:
                BearyRevenueCat.shared.loadProducts { _ in
                    completion()
                }
            }
        }
    }

    /// 游客先登录再续购/恢复（opt-B16），不走完购买才报未登录。
    private func requireLogin(then action: @escaping () -> Void) -> Bool {
        if SessionManager.shared.isLoggedIn { return true }
        guard presentedViewController == nil else { return false }
        let welcome = BearyLoginSheet.make()
        welcome.onLoggedIn = { [weak self, weak welcome] _ in
            welcome?.dismiss(animated: BearyMotion.animated(true)) { action() }
            _ = self
        }
        welcome.onCancelled = { [weak welcome] in
            welcome?.dismiss(animated: BearyMotion.animated(true))
        }
        present(welcome, animated: BearyMotion.animated(true))
        return false
    }

    @objc private func purchaseButtonTapped() {
        guard !isPurchasing, !isRestoring, !isPlusValue else { return }
        guard requireLogin(then: { [weak self] in self?.purchaseButtonTapped() }) else { return }
        guard let product = BearyRevenueCat.shared.product(for: selectedPlan) else {
            // 商品还没拉到：先拉一次，拉到再买；拉不到给明确反馈，不静默。
            isPurchasing = true
            applyMainButtonState()
            reloadProducts { [weak self] in
                guard let self = self else { return }
                self.isPurchasing = false
                self.applyMainButtonState()
                if let product = BearyRevenueCat.shared.product(for: self.selectedPlan) {
                    self.startPurchase(product)
                } else {
                    self.showPurchaseToast(key: "plus.purchase.products_unavailable")
                }
            }
            return
        }
        startPurchase(product)
    }

    private func startPurchase(_ product: Product) {
        isPurchasing = true
        applyMainButtonState()
        BearyRevenueCat.shared.purchase(product) { [weak self] result in
            guard let self = self else { return }
            self.isPurchasing = false
            switch result {
            case .success:
                self.applyPurchasedState()
            case .cancelled:
                self.applyMainButtonState()
                self.showPurchaseToast(key: "plus.purchase.cancelled")
            case .pending:
                self.applyMainButtonState()
                self.showPurchaseToast(key: "plus.purchase.pending")
            case .failure(let error):
                self.applyMainButtonState()
                switch error {
                case .productsUnavailable:
                    self.showPurchaseToast(key: "plus.purchase.products_unavailable")
                case .verificationFailed:
                    self.showPurchaseToast(key: "plus.purchase.verify_failed")
                case .revoked:
                    self.showPurchaseToast(key: "plus.purchase.revoked")
                case .notLoggedIn:
                    self.showPurchaseToast(key: "plus.purchase.not_logged_in")
                case .network:
                    self.showPurchaseToast(key: "plus.purchase.network_retry")
                case .unknown:
                    self.showPurchaseToast(key: "plus.purchase.verify_failed")
                }
            }
        }
    }

    @objc private func restoreButtonTapped() {
        guard !isRestoring, !isPurchasing, !isPlusValue else { return }
        guard requireLogin(then: { [weak self] in self?.restoreButtonTapped() }) else { return }
        isRestoring = true
        applyMainButtonState()
        BearyRevenueCat.shared.restorePurchases { [weak self] result in
            guard let self = self else { return }
            self.isRestoring = false
            self.applyMainButtonState()
            switch result {
            case .success(let count):
                if count > 0 {
                    self.applyPurchasedState()
                } else {
                    self.showPurchaseToast(key: "plus.restore.none")
                }
            case .failure:
                self.showPurchaseToast(key: "plus.restore.failed")
            }
        }
    }

    /// 使用条款：苹果标准 EULA，外跳 Safari（App 内无该页原生文本；
    /// 外跳做法同 BearyForceUpdate／BearyLocalNotifications）。
    @objc private func legalTermsTapped() {
        guard let url = URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/") else { return }
        UIApplication.shared.open(url)
    }

    /// 隐私政策：设置页同款原生法律页（服务器＋缓存＋包内兜底，不开网页）。
    @objc private func legalPrivacyTapped() {
        let vc = BearyLegalTextViewController(pageTitle: NSLocalizedString("plus.legal_privacy", comment: ""), pageText: BearyLegalServerText.displayText(for: .privacy), pageVersion: BearyLegalServerText.cachedUpdatedAt(for: .privacy))
        vc.modalPresentationStyle = .fullScreen
        // 全页视差过渡：此前是 fadeRise、无左边缘右滑；改走 EdgeDismiss
        // （欢迎页法律文字页同款）。
        let subpageEdgeDismiss = BearyEdgeDismissController()
        subpageEdgeDismiss.attach(to: vc)
        vc.transitioningDelegate = subpageEdgeDismiss
        self.subpageEdgeDismiss = subpageEdgeDismiss
        present(vc, animated: BearyMotion.animated(true))
        BearyLegalServerText.refresh(doc: .privacy) { [weak vc] text in
            guard let text = text, let vc = vc, vc.isViewLoaded else { return }
            vc.updateText(text)
            vc.updateVersionText(BearyLegalServerText.cachedUpdatedAt(for: .privacy))
        }
    }

    private func applyPurchasedState() {
        isPlusValue = true
        heroTitleLabel?.attributedText = heroTitleAttributed()
        segmentWrap?.isHidden = true
        applyMainButtonState()
        updateRenewNote()
        playUnlockAnimation()
    }

    private func showPurchaseToast(key: String) {
        BearyToast.show(in: view, message: NSLocalizedString(key, comment: ""))
    }

    // MARK: - 解锁动效（v32 定版）

    /// 皇冠轻跳 .8s（终值 1.06）＋6 颗星 600ms 飘散＋橙色外发光 2.4s 呼吸；
    /// 减动效时直接落位，不播动画。锚点：价格卡皇冠图。
    private func playUnlockAnimation() {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        guard priceCrownImageView != nil else { return }
        priceCrownImageView?.transform = .identity
        UIView.animate(withDuration: 0.8, delay: 0, usingSpringWithDamping: 0.55, initialSpringVelocity: 0, options: [], animations: { [weak self] in // beary-lint: allow（v32 定版 .8s，不在 BearyMotion 三档内）
            self?.priceCrownImageView?.transform = CGAffineTransform(scaleX: 1.06, y: 1.06)
        }, completion: nil)
        playUnlockStars()
        startUnlockGlow()
    }

    /// v32：6 颗 4 角星从皇冠处向上扇形飘散，600ms 后消失。
    private func playUnlockStars() {
        guard let anchor = priceCrownImageView, anchor.superview != nil else { return }
        let center = view.convert(anchor.center, from: anchor.superview)
        let angles: [CGFloat] = [-155, -125, -95, -85, -55, -25]
        for angle in angles {
            let star = unlockStarView()
            star.center = center
            view.addSubview(star)
            let radians = angle * .pi / 180
            let distance: CGFloat = 28
            let target = CGPoint(x: center.x + cos(radians) * distance, y: center.y + sin(radians) * distance)
            UIView.animate(withDuration: 0.6, delay: 0, options: .curveEaseOut, animations: {
                star.center = target
                star.alpha = 0
            }, completion: { _ in star.removeFromSuperview() })
        }
    }

    /// v32 预览同款 4 角星（16pt，橙宝石色）。
    private func unlockStarView() -> UIView {
        let star = UIView(frame: CGRect(x: 0, y: 0, width: 16, height: 16))
        let path = UIBezierPath()
        path.move(to: CGPoint(x: 8, y: 0))
        path.addLine(to: CGPoint(x: 9.8, y: 6.2))
        path.addLine(to: CGPoint(x: 16, y: 8))
        path.addLine(to: CGPoint(x: 9.8, y: 9.8))
        path.addLine(to: CGPoint(x: 8, y: 16))
        path.addLine(to: CGPoint(x: 6.2, y: 9.8))
        path.addLine(to: CGPoint(x: 0, y: 8))
        path.addLine(to: CGPoint(x: 6.2, y: 6.2))
        path.close()
        let shape = CAShapeLayer()
        shape.path = path.cgPath
        shape.fillColor = BearyColors.orange.cgColor
        star.layer.addSublayer(shape)
        return star
    }

    /// 橙色外发光：径向渐变（中心橙 35% → 透明）罩在皇冠后方，2.4s 呼吸常驻到页面消失。
    /// CAGradientLayer 的径向渐变实测整块实色填充（不渐隐），改用 Core Graphics 画径向渐变图。
    private func startUnlockGlow() {
        guard let anchor = priceCrownImageView, let superview = anchor.superview, unlockGlowView == nil else { return }
        let glow = UIImageView(image: Self.unlockGlowImage())
        glow.translatesAutoresizingMaskIntoConstraints = false
        glow.isUserInteractionEnabled = false
        superview.insertSubview(glow, belowSubview: anchor)
        NSLayoutConstraint.activate([
            glow.centerXAnchor.constraint(equalTo: anchor.centerXAnchor),
            glow.centerYAnchor.constraint(equalTo: anchor.centerYAnchor),
            glow.widthAnchor.constraint(equalToConstant: 96),
            glow.heightAnchor.constraint(equalToConstant: 96),
        ])
        glow.layer.opacity = 0.35
        let breathe = CABasicAnimation(keyPath: "opacity")
        breathe.fromValue = 0.35
        breathe.toValue = 0.9
        breathe.duration = 2.4
        breathe.autoreverses = true
        breathe.repeatCount = .infinity
        glow.layer.add(breathe, forKey: "breathe")
        unlockGlowView = glow
    }

    /// 96×96 径向光晕图：圆心橙 35% → 半径 48 处透明，边缘收尽不留硬边。
    private static func unlockGlowImage() -> UIImage {
        let size = CGSize(width: 96, height: 96)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { ctx in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let colors = [BearyColors.alpha(BearyColors.orange, 0.35).cgColor, UIColor.clear.cgColor] as CFArray
            guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) else { return }
            ctx.cgContext.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: size.width / 2, options: [])
        }
    }

    private func stopUnlockGlow() {
        unlockGlowView?.removeFromSuperview()
        unlockGlowView = nil
    }

    // MARK: - 动作

    @objc private func backButtonTapped() {
        guard !isPurchasing, !isRestoring else { return }
        dismiss(animated: BearyMotion.animated(true), completion: nil)
    }

}

/// 垂直虚线（价格卡内分隔线）：1pt、虚线 [4, 4]、line 色；path 随 bounds 重画。
private final class DashedVerticalLineView: UIView {

    private let lineLayer = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        lineLayer.fillColor = UIColor.clear.cgColor
        lineLayer.strokeColor = BearyColors.line.cgColor
        lineLayer.lineWidth = 1
        lineLayer.lineDashPattern = [4, 4]
        layer.addSublayer(lineLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        lineLayer.frame = bounds
        let path = UIBezierPath()
        path.move(to: CGPoint(x: bounds.width / 2, y: 0))
        path.addLine(to: CGPoint(x: bounds.width / 2, y: bounds.height))
        lineLayer.path = path.cgPath
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        // 描边色是 CGColor 快照，深浅切换须重刷（与旧层口径一致）。
        lineLayer.strokeColor = BearyColors.line.cgColor
    }
}
