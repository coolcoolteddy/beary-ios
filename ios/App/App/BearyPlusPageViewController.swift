import StoreKit
import UIKit

// ===== Plus 开通页（StoreKit 2 内购已接通）=====
// 口径（2026-11-25 Li 定现在做）：三档套餐（包月／包年／永久）→
// 点 CTA 走系统支付 → 服务端 POST /api/account/plus-verify 验单
// 通过才解锁（BearyPlusStore）。价格与周期取自 StoreKit 商品、显示在页上，
// 订阅档另有一句自动续费说明（2026-11-29 上架合规 H5，覆盖“价格只在系统
// 支付页出现”旧口径；Li 定审核要求优先、按审计修）。
// A 方向重做（2026-11-29，按修正预览一比一）：皇冠 hero＋三张套餐卡并排
// （点卡选中、黑框；包年卡顶“最划算”胶囊）＋灰底权益卡（5 项＋“全部 10 项
// 权益”入口，进卡片宫格展开页）＋免费得 Plus／来源明细（折叠行，就地展开）
// ＋包月用户专属“升级到包年”行；页底黑色 CTA＋跟套餐变的价格行＋单行链接
// （恢复购买 · 使用条款 · 隐私政策）。早鸟免费永久行（2026-11-30 Li 定
// 0 元走内购）：套餐卡下“免费领取”按钮，StoreKit 返回 plus_lifetime_free
// 才显示，下架后自然消失；点按走同款购买＋验单流程，不显示 $0.00。展开态只列已上的 10 项（九宫格、标签
// 不限量、编辑快照 30 天、快照四项没上，不列）。
// 价格一律取自 StoreKit，不写死售价；永久档“限时价”只拿常规价 ¥198
// （2026-11-24 Li 定）作对照，卖价仍取 StoreKit。
// 解锁动效同 v32（皇冠轻跳＋星星飘散＋呼吸光晕）。
// 页底一行小字法律链接（2026-11-27 1.0 审核合规：订阅页须有
// EULA 与隐私政策入口）；Plus 会员服务协议
// 正文未定：全仓无《Plus 会员服务协议》正文，绝不现编正文。
// 状态由调用方传入（/me 的 plus），购买成功后本页内翻转为已开通。

final class BearyPlusPageViewController: UIViewController {

    private var isPlusValue: Bool
    /// 子页（Plus 权益明细／法律文字）的 EdgeDismiss 强持有
    /// （transitioningDelegate 弱引用；全页视差过渡，2026-11-30 Li 定
    /// 所有页都这样改，此前两处是 fadeRise、无左边缘右滑）。
    private var subpageEdgeDismiss: BearyEdgeDismissController?
    /// A2：设置页的 Plus 共享加载结果（同会话在途结果共用）；为 nil 时
    /// 本页自己拉一次（防御性兜底，设置页现行必传）。
    private var sharedLoad: BearySharedLoad<BearyPlusDetailResponse>?

    init(isPlus: Bool, sharedLoad: BearySharedLoad<BearyPlusDetailResponse>? = nil) {
        self.isPlusValue = isPlus
        self.sharedLoad = sharedLoad
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        return nil
    }

    private let topBarView = UIView()

    private lazy var backButton: UIButton = {
        let buttonValue = UIButton(type: .custom)
        buttonValue.translatesAutoresizingMaskIntoConstraints = false
        buttonValue.setImage(BearyIconImages.image(named: "icon_back", pointSize: 24), for: .normal)
        buttonValue.tintColor = BearyColors.ink
        buttonValue.accessibilityLabel = "返回"
        buttonValue.addTarget(self, action: #selector(backButtonTapped), for: .touchUpInside)
        buttonValue.bearyAddPressFeedback()
        return buttonValue
    }()

    private let titleLabel: UILabel = {
        let labelValue = UILabel()
        labelValue.translatesAutoresizingMaskIntoConstraints = false
        labelValue.font = BearyDynamicType.cappedFont(for: UIFont.systemFont(ofSize: 17, weight: .bold))
        labelValue.adjustsFontForContentSizeCategory = true
        labelValue.textColor = BearyColors.ink
        labelValue.textAlignment = .center
        labelValue.text = "Plus 会员"
        return labelValue
    }()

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

    private let crownView: BearyCrownView = {
        let crownValue = BearyCrownView()
        crownValue.translatesAutoresizingMaskIntoConstraints = false
        return crownValue
    }()

    private let statusLabel: UILabel = {
        let labelValue = UILabel()
        labelValue.translatesAutoresizingMaskIntoConstraints = false
        labelValue.font = BearyDynamicType.plusHeroTitleFont()
        labelValue.adjustsFontForContentSizeCategory = true
        labelValue.textColor = BearyColors.ink
        labelValue.textAlignment = .center
        return labelValue
    }()

    private let subLabel: UILabel = {
        let labelValue = UILabel()
        labelValue.translatesAutoresizingMaskIntoConstraints = false
        labelValue.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 13))
        labelValue.adjustsFontForContentSizeCategory = true
        labelValue.textColor = BearyColors.gray
        labelValue.textAlignment = .center
        labelValue.numberOfLines = 0
        labelValue.text = "基础功能免费使用。"
        return labelValue
    }()

    private lazy var mainButton: UIButton = {
        let buttonValue = UIButton(type: .custom)
        buttonValue.translatesAutoresizingMaskIntoConstraints = false
        buttonValue.titleLabel?.font = BearyDynamicType.buttonFont()
        buttonValue.titleLabel?.adjustsFontForContentSizeCategory = true
        buttonValue.layer.cornerRadius = BearyCorners.single
        buttonValue.clipsToBounds = true
        buttonValue.addTarget(self, action: #selector(purchaseButtonTapped), for: .touchUpInside)
        buttonValue.bearyAddPressFeedback()
        return buttonValue
    }()

    private let priceNoteLabel: UILabel = {
        let labelValue = UILabel()
        labelValue.translatesAutoresizingMaskIntoConstraints = false
        labelValue.font = BearyDynamicType.captionFont()
        labelValue.adjustsFontForContentSizeCategory = true
        labelValue.textColor = BearyColors.gray
        labelValue.textAlignment = .center
        labelValue.numberOfLines = 0
        labelValue.text = NSLocalizedString("plus.cancel_note", comment: "")
        return labelValue
    }()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyColors.bg
        topBarView.translatesAutoresizingMaskIntoConstraints = false
        topBarView.backgroundColor = BearyColors.bg
        view.addSubview(topBarView)
        topBarView.addSubview(backButton)
        topBarView.addSubview(titleLabel)
        view.addSubview(scrollView)
        scrollView.addSubview(contentStack)

        buildHero()
        buildPlanCards()
        buildFreeLifetimeRow()
        // 权益清单服务端刷新落地时重建权益区（有缓存先画缓存、后台再刷新）。
        NotificationCenter.default.addObserver(self, selector: #selector(benefitsConfigDidUpdate), name: BearyPlusBenefitsStore.didUpdateNotification, object: nil)
        // 权益区锚点：权益全隐藏时首次不建区，刷新回来后按此位插回。
        benefitSectionAnchorView = contentStack.arrangedSubviews.last
        buildBenefitSection()
        buildInviteRow()
        buildGrantsSection()
        buildUpgradeRow()
        buildFoot()
        preloadProducts()
        updatePlanCards()
        updatePriceNote()
        refreshCurrentSubscription()

        NSLayoutConstraint.activate([
            topBarView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            topBarView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topBarView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topBarView.heightAnchor.constraint(equalToConstant: 44),
            backButton.leadingAnchor.constraint(equalTo: topBarView.leadingAnchor, constant: 16),
            backButton.centerYAnchor.constraint(equalTo: topBarView.centerYAnchor),
            backButton.widthAnchor.constraint(equalToConstant: 44),
            backButton.heightAnchor.constraint(equalToConstant: 44),
            titleLabel.centerXAnchor.constraint(equalTo: topBarView.centerXAnchor),
            titleLabel.centerYAnchor.constraint(equalTo: topBarView.centerYAnchor),
            titleLabel.topAnchor.constraint(greaterThanOrEqualTo: topBarView.topAnchor, constant: 7),
            titleLabel.bottomAnchor.constraint(lessThanOrEqualTo: topBarView.bottomAnchor, constant: -7),
            titleLabel.leadingAnchor.constraint(greaterThanOrEqualTo: backButton.trailingAnchor, constant: 8),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: topBarView.trailingAnchor, constant: -52),
            scrollView.topAnchor.constraint(equalTo: topBarView.bottomAnchor),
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

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if isPlusValue { crownView.start() } else { crownView.stop() }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        crownView.stop()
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
        // “最划算”胶囊半高圆角（height/2 公式，lint 放行写法）。
        if let tag = bestValueTag {
            tag.layer.cornerRadius = tag.bounds.height / 2
        }
    }

    // MARK: - 区块

    private func buildHero() {
        let hero = UIView()
        hero.translatesAutoresizingMaskIntoConstraints = false
        hero.addSubview(crownView)
        hero.addSubview(statusLabel)
        hero.addSubview(subLabel)
        statusLabel.text = heroTitleText()
        NSLayoutConstraint.activate([
            crownView.topAnchor.constraint(equalTo: hero.topAnchor, constant: 6),
            crownView.centerXAnchor.constraint(equalTo: hero.centerXAnchor),
            crownView.widthAnchor.constraint(equalToConstant: 52),
            crownView.heightAnchor.constraint(equalToConstant: 52),
            statusLabel.topAnchor.constraint(equalTo: crownView.bottomAnchor, constant: 10),
            statusLabel.centerXAnchor.constraint(equalTo: hero.centerXAnchor),
            statusLabel.leadingAnchor.constraint(greaterThanOrEqualTo: hero.leadingAnchor, constant: 16),
            statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: hero.trailingAnchor, constant: -16),
            subLabel.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 4),
            subLabel.centerXAnchor.constraint(equalTo: hero.centerXAnchor),
            subLabel.leadingAnchor.constraint(equalTo: hero.leadingAnchor, constant: 16),
            subLabel.trailingAnchor.constraint(equalTo: hero.trailingAnchor, constant: -16),
            subLabel.bottomAnchor.constraint(equalTo: hero.bottomAnchor, constant: -8),
        ])
        contentStack.addArrangedSubview(hero)
    }

    /// Hero 标题：未开通是“开通 Plus，日记写得更尽兴”，已开通是“已开通”。
    private func heroTitleText() -> String {
        isPlusValue
            ? NSLocalizedString("plus.status.subscribed", comment: "")
            : NSLocalizedString("plus.hero.title", comment: "")
    }

    private func hairline() -> UIView {
        let line = UIView()
        line.translatesAutoresizingMaskIntoConstraints = false
        line.backgroundColor = BearyColors.line
        NSLayoutConstraint.activate([
            line.heightAnchor.constraint(equalToConstant: 0.5),
        ])
        return line
    }

    // MARK: - 套餐卡（A 方向：三张并排，点卡选中）

    /// 默认选中包年（修正预览定版）。
    private var selectedPlan: BearyPlusProduct = .yearly
    private var plansWrap: UIView?
    private var planCardButtons: [BearyPlusProduct: UIButton] = [:]
    private var planCardPriceLabels: [BearyPlusProduct: UILabel] = [:]
    private var planCardSubLabels: [BearyPlusProduct: UILabel] = [:]
    private var bestValueTag: UIButton?
    /// 永久档定版常规价（2026-11-24 Li 定 ¥198）：只作“限时价”对照——取到的
    /// 价低于它时副行才显“限时价 · 原价 ¥198”；卖价一律取自 StoreKit，不写死。
    private static let regularLifetimePrice: Decimal = 198

    private func buildPlanCards() {
        // 已开通不选套餐；未开通才显套餐卡。
        guard !isPlusValue else { return }
        let wrap = UIView()
        wrap.translatesAutoresizingMaskIntoConstraints = false
        let cardStack = UIStackView()
        cardStack.translatesAutoresizingMaskIntoConstraints = false
        cardStack.axis = .horizontal
        cardStack.spacing = BearySpace.sm
        cardStack.alignment = .fill
        cardStack.distribution = .fillEqually
        for plan in BearyPlusProduct.allCases {
            let card = makePlanCard(for: plan)
            planCardButtons[plan] = card
            cardStack.addArrangedSubview(card)
        }
        let noteLabel = UILabel()
        noteLabel.translatesAutoresizingMaskIntoConstraints = false
        noteLabel.font = BearyDynamicType.plusNoteFont()
        noteLabel.adjustsFontForContentSizeCategory = true
        noteLabel.textColor = BearyColors.gray
        noteLabel.textAlignment = .center
        noteLabel.numberOfLines = 0
        noteLabel.text = NSLocalizedString("plus.plans.renew_note", comment: "")
        wrap.addSubview(cardStack)
        wrap.addSubview(noteLabel)
        NSLayoutConstraint.activate([
            cardStack.topAnchor.constraint(equalTo: wrap.topAnchor, constant: 18),
            cardStack.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: BearySpace.lg),
            cardStack.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -BearySpace.lg),
            noteLabel.topAnchor.constraint(equalTo: cardStack.bottomAnchor, constant: 10),
            noteLabel.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: BearySpace.lg),
            noteLabel.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -BearySpace.lg),
            noteLabel.bottomAnchor.constraint(equalTo: wrap.bottomAnchor),
        ])
        plansWrap = wrap
        contentStack.addArrangedSubview(wrap)
    }

    private func planNameKey(_ plan: BearyPlusProduct) -> String {
        switch plan {
        case .monthly: return "plus.plan.monthly"
        case .yearly: return "plus.plan.yearly"
        case .lifetime: return "plus.plan.lifetime"
        }
    }

    private func makePlanCard(for plan: BearyPlusProduct) -> UIButton {
        let card = UIButton(type: .custom)
        card.translatesAutoresizingMaskIntoConstraints = false
        card.layer.borderWidth = 1
        card.layer.borderColor = BearyColors.line.cgColor
        card.layer.cornerRadius = BearyCorners.single
        card.backgroundColor = .clear
        card.addTarget(self, action: #selector(planCardTapped(_:)), for: .touchUpInside)
        card.bearyAddPressFeedback()

        let nameLabel = UILabel()
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.font = BearyDynamicType.secondaryFont()
        nameLabel.adjustsFontForContentSizeCategory = true
        nameLabel.textColor = BearyColors.gray
        nameLabel.textAlignment = .center
        nameLabel.text = NSLocalizedString(planNameKey(plan), comment: "")
        let priceLabel = UILabel()
        priceLabel.translatesAutoresizingMaskIntoConstraints = false
        priceLabel.textColor = BearyColors.ink
        priceLabel.textAlignment = .center
        priceLabel.numberOfLines = 1
        priceLabel.adjustsFontForContentSizeCategory = true
        let subLabel = UILabel()
        subLabel.translatesAutoresizingMaskIntoConstraints = false
        subLabel.font = BearyDynamicType.plusNoteFont()
        subLabel.adjustsFontForContentSizeCategory = true
        subLabel.textColor = BearyColors.gray
        subLabel.textAlignment = .center
        subLabel.numberOfLines = 0
        // 选中态变色只动副行；名与价行定高不被拉伸，多余高度由副行吃掉。
        nameLabel.setContentHuggingPriority(.required, for: .vertical)
        priceLabel.setContentHuggingPriority(.required, for: .vertical)
        let stack = UIStackView(arrangedSubviews: [nameLabel, priceLabel, subLabel])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 0
        stack.alignment = .center
        stack.isUserInteractionEnabled = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 13),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: BearySpace.xs),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -BearySpace.xs),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -11),
        ])
        planCardPriceLabels[plan] = priceLabel
        planCardSubLabels[plan] = subLabel
        if plan == .yearly {
            // “最划算”胶囊固定在包年卡上：橙底黑字，骑在卡顶边框上。
            let tag = UIButton(type: .custom)
            tag.translatesAutoresizingMaskIntoConstraints = false
            tag.isUserInteractionEnabled = false
            tag.setTitle(NSLocalizedString("plus.plan.best_value", comment: ""), for: .normal)
            tag.setTitleColor(.black, for: .normal)
            tag.titleLabel?.font = BearyDynamicType.plusTagFont()
            tag.titleLabel?.adjustsFontForContentSizeCategory = true
            tag.backgroundColor = BearyColors.orange
            tag.contentEdgeInsets = UIEdgeInsets(top: 0, left: BearySpace.sm, bottom: 0, right: BearySpace.sm)
            card.addSubview(tag)
            NSLayoutConstraint.activate([
                tag.centerXAnchor.constraint(equalTo: card.centerXAnchor),
                tag.topAnchor.constraint(equalTo: card.topAnchor, constant: -9),
                tag.heightAnchor.constraint(equalToConstant: 18),
            ])
            bestValueTag = tag
        }
        return card
    }

    @objc private func planCardTapped(_ sender: UIButton) {
        guard let plan = planCardButtons.first(where: { $0.value == sender })?.key else { return }
        selectPlan(plan)
    }

    private func selectPlan(_ plan: BearyPlusProduct) {
        guard plan != selectedPlan else { return }
        selectedPlan = plan
        applyPlanCardSelection()
        updatePriceNote()
    }

    /// 选中卡黑框＋副行深橙，其余卡细线＋副行灰；永久档限时副行重建一次
    /// （删除线那段不带颜色，走 label 当前色）。
    private func applyPlanCardSelection() {
        for plan in BearyPlusProduct.allCases {
            guard let card = planCardButtons[plan], let subLabel = planCardSubLabels[plan] else { continue }
            let selected = plan == selectedPlan
            card.layer.borderColor = selected ? BearyColors.ink.cgColor : BearyColors.line.cgColor
            card.layer.borderWidth = selected ? 1.5 : 1
            if plan == .lifetime, let product = BearyPlusStore.shared.product(for: .lifetime) {
                updateLifetimeSub(product: product)
            } else {
                subLabel.textColor = selected ? BearyColors.deepOrangeText : BearyColors.gray
            }
        }
    }

    /// 套餐价行（主价＋小字后缀）：主价 22 加粗墨色，后缀 12 灰
    /// （“/月”“/年”“ 首年”）；主价不带颜色属性，走 label 的墨色。
    private func planPriceAttributed(main: String, suffix: String) -> NSAttributedString {
        let attributed = NSMutableAttributedString(string: main, attributes: [.font: BearyDynamicType.plusPlanPriceFont()])
        if !suffix.isEmpty {
            attributed.append(NSAttributedString(string: suffix, attributes: [.font: BearyDynamicType.captionFont(), .foregroundColor: BearyColors.gray]))
        }
        return attributed
    }

    /// 包年月均价（年价／12，保留 1 位小数、去 “.0”：¥48 → ¥4，¥68 → ¥5.7）；
    /// 货币符号取自 StoreKit 本地化价格串（滤掉数字、空格与千分位／小数点），不写死 ¥。
    private static func monthlyEquivalentText(price: Decimal, displayPrice: String) -> String {
        let monthly = (price as NSDecimalNumber).doubleValue / 12
        let rounded = (monthly * 10).rounded() / 10
        let symbol = displayPrice.filter { !$0.isNumber && $0 != "." && $0 != "," && $0 != " " }
        if rounded.truncatingRemainder(dividingBy: 1) == 0 {
            return "\(symbol)\(Int(rounded))"
        }
        return "\(symbol)\(String(format: "%.1f", rounded))"
    }

    /// 包年副行：有 intro offer（早鸟首年）时“≈月均/月，之后年价/年”，
    /// 无 intro 时只有“≈月均/月”。
    private func yearlySubText(product: Product) -> String {
        let equiv = Self.monthlyEquivalentText(price: product.price, displayPrice: product.displayPrice)
        if product.subscription?.introductoryOffer != nil {
            return String(format: NSLocalizedString("plus.plan.yearly_sub_intro", comment: ""), equiv, product.displayPrice)
        }
        return String(format: NSLocalizedString("plus.plan.monthly_equiv", comment: ""), equiv)
    }

    /// 永久副行：取到的价低于常规价时“限时价 · 原价 <价>”（价带删除线），
    /// 否则“一次买断”；颜色不写进属性串里，走 label 当前色（选中深橙／未选灰）。
    private func updateLifetimeSub(product: Product) {
        guard let subLabel = planCardSubLabels[.lifetime] else { return }
        let selected = selectedPlan == .lifetime
        if product.price < Self.regularLifetimePrice {
            let text = String(format: NSLocalizedString("plus.plan.lifetime_limited", comment: ""), product.displayPrice)
            let attributed = NSMutableAttributedString(string: text, attributes: [.font: BearyDynamicType.plusNoteFont()])
            if let range = text.range(of: product.displayPrice) {
                attributed.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: NSRange(range, in: text))
            }
            subLabel.attributedText = attributed
        } else {
            subLabel.attributedText = nil
            subLabel.text = NSLocalizedString("plus.plan.one_time", comment: "")
        }
        subLabel.textColor = selected ? BearyColors.deepOrangeText : BearyColors.gray
    }

    /// 三张卡的价格＋副行（取自 StoreKit 商品，商品未拉到时留空、不写死价格）。
    private func updatePlanCards() {
        guard !planCardButtons.isEmpty else { return }
        for plan in BearyPlusProduct.allCases {
            guard let priceLabel = planCardPriceLabels[plan], let subLabel = planCardSubLabels[plan] else { continue }
            guard let product = BearyPlusStore.shared.product(for: plan) else {
                priceLabel.attributedText = nil
                subLabel.text = nil
                continue
            }
            switch plan {
            case .monthly:
                priceLabel.attributedText = planPriceAttributed(main: product.displayPrice, suffix: NSLocalizedString("plus.plan.per_month", comment: ""))
                subLabel.text = NSLocalizedString("plus.plan.auto_renew", comment: "")
            case .yearly:
                if let intro = product.subscription?.introductoryOffer {
                    priceLabel.attributedText = planPriceAttributed(main: intro.displayPrice, suffix: " " + NSLocalizedString("plus.plan.first_year", comment: ""))
                } else {
                    priceLabel.attributedText = planPriceAttributed(main: product.displayPrice, suffix: NSLocalizedString("plus.plan.per_year", comment: ""))
                }
                subLabel.text = yearlySubText(product: product)
            case .lifetime:
                priceLabel.attributedText = planPriceAttributed(main: product.displayPrice, suffix: "")
                updateLifetimeSub(product: product)
            }
        }
        applyPlanCardSelection()
    }

    /// CTA 下的价格行（A 方向）：跟选中套餐变；已开通只留取消提示；
    /// 商品未拉到时先留取消提示（与旧版初始态一致）。
    private func updatePriceNote() {
        let cancelNote = NSLocalizedString("plus.cancel_note", comment: "")
        guard !isPlusValue, let product = BearyPlusStore.shared.product(for: selectedPlan) else {
            priceNoteLabel.text = cancelNote
            return
        }
        let planName = NSLocalizedString(planNameKey(selectedPlan), comment: "")
        switch selectedPlan {
        case .monthly:
            let price = planName + " " + product.displayPrice
            priceNoteLabel.text = String(format: NSLocalizedString("plus.cta.note_renew", comment: ""), price)
        case .yearly:
            if let intro = product.subscription?.introductoryOffer {
                let price = planName + NSLocalizedString("plus.plan.first_year", comment: "") + " " + intro.displayPrice
                priceNoteLabel.text = String(format: NSLocalizedString("plus.cta.note_renew", comment: ""), price)
            } else {
                let price = planName + " " + product.displayPrice
                priceNoteLabel.text = String(format: NSLocalizedString("plus.cta.note_renew", comment: ""), price)
            }
        case .lifetime:
            let price = planName + " " + product.displayPrice
            priceNoteLabel.text = String(format: NSLocalizedString("plus.cta.note_one_time", comment: ""), price)
        }
    }

    // MARK: - 免费永久（早鸟 0 元内购，2026-11-30）

    /// 套餐卡下的“免费领取”行：不占套餐卡位、不改三档行为；商品在售
    /// 才显（ASC 下架后 StoreKit 不返回，行自动消失，不写日期逻辑）。
    private var freeLifetimeWrap: UIView?
    private var freeLifetimeButton: UIButton?

    private func buildFreeLifetimeRow() {
        // 已开通不领；未开通才建行，商品未拉到时先藏着、拉到才显。
        guard !isPlusValue else { return }
        let wrap = UIView()
        wrap.translatesAutoresizingMaskIntoConstraints = false
        let button = UIButton(type: .custom)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.setTitle(NSLocalizedString("plus.free_lifetime.claim", comment: ""), for: .normal)
        button.setTitleColor(BearyColors.ink, for: .normal)
        button.titleLabel?.font = BearyDynamicType.buttonFont()
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.layer.borderWidth = 1
        button.layer.borderColor = BearyColors.line.cgColor
        button.layer.cornerRadius = BearyCorners.single
        button.backgroundColor = .clear
        button.addTarget(self, action: #selector(freeLifetimeButtonTapped), for: .touchUpInside)
        button.bearyAddPressFeedback()
        wrap.addSubview(button)
        NSLayoutConstraint.activate([
            button.topAnchor.constraint(equalTo: wrap.topAnchor, constant: BearySpace.md),
            button.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: BearySpace.lg),
            button.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -BearySpace.lg),
            button.heightAnchor.constraint(equalToConstant: 48),
            button.bottomAnchor.constraint(equalTo: wrap.bottomAnchor),
        ])
        wrap.isHidden = true
        freeLifetimeWrap = wrap
        freeLifetimeButton = button
        contentStack.addArrangedSubview(wrap)
    }

    private func updateFreeLifetimeRow() {
        guard let wrap = freeLifetimeWrap else { return }
        wrap.isHidden = isPlusValue || BearyPlusStore.shared.freeLifetimeProduct() == nil
    }

    /// 点按即走同款购买流程（系统支付 → 服务端验单 → 通过解锁）；
    /// 商品还没拉到时先拉一次，拉不到给明确反馈，不静默。
    @objc private func freeLifetimeButtonTapped() {
        guard !isPurchasing, !isPlusValue else { return }
        guard let product = BearyPlusStore.shared.freeLifetimeProduct() else {
            isPurchasing = true
            applyMainButtonState()
            BearyPlusStore.shared.loadProducts { [weak self] result in
                guard let self = self else { return }
                self.isPurchasing = false
                self.applyMainButtonState()
                self.updateFreeLifetimeRow()
                switch result {
                case .success(let products):
                    if let product = products.first(where: { $0.id == BearyPlusStore.freeLifetimeProductID }) {
                        self.startPurchase(product)
                    } else {
                        self.showPurchaseToast(key: "plus.purchase.products_unavailable")
                    }
                case .failure:
                    self.showPurchaseToast(key: "plus.purchase.products_unavailable")
                }
            }
            return
        }
        startPurchase(product)
    }

    // MARK: - 权益卡（A 方向：灰底卡 3×2＋“全部 11 项权益”入口）

    /// 权益区两块视图（标题行＋灰底卡）：服务端刷新时按原位重建用。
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
        let sectionWrap = UIView()
        sectionWrap.translatesAutoresizingMaskIntoConstraints = false
        let sectionLabel = UILabel()
        sectionLabel.translatesAutoresizingMaskIntoConstraints = false
        sectionLabel.font = BearyDynamicType.secondaryFont()
        sectionLabel.adjustsFontForContentSizeCategory = true
        sectionLabel.textColor = BearyColors.gray
        sectionLabel.text = NSLocalizedString("plus.benefits.section", comment: "")
        sectionWrap.addSubview(sectionLabel)
        NSLayoutConstraint.activate([
            sectionLabel.topAnchor.constraint(equalTo: sectionWrap.topAnchor, constant: 20),
            sectionLabel.leadingAnchor.constraint(equalTo: sectionWrap.leadingAnchor, constant: 16),
            sectionLabel.trailingAnchor.constraint(equalTo: sectionWrap.trailingAnchor, constant: -16),
            sectionLabel.bottomAnchor.constraint(equalTo: sectionWrap.bottomAnchor, constant: -8),
        ])
        // 灰底权益卡：3×2 图标＋名，下接“全部 N 项权益”入口行（服务端可配）。
        let card = UIStackView()
        card.translatesAutoresizingMaskIntoConstraints = false
        card.axis = .vertical
        card.spacing = 0
        card.alignment = .fill
        card.backgroundColor = BearyColors.surface1
        card.layer.cornerRadius = BearyCorners.single
        card.clipsToBounds = true

        let gridContainer = UIView()
        gridContainer.translatesAutoresizingMaskIntoConstraints = false
        let grid = UIStackView()
        grid.translatesAutoresizingMaskIntoConstraints = false
        grid.axis = .vertical
        grid.spacing = BearySpace.md
        grid.alignment = .fill
        // 取可见权益前 6 条；不足 6 条有几条画几条，全隐藏时整区不建。
        let visibleBenefits = Array(BearyPlusBenefitsStore.shared.visibleBenefits.prefix(6))
        guard !visibleBenefits.isEmpty else { return }
        let firstRowItems = Array(visibleBenefits.prefix(3)).map { (icon: $0.icon, name: $0.title) }
        let secondRowItems = Array(visibleBenefits.dropFirst(3).prefix(3)).map { (icon: $0.icon, name: $0.title) }
        grid.addArrangedSubview(benefitGridRow(items: firstRowItems))
        if !secondRowItems.isEmpty {
            grid.addArrangedSubview(benefitGridRow(items: secondRowItems))
        }
        gridContainer.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: gridContainer.topAnchor, constant: 14),
            grid.leadingAnchor.constraint(equalTo: gridContainer.leadingAnchor, constant: BearySpace.sm),
            grid.trailingAnchor.constraint(equalTo: gridContainer.trailingAnchor, constant: -BearySpace.sm),
            grid.bottomAnchor.constraint(equalTo: gridContainer.bottomAnchor, constant: -BearySpace.md),
        ])
        card.addArrangedSubview(gridContainer)
        card.addArrangedSubview(hairline())
        card.addArrangedSubview(benefitsEntryRow())

        let cardWrap = UIView()
        cardWrap.translatesAutoresizingMaskIntoConstraints = false
        cardWrap.addSubview(card)
        NSLayoutConstraint.activate([
            card.topAnchor.constraint(equalTo: cardWrap.topAnchor),
            card.leadingAnchor.constraint(equalTo: cardWrap.leadingAnchor, constant: BearySpace.lg),
            card.trailingAnchor.constraint(equalTo: cardWrap.trailingAnchor, constant: -BearySpace.lg),
            card.bottomAnchor.constraint(equalTo: cardWrap.bottomAnchor),
        ])
        if let insertIndex {
            contentStack.insertArrangedSubview(sectionWrap, at: insertIndex)
            contentStack.insertArrangedSubview(cardWrap, at: insertIndex + 1)
        } else {
            contentStack.addArrangedSubview(sectionWrap)
            contentStack.addArrangedSubview(cardWrap)
        }
        benefitSectionViews = [sectionWrap, cardWrap]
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
        return row
    }

    private func benefitGridItem(icon: String, name: String) -> UIView {
        let item = UIStackView()
        item.translatesAutoresizingMaskIntoConstraints = false
        item.axis = .vertical
        item.spacing = BearySpace.xs
        item.alignment = .center
        // 图标取不到（admin 填错名）时退到 icon_star，不留空位。
        let iconView = UIImageView(image: BearyIconImages.image(named: icon, pointSize: 24) ?? BearyIconImages.image(named: "icon_star", pointSize: 24))
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.tintColor = BearyColors.ink
        iconView.contentMode = .scaleAspectFit
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 24),
            iconView.heightAnchor.constraint(equalToConstant: 24),
        ])
        let nameLabel = UILabel()
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.font = BearyDynamicType.captionFont()
        nameLabel.adjustsFontForContentSizeCategory = true
        nameLabel.textColor = BearyColors.ink
        nameLabel.textAlignment = .center
        nameLabel.numberOfLines = 0
        nameLabel.text = name
        item.addArrangedSubview(iconView)
        item.addArrangedSubview(nameLabel)
        return item
    }

    private func benefitsEntryRow() -> UIView {
        let content = UIView()
        content.translatesAutoresizingMaskIntoConstraints = false
        let row = UIStackView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.axis = .horizontal
        row.spacing = BearySpace.sm
        row.alignment = .center
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = BearyDynamicType.buttonCompactFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.ink
        label.text = String(format: NSLocalizedString("plus.benefits.all_count", comment: ""), BearyPlusBenefitsStore.shared.visibleBenefits.count)
        let spacer = UIView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        let chevron = UIImageView(image: BearyIconImages.image(named: "icon_chevron_right", pointSize: 16))
        chevron.translatesAutoresizingMaskIntoConstraints = false
        chevron.tintColor = BearyColors.ink
        chevron.contentMode = .scaleAspectFit
        NSLayoutConstraint.activate([
            chevron.widthAnchor.constraint(equalToConstant: 16),
            chevron.heightAnchor.constraint(equalToConstant: 16),
        ])
        row.addArrangedSubview(label)
        row.addArrangedSubview(spacer)
        row.addArrangedSubview(chevron)
        content.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: content.topAnchor, constant: BearySpace.md),
            row.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: BearySpace.lg),
            row.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -BearySpace.lg),
            row.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -BearySpace.md),
        ])
        let button = UIButton(type: .custom)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.addTarget(self, action: #selector(benefitsEntryTapped), for: .touchUpInside)
        button.bearyAddPressFeedback()
        return tappableRow(content: content, button: button)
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

    private func buildInviteRow() {
        // 远程开关：invite 关掉时不建“免费得 Plus”行（邀请入口隐藏）；点按拦截仍在 inviteButtonTapped 兜底。
        guard !BearyForceUpdateCenter.shared.isFeatureDisabled(.invite) else { return }
        let gap = UIView()
        gap.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            gap.heightAnchor.constraint(equalToConstant: 12),
        ])
        contentStack.addArrangedSubview(gap)

        let row = UIView()
        row.translatesAutoresizingMaskIntoConstraints = false
        let topLine = hairline()
        row.addSubview(topLine)
        let titleLabelValue = UILabel()
        titleLabelValue.translatesAutoresizingMaskIntoConstraints = false
        titleLabelValue.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 16, weight: .bold))
        titleLabelValue.adjustsFontForContentSizeCategory = true
        titleLabelValue.textColor = BearyColors.ink
        titleLabelValue.numberOfLines = 0
        titleLabelValue.text = NSLocalizedString("plus.invite.title", comment: "")
        row.addSubview(titleLabelValue)
        let descLabel = UILabel()
        descLabel.translatesAutoresizingMaskIntoConstraints = false
        descLabel.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 13))
        descLabel.adjustsFontForContentSizeCategory = true
        descLabel.textColor = BearyColors.gray
        descLabel.numberOfLines = 0
        descLabel.text = NSLocalizedString("plus.invite.desc", comment: "")
        row.addSubview(descLabel)
        let inviteButton = UIButton(type: .custom)
        inviteButton.translatesAutoresizingMaskIntoConstraints = false
        inviteButton.setTitle("去邀请", for: .normal)
        inviteButton.setTitleColor(BearyColors.ink, for: .normal)
        inviteButton.titleLabel?.font = BearyDynamicType.smallSemiboldFont()
        inviteButton.titleLabel?.adjustsFontForContentSizeCategory = true
        inviteButton.setContentHuggingPriority(.required, for: .horizontal)
        inviteButton.addTarget(self, action: #selector(inviteButtonTapped), for: .touchUpInside)
        inviteButton.bearyAddPressFeedback()
        row.addSubview(inviteButton)
        let bottomLine = hairline()
        row.addSubview(bottomLine)
        NSLayoutConstraint.activate([
            topLine.topAnchor.constraint(equalTo: row.topAnchor),
            topLine.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            topLine.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            titleLabelValue.topAnchor.constraint(equalTo: row.topAnchor, constant: 16),
            titleLabelValue.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 16),
            descLabel.topAnchor.constraint(equalTo: titleLabelValue.bottomAnchor, constant: 4),
            descLabel.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 16),
            descLabel.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -16),
            inviteButton.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            inviteButton.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -16),
            inviteButton.leadingAnchor.constraint(greaterThanOrEqualTo: titleLabelValue.trailingAnchor, constant: 12),
            inviteButton.leadingAnchor.constraint(greaterThanOrEqualTo: descLabel.trailingAnchor, constant: 12),
            inviteButton.heightAnchor.constraint(equalToConstant: 44),
            bottomLine.bottomAnchor.constraint(equalTo: row.bottomAnchor),
            bottomLine.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            bottomLine.trailingAnchor.constraint(equalTo: row.trailingAnchor),
        ])
        contentStack.addArrangedSubview(row)
    }

    // MARK: - 来源明细（A 方向：折叠摘要行＋就地展开，2026-11-19 七组版）
    /// 内测限免、专属会员、其他发放记录统一列出；行格式与
    /// 原来源明细页同款（当前状态／专属会员／内测限免行 +
    /// 来源名 15 墨 + 「日期 · +N 天」13 灰、空态「暂无发放记录」、
    /// 失败态「加载失败」+ 重试）。数据优先接设置页同一份在途结果（A2），
    /// 未拉到时本页自己拉一次。默认只显摘要行，点按就地展开明细。
    private let grantsSectionView = UIView()
    private var grantsStack: UIStackView?
    private var plusDetail: BearyPlusDetailResponse?
    private var grantsLoadFailed = false
    private var isRetryingGrants = false
    private var grantsRetryGeneration = 0
    private var isGrantsDetailExpanded = false

    private func buildGrantsSection() {
        grantsSectionView.translatesAutoresizingMaskIntoConstraints = false
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 0
        stack.alignment = .fill
        grantsSectionView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: grantsSectionView.topAnchor),
            stack.leadingAnchor.constraint(equalTo: grantsSectionView.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: grantsSectionView.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: grantsSectionView.bottomAnchor),
        ])
        grantsStack = stack
        contentStack.addArrangedSubview(grantsSectionView)
        renderGrantsSection()
        loadGrantsSection()
    }

    private func loadGrantsSection() {
        if let sharedLoad = sharedLoad {
            // A2：接设置页同会话在途结果——在途则等同一份回包，已取到
            // 则直接用缓存；失败则走失败态。回包已在主线程（见 loader）。
            sharedLoad.load { [weak self] result in
                guard let self = self else { return }
                switch result {
                case .success(let detail):
                    self.plusDetail = detail
                    self.grantsLoadFailed = false
                case .failure:
                    self.grantsLoadFailed = true
                }
                self.renderGrantsSection()
            }
        } else {
            BearyAPI.shared.fetchPlusDetail { [weak self] result in
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    switch result {
                    case .success(let detail):
                        self.plusDetail = detail
                        self.grantsLoadFailed = false
                    case .failure(let error):
                        if case .cancelled = error { return }
                        self.grantsLoadFailed = true
                    }
                    self.renderGrantsSection()
                }
            }
        }
    }

    /// 设置页 fillPlusDetail 同款状态文案。
    private static func grantsStatusText(detail: BearyPlusDetailResponse) -> String {
        let now = Int(Date().timeIntervalSince1970 * 1000)
        if detail.permanent == true { return "Plus 会员 · 永久" }
        if let effective = detail.effectiveUntil, effective > now {
            return "Plus 会员 · 至 " + BearyAccountText.dateString(ms: effective)
        }
        return "普通用户"
    }

    /// 来源明细页同款专属会员文案。
    private static func grantsPersonalText(detail: BearyPlusDetailResponse) -> String {
        let now = Int(Date().timeIntervalSince1970 * 1000)
        let personal = detail.personalUntil ?? 0
        let freeUntil = detail.freeUntil ?? 0
        if detail.permanent == true { return "永久会员" }
        if personal > now {
            var text = "至 " + BearyAccountText.dateString(ms: personal)
            if freeUntil > 0 && personal > freeUntil {
                text += " · 限免结束后保留 \((personal - freeUntil) / 86400000) 天"
            } else if freeUntil > now {
                text += " · 与限免期重叠"
            }
            return text
        }
        return NSLocalizedString("plus.grants.personal_none", comment: "")
    }

    /// 内测限免行文案（旧设置页 Plus 组同款）。
    private static func grantsFreeText(detail: BearyPlusDetailResponse) -> String {
        let now = Int(Date().timeIntervalSince1970 * 1000)
        let freeUntil = detail.freeUntil ?? 0
        if freeUntil > now {
            return "全体内测用户免费 · 至 " + BearyAccountText.dateString(ms: freeUntil)
        }
        return "已结束 · " + BearyAccountText.dateString(ms: freeUntil) + " 到期"
    }

    /// 摘要行右文案：加载中／加载失败／已加载（状态 · 记录数）。
    private func grantsSummaryText() -> String {
        if plusDetail == nil && !grantsLoadFailed {
            return NSLocalizedString("plus.grants.loading", comment: "")
        }
        if grantsLoadFailed {
            return NSLocalizedString("plus.grants.failed", comment: "")
        }
        guard let detail = plusDetail else {
            return NSLocalizedString("plus.grants.loading", comment: "")
        }
        let status = Self.grantsStatusText(detail: detail)
        let grants = detail.grants ?? []
        let records = grants.isEmpty
            ? NSLocalizedString("plus.grants.empty", comment: "")
            : String(format: NSLocalizedString("plus.grants.count", comment: ""), grants.count)
        return status + " · " + records
    }

    private func renderGrantsSection() {
        guard let stack = grantsStack else { return }
        for view in stack.arrangedSubviews {
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        // 摘要行（默认折叠）：左“来源明细”，右状态＋记录数＋右箭头；
        // 展开时箭头朝下。点按展开／收起明细，失败态点按即重试。
        let content = UIView()
        content.translatesAutoresizingMaskIntoConstraints = false
        let row = UIStackView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.axis = .horizontal
        row.spacing = BearySpace.md
        row.alignment = .center
        let titleLabel = UILabel()
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = BearyDynamicType.smallBodyFont()
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.ink
        titleLabel.numberOfLines = 0
        titleLabel.text = NSLocalizedString("plus.grants.title", comment: "")
        titleLabel.setContentHuggingPriority(.required, for: .horizontal)
        let summaryLabel = UILabel()
        summaryLabel.translatesAutoresizingMaskIntoConstraints = false
        summaryLabel.font = BearyDynamicType.secondaryFont()
        summaryLabel.adjustsFontForContentSizeCategory = true
        summaryLabel.textColor = BearyColors.gray
        summaryLabel.textAlignment = .right
        summaryLabel.numberOfLines = 0
        summaryLabel.text = grantsSummaryText()
        let chevron = UIImageView(image: BearyIconImages.image(named: "icon_chevron_right", pointSize: 14))
        chevron.translatesAutoresizingMaskIntoConstraints = false
        chevron.tintColor = BearyColors.gray
        chevron.contentMode = .scaleAspectFit
        chevron.transform = isGrantsDetailExpanded ? CGAffineTransform(rotationAngle: .pi / 2) : .identity
        NSLayoutConstraint.activate([
            chevron.widthAnchor.constraint(equalToConstant: 14),
            chevron.heightAnchor.constraint(equalToConstant: 14),
        ])
        row.addArrangedSubview(titleLabel)
        row.addArrangedSubview(summaryLabel)
        row.addArrangedSubview(chevron)
        content.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: content.topAnchor),
            row.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            row.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        let button = UIButton(type: .custom)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.addTarget(self, action: #selector(grantsSummaryTapped), for: .touchUpInside)
        button.bearyAddPressFeedback()
        stack.addArrangedSubview(plusRowWrap(content: tappableRow(content: content, button: button), isLast: !isGrantsDetailExpanded))
        guard isGrantsDetailExpanded else { return }
        if plusDetail == nil && !grantsLoadFailed {
            // 拉取进行中：先显加载行，不闪空态（回包后重绘）。
            let spinner = BearyRefreshIconView()
            spinner.image = BearyIconImages.image(named: "icon_refresh", pointSize: 20)
            spinner.startSpinning()
            let loadingLabel = UILabel()
            loadingLabel.translatesAutoresizingMaskIntoConstraints = false
            loadingLabel.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 14))
            loadingLabel.adjustsFontForContentSizeCategory = true
            loadingLabel.textColor = BearyColors.gray
            loadingLabel.text = "加载中…"
            let loadingRow = UIStackView(arrangedSubviews: [spinner, loadingLabel])
            loadingRow.axis = .horizontal
            loadingRow.spacing = 8
            loadingRow.alignment = .center
            stack.addArrangedSubview(plusRowWrap(content: loadingRow, isLast: true))
        } else if grantsLoadFailed {
            let failedLabel = UILabel()
            failedLabel.translatesAutoresizingMaskIntoConstraints = false
            failedLabel.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 14))
            failedLabel.adjustsFontForContentSizeCategory = true
            failedLabel.textColor = BearyColors.gray
            failedLabel.text = "加载失败"
            let retryButton = BearyButton.retryInline()
            retryButton.addTarget(self, action: #selector(grantsRetryTapped), for: .touchUpInside)
            retryButton.bearyAddPressFeedback()
            let failedStack = UIStackView(arrangedSubviews: [failedLabel, retryButton])
            failedStack.axis = .vertical
            failedStack.spacing = 8
            failedStack.alignment = .leading
            stack.addArrangedSubview(plusRowWrap(content: failedStack, isLast: true))
        } else if let detail = plusDetail {
            var contents: [UIView] = []
            contents.append(grantsStatusContent(title: "专属会员", detail: Self.grantsPersonalText(detail: detail)))
            if (detail.freeUntil ?? 0) > 0 {
                contents.append(grantsStatusContent(title: "内测限免", detail: Self.grantsFreeText(detail: detail)))
            }
            let grants = detail.grants ?? []
            if grants.isEmpty {
                let emptyLabel = UILabel()
                emptyLabel.translatesAutoresizingMaskIntoConstraints = false
                emptyLabel.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 14))
                emptyLabel.adjustsFontForContentSizeCategory = true
                emptyLabel.textColor = BearyColors.gray
                emptyLabel.numberOfLines = 0
                emptyLabel.text = "暂无发放记录"
                contents.append(emptyLabel)
            } else {
                for grant in grants {
                    let nameLabel = UILabel()
                    nameLabel.translatesAutoresizingMaskIntoConstraints = false
                    nameLabel.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 15))
                    nameLabel.adjustsFontForContentSizeCategory = true
                    nameLabel.textColor = BearyColors.ink
                    nameLabel.numberOfLines = 0
                    nameLabel.text = BearyAccountText.grantSourceName(grant.source)
                    let detailLabel = UILabel()
                    detailLabel.translatesAutoresizingMaskIntoConstraints = false
                    detailLabel.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 13))
                    detailLabel.adjustsFontForContentSizeCategory = true
                    detailLabel.textColor = BearyColors.gray
                    detailLabel.numberOfLines = 0
                    detailLabel.text = BearyAccountText.dateString(ms: grant.createdAt) + " · " + BearyAccountText.grantValueText(days: grant.days)
                    let rowStack = UIStackView(arrangedSubviews: [nameLabel, detailLabel])
                    rowStack.axis = .vertical
                    rowStack.spacing = 4
                    contents.append(rowStack)
                }
            }
            for (index, content) in contents.enumerated() {
                stack.addArrangedSubview(plusRowWrap(content: content, isLast: index == contents.count - 1))
            }
        }
    }

    /// 状态行内容（标题 15 墨左、文案 14 灰右，来源明细页同款）。
    private func grantsStatusContent(title: String, detail: String) -> UIView {
        let titleLabel = UILabel()
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 15))
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.ink
        titleLabel.numberOfLines = 0
        titleLabel.text = title
        titleLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        let detailLabel = UILabel()
        detailLabel.translatesAutoresizingMaskIntoConstraints = false
        detailLabel.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 14))
        detailLabel.adjustsFontForContentSizeCategory = true
        detailLabel.textColor = BearyColors.gray
        detailLabel.numberOfLines = 0
        detailLabel.textAlignment = .right
        detailLabel.text = detail
        let row = UIStackView(arrangedSubviews: [titleLabel, detailLabel])
        row.axis = .horizontal
        row.spacing = 12
        row.alignment = .center
        return row
    }

    /// Plus 页行包容器（顶细线、上下各 14、左右 16，末行补底细线）：
    /// 权益行与来源明细行共用，内容视图作参数。
    private func plusRowWrap(content: UIView, isLast: Bool) -> UIView {
        let row = UIView()
        row.translatesAutoresizingMaskIntoConstraints = false
        let topLine = hairline()
        row.addSubview(topLine)
        content.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(content)
        var constraints: [NSLayoutConstraint] = [
            topLine.topAnchor.constraint(equalTo: row.topAnchor),
            topLine.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            topLine.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            content.topAnchor.constraint(equalTo: row.topAnchor, constant: 14),
            content.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 16),
            content.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -16),
            content.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -14),
        ]
        if isLast {
            let bottomLine = hairline()
            row.addSubview(bottomLine)
            constraints.append(contentsOf: [
                bottomLine.bottomAnchor.constraint(equalTo: row.bottomAnchor),
                bottomLine.leadingAnchor.constraint(equalTo: row.leadingAnchor),
                bottomLine.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            ])
        }
        NSLayoutConstraint.activate(constraints)
        return row
    }

    @objc private func grantsSummaryTapped() {
        // 加载失败时点按即重试（与失败行重试按钮同款逻辑）；否则展开／收起明细。
        if grantsLoadFailed {
            grantsRetryTapped()
            return
        }
        isGrantsDetailExpanded.toggle()
        renderGrantsSection()
    }

    @objc private func grantsRetryTapped() {
        // 109：同会员来源明细页——在途重试直接忽略，先 render 加载态，
        // 回包后恢复。
        guard !isRetryingGrants else { return }
        isRetryingGrants = true
        grantsRetryGeneration += 1
        let gen = grantsRetryGeneration
        plusDetail = nil
        grantsLoadFailed = false
        renderGrantsSection()
        BearyAPI.shared.fetchPlusDetail { [weak self] result in
            DispatchQueue.main.async {
                // 先解锁再判代次：成功/失败/过期回包一律解锁，不留死锁。
                self?.isRetryingGrants = false
                guard let self = self, self.grantsRetryGeneration == gen else { return }
                switch result {
                case .success(let detail):
                    self.plusDetail = detail
                    self.grantsLoadFailed = false
                case .failure:
                    self.grantsLoadFailed = true
                }
                self.renderGrantsSection()
            }
        }
    }

    // MARK: - 升级入口（只对包月订阅用户显示）

    private var upgradeRowView: UIView?
    private var upgradePriceLabel: UILabel?
    private var currentSubscriptionPlan: BearyPlusProduct?

    private func buildUpgradeRow() {
        let content = UIView()
        content.translatesAutoresizingMaskIntoConstraints = false
        let row = UIStackView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.axis = .horizontal
        row.spacing = BearySpace.md
        row.alignment = .center
        let titleLabel = UILabel()
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = BearyDynamicType.cardTitleFont()
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.ink
        titleLabel.numberOfLines = 0
        titleLabel.text = NSLocalizedString("plus.upgrade.title", comment: "")
        titleLabel.setContentHuggingPriority(.required, for: .horizontal)
        let priceLabel = UILabel()
        priceLabel.translatesAutoresizingMaskIntoConstraints = false
        priceLabel.font = BearyDynamicType.smallSemiboldFont()
        priceLabel.adjustsFontForContentSizeCategory = true
        priceLabel.textColor = BearyColors.ink
        priceLabel.textAlignment = .right
        priceLabel.numberOfLines = 0
        let chevron = UIImageView(image: BearyIconImages.image(named: "icon_chevron_right", pointSize: 14))
        chevron.translatesAutoresizingMaskIntoConstraints = false
        chevron.tintColor = BearyColors.ink
        chevron.contentMode = .scaleAspectFit
        NSLayoutConstraint.activate([
            chevron.widthAnchor.constraint(equalToConstant: 14),
            chevron.heightAnchor.constraint(equalToConstant: 14),
        ])
        row.addArrangedSubview(titleLabel)
        row.addArrangedSubview(priceLabel)
        row.addArrangedSubview(chevron)
        content.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: content.topAnchor),
            row.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            row.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        let button = UIButton(type: .custom)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.addTarget(self, action: #selector(upgradeTapped), for: .touchUpInside)
        button.bearyAddPressFeedback()
        let rowView = plusRowWrap(content: tappableRow(content: content, button: button), isLast: true)
        rowView.isHidden = true
        upgradePriceLabel = priceLabel
        upgradeRowView = rowView
        contentStack.addArrangedSubview(rowView)
    }

    private func renderUpgradeRow() {
        guard let rowView = upgradeRowView else { return }
        // 只对当前包月订阅用户显示；点按直接买包年（走现有购买流程）。
        let isMonthly = currentSubscriptionPlan == .monthly
        rowView.isHidden = !isMonthly
        guard isMonthly, let priceLabel = upgradePriceLabel else { return }
        if let product = BearyPlusStore.shared.product(for: .yearly) {
            if let intro = product.subscription?.introductoryOffer {
                priceLabel.text = String(format: NSLocalizedString("plus.upgrade.first_year", comment: ""), intro.displayPrice)
            } else {
                priceLabel.text = String(format: NSLocalizedString("plus.upgrade.per_year", comment: ""), product.displayPrice)
            }
        }
    }

    /// 当前订阅档（Transaction.currentEntitlements）：包月才显升级行；
    /// 包年／永久／无交易（免费期、邀请赠送）不显。包月与包年同时在期时
    /// 以包年为准（已升级的用户不该再看到升级行）。
    private func refreshCurrentSubscription() {
        Task { [weak self] in
            var plans: [BearyPlusProduct] = []
            for await result in Transaction.currentEntitlements {
                guard case .verified(let transaction) = result else { continue }
                if let plan = BearyPlusProduct.allCases.first(where: { $0.productID == transaction.productID }), plan != .lifetime {
                    plans.append(plan)
                }
            }
            let found: BearyPlusProduct? = plans.contains(.yearly) ? .yearly : plans.first
            await MainActor.run { [weak self] in
                self?.currentSubscriptionPlan = found
                self?.renderUpgradeRow()
            }
        }
    }

    @objc private func upgradeTapped() {
        // 包月升包年：直接买包年商品（与 CTA 同款购买流程；苹果规则下
        // 现有包月用户换档拿不到 intro offer，实际扣费以系统支付页为准，
        // 待服务端 promo offer 签名接上）。
        guard !isPurchasing, currentSubscriptionPlan == .monthly else { return }
        guard let product = BearyPlusStore.shared.product(for: .yearly) else {
            // 商品还没拉到：先拉一次，拉到再买；拉不到给明确反馈，不静默。
            isPurchasing = true
            applyMainButtonState()
            BearyPlusStore.shared.loadProducts { [weak self] result in
                guard let self = self else { return }
                self.isPurchasing = false
                self.applyMainButtonState()
                switch result {
                case .success(let products):
                    if let product = products.first(where: { $0.id == BearyPlusProduct.yearly.productID }) {
                        self.startPurchase(product)
                    } else {
                        self.showPurchaseToast(key: "plus.purchase.products_unavailable")
                    }
                case .failure:
                    self.showPurchaseToast(key: "plus.purchase.products_unavailable")
                }
            }
            return
        }
        startPurchase(product)
    }

    private func buildFoot() {
        // 吸底占位：内容不足一屏时撑开，把按钮沉底；内容超一屏时压为 0、跟内容走。
        let spacer = UIView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.setContentHuggingPriority(.defaultLow, for: .vertical)
        spacer.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        contentStack.addArrangedSubview(spacer)

        // 页尾 CTA：未开通是购买入口“开通 Plus”（点后进系统支付页）；
        // 已开通按 v32 定版置灰“已开通 ✓”（不可点）。CTA 下是跟套餐变的
        // 价格行；再下一行是恢复购买 · 使用条款 · 隐私政策（同一行，
        // 恢复隐藏时首个分隔符一并隐藏）；页尾顶有细线。
        let foot = UIView()
        foot.translatesAutoresizingMaskIntoConstraints = false
        let topLine = hairline()
        foot.addSubview(topLine)
        foot.addSubview(mainButton)
        foot.addSubview(priceNoteLabel)
        foot.addSubview(legalLinksRow)
        applyMainButtonState()
        NSLayoutConstraint.activate([
            topLine.topAnchor.constraint(equalTo: foot.topAnchor),
            topLine.leadingAnchor.constraint(equalTo: foot.leadingAnchor),
            topLine.trailingAnchor.constraint(equalTo: foot.trailingAnchor),
            mainButton.topAnchor.constraint(equalTo: foot.topAnchor, constant: 12),
            mainButton.leadingAnchor.constraint(equalTo: foot.leadingAnchor, constant: 16),
            mainButton.trailingAnchor.constraint(equalTo: foot.trailingAnchor, constant: -16),
            mainButton.heightAnchor.constraint(equalToConstant: 48),
            priceNoteLabel.topAnchor.constraint(equalTo: mainButton.bottomAnchor, constant: 10),
            priceNoteLabel.centerXAnchor.constraint(equalTo: foot.centerXAnchor),
            priceNoteLabel.leadingAnchor.constraint(greaterThanOrEqualTo: foot.leadingAnchor, constant: 16),
            priceNoteLabel.trailingAnchor.constraint(equalTo: foot.trailingAnchor, constant: -16),
            legalLinksRow.topAnchor.constraint(equalTo: priceNoteLabel.bottomAnchor, constant: 8),
            legalLinksRow.centerXAnchor.constraint(equalTo: foot.centerXAnchor),
            legalLinksRow.bottomAnchor.constraint(equalTo: foot.bottomAnchor, constant: -30),
        ])
        contentStack.addArrangedSubview(foot)
    }

    // MARK: - 内购（StoreKit 2，2026-11-25）

    private var isPurchasing = false
    private var isRestoring = false
    private var unlockGlowView: UIView?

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

    private let restoreSeparator: UILabel = {
        let separator = UILabel()
        separator.translatesAutoresizingMaskIntoConstraints = false
        separator.font = BearyDynamicType.captionFont()
        separator.adjustsFontForContentSizeCategory = true
        separator.textColor = BearyColors.gray
        separator.text = "·"
        return separator
    }()

    private let legalSeparator: UILabel = {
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
    /// 恢复购买与两段法律链接在同一行；已开通时恢复与首个分隔符一并隐藏。
    private lazy var legalTermsButton: UIButton = {
        let buttonValue = UIButton(type: .system)
        buttonValue.translatesAutoresizingMaskIntoConstraints = false
        buttonValue.setTitle(NSLocalizedString("plus.legal_terms", comment: ""), for: .normal)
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
        let row = UIStackView(arrangedSubviews: [restoreButton, restoreSeparator, legalTermsButton, legalSeparator, legalPrivacyButton])
        row.translatesAutoresizingMaskIntoConstraints = false
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = BearySpace.sm
        return row
    }()

    private func applyMainButtonState() {
        if isPlusValue {
            mainButton.setTitle(NSLocalizedString("plus.cta.subscribed", comment: ""), for: .normal)
            mainButton.setTitleColor(BearyColors.disabledCTAButtonText, for: .normal)
            mainButton.backgroundColor = BearyColors.disabledCTAButtonBackground
            mainButton.isEnabled = false
        } else {
            mainButton.setTitle(NSLocalizedString("plus.cta.subscribe", comment: ""), for: .normal)
            mainButton.setTitleColor(BearyColors.bg, for: .normal)
            mainButton.backgroundColor = BearyColors.ink
            mainButton.isEnabled = !isPurchasing
        }
        restoreButton.isHidden = isPlusValue
        restoreSeparator.isHidden = isPlusValue
        freeLifetimeButton?.isEnabled = !isPurchasing
    }

    /// 进页先拉商品，点 CTA／升级行时大概率已就绪；拉不到购买时再拉一次。
    /// 拉到后刷新套餐卡价格、CTA 价格行与升级行价格（复用本页已有的商品
    /// 加载路径，不另起一套）。
    private func preloadProducts() {
        BearyPlusStore.shared.loadProducts { [weak self] _ in
            self?.updatePlanCards()
            self?.updatePriceNote()
            self?.updateFreeLifetimeRow()
            self?.renderUpgradeRow()
        }
    }

    @objc private func purchaseButtonTapped() {
        guard !isPurchasing, !isPlusValue else { return }
        guard let product = BearyPlusStore.shared.product(for: selectedPlan) else {
            // 商品还没拉到：先拉一次，拉到再买；拉不到给明确反馈，不静默。
            isPurchasing = true
            applyMainButtonState()
            BearyPlusStore.shared.loadProducts { [weak self] result in
                guard let self = self else { return }
                self.isPurchasing = false
                self.applyMainButtonState()
                switch result {
                case .success(let products):
                    if let product = products.first(where: { $0.id == self.selectedPlan.productID }) {
                        self.startPurchase(product)
                    } else {
                        self.showPurchaseToast(key: "plus.purchase.products_unavailable")
                    }
                case .failure:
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
        BearyPlusStore.shared.purchase(product) { [weak self] result in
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
        guard !isRestoring, !isPlusValue else { return }
        isRestoring = true
        BearyPlusStore.shared.restorePurchases { [weak self] result in
            guard let self = self else { return }
            self.isRestoring = false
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
        statusLabel.text = heroTitleText()
        plansWrap?.isHidden = true
        freeLifetimeWrap?.isHidden = true
        applyMainButtonState()
        updatePriceNote()
        // 刚买的包月用户随即看到升级行；刚升包年的随即藏起。
        refreshCurrentSubscription()
        // 来源明细重拉：新发放的内购记录（包月订阅／包年订阅／永久买断）随之出现。
        loadGrantsSection()
        playUnlockAnimation()
    }

    private func showPurchaseToast(key: String) {
        BearyToast.show(in: view, message: NSLocalizedString(key, comment: ""))
    }

    // MARK: - 解锁动效（v32 定版）

    /// 皇冠轻跳 .8s（终值 1.06）＋6 颗星 600ms 飘散＋橙色外发光 2.4s 呼吸；
    /// 减动效时直接落位，不播动画。
    private func playUnlockAnimation() {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        crownView.transform = .identity
        UIView.animate(withDuration: 0.8, delay: 0, usingSpringWithDamping: 0.55, initialSpringVelocity: 0, options: [], animations: { [weak self] in // beary-lint: allow（v32 定版 .8s，不在 BearyMotion 三档内）
            self?.crownView.transform = CGAffineTransform(scaleX: 1.06, y: 1.06)
        }, completion: nil)
        playUnlockStars()
        startUnlockGlow()
    }

    /// v32：6 颗 4 角星从皇冠处向上扇形飘散，600ms 后消失。
    private func playUnlockStars() {
        guard crownView.superview != nil else { return }
        let center = view.convert(crownView.center, from: crownView.superview)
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
        guard let superview = crownView.superview, unlockGlowView == nil else { return }
        let glow = UIImageView(image: Self.unlockGlowImage())
        glow.translatesAutoresizingMaskIntoConstraints = false
        glow.isUserInteractionEnabled = false
        superview.insertSubview(glow, belowSubview: crownView)
        NSLayoutConstraint.activate([
            glow.centerXAnchor.constraint(equalTo: crownView.centerXAnchor),
            glow.centerYAnchor.constraint(equalTo: crownView.centerYAnchor),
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
        dismiss(animated: BearyMotion.animated(true), completion: nil)
    }

    @objc private func inviteButtonTapped() {
        // 远程开关（2026-11-19）：invite 关掉时不进邀请页，点按只 toast、不跳转；
        // 另一入口（顶栏礼物钮／首页邀请提示）在 SceneDelegate.presentInvite 同款关。
        if BearyForceUpdateCenter.shared.isFeatureDisabled(.invite) {
            BearyToast.show(in: view, message: NSLocalizedString("common.feature_maintenance", comment: ""))
            return
        }
        // 邀请页走系统 sheet（BearySystemSheet.present，宽屏居中 600、窄屏底 sheet；
        // 点遮罩关闭由系统 sheet 自带 outside-tap 补齐，下滑关闭走系统默认）。
        // 本页三个入口均为已登录语境，onRequireLogin 仅作兜底（关邀请页、不弹登录门）。
        guard presentedViewController == nil else { return }
        let vc = BearyInviteViewController()
        vc.onClose = { [weak vc] in vc?.dismiss(animated: BearyMotion.animated(true)) }
        vc.onRequireLogin = { [weak vc] in vc?.dismiss(animated: BearyMotion.animated(true)) }
        BearySystemSheet.present(vc, from: self)
    }
}
