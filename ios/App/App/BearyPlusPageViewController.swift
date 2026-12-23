import StoreKit
import UIKit

// ===== Plus 开通页（2026-12-11 截图版 paywall）=====
// 设计稿：Li 2026-12-11 12:35 定的截图，1:1 还原。
// 结构（自上而下）：顶行（左 X 灰圆＋右恢复购买，2026-12-13 Li 定一比一复刻截图）→ 左对齐大标题＋副标题 →
// 三档切换（包月／包年／永久，默认包年）→ 价格卡（小熊气泡＋皇冠＋Beary Plus＋
// 大价＋日均行＋省钱行，右虚线分隔＋自动续费）→ 6 格权益 →
// “全部 15 项权益 ›”（进展开页）→ 恢复没找到 Plus 时的结果条（默认藏，
// 2026-12-19 Li 定轻版）→ “把这一年，好好留下来。” →
// 橙色 CTA（价格跟档位）→ 游客登录提示行（先登录账号，Plus 跟着账号走）→ 续费行 → 隐私政策 · Apple 使用条款（EULA）· 恢复购买 · 管理订阅 · 申请退款。
// 免费版那行按 Li 2026-12-11 决定去掉（截图里有，本页不要）。
// 来源明细区与包月升级行随截图版去掉（前者 2026-11-22 曾定放 Plus 页，
// 以最新截图为准；后者功能被 CTA 覆盖）。价格无划线原价（Li 2026-12-13 定）。
// 购买与恢复走 RevenueCat 默认 Offering；拉不到时回落到按商品 ID 拉
// （loadProducts）。价格只取 StoreKit 商品的本地化售价；未拉到时显示
// 占位，不写死任何币种定价（海外区显示人民币价会误导，定价改了也会过期）。
// 入口：设置页顶部 Plus 行与各功能门撞门直跳。
// 解锁动效同 v32（皇冠轻跳＋星星飘散＋呼吸光晕），锚点改到价格卡皇冠图。

final class BearyPlusPageViewController: UIViewController {

    private var isPlusValue: Bool
    /// 当前在期的订阅档（包月／包年，含试用期；viewDidLoad 异步核回）。
    /// 只有订阅中才显永久版购买入口：永久档、服务端授予、未核回一律
    /// 不显，防已永久的人再买一次、也防给没订阅的人写取消订阅提示。
    private var ownedSubscriptionPlan: BearyPlusProduct?
    /// 订阅档核回代次：购买／恢复变态时递增，旧核回结果作废，
    /// 防核回晚到把已买永久的状态盖回订阅中、入口重现。
    private var ownedPlanGeneration = 0
    /// 从订阅中买完永久后，取消订阅提示继续留着（这时最需要它：
    /// 原订阅还在自动续费）；入口本身已撤。
    private var keepCancelHintAfterLifetime = false
    /// 永久版购买入口行（CTA 下链接行）与其中标签／按钮。
    private weak var lifetimeEntryRow: UIView?
    private weak var lifetimeEntryLabel: UILabel?
    private weak var lifetimeEntryButton: UIButton?
    private var lifetimeEntryTopConstraint: NSLayoutConstraint?
    private var lifetimeEntryMinHeightConstraint: NSLayoutConstraint?
    private var lifetimeEntryZeroHeightConstraint: NSLayoutConstraint?
    private var renewNoteTopConstraint: NSLayoutConstraint?

    /// 永久入口是否显示：已开通且确有在期订阅（试用／订阅中）。
    private var showsLifetimeEntry: Bool { isPlusValue && ownedSubscriptionPlan != nil && !isLifetimeValue }
    /// 永久档已开通（服务端 plusUntil 达永久阈值，或 RevenueCat 权益
    /// 商品为永久档，viewDidLoad 异步核回）：不显购买付费墙，CTA 只
    /// 报已开通永久、续费行只写一次付清；管理订阅链接保留（永久与订阅并存时
    /// 仍须能去系统侧取消订阅）。永久入口同撤（showsLifetimeEntry 已含此门）。
    private var isLifetimeValue = false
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
    /// 首期优惠资格（StoreKit isEligibleForIntroOffer 异步查回后填）：
    /// 未查到／不合资格都不显首期价、只显常规价，防不合资格的人
    /// 看到首期价下单才发现按常规价扣（2026-12-19 专家待定第 4 条）。
    private var introEligibleByPlan: [BearyPlusProduct: Bool] = [:]
    private var isPurchasing = false
    private var isRestoring = false
    /// 已购买但权益未到账、正在确认：CTA 显「已购买，正在确认」
    /// 并禁用（防重复购买），不演解锁；权益晚到经
    /// bearyPlusStatusChanged 广播翻成已开通才演解锁。
    private var isConfirmingEntitlement = false
    private var unlockGlowView: UIView?

    /// 价格卡皇冠图（解锁动效锚点）。
    private weak var priceCrownImageView: UIView?
    /// 价格卡小熊（深浅切换换图用）。
    private weak var priceBearImageView: UIImageView?
    /// 小熊气泡「给你留的，相当划算」（已开通隐藏，2026-12-20 Li 定 D2）。
    private weak var priceBubbleView: UIView?
    /// 三档切换共用件（审查批3条62；选中态由 selectPlan 回写）。
    private weak var segmentControl: BearyPillSegmentedControl?
    /// 购买成功后藏起三档切换；价格卡留着，显示已购档位。
    private weak var segmentWrap: UIView?
    /// 价格卡各行（商品拉到后刷新用）。
    private weak var priceMainLabel: UILabel?
    private weak var pricePerDayLabel: UILabel?
    private weak var priceSaveLabel: UILabel?
    private weak var priceRenewColumn: UIView?
    private weak var priceDivider: UIView?
    private weak var priceRenewTopLabel: UILabel?
    private weak var priceRenewBottomLabel: UILabel?
    /// 大标题（购买成功后刷新用）。
    private weak var heroTitleLabel: UILabel?
    /// 顶行 X 钮（圆角按半高算，见 viewDidLayoutSubviews）。
    private weak var closeButton: UIButton?
    /// 顶行恢复购买（已开通时隐藏，与页底恢复按钮同步）。
    private weak var topRestoreButton: UIButton?
    /// 恢复成功但没找到 Plus 的结果条（2026-12-19 Li 定轻版：不开整页，
    /// 权益格下方出现、右侧复制诊断；重试仍走原恢复购买入口）。
    private weak var restoreNoneBarWrap: UIView?
    /// 最近一次「恢复成功、没找到 Plus」的时刻，诊断里的时间取它。
    private var restoreNoneDate: Date?
    /// 游客登录提示行（第 7 项）：未登录时显「先登录账号，Plus
    /// 跟着账号走」，已登录／已开通藏并塌高，不占位。
    private weak var guestHintLabel: UILabel?
    private var guestHintZeroHeightConstraint: NSLayoutConstraint?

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
        scrollValue.showsVerticalScrollIndicator = false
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

    /// 页尾 CTA：橙底黑字（A 版，2026-12-14 Li 定，橙底与硬阴影不变）；已开通改“已开通 · 管理订阅”可点（2026-12-16 Li 定，整页版式与未开通一致）。
    /// 标题纯文字（2026-12-19 Li 定去 CTA 皇冠，皇冠只留大标题与价格卡）。
    private lazy var mainButton: UIButton = {
        let buttonValue = UIButton(type: .custom)
        buttonValue.translatesAutoresizingMaskIntoConstraints = false
        buttonValue.titleLabel?.font = BearyDynamicType.pageTitleFont()
        buttonValue.titleLabel?.adjustsFontForContentSizeCategory = true
        buttonValue.layer.cornerRadius = 14 // beary-lint: allow 截图一比一 CTA 圆角
        buttonValue.clipsToBounds = false
        buttonValue.layer.shadowColor = UIColor(red: 0.85, green: 0.45, blue: 0, alpha: 1).cgColor
        buttonValue.layer.shadowOpacity = 0.55
        buttonValue.layer.shadowOffset = CGSize(width: 0, height: 3)
        buttonValue.layer.shadowRadius = 0
        buttonValue.addTarget(self, action: #selector(purchaseButtonTapped), for: .touchUpInside)
        buttonValue.bearyAddPressFeedback()
        return buttonValue
    }()

    /// CTA 下的续费行（跟选中套餐变；已开通只留取消提示，与管理订阅入口不重复）。
    private let renewNoteLabel: UILabel = {
        let labelValue = UILabel()
        labelValue.translatesAutoresizingMaskIntoConstraints = false
        labelValue.font = BearyDynamicType.secondaryFont()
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
        // 权益快照变化（取消续费、试用转正等）刷新 CTA 下到期行。
        NotificationCenter.default.addObserver(self, selector: #selector(entitlementSnapshotDidUpdate), name: BearyRevenueCat.entitlementSnapshotDidUpdateNotification, object: nil)
        // 常驻呼吸光门控变化即停／续（光晕静态保留）。
        for name in BearyMotion.persistentAnimationGateNotifications {
            NotificationCenter.default.addObserver(
                self, selector: #selector(persistentAnimationGateChanged),
                name: name, object: nil)
        }
        // 购买确认中权益晚到翻已开通（确认态专用，见 plusStatusDidChange）。
        NotificationCenter.default.addObserver(self, selector: #selector(plusStatusDidChange(_:)), name: .bearyPlusStatusChanged, object: nil)
        // 权益区锚点：权益全隐藏时首次不建区，刷新回来后按此位插回。
        benefitSectionAnchorView = contentStack.arrangedSubviews.last
        buildBenefitSection()
        buildRestoreNoneBar()
        buildKeepLine()
        buildFoot()
        preloadProducts()
        refreshOwnedSubscriptionPlan()
        refreshLifetimeState()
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
        NotificationCenter.default.removeObserver(self)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 每次露面刷一次快照：从系统订阅设置取消续费回来时
        // 页面不重建，到期行靠这里跟上 willRenew 变化。
        refreshEntitlementSnapshot()
    }

    @objc private func persistentAnimationGateChanged() {
        guard let glow = unlockGlowView else { return }
        if BearyMotion.allowsPersistentAnimation {
            addUnlockGlowBreathe(to: glow)
        } else {
            glow.layer.removeAnimation(forKey: "breathe")
            glow.layer.opacity = 0.35
        }
    }

    /// 权益晚到（确认中 → 已开通）：只在确认态响应，正常购买成功
    /// 仍由购买回调演解锁，不重复播。广播可能来自后台线程，
    /// 回主线程再动 UI。
    @objc private func plusStatusDidChange(_ notification: Notification) {
        guard (notification.userInfo?["isPlus"] as? Bool) == true else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isConfirmingEntitlement else { return }
            // 已由恢复等路径翻成已开通时只清确认态，不重复演解锁。
            if self.isPlusValue {
                self.isConfirmingEntitlement = false
                self.applyMainButtonState()
            } else {
                self.applyPurchasedState()
            }
        }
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
    private lazy var contentWideWidth: NSLayoutConstraint = contentStack.widthAnchor.constraint(equalToConstant: BearyDesktop.columnWidth)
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
        // CTA 底部唇边阴影按圆角矩形走，不露方角。
        mainButton.layer.shadowPath = UIBezierPath(
            roundedRect: mainButton.bounds, cornerRadius: mainButton.layer.cornerRadius).cgPath
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        // 小熊深浅两套资产手动切（emote_happy / emote_happy_dark）。
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle {
            priceBearImageView?.image = UIImage(named: traitCollection.userInterfaceStyle == .dark ? "emote_happy_dark" : "emote_happy")
        }
        // N10：字号跨 AX 档时权益区宫格/单列跟着换（页开着改字号也生效）。
        if previousTraitCollection?.preferredContentSizeCategory.isAccessibilityCategory
            != traitCollection.preferredContentSizeCategory.isAccessibilityCategory {
            rebuildBenefitSection()
        }
    }

    /// 页边距（截图版：标题／卡片／CTA 左右各 20pt）。
    private var pageMargin: CGFloat { BearySpace.lg }

    /// 文案里的 {crown} 占位换成皇冠附件（大标题用，原图黑线＋橙宝石）。
    private func attributedWithCrown(_ text: String, font: UIFont, color: UIColor, crownSize: CGFloat) -> NSAttributedString {
        let attributed = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        guard let range = text.range(of: "{crown}") else { return attributed }
        guard let attachment = BearyCrownView.makeTextAttachment(size: crownSize) else { return attributed }
        attributed.replaceCharacters(in: NSRange(range, in: text), with: NSAttributedString(attachment: attachment))
        return attributed
    }

    // MARK: - 顶行

    private func buildTopRow() {
        let wrap = UIView()
        wrap.translatesAutoresizingMaskIntoConstraints = false
        // 顶行：左 X、右恢复购买。X 走官方液态玻璃圆工厂
        // （Li 2026-12-16 定，覆盖截图灰圆）：系统 regular 玻璃、
        // interactive 按压形变，工厂兜模板图 tint，叉正常显示。
        let close = BearyGlassButton.navCircle(type: .custom)
        close.translatesAutoresizingMaskIntoConstraints = false
        close.setImage(BearyIconImages.image(named: "icon_close", pointSize: 24), for: .normal)
        close.addTarget(self, action: #selector(backButtonTapped), for: .touchUpInside)
        close.accessibilityLabel = NSLocalizedString("common.close", comment: "")
        let restore = UIButton(type: .custom)
        restore.translatesAutoresizingMaskIntoConstraints = false
        restore.setTitle(NSLocalizedString("plus.restore", comment: ""), for: .normal)
        restore.setTitleColor(BearyColors.gray, for: .normal)
        restore.titleLabel?.font = BearyDynamicType.secondaryFont()
        restore.titleLabel?.adjustsFontForContentSizeCategory = true
        restore.titleLabel?.numberOfLines = 1
        restore.titleLabel?.lineBreakMode = .byTruncatingTail
        restore.addTarget(self, action: #selector(restoreButtonTapped), for: .touchUpInside)
        restore.bearyAddPressFeedback()
        wrap.addSubview(close)
        wrap.addSubview(restore)
        NSLayoutConstraint.activate([
            wrap.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            close.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: pageMargin - 4),
            close.centerYAnchor.constraint(equalTo: wrap.centerYAnchor),
            close.widthAnchor.constraint(equalToConstant: 44),
            close.heightAnchor.constraint(equalToConstant: 44),
            // 恢复钮不压关闭圆：左界让到关闭圆右侧 8pt，窄屏单行截断。
            restore.leadingAnchor.constraint(greaterThanOrEqualTo: close.trailingAnchor, constant: BearySpace.sm),
            restore.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -pageMargin),
            restore.centerYAnchor.constraint(equalTo: wrap.centerYAnchor),
            restore.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
        closeButton = close
        topRestoreButton = restore
        contentStack.addArrangedSubview(wrap)
    }

    // MARK: - Hero（左对齐大标题＋副标题，2026-12-20 Li 定恢复原主句）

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
        subtitleLabel.font = BearyDynamicType.secondaryFont()
        subtitleLabel.adjustsFontForContentSizeCategory = true
        subtitleLabel.textColor = BearyColors.gray
        subtitleLabel.numberOfLines = 0
        subtitleLabel.text = NSLocalizedString("plus.paywall.hero_subtitle", comment: "")
        wrap.addSubview(titleLabel)
        wrap.addSubview(subtitleLabel)
        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: wrap.topAnchor, constant: BearySpace.xxl),
            titleLabel.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: pageMargin),
            titleLabel.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -pageMargin),
            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: BearySpace.sm),
            subtitleLabel.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: pageMargin),
            subtitleLabel.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -pageMargin),
            subtitleLabel.bottomAnchor.constraint(equalTo: wrap.bottomAnchor),
        ])
        heroTitleLabel = titleLabel
        contentStack.addArrangedSubview(wrap)
    }

    /// Hero 标题：截图版大标题（皇冠附件＋两行），已开通同样显示（2026-12-16 Li 定）。
    private func heroTitleAttributed() -> NSAttributedString {
        let text = NSLocalizedString("plus.paywall.hero_title", comment: "")
        return attributedWithCrown(text, font: BearyDynamicType.plusPaywallTitleFont(), color: BearyColors.ink, crownSize: 28)
    }

    // MARK: - 三档切换（包月／包年／永久，默认包年）

    private func buildSegment() {
        // 已开通同样显切换：可点切档看价，只看价不触发购买（CTA 已改管理订阅）。
        let wrap = UIView()
        wrap.translatesAutoresizingMaskIntoConstraints = false
        let plans = BearyPlusProduct.allCases
        let control = BearyPillSegmentedControl(
            titles: plans.map { NSLocalizedString(planNameKey($0), comment: "") },
            selectedIndex: plans.firstIndex(of: selectedPlan) ?? 0,
            height: 45, cornerRadius: 18, selectedCornerRadius: 14 // beary-lint: allow 截图一比一分段器圆角
        )
        control.onSelect = { [weak self] index in
            guard let self = self, plans.indices.contains(index) else { return }
            self.segmentTapped(plan: plans[index])
        }
        segmentControl = control
        wrap.addSubview(control)
        NSLayoutConstraint.activate([
            control.topAnchor.constraint(equalTo: wrap.topAnchor, constant: BearySpace.xxl),
            control.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: pageMargin),
            control.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -pageMargin),
            control.bottomAnchor.constraint(equalTo: wrap.bottomAnchor),
        ])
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

    private func segmentTapped(plan: BearyPlusProduct) {
        guard !isPurchasing, !isRestoring, !isConfirmingEntitlement else { return }
        selectPlan(plan)
    }

    private func selectPlan(_ plan: BearyPlusProduct) {
        guard plan != selectedPlan else { return }
        selectedPlan = plan
        BearyHaptics.selection()
        if let index = BearyPlusProduct.allCases.firstIndex(of: plan) {
            segmentControl?.selectedIndex = index
        }
        updatePriceCard()
        updateCTA()
        updateRenewNote()
    }

    // MARK: - 价格卡

    private func buildPriceCard() {
        // 已开通同样显价格卡（2026-12-16 Li 定整页版式一致）；默认包年档，
        // 切档只看价。刚买完那次卡留着显示刚买的档位，解锁动效锚在它上面。
        let wrap = UIView()
        wrap.translatesAutoresizingMaskIntoConstraints = false
        let card = UIView()
        card.translatesAutoresizingMaskIntoConstraints = false
        card.backgroundColor = BearyColors.surface1
        card.layer.borderWidth = 0
        card.layer.cornerRadius = 25 // beary-lint: allow 截图一比一价格卡圆角
        // 小熊涂鸦：右上探头，头顶高出卡顶约 20、右耳贴卡右上角（预览量测）。
        let bear = UIImageView(image: UIImage(named: traitCollection.userInterfaceStyle == .dark ? "emote_happy_dark" : "emote_happy"))
        bear.translatesAutoresizingMaskIntoConstraints = false
        bear.contentMode = .scaleAspectFit
        bear.isAccessibilityElement = false
        // 小熊气泡：价格卡右上角小熊左侧（2026-12-20 Li 定加回）；
        // 已开通（订阅／试用／永久／授予，isPlusValue 同口径）隐藏，
        // 未开通照常显；购买／恢复成功后由 applyMainButtonState 同步藏。
        let bubble = UIView()
        bubble.isHidden = isPlusValue
        bubble.translatesAutoresizingMaskIntoConstraints = false
        bubble.backgroundColor = BearyColors.surface2
        bubble.layer.cornerRadius = 14 // beary-lint: allow 气泡胶囊圆角
        bubble.layer.masksToBounds = true
        let bubbleLabel = UILabel()
        bubbleLabel.translatesAutoresizingMaskIntoConstraints = false
        bubbleLabel.font = BearyDynamicType.secondaryFont()
        bubbleLabel.adjustsFontForContentSizeCategory = true
        bubbleLabel.textColor = BearyColors.gray
        bubbleLabel.numberOfLines = 0
        bubbleLabel.text = NSLocalizedString("plus.paywall.bear_bubble", comment: "")
        bubble.addSubview(bubbleLabel)
        NSLayoutConstraint.activate([
            bubbleLabel.topAnchor.constraint(equalTo: bubble.topAnchor, constant: BearySpace.xs),
            bubbleLabel.leadingAnchor.constraint(equalTo: bubble.leadingAnchor, constant: BearySpace.md),
            bubbleLabel.trailingAnchor.constraint(equalTo: bubble.trailingAnchor, constant: -BearySpace.md),
            bubbleLabel.bottomAnchor.constraint(equalTo: bubble.bottomAnchor, constant: -BearySpace.xs),
        ])
        wrap.addSubview(card)
        wrap.addSubview(bubble)
        wrap.addSubview(bear)
        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: wrap.topAnchor, constant: BearySpace.xxl + 11),
            card.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: pageMargin),
            card.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -pageMargin),
            card.bottomAnchor.constraint(equalTo: wrap.bottomAnchor),
            bear.centerXAnchor.constraint(equalTo: card.trailingAnchor, constant: -34),
            bear.topAnchor.constraint(equalTo: card.topAnchor, constant: -20),
            bear.widthAnchor.constraint(equalToConstant: 55),
            bear.heightAnchor.constraint(equalToConstant: 55),
            bubble.trailingAnchor.constraint(equalTo: bear.leadingAnchor, constant: -BearySpace.xs),
            bubble.centerYAnchor.constraint(equalTo: bear.centerYAnchor, constant: -BearySpace.sm),
            bubble.leadingAnchor.constraint(greaterThanOrEqualTo: wrap.leadingAnchor, constant: pageMargin),
        ])
        priceBearImageView = bear
        priceBubbleView = bubble
        buildPriceCardContent(in: card)
        contentStack.addArrangedSubview(wrap)
    }

    /// 价格卡内：左列（皇冠＋Beary Plus／大价／日均行／省钱行）＋
    /// 中间虚线分隔＋右列（自动续费／可随时取消，订阅档才有）。
    private func buildPriceCardContent(in card: UIView) {
        let content = UIView()
        content.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(content)
        let leftStack = UIStackView()
        leftStack.translatesAutoresizingMaskIntoConstraints = false
        leftStack.axis = .vertical
        leftStack.spacing = BearySpace.sm
        leftStack.alignment = .leading
        let titleRow = UIStackView()
        titleRow.translatesAutoresizingMaskIntoConstraints = false
        titleRow.axis = .horizontal
        titleRow.spacing = BearySpace.sm
        titleRow.alignment = .center
        let crownImageView = BearyCrownView.makeStaticImageView()
        NSLayoutConstraint.activate([
            crownImageView.widthAnchor.constraint(equalToConstant: 20),
            crownImageView.heightAnchor.constraint(equalToConstant: 20),
        ])
        let titleLabel = UILabel()
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = BearyDynamicType.plusCardTitleFont()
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
        priceRow.addArrangedSubview(mainPriceLabel)
        let perDayLabel = UILabel()
        perDayLabel.translatesAutoresizingMaskIntoConstraints = false
        perDayLabel.font = BearyDynamicType.smallSemiboldFont()
        perDayLabel.adjustsFontForContentSizeCategory = true
        perDayLabel.textColor = BearyColors.deepOrangeText
        perDayLabel.numberOfLines = 1
        let saveLabel = UILabel()
        saveLabel.translatesAutoresizingMaskIntoConstraints = false
        saveLabel.font = BearyDynamicType.plusTicketSecondaryFont()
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
        autoRenewLabel.font = BearyDynamicType.plusTicketSecondaryFont()
        autoRenewLabel.adjustsFontForContentSizeCategory = true
        autoRenewLabel.textColor = BearyColors.gray
        autoRenewLabel.textAlignment = .center
        autoRenewLabel.numberOfLines = 0
        autoRenewLabel.text = NSLocalizedString("plus.plan.auto_renew", comment: "")
        let cancelLabel = UILabel()
        cancelLabel.translatesAutoresizingMaskIntoConstraints = false
        cancelLabel.font = BearyDynamicType.plusTicketSecondaryFont()
        cancelLabel.adjustsFontForContentSizeCategory = true
        cancelLabel.textColor = BearyColors.gray
        cancelLabel.textAlignment = .center
        cancelLabel.numberOfLines = 0
        cancelLabel.text = NSLocalizedString("plus.paywall.cancel_anytime", comment: "")
        renewColumn.addArrangedSubview(autoRenewLabel)
        renewColumn.addArrangedSubview(cancelLabel)
        // 第 36 项：续订列优先保文案宽，左列先让（价格行自带截断兜底）。
        renewColumn.setContentHuggingPriority(.required, for: .horizontal)
        leftStack.setContentHuggingPriority(.defaultLow, for: .horizontal)
        content.addSubview(leftStack)
        content.addSubview(divider)
        content.addSubview(renewColumn)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: card.topAnchor, constant: BearySpace.xxl),
            content.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 22),
            content.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -22),
            content.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -BearySpace.xxl),
            leftStack.topAnchor.constraint(equalTo: content.topAnchor),
            leftStack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            leftStack.trailingAnchor.constraint(equalTo: divider.leadingAnchor, constant: -BearySpace.md),
            leftStack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            divider.topAnchor.constraint(equalTo: content.topAnchor),
            divider.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            divider.widthAnchor.constraint(equalToConstant: BearyColors.dividerHeight),
            renewColumn.leadingAnchor.constraint(equalTo: divider.trailingAnchor, constant: BearySpace.md),
            renewColumn.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            renewColumn.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            // UI 审查二轮第 36 项：列宽最小 80 随文案长、封顶内容宽 40% 后换行，
            // 不再 80 写死截断；默认文案固有宽小于 80，版式不变。
            renewColumn.widthAnchor.constraint(greaterThanOrEqualToConstant: 80),
            renewColumn.widthAnchor.constraint(lessThanOrEqualTo: content.widthAnchor, multiplier: 0.4),
        ])
        priceCrownImageView = crownImageView
        self.priceMainLabel = mainPriceLabel
        pricePerDayLabel = perDayLabel
        priceSaveLabel = saveLabel
        priceDivider = divider
        priceRenewColumn = renewColumn
        priceRenewTopLabel = autoRenewLabel
        priceRenewBottomLabel = cancelLabel
    }

    /// 套餐价行（主价＋小字后缀）：主价 36 bold 墨色、¥ 20 bold，后缀 13 灰（票根例外字）
    /// （“/月”“/年”）；主价不带颜色属性，走 label 的墨色。
    private func planPriceAttributed(main: String, suffix: String) -> NSAttributedString {
        // 截图款：¥ 小一号、数字大价、后缀小灰字，基线对齐。
        let attributed = NSMutableAttributedString()
        if main.hasPrefix("¥") {
            attributed.append(NSAttributedString(string: "¥", attributes: [.font: BearyDynamicType.plusCardTitleFont()]))
            attributed.append(NSAttributedString(string: String(main.dropFirst()), attributes: [.font: BearyDynamicType.plusPlanPriceFont()]))
        } else {
            attributed.append(NSAttributedString(string: main, attributes: [.font: BearyDynamicType.plusPlanPriceFont()]))
        }
        if !suffix.isEmpty {
            attributed.append(NSAttributedString(string: suffix, attributes: [.font: BearyDynamicType.plusTicketSecondaryFont(), .foregroundColor: BearyColors.gray]))
        }
        return attributed
    }

    /// 档位当前售价（显示串＋数值）：有首年优惠且合资格时按首年
    /// 价卖，不合资格／资格未查到只显常规价；商品未拉到时为 nil，
    /// 界面显示占位，不编造价格。
    private func effectivePrice(for plan: BearyPlusProduct) -> (display: String, value: Decimal)? {
        guard let product = BearyRevenueCat.shared.product(for: plan) else { return nil }
        // 免费试用不是 ¥0 售价：主价／CTA／日均走试用文案（见
        // freeTrialOffer），这里回常规价，免得任何一处漏出 ¥0/年。
        if introEligibleByPlan[plan] == true,
           let intro = product.subscription?.introductoryOffer,
           intro.paymentMode != .freeTrial {
            return (intro.displayPrice, intro.price)
        }
        return (product.displayPrice, product.price)
    }

    /// 选中档当前可用的免费试用（有首期优惠、是免费试用、且本
    /// Apple 账户合资格三者齐）：资格未查回／不合资格一律 nil，
    /// 界面只显常规价，不先许诺试用再收回（资格按订阅组计，
    /// 曾订过同组任一档即无资格，StoreKit 判定为准）。
    private func freeTrialOffer(for plan: BearyPlusProduct) -> Product.SubscriptionOffer? {
        guard !isPlusValue, !isLifetimeValue, introEligibleByPlan[plan] == true,
              let intro = BearyRevenueCat.shared.product(for: plan)?.subscription?.introductoryOffer,
              intro.paymentMode == .freeTrial, intro.price == 0,
              regularPrice(for: plan) != nil else { return nil }
        return intro
    }

    /// 试用时长文案（时长取商店配置，不写死天数；周按天写，
    /// 与「7 天试用」口径一致，Apple 付款单写 1 周是同一时长）。
    private func trialDurationText(_ offer: Product.SubscriptionOffer) -> String {
        let period = offer.period
        switch period.unit {
        case .day:
            return NSString.localizedStringWithFormat(NSLocalizedString("plus.paywall.trial_days", comment: "") as NSString, period.value) as String
        case .week:
            return NSString.localizedStringWithFormat(NSLocalizedString("plus.paywall.trial_days", comment: "") as NSString, period.value * 7) as String
        case .month:
            return NSString.localizedStringWithFormat(NSLocalizedString("plus.paywall.trial_months", comment: "") as NSString, period.value) as String
        case .year:
            return NSString.localizedStringWithFormat(NSLocalizedString("plus.paywall.trial_years", comment: "") as NSString, period.value) as String
        @unknown default:
            return NSString.localizedStringWithFormat(NSLocalizedString("plus.paywall.trial_days", comment: "") as NSString, period.value) as String
        }
    }

    /// 档位常规价（续费价）：首年优惠不影响续费，续费永远按常规价；
    /// 商品未拉到时为 nil。
    private func regularPrice(for plan: BearyPlusProduct) -> (display: String, value: Decimal)? {
        guard let product = BearyRevenueCat.shared.product(for: plan) else { return nil }
        return (product.displayPrice, product.price)
    }

    /// 金额格式化：走商品的本地化格式；无商品时占位（调用方已先判空，
    /// 这里只是防御，不回落任何币种）。
    private func formatPrice(_ value: Decimal, for plan: BearyPlusProduct) -> String {
        guard let product = BearyRevenueCat.shared.product(for: plan) else { return "–" }
        return product.priceFormatStyle.format(value)
    }

    /// 价格卡整卡刷新（跟选中档位变；商品拉到后重刷一次）。
    private func updatePriceCard() {
        guard let priceMainLabel else { return }
        // 有试用资格：主价行写「免费试用」（大价字号，时长塞不下），
        // 时长＋试用后价在下一行、完整条款在 CTA 下续费行，同屏写清；
        // 无资格走原常规价。
        if freeTrialOffer(for: selectedPlan) != nil {
            let headline = NSLocalizedString("plus.paywall.trial_headline", comment: "")
            BearyMotion.crossfade(priceMainLabel) { priceMainLabel.attributedText = self.planPriceAttributed(main: headline, suffix: "") }
            updatePerDayLine()
            updateSaveLine()
            if let priceRenewColumn = priceRenewColumn { BearyMotion.setHidden(false, on: priceRenewColumn) }
            if let priceDivider = priceDivider { BearyMotion.setHidden(false, on: priceDivider) }
            priceRenewTopLabel?.text = NSLocalizedString("plus.plan.auto_renew", comment: "")
            priceRenewBottomLabel?.text = NSLocalizedString("plus.paywall.cancel_anytime", comment: "")
            return
        }
        let display = effectivePrice(for: selectedPlan)?.display ?? "–"
        let suffix: String
        if effectivePrice(for: selectedPlan) == nil {
            suffix = ""
        } else {
            switch selectedPlan {
            case .monthly: suffix = NSLocalizedString("plus.plan.per_month", comment: "")
            case .yearly: suffix = NSLocalizedString("plus.plan.per_year", comment: "")
            case .lifetime: suffix = ""
            }
        }
        BearyMotion.crossfade(priceMainLabel) { priceMainLabel.attributedText = self.planPriceAttributed(main: display, suffix: suffix) }
        updatePerDayLine()
        updateSaveLine()
        // 右列三档都有：订阅档「自动续费／可随时取消」，
        // 一次付清档「无自动续费／一次付清」，虚线分隔常显。
        if let priceRenewColumn = priceRenewColumn { BearyMotion.setHidden(false, on: priceRenewColumn) }
        if let priceDivider = priceDivider { BearyMotion.setHidden(false, on: priceDivider) }
        if selectedPlan == .lifetime {
            priceRenewTopLabel?.text = NSLocalizedString("plus.paywall.no_auto_renew", comment: "")
            priceRenewBottomLabel?.text = NSLocalizedString("plus.paywall.lifetime_valid", comment: "")
        } else {
            priceRenewTopLabel?.text = NSLocalizedString("plus.plan.auto_renew", comment: "")
            priceRenewBottomLabel?.text = NSLocalizedString("plus.paywall.cancel_anytime", comment: "")
        }
    }

    /// 日均行：包月按 30 天、包年按 365 天，写具体金额
    /// （包年 ¥25 约每天 ¥0.07，按商品价动态算）；一次付清档显示“一次付清，无自动续费”。
    private func updatePerDayLine() {
        guard let pricePerDayLabel else { return }
        switch selectedPlan {
        case .lifetime:
            pricePerDayLabel.text = NSLocalizedString("plus.paywall.lifetime_once", comment: "")
            pricePerDayLabel.isAccessibilityElement = true
        case .monthly, .yearly:
            // 试用期日均无意义（¥0）：这一行改写试用后价，与主价行
            // 的试用时长同屏，价格取本地化常规价。
            if let trial = freeTrialOffer(for: selectedPlan) {
                if let priceText = priceText(for: selectedPlan, useEffective: false) {
                    pricePerDayLabel.text = String(format: NSLocalizedString("plus.paywall.trial_after", comment: ""), trialDurationText(trial), priceText)
                    pricePerDayLabel.isAccessibilityElement = true
                } else {
                    pricePerDayLabel.text = " "
                    pricePerDayLabel.isAccessibilityElement = false
                }
                return
            }
            // 日均按常规价算（R2-C G-31）：付费首期优惠价只管首期，
            // 拿它算日均会把首期低价读成长年均摊；与省钱行同口径，
            // 首期价本身仍在主价/CTA 显示、续费行写常规价。
            guard let value = regularPrice(for: selectedPlan)?.value else {
                // 价格未拉到：留一行占位保卡高恒定，不写日均金额。
                pricePerDayLabel.text = " "
                pricePerDayLabel.isAccessibilityElement = false
                return
            }
            pricePerDayLabel.isAccessibilityElement = true
            let days: Decimal = selectedPlan == .monthly ? 30 : 365
            let daily = value / days
            let dailyText = String(format: NSLocalizedString("plus.paywall.per_day", comment: ""), formatPrice(daily, for: selectedPlan))
            if selectedPlan == .yearly {
                pricePerDayLabel.text = dailyText + " · " + NSLocalizedString("plus.plan.best_value", comment: "")
            } else {
                pricePerDayLabel.text = dailyText
            }
        }
    }

    /// 省钱行：包年显示省钱（包月价 ×12 − 包年价）；永久档显示
    /// 约等于几年包年价（永久价 ÷ 包年常规价，一位小数，商品价动态算）。
    /// 三档切换卡高恒定（2026-12-14 对预览修）：不用时留一行占位，
    /// 不隐藏收缩，整页不跳。
    private func updateSaveLine() {
        guard let priceSaveLabel else { return }
        if selectedPlan == .lifetime {
            guard let lifetime = regularPrice(for: .lifetime)?.value,
                  let yearly = regularPrice(for: .yearly)?.value, yearly > 0 else {
                priceSaveLabel.text = " "
                priceSaveLabel.isAccessibilityElement = false
                return
            }
            let years = (lifetime as NSDecimalNumber).doubleValue / (yearly as NSDecimalNumber).doubleValue
            let yearsText = NumberFormatter.localizedString(from: NSNumber(value: years), number: .decimal)
            // 一位小数：localizedString 默认至多三位，手动定格式保「2.7」。
            priceSaveLabel.isAccessibilityElement = true
            priceSaveLabel.text = String(format: NSLocalizedString("plus.paywall.lifetime_years", comment: ""), BearyFormatters.oneDecimalString(years) ?? yearsText)
            return
        }
        let savings: Decimal
        // 省钱按两档常规价算：首期优惠／试用只影响首期，
        // 拿首期价算会把省钱额虚报。
        if selectedPlan == .yearly,
           let monthly = regularPrice(for: .monthly)?.value,
           let yearly = regularPrice(for: .yearly)?.value {
            savings = monthly * 12 - yearly
        } else {
            savings = 0
        }
        guard savings > 0 else {
            priceSaveLabel.text = " "
            priceSaveLabel.isAccessibilityElement = false
            return
        }
        priceSaveLabel.isAccessibilityElement = true
        priceSaveLabel.text = String(format: NSLocalizedString("plus.paywall.save_yearly", comment: ""), formatPrice(savings, for: .yearly))
    }

    // MARK: - 权益区（白底 6 格＋“全部 15 项权益 ›”居中入口）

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
        grid.spacing = BearySpace.md
        grid.alignment = .fill
        // N10：AX 大字号三列挤字，改单列逐行（图标左、标题左对齐）；
        // 非 AX 保持 3×2 宫格原样。字号跨档重建见 traitCollectionDidChange。
        if traitCollection.preferredContentSizeCategory.isAccessibilityCategory {
            for benefit in visibleBenefits {
                grid.addArrangedSubview(benefitGridItem(icon: benefit.icon, name: benefit.title, singleColumn: true))
            }
        } else {
            let firstRowItems = Array(visibleBenefits.prefix(3)).map { (icon: $0.icon, name: $0.title) }
            let secondRowItems = Array(visibleBenefits.dropFirst(3).prefix(3)).map { (icon: $0.icon, name: $0.title) }
            grid.addArrangedSubview(benefitGridRow(items: firstRowItems))
            if !secondRowItems.isEmpty {
                grid.addArrangedSubview(benefitGridRow(items: secondRowItems))
            }
        }
        let entry = benefitsEntryRow()
        wrap.addSubview(grid)
        wrap.addSubview(entry)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: wrap.topAnchor, constant: BearySpace.xxl),
            grid.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: pageMargin),
            grid.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -pageMargin),
            entry.topAnchor.constraint(equalTo: grid.bottomAnchor, constant: BearySpace.lg),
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

    private func benefitGridItem(icon: String, name: String, singleColumn: Bool = false) -> UIView {
        let item = UIStackView()
        item.translatesAutoresizingMaskIntoConstraints = false
        item.axis = singleColumn ? .horizontal : .vertical
        item.spacing = BearySpace.sm
        item.alignment = .center
        // 图标取不到（admin 填错名）时退到 icon_star，不留空位。
        let iconView = UIImageView(image: BearyIconImages.image(named: icon, pointSize: 22) ?? BearyIconImages.image(named: "icon_star", pointSize: 22))
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.tintColor = BearyColors.ink
        iconView.contentMode = .scaleAspectFit
        iconView.isAccessibilityElement = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 22),
            iconView.heightAnchor.constraint(equalToConstant: 22),
        ])
        let nameLabel = UILabel()
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.font = BearyDynamicType.secondaryFont()
        nameLabel.adjustsFontForContentSizeCategory = true
        nameLabel.textColor = BearyColors.ink
        nameLabel.textAlignment = singleColumn ? .left : .center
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
        label.text = NSString.localizedStringWithFormat(NSLocalizedString("plus.benefits.all_count", comment: "") as NSString, BearyPlusBenefitsStore.shared.visibleBenefits.count) as String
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

    /// 可点行（审查批3条47：走 BearySettingsUI 共享工厂，rowGesture 按压档保现行）。
    private func tappableRow(content: UIView, button: UIButton) -> UIView {
        BearySettingsUI.makeTappableRow(content: content, button: button, pressStyle: .rowGesture)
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

    // MARK: - 恢复结果条（没找到 Plus，2026-12-19 Li 定轻版）

    /// 权益格下方、CTA 上方的结果条：左票根图标＋一句结果，右侧小药丸
    /// 「复制诊断」。默认藏（栈内塌高不占位），恢复成功但没找到 Plus 时
    /// 才出现；图标走 App 现有官方资产 icon_ticket／icon_copy，不自画，
    /// 也不用恢复图标（与恢复入口撞义）。
    private func buildRestoreNoneBar() {
        let wrap = UIView()
        wrap.translatesAutoresizingMaskIntoConstraints = false
        wrap.isHidden = true
        let bar = UIView()
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.backgroundColor = BearyColors.surface1
        bar.layer.cornerRadius = BearyCorners.single
        bar.clipsToBounds = true
        let iconView = UIImageView(image: BearyIconImages.image(named: "icon_ticket", pointSize: 24))
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.tintColor = BearyColors.deepOrangeText
        iconView.contentMode = .scaleAspectFit
        iconView.isAccessibilityElement = false
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = BearyDynamicType.buttonFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.ink
        label.numberOfLines = 0
        label.text = NSLocalizedString("plus.restore.none_result", comment: "")
        let copyButton = UIButton(type: .custom)
        copyButton.translatesAutoresizingMaskIntoConstraints = false
        var config = UIButton.Configuration.plain()
        config.title = NSLocalizedString("plus.restore.copy_diagnosis", comment: "")
        config.image = BearyIconImages.image(named: "icon_copy", pointSize: 18)
        config.imagePadding = BearySpace.sm
        config.contentInsets = NSDirectionalEdgeInsets(
            top: BearySpace.sm, leading: BearySpace.md,
            bottom: BearySpace.sm, trailing: BearySpace.md)
        config.baseForegroundColor = BearyColors.ink
        config.background.backgroundColor = BearyColors.surface2
        config.cornerStyle = .capsule
        config.titleLineBreakMode = .byWordWrapping
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { container in
            var container = container
            // 闭包内现取：字号档变化时配置重算能拿到新缩放字体。
            container.font = BearyDynamicType.secondarySemiboldFont()
            return container
        }
        copyButton.configuration = config
        copyButton.tintColor = BearyColors.ink
        copyButton.titleLabel?.adjustsFontForContentSizeCategory = true
        copyButton.titleLabel?.numberOfLines = 0
        copyButton.setContentHuggingPriority(.required, for: .horizontal)
        // 大字号英文长标题允许换行压缩，不把左侧结果句挤没。
        copyButton.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        copyButton.addTarget(self, action: #selector(copyRestoreDiagnosisTapped), for: .touchUpInside)
        copyButton.bearyAddPressFeedback()
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let row = UIStackView(arrangedSubviews: [iconView, label, copyButton])
        row.translatesAutoresizingMaskIntoConstraints = false
        row.axis = .horizontal
        row.spacing = BearySpace.md
        row.alignment = .center
        bar.addSubview(row)
        wrap.addSubview(bar)
        // 底边距降一档：隐藏时栈把 wrap 塌到 0 高，required 垂直链
        // 会与折叠冲突打架；999 显示时照常满足、隐藏时让位。
        let barBottom = bar.bottomAnchor.constraint(equalTo: wrap.bottomAnchor)
        barBottom.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: wrap.topAnchor, constant: BearySpace.lg),
            bar.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: pageMargin),
            bar.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -pageMargin),
            barBottom,
            row.topAnchor.constraint(equalTo: bar.topAnchor, constant: BearySpace.lg),
            row.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: BearySpace.lg),
            row.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -BearySpace.lg),
            row.bottomAnchor.constraint(equalTo: bar.bottomAnchor, constant: -BearySpace.lg),
            iconView.widthAnchor.constraint(equalToConstant: 24),
            iconView.heightAnchor.constraint(equalToConstant: 24),
            copyButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
        contentStack.addArrangedSubview(wrap)
        restoreNoneBarWrap = wrap
    }

    /// 恢复成功但没找到 Plus：出结果条（替原 toast），并滚到可见处——
    /// 从顶行恢复入口点的，结果条可能在首屏外。读屏同步播报结果一句。
    private func showRestoreNoneBar() {
        restoreNoneDate = Date()
        guard let wrap = restoreNoneBarWrap else { return }
        BearyMotion.setHidden(false, on: wrap)
        // 每次都滚：条已显示时用户可能已滚离、从顶行再恢复也要看得到结果。
        // 读屏播报放滚动后，焦点与可见位置对得上。
        DispatchQueue.main.asyncAfter(deadline: .now() + BearyMotion.micro) { [weak self] in
            guard let self = self, let wrap = self.restoreNoneBarWrap, !wrap.isHidden else { return }
            self.view.layoutIfNeeded()
            self.scrollView.scrollRectToVisible(wrap.convert(wrap.bounds, to: self.scrollView), animated: BearyMotion.animated(true))
            UIAccessibility.post(notification: .announcement,
                                 argument: NSLocalizedString("plus.restore.none_result", comment: ""))
        }
    }

    /// 复制诊断：只含购买状态／App 版本／系统版本／时间，不含日记与账号。
    @objc private func copyRestoreDiagnosisTapped() {
        let shortVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "–"
        let buildVersion = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "–"
        let appVersion = "\(shortVersion) (\(buildVersion))"
        let systemVersion = "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)"
        let time = BearyFormatters.iso8601String(from: restoreNoneDate ?? Date())
        BearyClipboard.copyLocalOnly(String(
            format: NSLocalizedString("plus.restore.diagnosis_format", comment: ""),
            appVersion, systemVersion, time))
        BearyToast.show(in: view, message: NSLocalizedString("common.copied", comment: ""))
    }

    // MARK: - 把这一年，好好留下来。

    private func buildKeepLine() {
        let wrap = UIView()
        wrap.translatesAutoresizingMaskIntoConstraints = false
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = BearyDynamicType.plusKeepLineFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.gray
        label.textAlignment = .center
        label.numberOfLines = 0
        label.text = NSLocalizedString("plus.paywall.keep_line", comment: "")
        wrap.addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: wrap.topAnchor, constant: BearySpace.lg),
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
        buttonValue.titleLabel?.font = BearyDynamicType.secondaryFont()
        buttonValue.titleLabel?.adjustsFontForContentSizeCategory = true
        buttonValue.addTarget(self, action: #selector(restoreButtonTapped), for: .touchUpInside)
        buttonValue.bearyAddPressFeedback()
        return buttonValue
    }()

    private let privacyTermsSeparator: UILabel = {
        let separator = BearySettingsUI.makeLegalSeparator()
        // polish-p3-16：分隔点是装饰，不单独读屏停靠。
        separator.isAccessibilityElement = false
        return separator
    }()

    private let restoreManageSeparator: UILabel = {
        let separator = BearySettingsUI.makeLegalSeparator()
        separator.isAccessibilityElement = false
        return separator
    }()

    private let manageRefundSeparator: UILabel = {
        let separator = BearySettingsUI.makeLegalSeparator()
        separator.isAccessibilityElement = false
        return separator
    }()

    /// 页底法律链接行（2026-11-27 1.0 审核合规）：小字灰链，各段可点；
    /// 使用条款→苹果标准 EULA（外跳 Safari），隐私政策→设置页同款原生法律页，
    /// 管理订阅→苹果订阅管理页（常显，已开通时靠它取消/改档），
    /// 申请退款→苹果退款页（常显，2026-12-20 Li 定移进 Plus 页：到期/取消后
    /// 不再是 Plus 的人也要能退，不按已开通显隐）。
    /// 分两行居中：隐私政策 · Apple 使用条款（EULA）／恢复购买 ·
    /// 管理订阅 · 申请退款。五条一字排开总宽超屏，末尾「申请退款」
    /// 会被 stack 压缩成一字宽竖排（2026-12-21 Li 真机截图，
    /// 已开通隐藏恢复购买后四条仍超），故拆两行、短链接不许压缩换行。
    /// 已开通时恢复购买与其后一个分隔符一并隐藏，其余保留。
    private lazy var legalTermsButton = BearySettingsUI.makeLegalLinkButton(
        title: NSLocalizedString("plus.paywall.terms", comment: ""),
        target: self, action: #selector(legalTermsTapped))

    private lazy var legalPrivacyButton = BearySettingsUI.makeLegalLinkButton(
        title: NSLocalizedString("plus.legal_privacy", comment: ""),
        target: self, action: #selector(legalPrivacyTapped))

    private lazy var manageSubscriptionButton = BearySettingsUI.makeLegalLinkButton(
        title: NSLocalizedString("plus.manage_subscription", comment: ""),
        target: self, action: #selector(manageSubscriptionTapped))

    private lazy var refundButton = BearySettingsUI.makeLegalLinkButton(
        title: NSLocalizedString("plus.refund.title", comment: ""),
        target: self, action: #selector(refundTapped))

    private lazy var legalLinksStack: UIStackView = {
        func makeRow(_ views: [UIView]) -> UIStackView {
            let row = UIStackView(arrangedSubviews: views)
            row.axis = .horizontal
            row.alignment = .center
            row.spacing = BearySpace.sm
            return row
        }
        let stack = UIStackView(arrangedSubviews: [
            makeRow([legalPrivacyButton, privacyTermsSeparator, legalTermsButton]),
            makeRow([restoreButton, restoreManageSeparator, manageSubscriptionButton, manageRefundSeparator, refundButton]),
        ])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.alignment = .center
        // 两行各 44 高（热区），行距 0，热区不重叠。
        stack.spacing = 0
        return stack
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
        let lifetimeEntry = buildLifetimeEntryRow()
        foot.addSubview(mainButton)
        foot.addSubview(lifetimeEntry)
        foot.addSubview(renewNoteLabel)
        let guestHint = UILabel()
        guestHint.translatesAutoresizingMaskIntoConstraints = false
        guestHint.font = BearyDynamicType.secondaryFont()
        guestHint.adjustsFontForContentSizeCategory = true
        guestHint.textColor = BearyColors.gray
        guestHint.textAlignment = .center
        guestHint.numberOfLines = 0
        guestHint.text = NSLocalizedString("plus.restore.login_first_hint", comment: "")
        foot.addSubview(guestHint)
        guestHintLabel = guestHint
        guestHintZeroHeightConstraint = guestHint.heightAnchor.constraint(equalToConstant: 0)
        foot.addSubview(legalLinksStack)
        // 入口行显隐时高度与上下间距一并塌掉，不显时页尾与现行一致。
        let entryTop = lifetimeEntry.topAnchor.constraint(equalTo: mainButton.bottomAnchor, constant: 0)
        let entryMinHeight = lifetimeEntry.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        let entryZeroHeight = lifetimeEntry.heightAnchor.constraint(equalToConstant: 0)
        let renewTop = renewNoteLabel.topAnchor.constraint(equalTo: lifetimeEntry.bottomAnchor, constant: BearySpace.md)
        lifetimeEntryTopConstraint = entryTop
        lifetimeEntryMinHeightConstraint = entryMinHeight
        lifetimeEntryZeroHeightConstraint = entryZeroHeight
        renewNoteTopConstraint = renewTop
        NSLayoutConstraint.activate([
            mainButton.topAnchor.constraint(equalTo: foot.topAnchor, constant: BearySpace.xxl),
            mainButton.leadingAnchor.constraint(equalTo: foot.leadingAnchor, constant: pageMargin),
            mainButton.trailingAnchor.constraint(equalTo: foot.trailingAnchor, constant: -pageMargin),
            mainButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 55),
            entryTop,
            lifetimeEntry.leadingAnchor.constraint(equalTo: foot.leadingAnchor, constant: pageMargin),
            lifetimeEntry.trailingAnchor.constraint(equalTo: foot.trailingAnchor, constant: -pageMargin),
            entryZeroHeight,
            renewTop,
            renewNoteLabel.centerXAnchor.constraint(equalTo: foot.centerXAnchor),
            renewNoteLabel.leadingAnchor.constraint(greaterThanOrEqualTo: foot.leadingAnchor, constant: pageMargin),
            renewNoteLabel.trailingAnchor.constraint(lessThanOrEqualTo: foot.trailingAnchor, constant: -pageMargin),
            guestHint.topAnchor.constraint(equalTo: renewNoteLabel.bottomAnchor, constant: BearySpace.sm),
            guestHint.centerXAnchor.constraint(equalTo: foot.centerXAnchor),
            guestHint.leadingAnchor.constraint(greaterThanOrEqualTo: foot.leadingAnchor, constant: pageMargin),
            guestHint.trailingAnchor.constraint(lessThanOrEqualTo: foot.trailingAnchor, constant: -pageMargin),
            legalLinksStack.topAnchor.constraint(equalTo: guestHint.bottomAnchor, constant: BearySpace.sm),
            legalLinksStack.centerXAnchor.constraint(equalTo: foot.centerXAnchor),
            // polish-p3-16：法律行加左右界，大字号／长语言不溢出页边；
            // 长的条款钮允许多行换行，短链接单行不压缩（见下）。
            legalLinksStack.leadingAnchor.constraint(greaterThanOrEqualTo: foot.leadingAnchor, constant: pageMargin),
            legalLinksStack.trailingAnchor.constraint(lessThanOrEqualTo: foot.trailingAnchor, constant: -pageMargin),
            legalLinksStack.bottomAnchor.constraint(equalTo: foot.bottomAnchor, constant: -BearySpace.md),
            legalPrivacyButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            legalTermsButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            restoreButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            manageSubscriptionButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            refundButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
        for button in [legalPrivacyButton, legalTermsButton, restoreButton, manageSubscriptionButton, refundButton] {
            button.titleLabel?.font = BearyDynamicType.secondaryFont()
            button.titleLabel?.adjustsFontForContentSizeCategory = true
            // 短链接单行＋抗压缩，永不被挤成竖排；只有长的条款钮
            // 在大字号／长语言下允许多行换行。
            button.titleLabel?.numberOfLines = button === legalTermsButton ? 0 : 1
            button.titleLabel?.lineBreakMode = .byWordWrapping
            button.titleLabel?.textAlignment = .center
            if button !== legalTermsButton {
                button.setContentCompressionResistancePriority(.required, for: .horizontal)
            }
        }
        contentStack.addArrangedSubview(foot)
    }

    /// 永久版购买入口：复用“全部 N 项权益 ›”入口行同构（居中标签＋
    /// 官方 icon_chevron_right，不新造组件、不加新图标）；深橙半粗
    /// 与灰色法律链接分开，价格取永久档商品本地化售价，未拉到不带价。
    private func buildLifetimeEntryRow() -> UIView {
        let content = UIView()
        content.translatesAutoresizingMaskIntoConstraints = false
        let row = UIStackView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.axis = .horizontal
        row.spacing = BearySpace.xs
        row.alignment = .center
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = BearyDynamicType.secondarySemiboldFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.deepOrangeText
        label.numberOfLines = 0
        label.textAlignment = .center
        let chevron = UIImageView(image: BearyIconImages.image(named: "icon_chevron_right", pointSize: 14))
        chevron.translatesAutoresizingMaskIntoConstraints = false
        chevron.tintColor = BearyColors.deepOrangeText
        chevron.contentMode = .scaleAspectFit
        chevron.isAccessibilityElement = false
        NSLayoutConstraint.activate([
            chevron.widthAnchor.constraint(equalToConstant: 14),
            chevron.heightAnchor.constraint(equalToConstant: 14),
        ])
        row.addArrangedSubview(label)
        row.addArrangedSubview(chevron)
        content.addSubview(row)
        // 约束激活前先入树：row 与 content 无共同祖先时激活跨视图约束会崩
        // （151 真机闪退，buildLifetimeEntryRow）；与 benefitsEntryRow 同序。
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: content.topAnchor),
            row.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            row.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            row.leadingAnchor.constraint(greaterThanOrEqualTo: content.leadingAnchor),
            row.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor),
        ])
        let button = UIButton(type: .custom)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.addTarget(self, action: #selector(lifetimeEntryTapped), for: .touchUpInside)
        button.bearyAddPressFeedback()
        let rowWrap = tappableRow(content: content, button: button)
        rowWrap.isHidden = true
        lifetimeEntryRow = rowWrap
        lifetimeEntryLabel = label
        lifetimeEntryButton = button
        return rowWrap
    }

    /// 入口行文案与显隐：价格拉到后带价重刷；不显时塌高、间距归零，
    /// 续费行回到 CTA 下 md 间距，与无入口时版式一致。
    private func updateLifetimeEntry() {
        let text: String
        if let display = regularPrice(for: .lifetime)?.display {
            text = String(format: NSLocalizedString("plus.lifetime_entry_format", comment: ""), display)
        } else {
            text = NSLocalizedString("plus.lifetime_entry", comment: "")
        }
        lifetimeEntryLabel?.text = text
        lifetimeEntryButton?.accessibilityLabel = text
        let shows = showsLifetimeEntry
        lifetimeEntryRow?.isHidden = !shows
        lifetimeEntryTopConstraint?.constant = shows ? BearySpace.xs : 0
        // 显示时至少 44pt 命中区、大字号随标签长高；不显时塌到 0。
        // 两条高度约束二选一激活，不留冲突。
        // 先撤旧约束再激活新约束，免得两条高度约束同刻激活冲突。
        if shows {
            lifetimeEntryZeroHeightConstraint?.isActive = false
            lifetimeEntryMinHeightConstraint?.isActive = true
        } else {
            lifetimeEntryMinHeightConstraint?.isActive = false
            lifetimeEntryZeroHeightConstraint?.isActive = true
        }
        renewNoteTopConstraint?.constant = shows ? BearySpace.xs : BearySpace.md
    }

    /// 核当前订阅档：已登录且已开通才查（游客匿名身份可能挂着同一
    /// Apple ID 的商店权益，查了会误显入口）；服务端永久阈值先认，
    /// RevenueCat 权益商品再异步核。核不到／永久／授予一律不显入口。
    private func refreshOwnedSubscriptionPlan() {
        guard isPlusValue, SessionManager.shared.isLoggedIn else { return }
        if let until = SessionManager.shared.currentUser?.plusUntil,
           until >= BearyPlusGate.permanentPlusUntilMs {
            ownedSubscriptionPlan = nil
            updateLifetimeEntry()
            updateRenewNote()
            return
        }
        let generation = ownedPlanGeneration
        Task { [weak self] in
            let plan = await BearyRevenueCat.shared.fetchEntitlementPlan()
            await MainActor.run {
                guard let self, self.ownedPlanGeneration == generation else { return }
                self.ownedSubscriptionPlan = (plan == .monthly || plan == .yearly) ? plan : nil
                self.updateLifetimeEntry()
                self.updateRenewNote()
            }
        }
    }

    /// 购买/恢复在途忙碌态（polish-p3-15/opt-B16）：CTA 与恢复钮降透明，
    /// 切档、恢复、关闭一并禁用，档位与所付一致、回调不落空页。
    private func applyBusyState() {
        let busy = isPurchasing || isRestoring
        BearyMotion.animateAlpha(mainButton, to: busy ? 0.6 : 1)
        mainButton.isEnabled = !busy
        BearyMotion.animateAlpha(restoreButton, to: busy ? 0.6 : 1)
        restoreButton.isEnabled = !busy
        BearyMotion.animateAlpha(manageSubscriptionButton, to: busy ? 0.6 : 1)
        manageSubscriptionButton.isEnabled = !busy
        BearyMotion.animateAlpha(refundButton, to: busy ? 0.6 : 1)
        refundButton.isEnabled = !busy
        if let lifetimeEntryButton { BearyMotion.animateAlpha(lifetimeEntryButton, to: busy ? 0.6 : 1) }
        lifetimeEntryButton?.isEnabled = !busy
        if let topRestoreButton = topRestoreButton { BearyMotion.animateAlpha(topRestoreButton, to: busy ? 0.6 : 1) }
        topRestoreButton?.isEnabled = !busy
        if let closeButton = closeButton { BearyMotion.animateAlpha(closeButton, to: busy ? 0.6 : 1) }
        closeButton?.isEnabled = !busy
        segmentControl?.setButtonsEnabled(!busy)
        isModalInPresentation = busy
    }

    private func applyMainButtonState() {
        // 游客提示行：未登录才显（恢复／购买都先登录，Plus 跟账号
        // 走）；已登录藏并塌高，页尾与现行一致。
        let showsGuestHint = !SessionManager.shared.isLoggedIn && !isPlusValue
        guestHintLabel?.isHidden = !showsGuestHint
        guestHintZeroHeightConstraint?.isActive = !showsGuestHint
        // 先显隐、后忙碌：setHidden 会把控件 isEnabled 强制写成
        // !hidden 并把 alpha 动画回 1，排在忙碌态之后会把恢复钮
        // 的禁用与降透明冲掉（忙碌中看起来可点、还会闪一下）。
        // 显隐没变时不调 setHidden，避免已可见的钮每次重播淡入。
        if restoreButton.isHidden != isPlusValue {
            BearyMotion.setHidden(isPlusValue, on: restoreButton)
        }
        if restoreManageSeparator.isHidden != isPlusValue {
            BearyMotion.setHidden(isPlusValue, on: restoreManageSeparator)
        }
        topRestoreButton?.isHidden = isPlusValue
        priceBubbleView?.isHidden = isPlusValue
        applyBusyState()
        if isConfirmingEntitlement && !isPlusValue {
            mainButton.setAttributedTitle(nil, for: .normal)
            mainButton.setTitle(NSLocalizedString("plus.purchase.confirming", comment: ""), for: .normal)
            mainButton.setTitleColor(BearyColors.onBrand, for: .normal)
            mainButton.backgroundColor = BearyColors.orange
            mainButton.isEnabled = false
        } else if isLifetimeValue {
            // 永久档没有可管理／可取消的订阅，CTA 只报状态、不可点；
            // 页底管理订阅链接仍留（与订阅并存时取消订阅靠它）。
            mainButton.setAttributedTitle(nil, for: .normal)
            mainButton.setTitle(NSLocalizedString("plus.cta.subscribed_lifetime", comment: ""), for: .normal)
            mainButton.setTitleColor(BearyColors.onBrand, for: .normal)
            mainButton.backgroundColor = BearyColors.orange
            mainButton.isEnabled = false
        } else if isPlusValue {
            mainButton.setAttributedTitle(nil, for: .normal)
            mainButton.setTitle(NSLocalizedString("plus.cta.subscribed_manage", comment: ""), for: .normal)
            mainButton.setTitleColor(BearyColors.onBrand, for: .normal)
            mainButton.backgroundColor = BearyColors.orange
            mainButton.isEnabled = !isPurchasing && !isRestoring
        } else {
            mainButton.setTitleColor(BearyColors.onBrand, for: .normal)
            mainButton.backgroundColor = BearyColors.orange
            mainButton.isEnabled = !isPurchasing && !isRestoring
            updateCTA()
        }
    }

    /// CTA 标题：开通 Plus · 价／期（价格跟选中档位走；商品未拉到时
    /// 只写开通 Plus、不带价格，点按仍会重拉商品）。
    private func updateCTA() {
        guard !isPlusValue else { return }
        let text: String
        if let trial = freeTrialOffer(for: selectedPlan) {
            text = String(format: NSLocalizedString("plus.paywall.trial_cta", comment: ""), trialDurationText(trial))
        } else if let priceText = priceText(for: selectedPlan, useEffective: true) {
            text = String(format: NSLocalizedString("plus.paywall.cta", comment: ""), priceText)
        } else {
            text = NSLocalizedString("plus.cta.subscribe", comment: "")
        }
        mainButton.setAttributedTitle(nil, for: .normal)
        mainButton.setTitle(text, for: .normal)
    }

    /// 档位价格串（价＋周期后缀），如包月“¥6/月”；商品未拉到时为 nil。
    /// useEffective 为 true 时取当前售价（含首年优惠），否则取常规价（续费价）。
    private func priceText(for plan: BearyPlusProduct, useEffective: Bool) -> String? {
        guard let display = (useEffective ? effectivePrice(for: plan) : regularPrice(for: plan))?.display else { return nil }
        switch plan {
        case .monthly: return display + NSLocalizedString("plus.plan.per_month", comment: "")
        case .yearly: return display + NSLocalizedString("plus.plan.per_year", comment: "")
        case .lifetime: return display
        }
    }

    /// CTA 下的续费行（跟选中套餐变；已开通显到期行四态，
    /// 2026-12-20 Li 预览点头，替掉原「在设置里随时取消」；
    /// 商品未拉到时只写续费口径、不带价格）。订阅档第二行写明
    /// 到期后已有日记仍保留在本机（2026-12-19 Li 定版 v5），
    /// 永久档无到期概念、不加这一行。
    private func updateRenewNote() {
        guard !isPlusValue else {
            // 到期行粗体墨色（预览定版）；判定不出（快照未到、
            // 扣款问题让位系统 sheet 等）回落原取消提示灰字，
            // 不编造日期。显永久入口／刚买完永久时，取消自动
            // 续费提示另起一行跟在到期行后（防重复付费），
            // 两条都不吞；判定不出到期时提示单独一行灰字。
            // 永久档已核实、又无在期订阅要取消时，判定不出到期
            // 写一次付清，不写取消提示。
            let expiryText = subscribedExpiryText()
            let needsCancelHint = showsLifetimeEntry || keepCancelHintAfterLifetime
            // 来源文案（2026-12-21 Li 定分来源）：TF 早期支持／兑换码／
            // 购买／赠送各一句，领在到期行前；来源未知不显、不编造。
            let sourceText = BearyPlusGateLogic.plusSourceMessageKey(
                source: SessionManager.shared.currentUser?.plusSource)
                .map { NSLocalizedString($0, comment: "") }
            var lines: [String] = []
            if let sourceText { lines.append(sourceText) }
            if let expiryText {
                lines.append(expiryText)
            } else if !needsCancelHint, sourceText == nil {
                lines.append(NSLocalizedString(
                    isLifetimeValue ? "plus.paywall.lifetime_once" : "plus.cancel_note", comment: ""))
            }
            if needsCancelHint {
                lines.append(NSLocalizedString("plus.lifetime_cancel_hint", comment: ""))
            }
            renewNoteLabel.text = lines.joined(separator: "\n")
            let isDefinite = expiryText != nil || sourceText != nil || (isLifetimeValue && !needsCancelHint)
            renewNoteLabel.font = isDefinite
                ? BearyDynamicType.secondarySemiboldFont()
                : BearyDynamicType.secondaryFont()
            renewNoteLabel.textColor = isDefinite ? BearyColors.ink : BearyColors.gray
            return
        }
        renewNoteLabel.font = BearyDynamicType.secondaryFont()
        renewNoteLabel.textColor = BearyColors.gray
        switch selectedPlan {
        case .monthly, .yearly:
            let renewText: String
            if let trial = freeTrialOffer(for: selectedPlan),
               let priceText = priceText(for: selectedPlan, useEffective: false) {
                // 试用条款同屏写全：时长＋试用后价＋自动续订＋可取消。
                renewText = String(format: NSLocalizedString("plus.paywall.trial_renew_note", comment: ""), trialDurationText(trial), priceText)
            } else if let priceText = priceText(for: selectedPlan, useEffective: false) {
                renewText = String(format: NSLocalizedString("plus.paywall.renew_note", comment: ""), priceText)
            } else {
                renewText = NSLocalizedString("plus.plans.renew_note", comment: "")
            }
            renewNoteLabel.text = renewText + "\n" + NSLocalizedString("plus.paywall.data_retention_note", comment: "") + offlineGraceNoteSuffix()
        case .lifetime:
            // 卡内已写「一次付清 · 永久使用／无自动续费」，底部只留档位＋价不重复。
            if let display = regularPrice(for: .lifetime)?.display {
                renewNoteLabel.text = NSLocalizedString(planNameKey(.lifetime), comment: "") + " " + display + offlineGraceNoteSuffix()
            } else {
                renewNoteLabel.text = NSLocalizedString(planNameKey(.lifetime), comment: "") + offlineGraceNoteSuffix()
            }
        }
    }

    /// 离线宽限明示行：状态未确认但宽限内功能仍可用时，
    /// 在 CTA 下说明剩余天数，免得购买页与可用功能对不上。
    private func offlineGraceNoteSuffix() -> String {
        guard let days = BearyPlusGate.offlineGraceRemainingDays(
            user: SessionManager.shared.currentUser) else { return "" }
        return "\n" + (NSString.localizedStringWithFormat(
            NSLocalizedString("plus.offline_grace_note", comment: "") as NSString,
            days) as String)
    }

    /// 已开通到期行四态（2026-12-20 Li 预览点头）：续费中显
    /// 续费日、已取消显可用到、试用显试用至＋之后价格（取消
    /// 试用写到期不续费）、永久不显日期。判定不出回 nil，
    /// 调用方回落取消提示。
    private func subscribedExpiryText() -> String? {
        if let snapshot = BearyRevenueCat.shared.entitlementSnapshot {
            if snapshot.isLifetime {
                return NSLocalizedString("plus.expiry.lifetime", comment: "")
            }
            // 扣款问题让位系统扣款 sheet：不显续费日，
            // 免得扣款已失败还报将于某日续费。
            if snapshot.hasBillingIssue { return nil }
            if let expiration = snapshot.expirationDate {
                let dateText = expiryDateText(expiration)
                if snapshot.isTrial {
                    guard snapshot.willRenew else {
                        return String(format: NSLocalizedString("plus.expiry.trial_until_no_renew", comment: ""), dateText)
                    }
                    if let plan = snapshot.plan,
                       let priceText = priceText(for: plan, useEffective: false) {
                        return String(format: NSLocalizedString("plus.expiry.trial_until_renews", comment: ""), dateText, priceText)
                    }
                    return String(format: NSLocalizedString("plus.expiry.trial_until", comment: ""), dateText)
                }
                return String(format: NSLocalizedString(
                    snapshot.willRenew ? "plus.expiry.renews_on" : "plus.expiry.cancelled_until",
                    comment: ""), dateText)
            }
            // 在期权益无到期日且非永久档（异常数据）：落到
            // 服务端到期判定，不编造日期。
        }
        // 服务端授予（后台开通、限免等 RevenueCat 查不到）：
        // 显服务端到期；达永久阈值同永久档不显日期。
        if let until = SessionManager.shared.currentUser?.plusUntil {
            if until >= BearyPlusGate.permanentPlusUntilMs {
                return NSLocalizedString("plus.expiry.lifetime", comment: "")
            }
            let date = Date(millisecondsSince1970: until)
            if date > Date() {
                return String(format: NSLocalizedString("plus.expiry.server_until", comment: ""), expiryDateText(date))
            }
        }
        return nil
    }

    /// 到期日文案（年月日，跟 App 语言档走；中文「2027年1月5日」）。
    private func expiryDateText(_ date: Date) -> String {
        BearyLocalizedDate.formatter(
            template: "yMMMd", zhFormat: "yyyy年M月d日", timeZone: TimeZone.current
        ).string(from: date)
    }

    /// 进页已开通时刷一次权益快照（缓存可能还是冷启动旧值，
    /// 如在系统设置里刚取消续费）；快照变化另有通知刷新。
    private func refreshEntitlementSnapshot() {
        guard isPlusValue else { return }
        // refreshEntitlement 回调不在主线程，UI 刷新切回主线程。
        BearyRevenueCat.shared.refreshEntitlement { [weak self] _ in
            DispatchQueue.main.async { self?.updateRenewNote() }
        }
    }

    @objc private func entitlementSnapshotDidUpdate() {
        guard isPlusValue else { return }
        updateRenewNote()
    }

    // MARK: - 内购（RevenueCat，2026-12-11 全替）

    /// 进页先拉商品（默认 Offering，拉不到回落按商品 ID 拉），点 CTA 时
    /// 大概率已就绪；拉不到购买时再拉一次。拉到后刷新价格卡、CTA 与续费行。
    private func preloadProducts() {
        reloadProducts { [weak self] in
            self?.updatePriceCard()
            self?.updateCTA()
            self?.updateRenewNote()
            self?.updateLifetimeEntry()
            self?.refreshIntroEligibility()
        }
    }

    /// 核永久档：服务端 plusUntil 达永久阈值先认（同步、无闪烁），
    /// RevenueCat 权益商品再异步核一次（商店买的永久 webhook 未到
    /// 时服务端还看不到）。已登录即核，游客不核（Plus 认账号）。
    private func refreshLifetimeState() {
        // Plus 认账号：游客不查（匿名身份可能挂着同一 Apple ID 的
        // 商店权益，查了会把游客误标永久）。已登录一律查：入口
        // isPlus 可能因 RevenueCat 未同步／webhook 未到而为 false，
        // 只查已开通会漏掉商店买的永久。
        guard SessionManager.shared.isLoggedIn, !isLifetimeValue else { return }
        if let until = SessionManager.shared.currentUser?.plusUntil,
           until >= BearyPlusGate.permanentPlusUntilMs {
            isLifetimeValue = true
            isPlusValue = true
            applyMainButtonState()
            updateLifetimeEntry()
            updatePriceCard()
            updateRenewNote()
            return
        }
        Task { [weak self] in
            let plan = await BearyRevenueCat.shared.fetchEntitlementPlan()
            await MainActor.run {
                guard let self, plan == .lifetime, !self.isLifetimeValue else { return }
                self.isLifetimeValue = true
                self.isPlusValue = true
                self.applyMainButtonState()
                self.updateLifetimeEntry()
                self.updatePriceCard()
                self.updateRenewNote()
            }
        }
    }

    /// 查三档首期优惠资格：查回前 effectivePrice 只显常规价，
    /// 合资格的档位查回后刷成首期价；查不到按不合资格处理。
    private func refreshIntroEligibility() {
        for plan in BearyPlusProduct.allCases {
            guard let subscription = BearyRevenueCat.shared.product(for: plan)?.subscription,
                  subscription.introductoryOffer != nil else { continue }
            Task { [weak self] in
                let eligible = await subscription.isEligibleForIntroOffer
                await MainActor.run {
                    guard let self, self.introEligibleByPlan[plan] != eligible else { return }
                    self.introEligibleByPlan[plan] = eligible
                    self.updatePriceCard()
                    self.updateCTA()
                    self.updateRenewNote()
                }
            }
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

    /// 游客先登录再续购/恢复（opt-B16；第 7 项选 B）：Plus 跟着
    /// Beary 账号走，恢复也必须先登录，页尾提示行已写清。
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
        guard !isPurchasing, !isRestoring, !isConfirmingEntitlement else { return }
        // 永久档 CTA 不可点；万一被触发也不进购买／管理订阅。
        if isLifetimeValue { return }
        // 已开通 CTA 是“已开通 · 管理订阅”：走现有管理订阅入口，不触发购买。
        if isPlusValue {
            manageSubscriptionTapped()
            return
        }
        purchasePlan(selectedPlan)
    }

    /// 永久入口点按：订阅中买一次付清永久档，走与 CTA 相同的购买
    /// 流程（登录、商品重拉、忙碌态、结果 toast 全共用）；选中档
    /// 不动，价格卡仍停在用户看的那档。
    @objc private func lifetimeEntryTapped() {
        guard !isPurchasing, !isRestoring, showsLifetimeEntry else { return }
        purchasePlan(.lifetime)
    }

    private func purchasePlan(_ plan: BearyPlusProduct) {
        guard requireLogin(then: { [weak self] in self?.purchasePlan(plan) }) else { return }
        guard let product = BearyRevenueCat.shared.product(for: plan) else {
            // 商品还没拉到：先拉一次，拉到再买；拉不到给明确反馈，不静默。
            isPurchasing = true
            applyMainButtonState()
            reloadProducts { [weak self] in
                guard let self = self else { return }
                self.isPurchasing = false
                self.applyMainButtonState()
                if let product = BearyRevenueCat.shared.product(for: plan) {
                    self.startPurchase(product, plan: plan)
                } else {
                    self.showPurchaseToast(key: "plus.purchase.products_unavailable")
                }
            }
            return
        }
        startPurchase(product, plan: plan)
    }

    private func startPurchase(_ product: Product, plan: BearyPlusProduct) {
        isPurchasing = true
        applyMainButtonState()
        BearyRevenueCat.shared.purchase(product) { [weak self] result in
            guard let self = self else { return }
            self.isPurchasing = false
            switch result {
            case .success:
                // 成功须权益真到账才演解锁：RevenueCat plus 激活
                // 或统一门并集已确认 Plus；两边都没有按确认中处理
                // （购买层已重查过，此处是页面侧最后一道核对）。
                if BearyRevenueCat.shared.isPlusActive || SessionManager.shared.isPlus {
                    self.applyPurchasedState(purchasedPlan: plan)
                } else {
                    self.applyConfirmingState()
                }
            case .confirming:
                self.applyConfirmingState()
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
                    self.showPurchaseToast(key: "plus.purchase.failed")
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
                    // 恢复请求成功、只是没找到 Plus：出结果条＋复制诊断，
                    // 不再只给一句 toast（2026-12-19 Li 定轻版）。
                    self.showRestoreNoneBar()
                }
            case .failure:
                // 断网等请求失败仍原 toast；旧结果条撤掉，免得与失败
                // 提示矛盾、复制诊断还报上一次的成功状态。
                if let wrap = self.restoreNoneBarWrap, !wrap.isHidden {
                    BearyMotion.setHidden(true, on: wrap)
                }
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

    /// 管理订阅：原生 StoreKit 管理页（取消/改档都在系统侧，App
    /// 内不做；R2-C G-15 由网页外跳切原生，iPad 多 scene 也不串窗）。
    /// 无 windowScene 或原生页拉起失败时回落苹果订阅管理网页。
    @objc private func manageSubscriptionTapped() {
        guard let scene = view.window?.windowScene else {
            openManageSubscriptionsWebPage()
            return
        }
        Task { @MainActor in
            do {
                try await AppStore.showManageSubscriptions(in: scene)
            } catch is CancellationError {
                // 用户关掉原生管理页不算失败，不再外跳网页。
            } catch {
                openManageSubscriptionsWebPage()
            }
        }
    }

    private func openManageSubscriptionsWebPage() {
        guard let url = URL(string: "https://apps.apple.com/account/subscriptions") else { return }
        UIApplication.shared.open(url)
    }

    /// 申请退款：外跳 Apple 退款页由 Apple 处理，不用 WebView、不承诺可退。
    @objc private func refundTapped() {
        guard let url = URL(string: "https://reportaproblem.apple.com/") else { return } // local-first: allow 退款外跳 Apple 官方页（Li 批准），不传日记数据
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

    /// 已购买、权益未到账：进确认态（CTA 文案＋禁用）并再重查
    /// RevenueCat 权益与 /me；到账经广播翻已开通（见
    /// plusStatusDidChange），未到账不演解锁、isPlusValue 不动。
    private func applyConfirmingState() {
        isConfirmingEntitlement = true
        applyMainButtonState()
        showPurchaseToast(key: "plus.purchase.confirming")
        // 重查结果显式处理，不只靠广播（广播只在并集翻转时发）；
        // 仍未到账保持确认态，关闭与恢复购买仍可用，不锁死整页。
        BearyRevenueCat.shared.refreshEntitlement { [weak self] active in
            DispatchQueue.main.async {
                guard let self, self.isConfirmingEntitlement, !self.isPlusValue else { return }
                if active || SessionManager.shared.isPlus {
                    self.applyPurchasedState()
                }
            }
        }
        SessionManager.shared.refreshMe()
    }

    /// 购买／恢复成功后变态。purchasedPlan 只在刚买完时传所买档；
    /// 恢复传 nil，订阅档以 refreshOwnedSubscriptionPlan、永久与否以
    /// refreshLifetimeState 核实际权益为准，不拿选中页签推断。买完
    /// 永久入口即撤、CTA 转已开通永久；买完订阅入口随即出现
    /// （订阅中可买永久，与进页已开通态一致）。
    private func applyPurchasedState(purchasedPlan: BearyPlusProduct? = nil) {
        isConfirmingEntitlement = false
        // 订阅中买完永久：isPlusValue 本已为真，下面的幂等守卫会
        // 提前返回，入口撤销／取消提示／永久态须在此先落，不然
        // 买完入口还留着、CTA 也不转永久。
        if purchasedPlan == .lifetime, isPlusValue {
            isLifetimeValue = true
            keepCancelHintAfterLifetime = ownedSubscriptionPlan != nil
            ownedSubscriptionPlan = nil
            ownedPlanGeneration += 1
            applyMainButtonState()
            updateLifetimeEntry()
            updatePriceCard()
            updateRenewNote()
            showPurchaseToast(key: "plus.source.purchase_success")
            return
        }
        // 幂等：重查回调与广播同时到账只演一次解锁。
        guard !isPlusValue else {
            applyMainButtonState()
            return
        }
        isPlusValue = true
        if purchasedPlan == .lifetime { isLifetimeValue = true }
        ownedPlanGeneration += 1
        switch purchasedPlan {
        case .lifetime:
            // 原有订阅还在续费：入口撤掉，取消提示留着。
            keepCancelHintAfterLifetime = ownedSubscriptionPlan != nil
            ownedSubscriptionPlan = nil
        case .monthly, .yearly:
            ownedSubscriptionPlan = purchasedPlan
        case nil:
            // 恢复到的档位未核回前先不显入口，防旧订阅档残留误显；
            // 取消提示标志一并复位，以核回结果为准。
            ownedSubscriptionPlan = nil
            keepCancelHintAfterLifetime = false
        }
        if let wrap = restoreNoneBarWrap, !wrap.isHidden {
            BearyMotion.setHidden(true, on: wrap)
        }
        heroTitleLabel?.attributedText = heroTitleAttributed()
        applyMainButtonState()
        updateLifetimeEntry()
        updatePriceCard()
        updateRenewNote()
        if purchasedPlan == nil { refreshOwnedSubscriptionPlan() }
        if !isLifetimeValue { refreshLifetimeState() }
        // 购买来源文案：刚买完才报开通成功；恢复不报（不是新开通）。
        if purchasedPlan != nil {
            showPurchaseToast(key: "plus.source.purchase_success")
        }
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
        unlockGlowView = glow
        addUnlockGlowBreathe(to: glow)
    }

    /// 呼吸光无限循环唯一入口：常驻动画统一门控（减动效／低电量
    /// 只留静态光晕）；有限的皇冠轻跳／星星飘散不受此门影响。
    private func addUnlockGlowBreathe(to glow: UIView) {
        guard BearyMotion.allowsPersistentAnimation else { return }
        let breathe = CABasicAnimation(keyPath: "opacity")
        breathe.fromValue = 0.35
        breathe.toValue = 0.9
        breathe.duration = 2.4
        breathe.autoreverses = true
        breathe.repeatCount = .infinity
        glow.layer.add(breathe, forKey: "breathe")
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
        lineLayer.strokeColor = BearyColors.divider.cgColor
        lineLayer.lineWidth = BearyColors.dividerHeight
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
        lineLayer.strokeColor = BearyColors.divider.cgColor
    }
}

#if DEBUG
// 付费墙五版原生预览（2026-12-23 Li 定：用原生界面渲染选版）。
// 只进 DEBUG、只经截图种子路由打开，生产无入口；价格为预览定版
// ¥9/月、¥48/年、¥98 一次付清，未改商店价格与现行 Plus 页。
final class BearyPaywallPreviewViewController: UIViewController {
    enum Variant { case a, b, c, d, e }
    private let variant: Variant
    private var gradientLayer: CAGradientLayer?
    override func viewDidLayoutSubviews() { super.viewDidLayoutSubviews(); gradientLayer?.frame = view.bounds }
    init(variant: Variant) { self.variant = variant; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func label(_ text: String, _ size: CGFloat, _ weight: UIFont.Weight = .regular,
                       color: UIColor = BearyColors.ink, align: NSTextAlignment = .left,
                       serif: Bool = false) -> UILabel {
        let l = UILabel()
        l.text = text; l.textColor = color; l.textAlignment = align; l.numberOfLines = 0
        if serif, let d = UIFont.systemFont(ofSize: size, weight: weight).fontDescriptor.withDesign(.serif) {
            l.font = UIFont(descriptor: d, size: size)
        } else { l.font = .systemFont(ofSize: size, weight: weight) }
        return l
    }
    private func stack(_ views: [UIView], axis: NSLayoutConstraint.Axis = .vertical,
                       spacing: CGFloat = 12, align: UIStackView.Alignment = .fill) -> UIStackView {
        let s = UIStackView(arrangedSubviews: views)
        s.axis = axis; s.spacing = spacing; s.alignment = align
        return s
    }
    private func card(_ content: UIView, bg: UIColor, radius: CGFloat = 16,
                      border: UIColor? = nil, borderWidth: CGFloat = 0) -> UIView {
        let v = UIView(); v.backgroundColor = bg; v.layer.cornerRadius = radius
        if let border { v.layer.borderColor = border.cgColor; v.layer.borderWidth = borderWidth }
        content.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: v.topAnchor, constant: 14),
            content.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -14),
            content.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 16),
            content.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -16)])
        return v
    }
    private func priceCard(_ name: String, _ price: String, _ sub: String,
                           highlighted: Bool, dark: Bool = false) -> UIView {
        let ink = dark ? UIColor.white : BearyColors.ink
        let subColor = dark ? UIColor(white: 1, alpha: 0.65) : BearyColors.gray
        let inner = stack([label(name, 13, .semibold, color: highlighted ? BearyColors.deepOrangeText : subColor),
                           label(price, 22, .bold, color: ink),
                           label(sub, 12, color: subColor)], spacing: 4)
        return card(inner, bg: dark ? UIColor(white: 0.13, alpha: 1) : BearyColors.surface1,
                    border: highlighted ? BearyColors.orange : nil, borderWidth: highlighted ? 2 : 0)
    }
    private func priceRow(dark: Bool = false) -> UIStackView {
        let row = stack([priceCard("月付", "¥9", "每月", highlighted: false, dark: dark),
                         priceCard("年付 · 主推", "¥48", "约 ¥4/月", highlighted: true, dark: dark),
                         priceCard("一次付清", "¥98", "永久", highlighted: false, dark: dark)],
                        axis: .horizontal, spacing: 10)
        row.distribution = .fillEqually
        return row
    }
    private func cta(_ title: String = "免费试 7 天", bg: UIColor = BearyColors.orange,
                     fg: UIColor = .black) -> UIButton {
        let b = UIButton(type: .system)
        b.setTitle(title, for: .normal); b.setTitleColor(fg, for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: 17, weight: .bold)
        b.backgroundColor = bg; b.layer.cornerRadius = 28
        b.heightAnchor.constraint(equalToConstant: 56).isActive = true
        return b
    }
    private func header(dark: Bool = false) -> UIStackView {
        let close = UIButton(type: .system)
        close.setImage(BearyIconImages.image(named: "icon_close", pointSize: 20), for: .normal)
        close.tintColor = dark ? .white : BearyColors.gray
        close.widthAnchor.constraint(equalToConstant: 44).isActive = true
        close.heightAnchor.constraint(equalToConstant: 44).isActive = true
        let restore = label("恢复购买", 14, color: dark ? UIColor(white: 1, alpha: 0.8) : BearyColors.gray, align: .right)
        return stack([close, restore], axis: .horizontal, spacing: 8, align: .center)
    }
    private func mascot(_ name: String, height: CGFloat) -> UIImageView {
        let iv = UIImageView(image: UIImage(named: name))
        iv.contentMode = .scaleAspectFit
        iv.heightAnchor.constraint(equalToConstant: height).isActive = true
        return iv
    }
    private func footnote(dark: Bool = false) -> UILabel {
        label("随时取消 · 订阅到期后，已有日记仍保留在本机。", 12,
              color: dark ? UIColor(white: 1, alpha: 0.6) : BearyColors.gray, align: .center)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let body: UIStackView
        switch variant {
        case .a: body = buildA()
        case .b: body = buildB()
        case .c: body = buildC()
        case .d: body = buildD()
        case .e: body = buildE()
        }
        body.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(body)
        NSLayoutConstraint.activate([
            body.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            body.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            body.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            body.bottomAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16)])
    }

    // A Duolingo 时间线：竖线三节点讲清试用扣费
    private func buildA() -> UIStackView {
        view.backgroundColor = BearyColors.bg
        func node(_ day: String, _ title: String, _ sub: String, filled: Bool) -> UIStackView {
            let dot = UIView()
            dot.backgroundColor = filled ? BearyColors.orange : BearyColors.surface2
            dot.layer.cornerRadius = 11
            dot.widthAnchor.constraint(equalToConstant: 22).isActive = true
            dot.heightAnchor.constraint(equalToConstant: 22).isActive = true
            let texts = stack([label(day, 12, .semibold, color: BearyColors.deepOrangeText),
                               label(title, 17, .bold), label(sub, 14, color: BearyColors.gray)], spacing: 2)
            return stack([dot, texts], axis: .horizontal, spacing: 14, align: .top)
        }
        let timeline = stack([
            node("今天", "免费开通 Plus", "原图、长视频、更多日记本全解锁", filled: true),
            node("第 5 天", "提前提醒你", "不想续费，随时取消", filled: false),
            node("第 7 天", "¥48 / 年", "约 ¥4/月，取消后日记都在", filled: false)], spacing: 22)
        return stack([header(),
                      label("先免费试 7 天", 30, .bold),
                      label("扣费前会提醒，不悄悄扣钱。", 16, color: BearyColors.gray),
                      timeline, priceRow(), cta(), footnote()], spacing: 20)
    }

    // B Headspace 大图：橙渐变全屏＋坐姿大图＋白卡价格
    private func buildB() -> UIStackView {
        let grad = CAGradientLayer()
        grad.colors = [UIColor(red: 1, green: 0.62, blue: 0.25, alpha: 1).cgColor,
                       UIColor(red: 1, green: 0.85, blue: 0.62, alpha: 1).cgColor]
        grad.frame = view.bounds
        gradientLayer = grad
        view.layer.insertSublayer(grad, at: 0)
        let prices = card(priceRow(), bg: .white, radius: 20)
        return stack([header(dark: true),
                      label("把日子留在这里", 32, .bold, align: .center, serif: true),
                      label("开通 Plus，写日记更尽兴", 16, color: UIColor(white: 0, alpha: 0.6), align: .center),
                      mascot("mascot_sit", height: 230),
                      prices,
                      cta(bg: .black, fg: .white), footnote()], spacing: 18)
    }

    // C CalAI 扫描：黑底取景框＋2×2 数据卡
    private func buildC() -> UIStackView {
        view.backgroundColor = .black
        let frame = UIView()
        frame.layer.borderColor = BearyColors.orange.cgColor; frame.layer.borderWidth = 2
        frame.layer.cornerRadius = 24
        let bear = mascot("mascot_stand", height: 210)
        bear.translatesAutoresizingMaskIntoConstraints = false
        frame.addSubview(bear)
        NSLayoutConstraint.activate([
            bear.centerXAnchor.constraint(equalTo: frame.centerXAnchor),
            bear.centerYAnchor.constraint(equalTo: frame.centerYAnchor),
            frame.heightAnchor.constraint(equalToConstant: 250)])
        func stat(_ big: String, _ small: String) -> UIView {
            card(stack([label(big, 20, .bold, color: .white),
                        label(small, 12, color: UIColor(white: 1, alpha: 0.6))], spacing: 2),
                 bg: UIColor(white: 0.13, alpha: 1))
        }
        let grid = stack([stack([stat("原图", "HDR 不压缩"), stat("长视频", "不限时长")], axis: .horizontal, spacing: 10),
                          stack([stat("90 天", "回收站保留"), stat("更多本", "日记本不限")], axis: .horizontal, spacing: 10)], spacing: 10)
        grid.arrangedSubviews.forEach { ($0 as? UIStackView)?.distribution = .fillEqually }
        return stack([header(dark: true),
                      label("扫一扫，你的日记", 28, .bold, color: .white, align: .center),
                      frame, grid, priceRow(dark: true), cta(), footnote(dark: true)], spacing: 16)
    }

    // D Strava 数据：大数字＋柱状图＋黑年付卡
    private func buildD() -> UIStackView {
        view.backgroundColor = BearyColors.bg
        func bigNum(_ num: String, _ unit: String) -> UIStackView {
            stack([label(num, 44, .bold), label(unit, 14, color: BearyColors.gray)], spacing: 2)
        }
        let nums = stack([bigNum("128", "连续天数"), bigNum("342", "篇日记"), bigNum("1,204", "张照片")],
                         axis: .horizontal, spacing: 16)
        nums.distribution = .fillEqually
        let bars = UIStackView()
        bars.axis = .horizontal; bars.spacing = 10; bars.alignment = .bottom; bars.distribution = .fillEqually
        for h in [36.0, 58, 44, 82, 66, 104, 92] {
            let bar = UIView(); bar.backgroundColor = BearyColors.orange; bar.layer.cornerRadius = 6
            bar.heightAnchor.constraint(equalToConstant: h).isActive = true
            bars.addArrangedSubview(bar)
        }
        bars.heightAnchor.constraint(equalToConstant: 110).isActive = true
        let annual = card(stack([label("年付 · 主推", 13, .semibold, color: BearyColors.orange),
                                 label("¥48 / 年", 28, .bold, color: .white),
                                 label("约 ¥4/月 · 先免费试 7 天", 13, color: UIColor(white: 1, alpha: 0.65))], spacing: 4),
                          bg: .black, radius: 18)
        let others = stack([label("月付 ¥9", 15, .semibold, align: .center),
                            label("一次付清 ¥98", 15, .semibold, align: .center)], axis: .horizontal, spacing: 10)
        others.distribution = .fillEqually
        return stack([header(),
                      label("你的坚持，值得留住", 28, .bold),
                      nums, bars,
                      label("最近 7 天", 12, color: BearyColors.gray, align: .center),
                      annual, others, cta(), footnote()], spacing: 18)
    }

    // E Flo 月历：圆点网格＋免费对比表
    private func buildE() -> UIStackView {
        view.backgroundColor = UIColor(red: 1, green: 0.965, blue: 0.93, alpha: 1)
        let grid = UIStackView(); grid.axis = .vertical; grid.spacing = 10
        for row in 0..<5 {
            let r = UIStackView(); r.axis = .horizontal; r.spacing = 10; r.distribution = .fillEqually
            for col in 0..<7 {
                let dot = UIView()
                let idx = row * 7 + col
                dot.backgroundColor = idx % 3 == 0 ? BearyColors.orange
                    : (idx % 3 == 1 ? UIColor(red: 1, green: 0.8, blue: 0.6, alpha: 1)
                       : UIColor(white: 0.9, alpha: 1))
                dot.layer.cornerRadius = 15
                dot.heightAnchor.constraint(equalToConstant: 30).isActive = true
                r.addArrangedSubview(dot)
            }
            grid.addArrangedSubview(r)
        }
        func compareRow(_ name: String, _ free: String, _ plus: String) -> UIStackView {
            let row = stack([label(name, 15), label(free, 15, color: BearyColors.gray, align: .center),
                             label(plus, 15, .bold, color: BearyColors.deepOrangeText, align: .center)],
                            axis: .horizontal, spacing: 8)
            row.distribution = .fillEqually
            return row
        }
        let table = card(stack([compareRow("", "免费", "Plus"),
                                compareRow("视频", "60 秒", "不限"),
                                compareRow("回收站", "30 天", "90 天"),
                                compareRow("日记本", "2 本", "更多")], spacing: 12),
                         bg: .white, radius: 18)
        return stack([header(),
                      label("每一天，都算数", 28, .bold, serif: true),
                      grid, table, priceRow(), cta(), footnote()], spacing: 18)
    }
}
#endif
