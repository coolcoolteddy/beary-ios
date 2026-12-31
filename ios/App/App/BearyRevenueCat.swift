//
//  BearyRevenueCat.swift
//  beary
//
//  Plus 权益唯一来源：RevenueCat（2026-12-11 Li 定全替，取代自搭
//  StoreKit 2 购买／服务端 JWS 验单；BearyPlusStore.swift 已删）。
//  Plus 已上线：configure＋登录绑定＋权益读取，
//  购买／恢复／管理订阅入口在 Plus 页，Offering 与商品拉取见下。
//
//  公开 API key 可进代码（RevenueCat 公开 key 只标识应用，不可写操作）；
//  密钥与商品出处见 ~/workspace/tmp-checks/revenuecat/SETUP.md。
//

import Foundation
import RevenueCat
import UIKit
import StoreKit

/// Plus 套餐（自 BearyPlusStore.swift 原样搬移，零行为变化）。
enum BearyPlusProduct: String, CaseIterable {
    case monthly
    case yearly
    case lifetime

    /// App Store Connect 商品 ID（与服务端白名单同值）。
    var productID: String {
        switch self {
        case .monthly: return "plus1mon"
        case .yearly: return "plus1year"
        case .lifetime: return "plus_lifetime"
        }
    }

    /// 套餐胶囊文案 key（v32 定版：英文胶囊 Monthly/Yearly/Lifetime，
    /// catalog 里中英文同值，见 Localizable.xcstrings）。
    var tierTitleKey: String {
        switch self {
        case .monthly: return "plus.tier.monthly"
        case .yearly: return "plus.tier.yearly"
        case .lifetime: return "plus.tier.lifetime"
        }
    }
}

/// 购买结果：成功不再带服务端验单回包（RevenueCat 直接结算）；取消／
/// 待确认（家长审批等）单独分流，调用方须给明确反馈，不静默吞掉。
enum BearyPlusPurchaseResult {
    case success(BearySale)
    case membershipChanged
    case cancelled
    case pending
    /// 仅在同一身份、商品、环境及 Apple 交易号全部匹配后才能确认。
    case confirming(BearySale?)
    case failure(BearyRevenueCatError)
}

/// Plus 权益快照（Plus 页到期行用，2026-12-20 Li 预览点头）：
/// applyCustomerInfo 时缓存一份，页面同步读、不再单独拉
/// CustomerInfo。只缓存在期权益；过期／无权益为 nil。
/// 扣款问题（billingIssueDetectedAt 非空）单独标记：到期行
/// 让位系统扣款 sheet，不显续费日误导用户。
struct BearyPlusEntitlementSnapshot: Equatable {
    let productID: String
    let expirationDate: Date?
    let willRenew: Bool
    let isTrial: Bool
    let hasBillingIssue: Bool

    /// 权益对应的档位。
    var plan: BearyPlusProduct? {
        BearyPlusProduct.allCases.first { $0.productID == productID }
    }

    var isLifetime: Bool { plan == .lifetime }
}

/// RevenueCat 侧错误。
enum BearyRevenueCatError: Error {
    case productsUnavailable
    case verificationFailed
    case revoked
    case notLoggedIn
    case network
    case unknown
}

extension BearyRevenueOwner {
    static var current: Self {
        let session = SessionManager.shared
        return Self(accountId: session.currentUser?.id, session: session.currentSessionGeneration,
                    epoch: session.currentAuthEpoch)
    }

    // Main-thread credential proof includes the restored offline binding.
    // A replacement cookie awaiting /me has no owner yet.
    var isCurrent: Bool {
        let manager = SessionManager.shared
        guard Thread.isMainThread, self == .current, !manager.cloudSessionExpired else { return false }
        if let accountId { return accountId > 0 && manager.handoffLocalOwner() == accountId }
        return manager.currentSessionToken() == nil
    }
}

/// Plus 权益唯一来源（RevenueCat）。单例，常驻；状态读写与广播一律在主线程。
final class BearyRevenueCat: NSObject, PurchasesDelegate {

    static let shared = BearyRevenueCat()

    /// RevenueCat 公开 API key（App Store 应用 Beary；公开 key，可进代码）。
    static let apiKey = "appl_AqxeBurlWQZYZbZujvkVLNpqdiZ"
    /// Plus 权益 identifier（RevenueCat 后台 Entitlements → plus）。
    static let plusEntitlementID = "plus"
    static var productIDs: [String] { BearyPlusProduct.allCases.map { $0.productID } }

    /// 权益快照变化广播（Plus 页到期行刷新用；权益翻转仍走
    /// bearyPlusStatusChanged，本通知只管快照内容变化，
    /// 如已开通期间取消续费、willRenew 翻转）。
    static let entitlementSnapshotDidUpdateNotification = Notification.Name("BearyPlusEntitlementSnapshotDidUpdate")

    typealias Ticket = BearyRevenueCatLane.Ticket

    private struct Publication {
        let ticket: Ticket
        let sdk: BearyRevenueIdentity
        let snapshot: BearyPlusEntitlementSnapshot?
        let purchasedID: String?
        let requestDate: Date
        let activeSale: BearySale?
        let knownIDs: Set<String>
        let subscriptionID: String?
        var mcpStamp = UUID()

        var mcpGrant: BearyPlusGateLogic.MCPStoreGrant? {
            guard let snapshot else { return nil }
            return .init(ticket: ticket, expirationDate: snapshot.expirationDate, stamp: mcpStamp)
        }
    }

    // Synchronous readers include background Plus gates. Publish all
    // values together. Never call SessionManager / the SDK under this lock.
    private let publicationLock = NSLock()
    private var publication: Publication?
    private var currentPublication: Publication? {
        publicationLock.lock()
        let value = publication
        publicationLock.unlock()
        guard let value, value.ticket.owner == .current,
              !SessionManager.shared.cloudSessionExpired,
              value.sdk == sdkIdentity, value.sdk.matches(value.ticket.owner) else { return nil }
        if Thread.isMainThread && !value.ticket.owner.isCurrent { return nil }
        return value
    }

    var entitlementSnapshot: BearyPlusEntitlementSnapshot? { currentPublication?.snapshot }
    var isPlusActive: Bool { entitlementSnapshot != nil }
    var hasSyncedEntitlement: Bool { currentPublication != nil }

    func isActive(for accountId: Int?) -> Bool {
        guard let accountId, let current = currentPublication else { return false }
        return current.ticket.owner.accountId == accountId && current.snapshot != nil
    }

    /// MCP may borrow only the existing live publication. Do not start a
    /// login, refresh, or second entitlement cache from a background reader.
    func currentMCPTicket(for owner: BearyRevenueOwner, now: Date) -> BearyPlusGateLogic.MCPStoreGrant? {
        guard let accountId = owner.accountId, accountId > 0,
              let current = currentPublication, current.ticket.owner == owner,
              let grant = current.mcpGrant,
              grant.expirationDate.map({ $0 > now }) ?? true else { return nil }
        return grant
    }

    /// Final cancellation check for an existing origin. Sample the clock
    /// after any lock wait. Never call out or hold this lock across a write.
    func isCurrentMCPGrant(_ origin: BearyPlusGateLogic.MCPOrigin) -> Bool {
        publicationLock.withLock {
            origin.matchesStore(publication?.mcpGrant, at: Date())
        }
    }

    // Use the same live grant at the actual nonblocking ACK submission.
    // No SDK, session lookup, I/O or waiting while this lock is held.
    func submitIfCurrentMCPGrant(_ origin: BearyPlusGateLogic.MCPOrigin,
                                 _ start: () -> Bool) -> Bool {
        guard publicationLock.try() else { return false }
        defer { publicationLock.unlock() }
        guard origin.matchesStore(publication?.mcpGrant, at: Date()) else { return false }
        return start()
    }

    @MainActor private lazy var lane = BearyRevenueCatLane()
    private var isConfigured = false
    private var storedReceipt: LocalReceipt?
    private var localReceipt: LocalReceipt? {
        get { publicationLock.withLock { storedReceipt } }
        set { publicationLock.withLock { storedReceipt = newValue } }
    }
    @MainActor private var receiptObserver: Task<Void, Never>?
    @MainActor private var receiptExpiry: Task<Void, Never>?
    @MainActor private var delegateRead: Ticket?

    private var cachedProducts: [String: StoreProduct] = [:]
    private var cachedSKProducts: [String: Product] = [:]

    private override init() { super.init() }

    private var sdkIdentity: BearyRevenueIdentity {
        BearyRevenueIdentity(appUserID: Purchases.shared.appUserID, anonymous: Purchases.shared.isAnonymous)
    }

    // SessionManager also exposes nonisolated refresh entry points.
    private static func onMain(_ work: @escaping @MainActor () -> Void) {
        if Thread.isMainThread { MainActor.assumeIsolated { work() } }
        else { DispatchQueue.main.async { work() } }
    }

    static func configure() {
        onMain {
            guard !shared.isConfigured else { return }
            Purchases.configure(withAPIKey: apiKey)
            shared.isConfigured = true
            Purchases.shared.delegate = shared
            NotificationCenter.default.addObserver(shared, selector: #selector(BearyRevenueCat.identityChanged),
                name: BearyAPI.authEpochDidChange, object: nil) // local-first: allow Observe local credential invalidation only.
            shared.prepareIdentity()
            shared.observeLocalRevocations()
        }
    }

    @MainActor @objc private func identityChanged() {
        // Notifications can arrive after /me already established the new
        // binding. Retire only a stale owner. Session sync owns the retry.
        guard let ticket = lane.requested, !ticket.owner.isCurrent else { return }
        lane.invalidate()
        retireLocalReceipt()
        publish(nil)
    }

    func syncIdentity(userId: Int?) {
        Self.onMain {
            guard userId == SessionManager.shared.currentUser?.id else { return }
            self.prepareIdentity()
        }
    }

    @MainActor private var pendingExit: BearyRevenueExit?

    func explicitExit(_ exit: BearyRevenueExit) {
        Self.onMain {
            guard exit.destination == .current, exit.destination.accountId == nil else { return }
            self.pendingExit = exit
            // A generic nil-owner sync may already be queued. It carries no exit permission.
            self.lane.invalidate()
            self.prepareIdentity(exit: exit)
        }
    }

    @MainActor private var canDisconnectForRestore: Bool {
        let session = SessionManager.shared
        return isConfigured && session.identityResolved && !session.authUnknown && !session.cloudSessionExpired
            && session.isConfirmedLocalGuest && session.currentSessionToken() == nil
            && !BearyPaths.restoreAdmission.blocked
    }

    @MainActor func restoreDisconnect(owner: BearyRevenueOwner) -> BearyRestoreDisconnect? {
        guard canDisconnectForRestore, owner.isCurrent, owner.accountId == nil else { return nil }
        let sdk = sdkIdentity
        guard !sdk.anonymous, !sdk.appUserID.isEmpty else { return nil }
        return BearyRestoreDisconnect(owner: owner, sdk: sdk, revision: lane.generation)
    }

    @MainActor @discardableResult
    private func prepareIdentity(exit: BearyRevenueExit? = nil, forRestore: Bool = false,
                                 disconnect: BearyRestoreDisconnect? = nil,
                                 visible: @escaping @MainActor () -> Bool = { true }) -> Ticket? {
        let owner = BearyRevenueOwner.current
        if pendingExit?.destination != owner { pendingExit = nil }
        guard isConfigured else { return nil }
        guard owner.isCurrent else {
            lane.invalidate()
            retireLocalReceipt()
            publish(nil)
            return nil
        }
        if let ticket = lane.request(owner, sdk: sdkIdentity) {
            retireLocalReceipt()
            lane.enqueue { [self] in
                guard lane.requested == ticket else { return }
                guard owner.isCurrent else { lane.invalidate(); return }
                do {
                    let info: CustomerInfo?
                    if let id = owner.accountId {
                        info = try await Purchases.shared.logIn(String(id)).customerInfo
                    } else {
                        if disconnect != nil && Purchases.shared.isAnonymous {
                            _ = lane.finish(ticket, current: nil, success: nil)
                            return
                        }
                        if !Purchases.shared.isAnonymous {
                            let authorized: Bool
                            if let disconnect {
                                authorized = visible() && canDisconnectForRestore && disconnect.owner == owner
                                    && disconnect.sdk == sdkIdentity && ticket.generation == lane.generation
                            } else if let exit, pendingExit == exit {
                                authorized = exit.permits(current: .current, sdk: sdkIdentity,
                                    local: SessionManager.shared.isConfirmedLocalGuest && !SessionManager.shared.authUnknown)
                            } else {
                                authorized = false
                            }
                            guard authorized else {
                                _ = lane.finish(ticket, current: nil, success: nil)
                                return
                            }
                            _ = try await Purchases.shared.logOut()
                            guard lane.requested == ticket, owner.isCurrent, pendingExit == exit,
                                  disconnect == nil || (visible() && canDisconnectForRestore),
                                  SessionManager.shared.isConfirmedLocalGuest, Purchases.shared.isAnonymous else {
                                _ = lane.finish(ticket, current: nil, success: nil)
                                return
                            }
                        }
                        pendingExit = nil
                        info = nil
                    }
                    guard lane.finish(ticket, current: owner.isCurrent ? owner : nil,
                                      success: sdkIdentity) else { return }
                    if let info { applyCustomerInfo(info, for: ticket) }
                    else if exit == nil && !forRestore { resumeMembership(ticket) }
                } catch {
                    // An offline login can leave the SDK on its previous ID.
                    // Release only this request. The next explicit read can retry.
                    _ = lane.finish(ticket, current: nil, success: nil)
                }
            }
            publish(nil)
        }
        guard lane.requested?.owner == owner, owner.isCurrent else { return nil }
        return lane.requested
    }

    /// Pin intent before product lookup. A pending login occupies the FIFO
    /// ahead of the operation. Only a successful binding permits dispatch.
    @MainActor func beginCommerce() -> Ticket? {
        Self.configure()
        guard let ticket = prepareIdentity(), ticket.owner.accountId != nil else { return nil }
        return ticket
    }

    @MainActor func accepts(_ ticket: Ticket) -> Bool {
        isConfigured && lane.accepts(ticket, current: ticket.owner.isCurrent ? ticket.owner : nil, sdk: sdkIdentity)
    }

    @MainActor func confirmedRestore(_ origin: Ticket) -> Bool {
        guard accepts(origin), let current = currentPublication else { return false }
        return current.ticket == origin && current.purchasedID != nil
    }

    @MainActor func confirmedSale(_ origin: Ticket, _ sale: BearySale) -> Bool {
        guard accepts(origin), let current = currentPublication else { return false }
        return current.ticket == origin && current.activeSale == sale
    }

    @MainActor func upgradeIntent(from plan: BearyPlusProduct) -> BearyChargeIntent? {
        guard plan == .monthly || plan == .yearly, let current = currentPublication,
              accepts(current.ticket), current.subscriptionID == plan.productID else { return nil }
        return .upgrade(ticket: current.ticket, from: plan.productID)
    }

    func refreshEntitlement(completion: ((Bool) -> Void)? = nil) {
        Self.onMain {
            guard let ticket = self.prepareIdentity(), ticket.owner.accountId != nil else {
                completion?(false)
                return
            }
            self.readEntitlement(ticket, completion: completion)
        }
    }

    @MainActor private func readEntitlement(_ ticket: Ticket, completion: ((Bool) -> Void)?) {
        lane.enqueue { [self] in
            guard accepts(ticket) else { completion?(false); return }
            if let info = try? await Purchases.shared.customerInfo(),
               info.requestDate >= (currentPublication?.requestDate ?? .distantPast) {
                applyCustomerInfo(info, for: ticket)
            }
            completion?(accepts(ticket) && isPlusActive)
        }
    }

    @MainActor private func publish(_ next: Publication?) {
        let wasPlus = SessionManager.shared.isPlus
        publicationLock.lock()
        let previous = publication
        publication = next
        // Only a semantically identical refresh keeps the old stamp. Each
        // newly constructed publication already has a fresh one, even on ABA.
        if let previous, let next, previous.ticket == next.ticket, previous.sdk == next.sdk,
           (previous.snapshot != nil) == (next.snapshot != nil),
           previous.snapshot?.expirationDate == next.snapshot?.expirationDate {
            publication?.mcpStamp = previous.mcpStamp
        }
        publicationLock.unlock()
        guard previous?.snapshot != next?.snapshot || previous?.purchasedID != next?.purchasedID
                || previous?.activeSale != next?.activeSale || previous?.subscriptionID != next?.subscriptionID else { return }
        BearyBroadcast.post(name: Self.entitlementSnapshotDidUpdateNotification, object: nil)
        // Keep server grants, free access and developer overrides authoritative.
        let active = SessionManager.shared.isPlus
        if active != wasPlus || (previous?.snapshot != nil && !active) {
            BearyBroadcast.post(name: .bearyPlusStatusChanged, object: nil, userInfo: ["isPlus": active])
        }
    }

    @MainActor private func applyCustomerInfo(_ info: CustomerInfo, for ticket: Ticket) {
        guard accepts(ticket) else { return }
        let entitlement = info.entitlements[Self.plusEntitlementID]
        let snapshot = entitlement?.isActive == true ? entitlement.map {
            BearyPlusEntitlementSnapshot(
                productID: $0.productIdentifier,
                expirationDate: $0.expirationDate,
                willRenew: $0.willRenew,
                isTrial: $0.periodType == .trial,
                hasBillingIssue: $0.billingIssueDetectedAt != nil)
        } : nil
        let purchasedID = BearyReceiptEvidence.purchasedID(
            activeID: snapshot?.productID,
            knownPurchaseStore: entitlement.map { $0.store != .promotional && $0.store != .unknownStore } ?? false,
            purchasedIDs: info.allPurchasedProductIdentifiers)
        var subscriptionID: String?
        if let snapshot, snapshot.plan == .monthly || snapshot.plan == .yearly,
           info.subscriptionsByProductIdentifier[snapshot.productID]?.isActive == true {
            subscriptionID = snapshot.productID
        }
        let knownIDs = Set(info.subscriptionsByProductIdentifier.values.compactMap { $0.storeTransactionId })
            .union(info.nonSubscriptions.map { $0.storeTransactionIdentifier })
        publish(Publication(ticket: ticket, sdk: sdkIdentity, snapshot: snapshot, purchasedID: purchasedID,
                            requestDate: info.requestDate, activeSale: activeSale(in: info),
                            knownIDs: knownIDs, subscriptionID: subscriptionID))
    }

    private func activeSale(in info: CustomerInfo) -> BearySale? {
        guard let entitlement = info.entitlements[Self.plusEntitlementID], entitlement.isActive,
              entitlement.store == .appStore, entitlement.ownershipType == .purchased else { return nil }
        let id = entitlement.productIdentifier
        if id == BearyPlusProduct.lifetime.productID {
            let record = info.nonSubscriptions.last {
                $0.productIdentifier == id && $0.store == .appStore && $0.isSandbox == entitlement.isSandbox
            }
            return BearySale(productID: id, transactionID: record?.storeTransactionIdentifier,
                             sandbox: entitlement.isSandbox)
        }
        guard let sub = info.subscriptionsByProductIdentifier[id], sub.productIdentifier == id,
              sub.isActive, sub.refundedAt == nil, sub.store == .appStore,
              sub.isSandbox == entitlement.isSandbox, sub.ownershipType == .purchased else { return nil }
        return BearySale(productID: id, transactionID: sub.storeTransactionId, sandbox: sub.isSandbox)
    }

    private func newSale(_ transaction: StoreTransaction, for product: Product,
                         prior: Publication) -> BearySale? {
        guard transaction.productIdentifier == product.id, let apple = transaction.sk2Transaction,
              apple.productID == product.id, apple.revocationDate == nil, apple.ownershipType == .purchased,
              apple.reason == .purchase, String(apple.id) == transaction.transactionIdentifier,
              apple.environment == .production || apple.environment == .sandbox,
              let sale = BearySale(productID: product.id, transactionID: transaction.transactionIdentifier,
                                   sandbox: apple.environment == .sandbox),
              sale.isNew(for: product.id, knownIDs: prior.knownIDs) else { return nil }
        return sale
    }

    func purchases(_ purchases: Purchases, receivedUpdated _: CustomerInfo) {
        // The delegate carries no originating appUserID. originalAppUserId
        // can be an alias. Use the event only to read the bound user's cache.
        Self.onMain {
            guard let ticket = self.lane.requested, self.accepts(ticket),
                  self.delegateRead != ticket else { return }
            self.delegateRead = ticket
            self.readEntitlement(ticket) { _ in
                if self.delegateRead == ticket { self.delegateRead = nil }
            }
        }
    }

    // MARK: - 商品与购买（Plus 页用）

    /// 默认 Offering（Plus 页用）：取 offerings.current 的三档包，按
    /// packageType 映射到 BearyPlusProduct；包内商品一并写进缓存，
    /// 供 product(for:) 与 purchase(_:) 用。取不到或无包时回
    /// .productsUnavailable，由调用方回落 loadProducts。
    func loadOfferingPackages(completion: @escaping (Result<[BearyPlusProduct: Package], BearyRevenueCatError>) -> Void) {
        guard isConfigured else { completion(.failure(.productsUnavailable)); return }
        Task {
            do {
                let offerings = try await Purchases.shared.offerings()
                guard let current = offerings.current else {
                    await MainActor.run { completion(.failure(.productsUnavailable)) }
                    return
                }
                var byPlan: [BearyPlusProduct: Package] = [:]
                for package in current.availablePackages {
                    let plan: BearyPlusProduct?
                    switch package.packageType {
                    case .monthly: plan = .monthly
                    case .annual: plan = .yearly
                    case .lifetime: plan = .lifetime
                    default: plan = BearyPlusProduct.allCases.first { $0.productID == package.storeProduct.productIdentifier }
                    }
                    if let plan { byPlan[plan] = package }
                }
                await MainActor.run {
                    var byId = self.cachedProducts
                    var skById = self.cachedSKProducts
                    for package in current.availablePackages {
                        byId[package.storeProduct.productIdentifier] = package.storeProduct
                        if let sk = package.storeProduct.sk2Product { skById[sk.id] = sk }
                    }
                    self.cachedProducts = byId
                    self.cachedSKProducts = skById
                    guard !byPlan.isEmpty else {
                        completion(.failure(.productsUnavailable))
                        return
                    }
                    completion(.success(byPlan))
                }
            } catch {
                await MainActor.run { completion(.failure(.productsUnavailable)) }
            }
        }
    }

    /// 拉三件 Plus 商品＋早鸟免费档（StoreKit Product，供 Plus 页渲染价格）。
    /// 拉不到任何一件回 .productsUnavailable。
    func loadProducts(completion: @escaping (Result<[Product], BearyRevenueCatError>) -> Void) {
        guard isConfigured else { completion(.failure(.productsUnavailable)); return }
        Task {
            let storeProducts = await Purchases.shared.products(Self.productIDs)
            let products = storeProducts.compactMap { $0.sk2Product }
            await MainActor.run {
                var byId: [String: StoreProduct] = [:]
                for sp in storeProducts { byId[sp.productIdentifier] = sp }
                self.cachedProducts = byId
                var skById: [String: Product] = [:]
                for p in products { skById[p.id] = p }
                self.cachedSKProducts = skById
                guard !products.isEmpty else {
                    completion(.failure(.productsUnavailable))
                    return
                }
                completion(.success(products))
            }
        }
    }

    func product(for plan: BearyPlusProduct) -> Product? {
        cachedSKProducts[plan.productID]
    }

    // Keep the existing product lookup. Its value cannot authenticate a receipt.
    @MainActor func purchase(_ product: Product, origin: Ticket,
                             intent: BearyChargeIntent, supplementalGrant: Bool,
                             stillVisible: @escaping @MainActor () -> Bool,
                             completion: @escaping (BearyPlusPurchaseResult) -> Void) {
        guard let storeProduct = self.cachedProducts[product.id] else {
            completion(.failure(.productsUnavailable))
            return
        }
        guard lane.trade({ [self] in
            guard accepts(origin), stillVisible() else {
                completion(.failure(.network))
                return
            }
            do {
                // A login or a refresh ahead of this gesture can have granted Plus.
                // Also check the owner-keyed SDK cache if its delegate read is behind us.
                guard let bound = currentPublication, bound.ticket == origin,
                      storeProduct.productIdentifier == product.id else {
                    completion(.failure(.verificationFailed))
                    return
                }
                if let cached = Purchases.shared.cachedCustomerInfo {
                    let plus = cached.entitlements[Self.plusEntitlementID]
                    let cachedPlan = plus?.isActive == true ? plus?.productIdentifier : nil
                    if cached.requestDate > bound.requestDate ||
                        (cached.requestDate == bound.requestDate && bound.snapshot == nil && cachedPlan != nil) {
                        applyCustomerInfo(cached, for: origin)
                    } else if cached.requestDate == bound.requestDate, case .upgrade = intent,
                              cachedPlan != bound.subscriptionID {
                        completion(.membershipChanged)
                        return
                    }
                }
                guard let current = currentPublication, current.ticket == origin else {
                    completion(.failure(.verificationFailed))
                    return
                }
                let session = SessionManager.shared
                let permanent = current.snapshot?.isLifetime == true ||
                    (session.currentUser?.plusUntil ?? 0) >= BearyPlusGate.permanentPlusUntilMs
                let member = supplementalGrant || current.snapshot != nil || session.isPlus ||
                    BearyPlusGate.realPlusState(user: session.currentUser) == true
                // grantJoin 只认商店权益防重扣：服务端授予在期不是
                // 已订阅，购买时快照若已有商店权益仍被 member 拦下。
                let permitsMember = intent.isGrantJoin ? current.snapshot != nil : member
                if case .upgrade = intent, let end = current.snapshot?.expirationDate, end <= Date() {
                    completion(.membershipChanged)
                    refreshEntitlement()
                    return
                }
                guard intent.permits(origin: origin, productID: product.id,
                                     lifetimeID: BearyPlusProduct.lifetime.productID,
                                     member: permitsMember, permanent: permanent,
                                     subscriptionID: current.subscriptionID) else {
                    completion(.membershipChanged)
                    return
                }
                guard accepts(origin), stillVisible() else { completion(.failure(.network)); return }
                let result = try await submitPurchase(storeProduct)
                guard accepts(origin) else { completion(.failure(.verificationFailed)); return }
                if result.userCancelled { completion(.cancelled); return }
                let sale = result.transaction.flatMap { transaction in
                    newSale(transaction, for: product, prior: current)
                }
                applyCustomerInfo(result.customerInfo, for: origin)
                if accepts(origin), sale.map({ confirmedSale(origin, $0) }) != true,
                   let current = try? await Purchases.shared.customerInfo(fetchPolicy: .fetchCurrent) {
                    applyCustomerInfo(current, for: origin)
                }
                guard accepts(origin) else { completion(.failure(.verificationFailed)); return }
                SessionManager.shared.refreshMe()
                guard accepts(origin) else { completion(.failure(.verificationFailed)); return }
                if let sale, confirmedSale(origin, sale) {
                    completion(.success(sale))
                } else {
                    completion(.confirming(sale))
                }
            } catch {
                guard accepts(origin) else { completion(.failure(.verificationFailed)); return }
                switch (error as NSError).asErrorCode {
                case .paymentPendingError: completion(.pending)
                case .purchaseCancelledError: completion(.cancelled)
                case .productNotAvailableForPurchaseError: completion(.failure(.productsUnavailable))
                default: completion(.failure(.unknown))
                }
            }
        }) else { completion(.failure(.unknown)); return }
    }

    @MainActor func restorePurchases(origin: Ticket, stillVisible: @escaping @MainActor () -> Bool,
                                     completion: @escaping (Result<BearyRestoreOutcome, BearyRevenueCatError>) -> Void) {
        guard lane.trade({ [self] in
            guard accepts(origin), stillVisible() else { completion(.failure(.network)); return }
            do {
                let info = try await Purchases.shared.restorePurchases()
                guard accepts(origin) else { completion(.failure(.verificationFailed)); return }
                applyCustomerInfo(info, for: origin)
                guard accepts(origin) else { completion(.failure(.verificationFailed)); return }
                let serverPlus = await confirmedServerPlus(origin)
                guard accepts(origin) else { completion(.failure(.verificationFailed)); return }
                var evidence = isPlusActive || !info.allPurchasedProductIdentifiers.isEmpty
                if !confirmedRestore(origin) {
                    let freshInfo = try? await Purchases.shared.customerInfo(fetchPolicy: .fetchCurrent)
                    guard accepts(origin) else { completion(.failure(.verificationFailed)); return }
                    guard let fresh = freshInfo else { completion(.success(.unconfirmed)); return }
                    applyCustomerInfo(fresh, for: origin)
                    evidence = evidence || isPlusActive || !fresh.allPurchasedProductIdentifiers.isEmpty
                    guard accepts(origin) else { completion(.failure(.verificationFailed)); return }
                    if !isPlusActive && !evidence { evidence = await hasStoreEvidence() }
                }
                guard accepts(origin) else { completion(.failure(.verificationFailed)); return }
                completion(.success(.resolve(confirmed: confirmedRestore(origin), serverPlus: serverPlus, purchaseEvidence: evidence)))
            } catch {
                completion(.failure(.unknown))
            }
        }) else { completion(.failure(.unknown)); return }
    }

    @MainActor private func confirmedServerPlus(_ origin: Ticket) async -> Bool? {
        await withCheckedContinuation { continuation in
            let session = SessionManager.shared
            session.refreshMe { result in
                guard case .success(let user?) = result, let id = user.id, id == origin.owner.accountId,
                      session.hasCurrentConfirmedMeCredential(accountId: id, epoch: origin.owner.epoch) else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: BearyPlusGate.realPlusState(user: user))
            }
        }
    }

    // Device receipts are not Beary account proof. Even an unverified or
    // unfinished item vetoes an empty diagnosis. Never finish or transfer it.
    @MainActor private func hasStoreEvidence() async -> Bool {
        for await _ in StoreKit.Transaction.currentEntitlements { return true }
        for await _ in StoreKit.Transaction.unfinished { return true }
        return false
    }
}

// Display identifiers only. Neither value participates in login, diary routing or SDK identity.
enum BearyMembershipUID {
    private static let installationKey = "beary.membership.installation.v1"
    static let installation: String = {
        let key = installationKey
        if let id = UserDefaults.standard.string(forKey: key), UUID(uuidString: id) != nil { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: key)
        return id
    }()
    static let linkedKey = "beary.membership.resolved.v1"
    static var display: String { UserDefaults.standard.string(forKey: linkedKey) ?? installation }
}

private final class MembershipTransport: NSObject, URLSessionTaskDelegate {
    struct Reply: Decodable {
        let ok: Bool
        let uid: String
        let expiresAt: Int64
        let source: String
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, // local-first: allow isolated Apple membership proof (docs/local-first.md)
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func resolve(_ proof: String, store: Bool) async throws -> Reply {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForResource = 20
        let client = URLSession(configuration: configuration, delegate: self, delegateQueue: nil) // local-first: allow isolated Apple membership proof (docs/local-first.md)
        defer { client.invalidateAndCancel() }
        let endpoint = URL(string: "https://teddyhn.com/mcp/membership/v1/resolve")!
        var request = URLRequest(url: endpoint) // local-first: allow isolated Apple membership proof (docs/local-first.md)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let key = store ? "transactionJWS" : "appTransactionJWS"
        request.httpBody = try JSONEncoder().encode([key: proof])
        let (data, response) = try await client.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url == endpoint, data.count <= 4096 else { throw URLError(.badServerResponse) }
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        guard reply.ok, reply.source == (store ? "store" : "testflight"),
              reply.expiresAt > Int64(Date.nowMs), reply.expiresAt <= Int64(Date.nowMs) + 600_000,
              (reply.uid.utf8.count == 10 && reply.uid.utf8.allSatisfy({ (48...57).contains($0) }))
                || (reply.uid.hasPrefix("m_") && reply.uid.utf8.count == 38
                    && UUID(uuidString: String(reply.uid.dropFirst(2)))?.uuidString.lowercased() == String(reply.uid.dropFirst(2)))
        else {
            throw URLError(.cannotParseResponse)
        }
        return reply
    }
}

extension BearyRevenueCat {
    private struct LocalReceipt {
        let ticket: Ticket
        let plan: BearyPlusProduct
        let expiry: Date
        let transaction: UInt64?
        let appleExpiry: Date?
        let verifiedIDs: [BearyLocalProofID]
        let sdk: BearyRevenueIdentity
        let deadline: ContinuousClock.Instant
    }

    // Both entry points must hold the same FIFO trade until the SDK returns.
    @MainActor private func submitPurchase(_ product: StoreProduct) async throws -> PurchaseResultData {
        try await Purchases.shared.purchase(product: product)
    }

    @MainActor private func localBound(_ ticket: Ticket) -> Bool {
        isConfigured && ticket.owner.accountId == nil && SessionManager.shared.isConfirmedLocalGuest
            && !SessionManager.shared.authUnknown && !BearyPaths.restoreAdmission.blocked
            && ticket.owner.isCurrent && lane.isBound(ticket, current: .current, sdk: sdkIdentity)
    }

    private var currentLocalReceipt: LocalReceipt? {
        guard let receipt = localReceipt, receipt.expiry > Date(), ContinuousClock.now < receipt.deadline,
              receipt.ticket.owner == .current, receipt.sdk == sdkIdentity, receipt.sdk.anonymous,
              !SessionManager.shared.authUnknown, !SessionManager.shared.cloudSessionExpired,
              SessionManager.shared.isConfirmedLocalGuest, !BearyPaths.restoreAdmission.blocked,
              localReceipt?.deadline == receipt.deadline else { return nil }
        if Thread.isMainThread {
            guard MainActor.assumeIsolated({ self.localBound(receipt.ticket) }) else { return nil }
        }
        return receipt
    }

    var localPlan: BearyPlusProduct? { currentLocalReceipt?.plan }
    var localSubscriptionExpiry: Date? { currentLocalReceipt?.appleExpiry }
    var localLifetimeHasSubscription: Bool {
        guard let receipt = currentLocalReceipt, receipt.plan == .lifetime,
              receipt.verifiedIDs.count == 2, let expiry = receipt.verifiedIDs.last?.expiry else { return false }
        return expiry > Date()
    }

    @MainActor private func retireLocalReceipt() {
        guard localReceipt != nil else { return }
        localReceipt = nil
        receiptExpiry?.cancel()
        if SessionManager.shared.isConfirmedLocalGuest {
            BearyBroadcast.post(name: .bearyPlusStatusChanged, object: nil, userInfo: ["isPlus": false])
        }
    }

    @MainActor private func observeLocalRevocations() {
        receiptObserver = Task { @MainActor [weak self] in
            for await update in StoreKit.Transaction.updates {
                guard let self, let ticket = self.lane.requested, self.localBound(ticket),
                      UserDefaults.standard.string(forKey: BearyMembershipUID.linkedKey + ".source") == "store"
                else { continue }
                let receipt = self.localReceipt
                guard case .verified(let transaction) = update else {
                    if Self.productIDs.contains(update.unsafePayloadValue.productID) { self.retireLocalReceipt() }
                    continue
                }
                guard Self.productIDs.contains(transaction.productID) else { continue }
                if receipt?.verifiedIDs.contains(Self.proofID(transaction)) == true,
                   transaction.revocationDate == nil, !transaction.isUpgraded { continue }
                self.retireLocalReceipt()
                // A revoked subscription must not strand a separately verified lifetime.
                if (transaction.revocationDate != nil || transaction.isUpgraded),
                   receipt?.verifiedIDs.count != 2 { continue }
                self.lane.enqueue { [weak self] in self?.resumeMembership(ticket) }
            }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(recheckLocalReceipt),
            name: UIApplication.willEnterForegroundNotification, object: nil)
    }

    @MainActor private func resumeMembership(_ ticket: Ticket) {
        guard localBound(ticket), localPlan == nil, !BearyPaths.restoreAdmission.blocked,
              let linked = UserDefaults.standard.string(forKey: BearyMembershipUID.linkedKey),
              !linked.isEmpty else { return }
        runMembership(owner: ticket.owner, purchase: nil, renewal: nil, resuming: true, visible: {
            UserDefaults.standard.string(forKey: BearyMembershipUID.linkedKey) == linked
        }, completion: { _ in })
    }

    @MainActor @objc private func recheckLocalReceipt() {
        if localPlan == nil, let ticket = lane.requested {
            resumeMembership(ticket)
            return
        }
        guard let receipt = localReceipt, let id = receipt.transaction else { return }
        Task { @MainActor in
            let proofs = await self.currentProofs()
            guard self.localReceipt?.transaction == id, self.localReceipt?.ticket == receipt.ticket else { return }
            if !self.localBound(receipt.ticket) || proofs?.map({ Self.proofID($0.0) }) != receipt.verifiedIDs {
                self.retireLocalReceipt()
                if proofs?.isEmpty == false {
                    self.lane.enqueue { [weak self] in self?.resumeMembership(receipt.ticket) }
                }
            }
        }
    }

    private static func proofID(_ transaction: StoreKit.Transaction) -> BearyLocalProofID {
        BearyLocalProofID(id: transaction.id, product: transaction.productID, expiry: transaction.expirationDate)
    }

    @MainActor private func currentProofs() async -> [(StoreKit.Transaction, String)]? {
        var results: [(StoreKit.Transaction, String)] = []
        for await result in StoreKit.Transaction.currentEntitlements {
            guard case .verified(let tx) = result else { return nil }
            guard Self.productIDs.contains(tx.productID) else { continue }
            guard tx.revocationDate == nil, !tx.isUpgraded, tx.ownershipType == .purchased,
                  tx.environment == .production || tx.environment == .sandbox,
                  tx.productID == BearyPlusProduct.lifetime.productID || (tx.expirationDate ?? .distantPast) > Date()
            else { return nil }
            results.append((tx, result.jwsRepresentation))
        }
        guard let ordered = BearyLocalProofID.ordered(results.map { Self.proofID($0.0) },
                lifetime: BearyPlusProduct.lifetime.productID) else { return nil }
        if ordered.first?.id != results.first?.0.id { results.reverse() }
        return results
    }

    @MainActor private func scheduleRenewal(_ receipt: LocalReceipt) {
        receiptExpiry = Task { @MainActor [weak self] in
            let remaining = receipt.expiry.timeIntervalSinceNow
            if remaining > 45 {
                do { try await Task.sleep(for: .seconds(remaining - 30)) } catch { return }
                guard let self, self.localReceipt?.expiry == receipt.expiry,
                      self.localBound(receipt.ticket) else { return }
                self.runMembership(owner: receipt.ticket.owner, purchase: nil, renewal: receipt, visible: {
                    self.localReceipt?.expiry == receipt.expiry && receipt.expiry > Date()
                }) { result in
                    if case .success = result { return }
                    if self.localReceipt?.expiry == receipt.expiry { self.retireLocalReceipt() }
                }
            }
            do { try await Task.sleep(for: .seconds(max(0, receipt.expiry.timeIntervalSinceNow))) }
            catch { return }
            if self?.localReceipt?.expiry == receipt.expiry { self?.retireLocalReceipt() }
        }
    }

    enum LocalResult { case success, cancelled, pending, failed, unconfirmed }

    @MainActor func localCommerce(owner: BearyRevenueOwner, purchase: BearyPlusProduct?,
                                  disconnect: BearyRestoreDisconnect? = nil,
                                  visible: @escaping @MainActor () -> Bool,
                                  completion: @escaping @MainActor (LocalResult) -> Void) {
        if disconnect != nil || (purchase == nil && lane.requested == nil) {
            guard purchase == nil, owner.accountId == nil, owner.isCurrent, visible(),
                  canDisconnectForRestore else { completion(.failed); return }
            if let disconnect {
                guard disconnect.owner == owner,
                      disconnect.permits(current: .current, live: sdkIdentity, revision: lane.generation,
                                         local: canDisconnectForRestore) else { completion(.failed); return }
                pendingExit = nil
                lane.invalidate()
            } else if !sdkIdentity.anonymous {
                completion(.failed)
                return
            }
            guard let retry = prepareIdentity(forRestore: true, disconnect: disconnect, visible: visible) else {
                completion(.failed)
                return
            }
            lane.enqueue { [self] in
                guard localBound(retry), visible() else { completion(.failed); return }
                runMembership(owner: owner, purchase: nil, renewal: nil, visible: visible, completion: completion)
            }
            return
        }
        runMembership(owner: owner, purchase: purchase, renewal: nil, visible: visible, completion: completion)
    }

    @MainActor private func runMembership(owner: BearyRevenueOwner, purchase: BearyPlusProduct?, renewal: LocalReceipt?, resuming: Bool = false,
                                  visible: @escaping @MainActor () -> Bool,
                                  completion: @escaping @MainActor (LocalResult) -> Void) {
        guard isConfigured, owner == .current, owner.accountId == nil,
              let ticket = lane.requested, ticket.owner == owner, localBound(ticket), visible()
        else { completion(.failed); return }
        #if BEARY_VERIFIED_ANONYMOUS_COMMERCE
        let selected = purchase.flatMap { cachedProducts[$0.productID] }
        #endif
        guard lane.trade({ [self] in
            var outcome = LocalResult.failed
            defer { completion(outcome) }
            guard localBound(ticket), visible() else { return }
            do {
                var saleID: UInt64?
                if let purchase {
                    #if BEARY_VERIFIED_ANONYMOUS_COMMERCE
                    guard localPlan == nil, let selected, selected.productIdentifier == purchase.productID,
                          let cached = cachedProducts[purchase.productID], cached === selected,
                          let prior = await currentProofs(), prior.isEmpty, localBound(ticket) else {
                        outcome = .unconfirmed
                        return
                    }
                    for await _ in StoreKit.Transaction.unfinished { outcome = .unconfirmed; return }
                    let before = try await Purchases.shared.customerInfo(fetchPolicy: .fetchCurrent)
                    guard before.entitlements[Self.plusEntitlementID]?.isActive != true,
                          localBound(ticket), visible(), cachedProducts[purchase.productID] === selected else {
                        outcome = .unconfirmed
                        return
                    }
                    let sale = try await submitPurchase(selected)
                    guard localBound(ticket) else { return }
                    if sale.userCancelled { outcome = .cancelled; return }
                    outcome = .unconfirmed
                    guard let transaction = sale.transaction, let apple = transaction.sk2Transaction,
                          apple.reason == .purchase, apple.productID == purchase.productID,
                          String(apple.id) == transaction.transactionIdentifier else { return }
                    saleID = apple.id
                    #else
                    return
                    #endif
                } else if renewal == nil && !resuming {
                    // Explicit StoreKit restore. No SDK transfer or alias before resolving ownership.
                    try await StoreKit.AppStore.sync()
                }
                outcome = .unconfirmed
                guard localBound(ticket), visible(), let proofs = await currentProofs(),
                      localBound(ticket), visible(), purchase == nil || proofs.count == 1 else { return }
                let ids = proofs.map { Self.proofID($0.0) }
                let proof: String
                let plan: BearyPlusProduct
                let source = UserDefaults.standard.string(forKey: BearyMembershipUID.linkedKey + ".source")
                if resuming && source != "testflight" && source != "store" { return }
                let tfLinked = source == "testflight"
                if (resuming || renewal != nil) && !tfLinked && proofs.isEmpty { return }
                let tx = tfLinked && purchase == nil ? nil : proofs.first?.0
                if let tx, let signed = proofs.first?.1 {
                    guard let match = BearyPlusProduct.allCases.first(where: { $0.productID == tx.productID }),
                          purchase == nil || (purchase == match && saleID == tx.id) else { return }
                    plan = match
                    proof = signed
                } else {
                    guard purchase == nil else { return }
                    let history = try await AppTransaction.shared
                    guard case .verified = history else { return }
                    plan = .lifetime
                    proof = history.jwsRepresentation
                }
                guard localBound(ticket), visible() else { return }
                if let renewal {
                    guard renewal.ticket == ticket, renewal.transaction == tx?.id,
                          renewal.plan == plan, localReceipt?.expiry == renewal.expiry else { return }
                }
                let reply = try await MembershipTransport().resolve(proof, store: tx != nil)
                guard localBound(ticket), visible() else { return }
                let defaults = UserDefaults.standard
                let key = BearyMembershipUID.linkedKey
                guard defaults.object(forKey: key) == nil || defaults.string(forKey: key) == reply.uid else { return }
                var end = Date(timeIntervalSince1970: Double(reply.expiresAt) / 1000)
                if let tx {
                    // A read cannot transfer a purchase. Apple + service can restore
                    // even when a new anonymous SDK customer has no matching record.
                    if purchase != nil {
                        let info = try await Purchases.shared.customerInfo(fetchPolicy: .fetchCurrent)
                        guard localBound(ticket), let plus = info.entitlements[Self.plusEntitlementID],
                              plus.isActive, plus.productIdentifier == tx.productID else { return }
                        end = min(end, plus.expirationDate ?? .distantFuture)
                    }
                    if proofs.count == 2 {
                        guard plan == .lifetime, purchase == nil, localBound(ticket), visible() else { return }
                        let other = try await MembershipTransport().resolve(proofs[1].1, store: true)
                        guard localBound(ticket), visible(),
                              BearyLocalProofID.agrees(uid: reply.uid, linked: defaults.string(forKey: key),
                                                       secondary: other.uid) else { return }
                        end = min(end, Date(timeIntervalSince1970: Double(other.expiresAt) / 1000))
                    }
                    guard let fresh = await currentProofs(), fresh.map({ Self.proofID($0.0) }) == ids,
                          fresh.first?.0.id == tx.id else { return }
                    end = min(end, tx.expirationDate ?? .distantFuture)
                }
                guard localBound(ticket), visible(), end > Date(),
                      defaults.object(forKey: key) == nil || defaults.string(forKey: key) == reply.uid else { return }
                guard reply.source != "testflight" || reply.uid.utf8.count == 10 else { return }
                defaults.set(reply.uid, forKey: key)
                defaults.set(reply.source, forKey: key + ".source")
                guard defaults.string(forKey: key) == reply.uid else { return }
                receiptExpiry?.cancel()
                localReceipt = LocalReceipt(ticket: ticket, plan: plan, expiry: end, transaction: tx?.id,
                    appleExpiry: tx?.expirationDate, verifiedIDs: tx == nil ? [] : ids, sdk: sdkIdentity,
                    deadline: ContinuousClock.now.advanced(by: .seconds(min(600, end.timeIntervalSinceNow))))
                if let receipt = localReceipt { scheduleRenewal(receipt) }
                outcome = .success
                BearyBroadcast.post(name: .bearyPlusStatusChanged, object: nil, userInfo: ["isPlus": true])
            } catch {
                switch (error as NSError).asErrorCode {
                case .purchaseCancelledError: outcome = .cancelled
                case .paymentPendingError: outcome = .pending
                default: break
                }
            }
        }) else { completion(.failed); return }
    }
}
