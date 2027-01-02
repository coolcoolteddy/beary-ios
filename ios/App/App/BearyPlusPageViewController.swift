import StoreKit
import SwiftUI
import UIKit

final class BearyPlusPageViewController: UIViewController, UISheetPresentationControllerDelegate {

    private var isPlusValue: Bool
    /// 会员来源三态（2026-12-29 专家 G 组 N20-2）：商店订阅在期／
    /// 服务端授予在期且无商店订阅（赠送、兑换码、限免）／永久档；
    /// 非会员为 none。判定只读已有信号——RevenueCat 快照 plan 与
    /// 服务端 plusUntil／supplementalGrant 分开读，不新增缓存。
    /// 服务端授予态允许买订阅、买断与恢复购买，不再恒走管理订阅
    /// 死胡同；商店订阅与永久档行为不变。init 时来源未核回，
    /// 已开通先按商店订阅保守呈现，updateMembership 核回后改判，
    /// 防快照未到时误显购买 CTA。
    private enum MembershipState { case none, storeSubscription, serverGrant, lifetime }
    private var membershipState: MembershipState
    /// 当前在期的商店订阅档（包月／包年，含试用期；异步核回）。
    /// 取消自动续费提示只认它：服务端授予没有商店订阅可取消。
    private var ownedSubscriptionPlan: BearyPlusProduct?
    /// 快照切到永久后已无原订阅档。仅原升级操作可以保留旧订阅管理提醒。
    private var confirmedUpgrade: BearyUpgradeReminder?
    private var usesLocalRestore: Bool {
        !isCatalogScreenshot && BearyRevenueCat.canRestoreLocalMembership
            && SessionManager.shared.isConfirmedLocalGuest && pageOwner.isCurrent
    }

    private var verifiedLocalPlan: BearyPlusProduct? {
        guard usesLocalRestore, BearyRevenueCat.shared.hasVerifiedLocalMembership else { return nil }
        return BearyRevenueCat.shared.localPlan
    }

    private var localBuyoutWithoutSubscription: Bool {
        verifiedLocalPlan == .lifetime && !BearyRevenueCat.shared.localLifetimeHasSubscription
    }

    private var keepCancelHintAfterLifetime: Bool {
        guard let reminder = confirmingPurchase?.upgrade ?? confirmedUpgrade,
              reminder.origin.owner == pageOwner, pageOwner == .current else { return false }
        return BearyRevenueCat.shared.accepts(reminder.origin)
    }

    /// 永久入口是否显示：商店订阅中可升级买断，服务端授予态
    /// 无商店订阅也可直接买断；永久档不显，防再买一次。
    private var showsLifetimeEntry: Bool {
        membershipState == .storeSubscription || membershipState == .serverGrant
    }
    /// 永久档已开通（服务端 plusUntil 达永久阈值，或 RevenueCat 权益
    /// 商品为永久档，viewDidLoad 异步核回）：只报一次开通状态，不显套餐、
    /// 省钱说明或购买按钮。管理订阅链接保留（永久与订阅并存时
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
    private lazy var introEligibleByPlan = BearyIntroEligibility<BearyPlusProduct>(owner: pageOwner)
    private var paymentPending = false
    private var isPurchasing = false
    private var isRestoring = false
    private var pageOwner = BearyRevenueOwner.current
    // Settings may already have a server detail grant before /me catches up.
    // This can veto a duplicate charge but can never confirm a sale.
    private var supplementalGrant: Bool
    private var confirmingPurchase: (origin: BearyRevenueCat.Ticket, plan: BearyPlusProduct,
                                     sale: BearySale?, upgrade: BearyUpgradeReminder?)?
    private var isConfirmingEntitlement: Bool { confirmingPurchase != nil }

    init(isPlus: Bool, sharedLoad: BearySharedLoad<BearyPlusDetailResponse>? = nil,
         allowsCatalogOnDisplay: Bool = false) {
        self.allowsCatalogOnDisplay = allowsCatalogOnDisplay
        self.isPlusValue = isPlus
        self.membershipState = isPlus ? .storeSubscription : .none
        self.supplementalGrant = isPlus && !SessionManager.shared.isPlus
        self.sharedLoad = sharedLoad
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        return nil
    }

    // All iPhone entry points use the same actual sheet, never a fullscreen
    // view painted to look like one. Keep iPad's existing presentation policy.
    private var usesPhoneSheet = false

    @discardableResult
    func configurePhoneSheet(from presenter: UIViewController) -> Bool {
        guard presenter.traitCollection.userInterfaceIdiom == .phone else { return false }
        usesPhoneSheet = true
        modalPresentationStyle = .pageSheet
        transitioningDelegate = nil
        modalPresentationCapturesStatusBarAppearance = false
        definesPresentationContext = true
        if let sheet = sheetPresentationController {
            sheet.detents = [.large()]
            sheet.selectedDetentIdentifier = .large
            sheet.prefersGrabberVisible = false
            sheet.prefersScrollingExpandsWhenScrolledToEdge = false
            sheet.prefersEdgeAttachedInCompactHeight = true
            sheet.delegate = self
        }
        return true
    }

    private var allowsPageDismissal: Bool {
        !isPurchasing && !isRestoring && presentedViewController == nil
    }

    func presentationControllerShouldDismiss(_ presentationController: UIPresentationController) -> Bool {
        allowsPageDismissal
    }

    private let opening = BearyTwilightOpening()
    private var hosting: BearyTwilightHost<BearyPlusProduct>?
    private var loadingProducts = true
    private let allowsCatalogOnDisplay: Bool
    private var catalogHasAppeared = false
    private var didRequestInitialCatalog = false
    private var restoreNoneDate: Date?
    private weak var priceCrownImageView: UIView?
    private var unlockGlowView: UIView?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyColors.bg
        // The intro deliberately lets the artwork overflow the inner scroll.
        // The outer sheet is the actual viewport and must remain clipped.
        if usesPhoneSheet { view.clipsToBounds = true }
        opening.allowsIdle = BearyMotion.allowsPersistentAnimation
        // Show already verified permanent access on the first frame, even offline.
        // Do not turn an unresolved subscriber into a purchase offer.
        if pageOwner == .current, usesLocalRestore || hasLifetimeAccess(plan: BearyRevenueCat.shared.entitlementSnapshot?.plan) {
            updateMembership()
        }
        let child = BearyTwilightHost(rootView: makeWall())
        hosting = child
        addChild(child)
        child.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(child.view)
        NSLayoutConstraint.activate([
            child.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            child.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            child.view.topAnchor.constraint(equalTo: view.topAnchor),
            child.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        child.didMove(toParent: self)
        NotificationCenter.default.addObserver(self, selector: #selector(entitlementSnapshotDidUpdate), name: BearyRevenueCat.entitlementSnapshotDidUpdateNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(entitlementSnapshotDidUpdate), name: .bearyPlusStatusChanged, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(benefitsConfigDidUpdate), name: BearyPlusBenefitsStore.didUpdateNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(paywallCatalogDidUpdate), name: BearyRevenueCat.paywallCatalogDidChange, object: nil)
        for name in BearyMotion.persistentAnimationGateNotifications {
            NotificationCenter.default.addObserver(
                self, selector: #selector(persistentAnimationGateChanged),
                name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(entitlementSnapshotDidUpdate),
                                               name: BearyAPI.authEpochDidChange, object: nil) // local-first: allow Observe credential changes locally.
        NotificationCenter.default.addObserver(self, selector: #selector(requestInitialCatalogIfVisible),
                                               name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    @objc private func persistentAnimationGateChanged() {
        opening.allowsIdle = BearyMotion.allowsPersistentAnimation
        if UIAccessibility.isReduceMotionEnabled { opening.settle() }
        guard let glow = unlockGlowView else { return }
        if BearyMotion.allowsPersistentAnimation {
            addUnlockGlowBreathe(to: glow)
        } else {
            glow.layer.removeAnimation(forKey: "breathe")
            glow.layer.opacity = 0.35
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        catalogHasAppeared = false
        stopUnlockGlow()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        catalogHasAppeared = true
        requestInitialCatalogIfVisible()
    }

    // Screenshot launches are synthetic display only. Never initialize
    // commerce or perform catalog/intro requests for their visible fixtures.
    private var isCatalogScreenshot: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("-BearyScreenshotPage")
        #else
        return false
        #endif
    }

    private var canRequestVisibleCatalog: Bool {
        allowsCatalogOnDisplay && !isCatalogScreenshot && catalogHasAppeared
            && UIApplication.shared.applicationState == .active
            && viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive
            && viewIfLoaded?.isHidden == false && presentingViewController != nil
            && canDispatch && pageOwner.isCurrent
    }

    @objc private func requestInitialCatalogIfVisible() {
        guard !didRequestInitialCatalog, catalogHasAppeared else { return }
        if !allowsCatalogOnDisplay || isCatalogScreenshot {
            // A prebuilt or synthetic preview is not a pricing intent.
            didRequestInitialCatalog = true
            loadingProducts = false
            applyMainButtonState()
            return
        }
        reconcileOwner()
        guard canRequestVisibleCatalog else {
            // An unresolved owner may retry after the visible identity settles.
            loadingProducts = false
            applyMainButtonState()
            return
        }
        didRequestInitialCatalog = true
        preloadProducts()
    }

    @objc private func benefitsConfigDidUpdate() {
        applyMainButtonState()
    }

    @objc private func paywallCatalogDidUpdate() {
        // Shared catalog replacement may invalidate a previously rendered
        // page or pending intro check. Keep its display in sync, not its owner.
        // The initiating page already refreshes eligibility on completion;
        // other retained pages only retire old eligibility, not issue extra requests.
        if !loadingProducts {
            introEligibleByPlan = BearyIntroEligibility<BearyPlusProduct>(owner: pageOwner)
        }
        applyMainButtonState()
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    private func applyMainButtonState() {
        isModalInPresentation = isPurchasing || isRestoring
        hosting?.apply(makeWall())
    }

    private var hasPurchasableDisclosure: Bool {
        BearyPlusBenefitsProjection.canOfferPurchase(
            currentBenefitCount: BearyPlusBenefitsStore.shared.currentBenefits.count)
    }

    private func displayedQuote(for plan: BearyPlusProduct) -> BearyPlusBenefitsProjection.DisplayedQuote? {
        guard !loadingProducts, let product = BearyRevenueCat.shared.product(for: plan),
              product.id == plan.productID, let effective = effectivePrice(for: plan) else { return nil }
        return .init(productID: product.id, catalogRevision: BearyRevenueCat.shared.paywallCatalogRevision,
                     regularAmount: product.price, effectiveAmount: effective.value,
                     currencyCode: product.priceFormatStyle.currencyCode,
                     regularDisplay: product.displayPrice, effectiveDisplay: effective.display,
                     trialText: freeTrialOffer(for: plan).map(trialDurationText))
    }

    private func makeWall() -> BearyTwilightPaywall {
        let owner = pageOwner
        let busy = isPurchasing || isRestoring
        let confirming = isConfirmingEntitlement
            && membershipState != .storeSubscription && membershipState != .lifetime
        let renderedQuotes: [BearyPlusProduct: BearyPlusBenefitsProjection.DisplayedQuote] =
            Dictionary(uniqueKeysWithValues: BearyPlusProduct.allCases.compactMap { plan in
            displayedQuote(for: plan).map { (plan, $0) }
        })
        let quotes = BearyPlusProduct.allCases.map { plan in
            BearyTwilightPaywall.Quote(id: plan, title: BearyTwilightCopy.planTitle(plan),
                                      price: renderedQuotes[plan]?.effectiveDisplay)
        }
        let store = BearyPlusBenefitsStore.shared
        let benefits = store.currentBenefits
        let upgrade = membershipState == .storeSubscription && !isConfirmingEntitlement
            ? ownedSubscriptionPlan.flatMap { BearyRevenueCat.shared.upgradeIntent(from: $0) } : nil
        let state = BearyTwilightPaywall.Snapshot(
            visible: benefits.prefix(6).map(BearyTwilightPaywall.entry), benefitCount: benefits.count,
            hasPlannedBenefits: !store.plannedBenefits.isEmpty,
            quotes: quotes, selection: selectedPlan, loading: loadingProducts,
            busy: busy, confirming: confirming, guest: false,
            comparisonLines: comparisonLines(),
            restoreEmptyAt: membershipState == .storeSubscription || membershipState == .lifetime
                ? nil : restoreNoneDate,
            // member 只表商店会员（订阅／永久）：服务端授予态按非商店
            // 会员渲染，恢复购买入口与价格未到提示才显；渲染层不动。
            member: membershipState == .storeSubscription || membershipState == .lifetime,
            lifetimeActive: membershipState == .lifetime,
            lifetimeEntry: showsLifetimeEntry && !usesLocalRestore && !isConfirmingEntitlement && hasPurchasableDisclosure
                && !loadingProducts && (upgrade != nil || membershipState == .serverGrant) ? lifetimeTitle() : nil,
            title: primaryTitle(), enabled: !busy && !confirming && !isLifetimeValue && !localBuyoutWithoutSubscription
                && (membershipState == .storeSubscription || (!loadingProducts && hasPurchasableDisclosure)),
            disclosure: renewalDisclosure())
        return BearyTwilightPaywall(s: state, opening: opening, fillsPresentedSheetTop: usesPhoneSheet) { [weak self] action in
            guard let self else { return }
            guard owner == self.pageOwner, owner == .current else { self.reconcileOwner(); return }
            switch action {
            case .select(let plan): self.segmentTapped(plan: plan)
            case .purchase:
                guard state.enabled, self.selectedPlan == state.selection,
                      (self.membershipState == .storeSubscription
                        || self.membershipState == .lifetime) == state.member,
                      self.primaryTitle() == state.title else { self.applyMainButtonState(); return }
                self.purchaseButtonTapped(shownQuote: renderedQuotes[state.selection])
            case .restore: self.restoreButtonTapped()
            case .lifetime:
                guard state.lifetimeEntry != nil else { return }
                if let upgrade { self.lifetimeEntryTapped(upgrade, shownQuote: renderedQuotes[.lifetime]) }
                else if self.membershipState == .serverGrant {
                    self.lifetimeEntryTapped(.grantJoin(productID: BearyPlusProduct.lifetime.productID),
                                             shownQuote: renderedQuotes[.lifetime])
                }
            case .terms: self.legalTermsTapped()
            case .privacy: self.legalPrivacyTapped()
            case .manage: self.manageSubscriptionTapped()
            case .refund: self.refundTapped()
            case .diagnose: self.copyRestoreDiagnosisTapped()
            case .benefits: self.benefitsEntryTapped()
            case .close: self.backButtonTapped()
            case .anchor(let crown): self.priceCrownImageView = crown
            }
        }
    }

    private func selectPlan(_ plan: BearyPlusProduct) {
        guard plan != selectedPlan else { return }
        selectedPlan = plan
        BearyHaptics.selection()
        applyMainButtonState()
    }

    private func showRestoreNoneBar() {
        restoreNoneDate = Date()
        applyMainButtonState()
    }

    private func preloadProducts(retrying plan: BearyPlusProduct? = nil) {
        guard canRequestVisibleCatalog else { return }
        let owner = pageOwner
        loadingProducts = true
        // Explicitly opening this paywall authorizes catalog access; a new
        // local installation can initialize RevenueCat here, not at launch.
        // No Beary login, commerce intent, purchase or restore starts here.
        if !BearyRevenueCat.shared.canReadPaywallCatalog {
            BearyRevenueCat.configure()
        }
        guard owner == pageOwner, canRequestVisibleCatalog else {
            loadingProducts = false
            applyMainButtonState()
            return
        }
        introEligibleByPlan = BearyIntroEligibility<BearyPlusProduct>(owner: owner)
        applyMainButtonState()
        BearyRevenueCat.shared.loadPaywallProducts { [weak self] in
            guard let self else { return }
            self.loadingProducts = false
            let previousOwner = self.pageOwner
            self.reconcileOwner()
            if self.pageOwner == previousOwner { self.refreshIntroEligibility() }
            self.applyMainButtonState()
            // Display-only completion. Never resume a purchase from this callback.
            if let plan, owner == self.pageOwner, self.canDispatch,
               BearyRevenueCat.shared.product(for: plan) == nil {
                self.showPurchaseToast(key: "plus.purchase.products_unavailable")
            }
        }
    }

    private func retryQuote(for plan: BearyPlusProduct) {
        guard canRequestVisibleCatalog, hasPurchasableDisclosure,
              !loadingProducts, !isPurchasing, !isRestoring,
              !isConfirmingEntitlement else { return }
        didRequestInitialCatalog = true
        preloadProducts(retrying: plan)
    }

    private func primaryTitle() -> String {
        if isConfirmingEntitlement, membershipState != .storeSubscription,
           membershipState != .lifetime {
            return NSLocalizedString("plus.purchase.unconfirmed", comment: "")
        }
        if verifiedLocalPlan == .lifetime {
            return NSLocalizedString(BearyRevenueCat.shared.localLifetimeHasSubscription
                ? "plus.manage_subscription" : "plus.source.purchase", comment: "")
        }
        if isLifetimeValue { return NSLocalizedString("plus.cta.subscribed_lifetime", comment: "") }
        // 只有商店订阅才报管理订阅；服务端授予态落到下方购买 CTA
        // （复用 plus.paywall.cta 价格文案），披露行说明重叠口径。
        if membershipState == .storeSubscription {
            return NSLocalizedString("plus.cta.subscribed_manage", comment: "")
        }
        if !hasPurchasableDisclosure {
            return NSLocalizedString("plus.purchase.benefits_unavailable", comment: "")
        }
        if loadingProducts { return BearyTwilightCopy.localized("loading") }
        let text: String
        if let trial = freeTrialOffer(for: selectedPlan) {
            text = String(format: NSLocalizedString("plus.paywall.trial_cta", comment: ""), trialDurationText(trial))
        } else if let priceText = priceText(for: selectedPlan, useEffective: true) {
            text = String(format: NSLocalizedString("plus.paywall.cta", comment: ""), priceText)
        } else {
            text = NSLocalizedString("common.retry", comment: "")
        }
        return text
    }

    private func lifetimeTitle() -> String {
        let text: String
        if let display = regularPrice(for: .lifetime)?.display {
            text = String(format: NSLocalizedString("plus.lifetime_entry_format", comment: ""), display)
        } else {
            text = NSLocalizedString("plus.purchase.retry_lifetime_price", comment: "")
        }
        return text
    }

    private func renewalDisclosure() -> (text: String, definite: Bool, note: String?) {
        if usesLocalRestore, isPlusValue {
            guard let plan = verifiedLocalPlan else { return ("", false, nil) }
            if plan == .lifetime {
                guard BearyRevenueCat.shared.localLifetimeHasSubscription else { return ("", false, nil) }
                let active = NSLocalizedString("plus.source.purchase", comment: "")
                let cancel = NSLocalizedString("plus.cancel_note", comment: "")
                return ([active, cancel].joined(separator: "\n"), true, nil)
            }
            return (NSLocalizedString("plus.cancel_note", comment: ""), false, nil)
        }
        if membershipState == .lifetime {
            // A lifetime purchase does not cancel an existing App Store subscription.
            let snapshot = BearyRevenueCat.shared.entitlementSnapshot
            let renewing = snapshot?.hasRenewingPlusPlan == true
            let warn = renewing || keepCancelHintAfterLifetime
            return (warn ? NSLocalizedString("plus.lifetime_cancel_hint", comment: "") : "", false, nil)
        }
        guard !isPlusValue else {
            // 到期行粗体墨色（预览定版）；判定不出（快照未到、
            // 扣款问题让位系统 sheet 等）回落原取消提示灰字，
            // 不编造日期。显永久入口／刚买完永久时，取消自动
            // 续费提示另起一行跟在到期行后（防重复付费），
            // 两条都不吞；判定不出到期时提示单独一行灰字。
            // 永久档已核实、又无在期订阅要取消时，判定不出到期
            // 写一次付清，不写取消提示。
            let expiryText = subscribedExpiryText()
            let needsCancelHint = ownedSubscriptionPlan != nil || keepCancelHintAfterLifetime
            // 来源文案（2026-12-21 Li 定分来源）：TF 早期支持／兑换码／
            // 购买／赠送各一句，领在到期行前；来源未知不显、不编造。
            let sourceText = BearyPlusGateLogic.plusSourceMessageKey(
                source: SessionManager.shared.currentUser?.plusSource)
                .map { NSLocalizedString($0, comment: "") }
            var lines: [String] = []
            if let sourceText { lines.append(sourceText) }
            if let expiryText {
                lines.append(expiryText)
            } else if !needsCancelHint, sourceText == nil,
                      membershipState != .serverGrant {
                lines.append(NSLocalizedString(
                    isLifetimeValue ? "plus.paywall.lifetime_once" : "plus.cancel_note", comment: ""))
            }
            if needsCancelHint {
                lines.append(NSLocalizedString("plus.lifetime_cancel_hint", comment: ""))
            }
            if membershipState == .serverGrant {
                // 授予态 CTA 是购买：如实写清从购买日起计、与当前
                // 期限重叠不顺延，并同屏给所选档的续费／一次付清条款。
                lines.append(NSLocalizedString("plus.grant.purchase_note", comment: ""))
                lines.append(purchaseTermsText())
            }
            return (lines.joined(separator: "\n"), expiryText != nil || sourceText != nil
                    || membershipState == .serverGrant || (isLifetimeValue && !needsCancelHint), nil)
        }
        // 一次付清档原披露不带数据保留行，抽取后保持原样。
        if selectedPlan == .lifetime {
            return (purchaseTermsText() + offlineGraceNoteSuffix(), false, nil)
        }
        let note = NSLocalizedString("plus.paywall.data_retention_note", comment: "")
            + offlineGraceNoteSuffix()
        return (purchaseTermsText(), false, note)
    }

    /// 所选档购买条款一行：试用／自动续费价／一次付清，非会员与
    /// 服务端授予态共用同一口径，不各写一份。
    private func purchaseTermsText() -> String {
        switch selectedPlan {
        case .monthly, .yearly:
            if let trial = freeTrialOffer(for: selectedPlan),
               let priceText = priceText(for: selectedPlan, useEffective: false) {
                // 试用条款同屏写全：时长＋试用后价＋自动续订＋可取消。
                return String(format: NSLocalizedString("plus.paywall.trial_renew_note", comment: ""), trialDurationText(trial), priceText)
            } else if let priceText = priceText(for: selectedPlan, useEffective: false) {
                return NSLocalizedString("plus.plan.auto_renew", comment: "") + " · " + String(format: NSLocalizedString("plus.paywall.renew_note", comment: ""), priceText)
            } else {
                return NSLocalizedString("plus.plans.renew_note", comment: "")
            }
        case .lifetime:
            if let display = regularPrice(for: .lifetime)?.display {
                return display + " · " + NSLocalizedString("plus.paywall.lifetime_once", comment: "")
            } else {
                return NSLocalizedString(planNameKey(.lifetime), comment: "")
            }
        }
    }

    private func priceText(for plan: BearyPlusProduct, useEffective: Bool) -> String? {
        guard let display = (useEffective ? effectivePrice(for: plan) : regularPrice(for: plan))?.display else { return nil }
        switch plan {
        case .monthly: return display + NSLocalizedString("plus.plan.per_month", comment: "")
        case .yearly: return display + NSLocalizedString("plus.plan.per_year", comment: "")
        case .lifetime: return display
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // Compact iPad uses the custom edge pan. Recheck on release in case
        // a child appeared or the page became busy during the gesture.
        if let edge = transitioningDelegate as? BearyEdgeDismissController,
           edge.shouldAllowInteractiveDismiss == nil, edge.onEdgeSwipeCompleted == nil {
            edge.shouldAllowInteractiveDismiss = { [weak self] in
                self?.allowsPageDismissal == true
            }
            edge.onEdgeSwipeCompleted = { [weak self] in
                guard let self, self.allowsPageDismissal else { return false }
                BearySoundPlayer.suppressNavigationSounds()
                self.backButtonTapped()
                return true
            }
        }
        reconcileOwner()
        // 每次露面刷一次快照：从系统订阅设置取消续费回来时
        // 页面不重建，到期行靠这里跟上 willRenew 变化。
        if usesLocalRestore { updateMembership() }
        else if !isCatalogScreenshot { refreshEntitlementSnapshot() }
    }

    // No old completion may reset a newer operation's busy state.
    private func reconcileOwner() {
        let current = BearyRevenueOwner.current
        guard current != pageOwner else { return }
        pageOwner = current
        refreshIntroEligibility()
        paymentPending = false
        supplementalGrant = false
        isPurchasing = false
        isRestoring = false
        confirmingPurchase = nil
        restoreNoneDate = nil
        confirmedUpgrade = nil
        stopUnlockGlow()
        priceCrownImageView?.transform = .identity
        updateMembership()
    }

    private func hasLifetimeAccess(plan: BearyPlusProduct?) -> Bool {
        let session = SessionManager.shared
        let permanent = (session.currentUser?.plusUntil ?? 0) >= BearyPlusGate.permanentPlusUntilMs
        return session.isLoggedIn && (permanent || plan == .lifetime)
    }

    private func updateMembership() {
        let session = SessionManager.shared
        let local = usesLocalRestore
        let plan = local ? verifiedLocalPlan : BearyRevenueCat.shared.entitlementSnapshot?.plan
        isLifetimeValue = !local && hasLifetimeAccess(plan: plan)
        isPlusValue = local ? plan != nil : supplementalGrant || session.isPlus || isLifetimeValue
        ownedSubscriptionPlan = isPlusValue && !isLifetimeValue
            && (plan == .monthly || plan == .yearly) ? plan : nil
        if isLifetimeValue {
            membershipState = .lifetime
        } else if !isPlusValue {
            membershipState = .none
        } else if ownedSubscriptionPlan != nil || (local && plan == .lifetime) {
            membershipState = .storeSubscription
        } else {
            membershipState = .serverGrant
        }
        if !isLifetimeValue { confirmedUpgrade = nil }
        applyMainButtonState()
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

    private func effectivePrice(for plan: BearyPlusProduct) -> (display: String, value: Decimal)? {
        guard !loadingProducts, let product = BearyRevenueCat.shared.product(for: plan) else { return nil }
        // 免费试用不是 ¥0 售价：主价／CTA／日均走试用文案（见
        // freeTrialOffer），这里回常规价，免得任何一处漏出 ¥0/年。
        if pageOwner == .current, introEligibleByPlan[plan] == true,
           let intro = product.subscription?.introductoryOffer,
           intro.paymentMode != .freeTrial {
            return (intro.displayPrice, intro.price)
        }
        return (product.displayPrice, product.price)
    }

    private func freeTrialOffer(for plan: BearyPlusProduct) -> Product.SubscriptionOffer? {
        if pageOwner != .current || loadingProducts { return nil }
        guard membershipState == .none || membershipState == .serverGrant,
              plan != .lifetime, introEligibleByPlan[plan] == true,
              let intro = BearyRevenueCat.shared.product(for: plan)?.subscription?.introductoryOffer,
              intro.paymentMode == .freeTrial, intro.price == 0,
              regularPrice(for: plan) != nil else { return nil }
        return intro
    }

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

    private func regularPrice(for plan: BearyPlusProduct) -> (display: String, value: Decimal)? {
        guard !loadingProducts, let product = BearyRevenueCat.shared.product(for: plan) else { return nil }
        return (product.displayPrice, product.price)
    }

    private func formatPrice(_ value: Decimal, for plan: BearyPlusProduct) -> String {
        guard let product = BearyRevenueCat.shared.product(for: plan) else { return "–" }
        return product.priceFormatStyle.format(value)
    }

    private func comparisonLines() -> (lines: [String], trialLead: Bool) {
        guard !loadingProducts else { return ([], false) }
        func regular(_ plan: BearyPlusProduct) -> BearyTwilightComparison.Price? {
            guard let product = BearyRevenueCat.shared.product(for: plan) else { return nil }
            return .init(amount: product.price, currency: product.priceFormatStyle.currencyCode)
        }
        let comparison = BearyTwilightComparison(
            monthly: regular(.monthly), yearly: regular(.yearly), lifetime: regular(.lifetime))
        var lines: [String] = []
        if selectedPlan == .lifetime {
            if let years = comparison.equivalentYears {
                let value = BearyFormatters.oneDecimalString(years)
                    ?? NumberFormatter.localizedString(from: NSNumber(value: years), number: .decimal)
                lines.append(String(format: NSLocalizedString("plus.paywall.lifetime_years", comment: ""), value))
            }
            return (lines, false)
        }
        var trialLead = false
        let annual = selectedPlan == .yearly
        if let trial = freeTrialOffer(for: selectedPlan) {
            if let regularText = priceText(for: selectedPlan, useEffective: false) {
                trialLead = true
                lines.append(String(format: NSLocalizedString("plus.paywall.trial_after", comment: ""),
                                    trialDurationText(trial), regularText))
            }
        } else if let daily = comparison.daily(year: annual) {
            var text = String(format: NSLocalizedString("plus.paywall.per_day", comment: ""),
                              formatPrice(daily, for: selectedPlan))
            if annual, comparison.annualSavings != nil {
                text += " · " + NSLocalizedString("plus.plan.best_value", comment: "")
            }
            lines.append(text)
        }
        if annual, let savings = comparison.annualSavings {
            lines.append(String(format: NSLocalizedString("plus.paywall.save_yearly", comment: ""),
                                formatPrice(savings, for: .yearly)))
        }
        return (lines, trialLead)
    }

    @objc private func benefitsEntryTapped() {
        guard presentedViewController == nil else { return }
        let vc = BearyPlusBenefitsViewController()
        // The approved catalog slides over the current paywall canvas, not
        // over the phone's status bar or a second vertically stacked sheet.
        vc.modalPresentationStyle = usesPhoneSheet ? .overCurrentContext : .fullScreen
        if usesPhoneSheet { vc.modalPresentationCapturesStatusBarAppearance = false }
        vc.transitioningDelegate = vc
        present(vc, animated: BearyMotion.animated(true))
    }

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

    private func offlineGraceNoteSuffix() -> String {
        guard let days = BearyPlusGate.offlineGraceRemainingDays(
            user: SessionManager.shared.currentUser) else { return "" }
        return "\n" + (NSString.localizedStringWithFormat(
            NSLocalizedString("plus.offline_grace_note", comment: "") as NSString,
            days) as String)
    }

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

    private func expiryDateText(_ date: Date) -> String {
        BearyLocalizedDate.formatter(
            template: "yMMMd", zhFormat: "yyyy年M月d日", timeZone: TimeZone.current
        ).string(from: date)
    }

    private func refreshEntitlementSnapshot() {
        let owner = pageOwner
        guard owner.accountId != nil else { return }
        BearyRevenueCat.shared.refreshEntitlement { [weak self] _ in
            guard let self, owner == self.pageOwner, owner == .current else { return }
            self.entitlementSnapshotDidUpdate()
        }
    }

    @objc private func entitlementSnapshotDidUpdate() {
        reconcileOwner()
        guard !isPurchasing, !isRestoring else { return }
        if let purchase = confirmingPurchase, let sale = purchase.sale, sale.productID == purchase.plan.productID,
           BearyRevenueCat.shared.confirmedSale(purchase.origin, sale) {
            applyPurchasedState(purchasedPlan: purchase.plan, upgrade: purchase.upgrade)
            return
        }
        updateMembership()
    }

    private func purchaseButtonTapped(shownQuote: BearyPlusBenefitsProjection.DisplayedQuote?) {
        guard !isPurchasing, !isRestoring,
              !isConfirmingEntitlement || membershipState == .storeSubscription else { return }
        // 永久档 CTA 不可点；万一被触发也不进购买／管理订阅。
        if isLifetimeValue || localBuyoutWithoutSubscription { return }
        // 商店订阅 CTA 是“已开通 · 管理订阅”：走现有管理订阅入口，
        // 不触发购买。服务端授予态无商店订阅可管，CTA 即购买。
        if membershipState == .storeSubscription {
            manageSubscriptionTapped()
            return
        }
        purchasePlan(selectedPlan, intent: membershipState == .serverGrant
            ? .grantJoin(productID: selectedPlan.productID)
            : .join(productID: selectedPlan.productID), shownQuote: shownQuote, fromSelection: true)
    }

    private func lifetimeEntryTapped(_ intent: BearyChargeIntent,
                                     shownQuote: BearyPlusBenefitsProjection.DisplayedQuote?) {
        guard !isPurchasing, !isRestoring, !isConfirmingEntitlement, showsLifetimeEntry else { return }
        purchasePlan(.lifetime, intent: intent, shownQuote: shownQuote, fromSelection: false)
    }

    private func purchasePlan(_ plan: BearyPlusProduct, intent: BearyChargeIntent,
                              shownQuote: BearyPlusBenefitsProjection.DisplayedQuote?,
                              fromSelection: Bool) {
        guard hasPurchasableDisclosure, !loadingProducts, !isPurchasing, !isRestoring,
              !isConfirmingEntitlement, !fromSelection || plan == selectedPlan else { return }
        let now = displayedQuote(for: plan)
        guard BearyPlusBenefitsProjection.matchesDisplayedQuote(shownQuote, current: now) else {
            if now == nil { retryQuote(for: plan) }
            else { applyMainButtonState() }
            return
        }
        // Existing verified account owners retain their original store path.
        // Without an admitted local membership resolver, never start a charge
        // or ask for a retired Beary sign-in.
        guard SessionManager.shared.isLoggedIn else {
            showPurchaseToast(key: "plus.purchase.benefits_unavailable")
            return
        }
        reconcileOwner()
        guard !isPurchasing, !isRestoring, !isConfirmingEntitlement, hasPurchasableDisclosure,
              !loadingProducts, !fromSelection || plan == selectedPlan,
              BearyPlusBenefitsProjection.matchesDisplayedQuote(shownQuote, current: displayedQuote(for: plan)),
              let product = BearyRevenueCat.shared.product(for: plan) else {
            applyMainButtonState()
            return
        }
        guard let origin = BearyRevenueCat.shared.beginCommerce(), origin.owner == pageOwner else {
            showPurchaseToast(key: "plus.purchase.network_retry")
            return
        }
        startPurchase(product, plan: plan, origin: origin, intent: intent,
                      shownQuote: shownQuote, fromSelection: fromSelection)
    }

    private var canDispatch: Bool {
        viewIfLoaded?.window != nil && !isBeingDismissed && presentedViewController == nil
    }

    private func startPurchase(_ product: Product, plan: BearyPlusProduct, origin: BearyRevenueCat.Ticket,
                               intent: BearyChargeIntent, shownQuote: BearyPlusBenefitsProjection.DisplayedQuote?,
                               fromSelection: Bool) {
        guard product.id == plan.productID else { updateMembership(); return }
        let upgrade = BearyUpgradeReminder(intent: intent, origin: origin, lifetime: plan == .lifetime,
                                          monthlyID: BearyPlusProduct.monthly.productID,
                                          yearlyID: BearyPlusProduct.yearly.productID)
        isPurchasing = true
        restoreNoneDate = nil
        applyMainButtonState()
        BearyRevenueCat.shared.purchase(product, origin: origin, intent: intent,
                                        supplementalGrant: supplementalGrant, stillVisible: { [weak self] in
            guard let self, self.canDispatch, self.isPurchasing, self.hasPurchasableDisclosure,
                  !fromSelection || plan == self.selectedPlan else { return false }
            return BearyPlusBenefitsProjection.matchesDisplayedQuote(shownQuote, current: self.displayedQuote(for: plan))
        }) { [weak self] result in
            guard let self else { return }
            self.reconcileOwner()
            guard self.pageOwner == origin.owner, origin.owner == .current else { return }
            self.isPurchasing = false
            guard self.canDispatch else { self.updateMembership(); return }
            switch result {
            case .membershipChanged:
                self.updateMembership()
            case .success(let sale):
                guard sale.productID == plan.productID, BearyRevenueCat.shared.confirmedSale(origin, sale) else {
                    self.updateMembership()
                    self.showPurchaseToast(key: "plus.purchase.verify_failed")
                    return
                }
                self.applyPurchasedState(purchasedPlan: plan, upgrade: upgrade)
            case .confirming(let sale):
                self.confirmingPurchase = (origin, plan, sale, upgrade)
                self.updateMembership()
                self.showPurchaseToast(key: "plus.purchase.unconfirmed")
                self.refreshEntitlementSnapshot()
            case .cancelled:
                self.updateMembership()
                self.showPurchaseToast(key: "plus.purchase.cancelled")
            case .pending:
                self.paymentPending = true
                self.updateMembership()
                self.showPurchaseToast(key: "plus.purchase.pending")
            case .failure(let error):
                self.updateMembership()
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

    @objc private func legalTermsTapped() {
        guard let url = URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/") else { return }
        UIApplication.shared.open(url)
    }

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

    @objc private func refundTapped() {
        guard let url = URL(string: "https://reportaproblem.apple.com/") else { return } // local-first: allow 退款外跳 Apple 官方页（Li 批准），不传日记数据
        UIApplication.shared.open(url)
    }

    @objc private func legalPrivacyTapped() {
        let vc = BearyLegalTextViewController(pageTitle: NSLocalizedString("plus.legal_privacy", comment: ""), document: .privacy)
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

    private func showPurchaseToast(key: String) {
        BearyToast.show(in: view, message: NSLocalizedString(key, comment: ""))
    }

    @objc private func backButtonTapped() {
        guard !isPurchasing, !isRestoring else { return }
        dismiss(animated: BearyMotion.animated(true), completion: nil)
    }

    private func refreshIntroEligibility() {
        let batch = BearyIntroEligibility<BearyPlusProduct>(owner: pageOwner)
        introEligibleByPlan = batch
        guard canRequestVisibleCatalog else { return }
        for plan in BearyPlusProduct.allCases {
            guard let product = BearyRevenueCat.shared.product(for: plan),
                  product.id == plan.productID, let subscription = product.subscription,
                  subscription.introductoryOffer != nil else { continue }
            Task { [weak self, productID = product.id] in
                let eligible = await subscription.isEligibleForIntroOffer
                await MainActor.run {
                    guard let self else { return }
                    self.reconcileOwner()
                    guard self.introEligibleByPlan.record(
                        eligible, for: plan, from: batch, pageOwner: self.pageOwner, current: .current,
                        productID: productID, currentProductID: BearyRevenueCat.shared.product(for: plan)?.id
                    ) else { return }
                    self.applyMainButtonState()
                }
            }
        }
    }

    private func restoreLocalGuest() {
        let owner = pageOwner
        guard usesLocalRestore, catalogHasAppeared, canDispatch,
              !isRestoring, !isPurchasing, !isConfirmingEntitlement,
              viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive else { return }
        restoreNoneDate = nil
        isRestoring = true
        applyMainButtonState()
        BearyRevenueCat.shared.localCommerce(owner: owner, purchase: nil, visible: { [weak self] in
            guard let self else { return false }
            return self.isRestoring && self.catalogHasAppeared && self.canDispatch
                && self.pageOwner == owner && self.usesLocalRestore
        }) { [weak self] result in
            guard let self else { return }
            self.reconcileOwner()
            guard self.pageOwner == owner, owner == .current, self.isRestoring else { return }
            self.isRestoring = false
            self.updateMembership()
            guard self.catalogHasAppeared, self.canDispatch, self.usesLocalRestore else { return }
            switch result {
            case .success:
                guard self.verifiedLocalPlan != nil, self.isPlusValue else {
                    self.showPurchaseToast(key: "plus.restore.unconfirmed")
                    return
                }
                self.playUnlockAnimation()
            case .cancelled:
                break
            case .pending, .unconfirmed:
                self.showPurchaseToast(key: "plus.restore.unconfirmed")
            case .failed:
                self.showPurchaseToast(key: "plus.restore.failed")
            }
        }
    }

    @objc private func restoreButtonTapped() {
        // 商店订阅／永久档不恢复（已有商店权益）；服务端授予态放行，
        // 让曾买过的人把商店权益绑回账号，不必等授予到期断档。
        guard !isRestoring, !isPurchasing,
              membershipState == .none || membershipState == .serverGrant else { return }
        if usesLocalRestore {
            restoreLocalGuest()
            return
        }
        guard SessionManager.shared.isLoggedIn else {
            showPurchaseToast(key: "plus.restore.unconfirmed")
            return
        }
        reconcileOwner()
        guard let origin = BearyRevenueCat.shared.beginCommerce(), origin.owner == pageOwner else {
            showPurchaseToast(key: "plus.restore.failed")
            return
        }
        restoreNoneDate = nil
        isRestoring = true
        applyMainButtonState()
        BearyRevenueCat.shared.restorePurchases(origin: origin, stillVisible: { [weak self] in
            self?.canDispatch == true && self?.isRestoring == true
        }) { [weak self] result in
            guard let self else { return }
            self.reconcileOwner()
            guard self.pageOwner == origin.owner, origin.owner == .current else { return }
            self.isRestoring = false
            self.applyMainButtonState()
            guard self.canDispatch else { self.updateMembership(); return }
            guard BearyRevenueCat.shared.accepts(origin) else {
                self.updateMembership()
                self.showPurchaseToast(key: "plus.restore.failed")
                return
            }
            switch result {
            case .success(.restored) where BearyRevenueCat.shared.confirmedRestore(origin):
                self.applyPurchasedState()
            case .success(let outcome):
                self.updateMembership()
                if outcome == .empty && self.membershipState != .storeSubscription
                    && self.membershipState != .lifetime && !self.isConfirmingEntitlement && !self.paymentPending {
                    self.showRestoreNoneBar()
                } else {
                    self.showPurchaseToast(key: "plus.restore.unconfirmed")
                }
            case .failure:
                self.updateMembership()
                self.showPurchaseToast(key: "plus.restore.failed")
            }
        }
    }

    private func applyPurchasedState(purchasedPlan: BearyPlusProduct? = nil,
                                     upgrade: BearyUpgradeReminder? = nil) {
        confirmedUpgrade = purchasedPlan == .lifetime ? upgrade : nil
        confirmingPurchase = nil
        paymentPending = false
        // 订阅中买完永久：isPlusValue 本已为真，下面的幂等守卫会
        // 提前返回，入口撤销／取消提示／永久态须在此先落，不然
        // 买完入口还留着、CTA 也不转永久。
        if purchasedPlan == .lifetime, isPlusValue {
            isLifetimeValue = true
            ownedSubscriptionPlan = nil
            membershipState = .lifetime
            applyMainButtonState()
            showPurchaseToast(key: "plus.source.purchase_success")
            return
        }
        // 服务端授予态买订阅：本已是 Plus，下面的幂等守卫会提前
        // 返回，商店订阅态须在此先落，CTA 才转管理订阅。
        if let purchasedPlan, purchasedPlan != .lifetime, isPlusValue {
            ownedSubscriptionPlan = purchasedPlan
            membershipState = .storeSubscription
            restoreNoneDate = nil
            applyMainButtonState()
            showPurchaseToast(key: "plus.source.purchase_success")
            return
        }
        // 幂等：重查回调与广播同时到账只演一次解锁。授予态恢复
        // 成功也走这里：重算来源，状态转商店订阅／永久。
        guard !isPlusValue else {
            updateMembership()
            return
        }
        isPlusValue = true
        if purchasedPlan == .lifetime { isLifetimeValue = true }
        membershipState = isLifetimeValue ? .lifetime
            : purchasedPlan == nil ? membershipState : .storeSubscription
        switch purchasedPlan {
        case .lifetime:
            // 原有订阅还在续费：入口撤掉，取消提示留着。
            ownedSubscriptionPlan = nil
        case .monthly, .yearly:
            ownedSubscriptionPlan = purchasedPlan
        case nil:
            // 恢复后由当前快照重算，防旧订阅档残留误显；
            // 取消提示标志一并复位，以核回结果为准。
            ownedSubscriptionPlan = nil
        }
        restoreNoneDate = nil
        applyMainButtonState()
        if purchasedPlan == nil { updateMembership() }
        // 购买来源文案：刚买完才报开通成功；恢复不报（不是新开通）。
        if purchasedPlan != nil {
            showPurchaseToast(key: "plus.source.purchase_success")
        }
        playUnlockAnimation()
    }

    // MARK: - 解锁动效（v32 定版）

    /// 皇冠轻跳 .8s（终值 1.06）＋6 颗星 600ms 飘散＋橙色外发光 2.4s 呼吸；
    /// 减动效时直接落位，不播动画。锚点：A 版皇冠图。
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
        star.isUserInteractionEnabled = false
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
}
