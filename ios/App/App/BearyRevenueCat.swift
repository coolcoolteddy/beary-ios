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
import StoreKit
import UIKit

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
    /// Display-only: the active entitlement may be lifetime even while a separate plan renews.
    let hasRenewingPlusPlan: Bool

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
    @MainActor private var delegateRead: Ticket?

    private var localReceipt: LocalReceipt?
    @MainActor private var localRenewal: Task<Void, Never>?
    @MainActor private var localObserver: Task<Void, Never>?
    @MainActor private var localRestoreGeneration = UUID()

    private var cachedProducts: [String: StoreProduct] = [:]
    private var cachedSKProducts: [String: Product] = [:]
    // Paywall display catalog, separate from the existing entitlement lane.
    @MainActor private(set) var paywallCatalogRevision: UInt64 = 0
    @MainActor private var lastOfferingProductIDs: Set<String>?
    static let paywallCatalogDidChange = Notification.Name("BearyPaywallCatalogDidChange")
    @MainActor var canReadPaywallCatalog: Bool { isConfigured }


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
        }
    }

    @MainActor @objc private func identityChanged() {
        // Notifications can arrive after /me already established the new
        // binding. Retire only a stale owner. Session sync owns the retry.
        guard let ticket = lane.requested, !ticket.owner.isCurrent else { return }
        lane.invalidate()
        publish(nil)
    }

    func syncIdentity(userId: Int?) {
        Self.onMain {
            guard userId == SessionManager.shared.currentUser?.id else { return }
            self.prepareIdentity()
        }
    }

    @MainActor @discardableResult
    private func prepareIdentity() -> Ticket? {
        let owner = BearyRevenueOwner.current
        guard isConfigured else { return nil }
        guard owner.isCurrent else {
            lane.invalidate()
            publish(nil)
            return nil
        }
        if let ticket = lane.request(owner, sdk: sdkIdentity) {
            lane.enqueue { [self] in
                guard lane.requested == ticket else { return }
                guard owner.isCurrent else { lane.invalidate(); return }
                do {
                    let info: CustomerInfo?
                    if let id = owner.accountId {
                        info = try await Purchases.shared.logIn(String(id)).customerInfo
                    } else {
                        if !Purchases.shared.isAnonymous { _ = try await Purchases.shared.logOut() }
                        info = nil
                    }
                    guard lane.finish(ticket, current: owner.isCurrent ? owner : nil,
                                      success: sdkIdentity) else { return }
                    if let info { applyCustomerInfo(info, for: ticket) }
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
                hasBillingIssue: $0.billingIssueDetectedAt != nil,
                hasRenewingPlusPlan: Self.hasRenewingPlusPlan(in: info, sandbox: $0.isSandbox))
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

    private static func hasRenewingPlusPlan(in info: CustomerInfo, sandbox: Bool) -> Bool {
        [BearyPlusProduct.monthly, .yearly].contains { plan in
            guard let sub = info.subscriptionsByProductIdentifier[plan.productID] else { return false }
            return sub.productIdentifier == plan.productID && sub.store == .appStore
                && sub.isSandbox == sandbox && sub.ownershipType == .purchased
                && sub.refundedAt == nil && sub.isActive && sub.willRenew
        }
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

    /// One requested catalog refresh. Preserve the existing offering-first
    /// network path and its direct-product fallback on request failure only.
    /// A successful empty/partial offering is authoritative, not a failure.
    @MainActor func loadPaywallProducts(completion: @escaping () -> Void) {
        paywallCatalogRevision &+= 1
        let revision = paywallCatalogRevision
        cachedProducts.removeAll()
        cachedSKProducts.removeAll()
        BearyBroadcast.post(name: Self.paywallCatalogDidChange, object: nil)
        guard isConfigured else { completion(); return }
        Task {
            let storeProducts: [StoreProduct]
            do {
                let offerings = try await Purchases.shared.offerings()
                guard paywallCatalogRevision == revision else { completion(); return }
                storeProducts = offerings.current?.availablePackages.map(\.storeProduct) ?? []
                lastOfferingProductIDs = Set(storeProducts.map(\.productIdentifier))
            } catch {
                guard paywallCatalogRevision == revision else { completion(); return }
                let fetched = await Purchases.shared.products(Self.productIDs)
                guard paywallCatalogRevision == revision else { completion(); return }
                let allowed = BearyPlusBenefitsProjection.fallbackProductIDs(
                    fetched: Set(fetched.map(\.productIdentifier)), lastOffering: lastOfferingProductIDs)
                storeProducts = fetched.filter { allowed.contains($0.productIdentifier) }
            }
            guard paywallCatalogRevision == revision else { completion(); return }
            // Rebuild both dictionaries together; no stale product survives
            // a missing plan or a failed/empty fallback.
            var byID: [String: StoreProduct] = [:]
            var skByID: [String: Product] = [:]
            for item in storeProducts {
                let id = item.productIdentifier
                byID[id] = item
                if let sk = item.sk2Product, sk.id == id { skByID[id] = sk }
            }
            cachedProducts = byID
            cachedSKProducts = skByID
            BearyBroadcast.post(name: Self.paywallCatalogDidChange, object: nil)
            completion()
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
                let result = try await Purchases.shared.purchase(product: storeProduct)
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

extension BearyRevenueCat {
    private static let linkedMembershipKey = "beary.membership.resolved.v1"

    // The current service integration is sandbox-only. A regular App Store
    // install, simulator, sideload or debug never transmits this new proof.
    static var canRestoreLocalMembership: Bool {
        #if DEBUG || targetEnvironment(simulator) || BEARY_INTERNAL_MCP_DEVICE
        return false
        #else
        return BearyDistributionChannel.isAppStore(channel: BearyDistributionChannel.current) &&
            BearyDistributionChannel.isCurrentTestFlight &&
            Bundle.main.appStoreReceiptURL?.lastPathComponent == "sandboxReceipt" &&
            Bundle.main.bundleIdentifier == "com.teddyhn.beary"
        #endif
    }

    enum LocalResult: Equatable { case success, cancelled, pending, failed, unconfirmed }

    private struct LocalProof: Equatable {
        let id: UInt64
        let originalID: UInt64
        let plan: BearyPlusProduct
        let expiry: Date?
    }

    // No raw Apple transaction, JWS, or authorization persists.
    private struct LocalReceipt {
        let stamp: UUID
        let owner: BearyRevenueOwner
        let uid: String
        let plan: BearyPlusProduct
        let proofs: [LocalProof]
        let expiry: Date
        let deadline: ContinuousClock.Instant
    }

    private var currentLocalReceipt: LocalReceipt? {
        let value = publicationLock.withLock { localReceipt }
        guard let value, Self.canRestoreLocalMembership,
              value.owner == .current,
              SessionManager.shared.isConfirmedLocalGuest,
              !SessionManager.shared.authUnknown, !SessionManager.shared.cloudSessionExpired,
              !BearyPaths.restoreAdmission.blocked,
              value.expiry > Date(), value.deadline > ContinuousClock.now,
              UserDefaults.standard.string(forKey: Self.linkedMembershipKey) == value.uid else { return nil }
        return value
    }

    var localMembershipUID: String? { currentLocalReceipt?.uid }
    var hasVerifiedLocalMembership: Bool { currentLocalReceipt != nil }
    // The product identifies the verified Apple purchase type only; a TF
    // sandbox non-consumable is not a permanent Plus award.
    var localPlan: BearyPlusProduct? { currentLocalReceipt?.plan }
    var localSubscriptionExpiry: Date? {
        currentLocalReceipt?.proofs.first(where: { $0.plan != .lifetime })?.expiry
    }
    var localLifetimeHasSubscription: Bool {
        currentLocalReceipt?.plan == .lifetime && localSubscriptionExpiry.map { $0 > Date() } == true
    }

    @MainActor private func localContext(_ owner: BearyRevenueOwner) -> Bool {
        let session = SessionManager.shared
        return Self.canRestoreLocalMembership && owner.accountId == nil && owner.isCurrent &&
            session.isConfirmedLocalGuest && !session.authUnknown && !session.cloudSessionExpired &&
            !BearyPaths.restoreAdmission.blocked && UIApplication.shared.isProtectedDataAvailable &&
            UIApplication.shared.applicationState != .background
    }

    @MainActor private func localProofs() async -> [(LocalProof, String)]? {
        var proofs: [(LocalProof, String)] = []
        for await item in StoreKit.Transaction.currentEntitlements {
            guard !Task.isCancelled, case .verified(let tx) = item else { return nil }
            guard let plan = BearyPlusProduct.allCases.first(where: { $0.productID == tx.productID }) else { continue }
            guard tx.environment == .sandbox, tx.ownershipType == .purchased,
                  tx.revocationDate == nil, !tx.isUpgraded, tx.purchaseDate <= Date(),
                  tx.id > 0, tx.originalID > 0 else { return nil }
            if plan == .lifetime {
                guard tx.productType == .nonConsumable, tx.expirationDate == nil else { return nil }
            } else {
                guard tx.productType == .autoRenewable, let expiry = tx.expirationDate, expiry > Date() else { return nil }
            }
            proofs.append((LocalProof(id: tx.id, originalID: tx.originalID, plan: plan, expiry: tx.expirationDate),
                           item.jwsRepresentation))
        }
        guard proofs.count <= 2,
              proofs.count != 2 || proofs.filter({ $0.0.plan == .lifetime }).count == 1 else { return nil }
        return proofs.sorted { left, right in
            if left.0.plan == .lifetime { return right.0.plan != .lifetime }
            if right.0.plan == .lifetime { return false }
            return left.0.id < right.0.id
        }
    }

    @MainActor private func setLocalReceipt(_ receipt: LocalReceipt?) {
        let previous = publicationLock.withLock { () -> LocalReceipt? in
            let old = localReceipt
            localReceipt = receipt
            return old
        }
        localRenewal?.cancel()
        localRenewal = nil
        if let receipt { scheduleLocalRenewal(receipt) }
        if previous != nil || receipt != nil {
            BearyBroadcast.post(name: Self.entitlementSnapshotDidUpdateNotification, object: nil)
            BearyBroadcast.post(name: .bearyPlusStatusChanged, object: nil,
                userInfo: ["isPlus": SessionManager.shared.isPlus])
        }
    }

    @MainActor private func observeLocalRestore() {
        guard localObserver == nil else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(localRestoreIdentityChanged),
            name: BearyAPI.authEpochDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(localRestoreForeground),
            name: UIApplication.didBecomeActiveNotification, object: nil)
        localObserver = Task { @MainActor [weak self] in
            for await update in StoreKit.Transaction.updates {
                guard let self, let receipt = self.currentLocalReceipt,
                      Self.productIDs.contains(update.unsafePayloadValue.productID) else { continue }
                if case .verified(let tx) = update, tx.revocationDate == nil, !tx.isUpgraded,
                   receipt.proofs.contains(where: { $0.id == tx.id && $0.expiry == tx.expirationDate }) { continue }
                // A changed/revoked/unverified purchase must stop authorizing
                // immediately. Only real foreground renewal can revalidate.
                self.setLocalReceipt(nil)
                if case .verified(let tx) = update, tx.revocationDate == nil, !tx.isUpgraded,
                   UIApplication.shared.applicationState == .active {
                    self.renewLocalMembership(receipt, replacingRetired: true)
                }
            }
        }
    }

    @MainActor @objc private func localRestoreIdentityChanged() {
        let previous = publicationLock.withLock { localReceipt }
        if let previous, !localContext(previous.owner) { setLocalReceipt(nil) }
    }

    @MainActor @objc private func localRestoreForeground() {
        guard let receipt = currentLocalReceipt else {
            if publicationLock.withLock({ localReceipt != nil }) { setLocalReceipt(nil) }
            return
        }
        renewLocalMembership(receipt)
    }

    @MainActor private func scheduleLocalRenewal(_ receipt: LocalReceipt) {
        localRenewal = Task { @MainActor [weak self] in
            // A very short server lease must not cause immediate repeated renewal.
            if receipt.expiry.timeIntervalSinceNow > 45 {
                do { try await Task.sleep(until: receipt.deadline.advanced(by: .seconds(-30)), clock: .continuous) }
                catch { return }
                guard let self, self.currentLocalReceipt?.stamp == receipt.stamp else { return }
                if UIApplication.shared.applicationState == .active {
                    self.renewLocalMembership(receipt)
                }
            }
            do { try await Task.sleep(until: receipt.deadline, clock: .continuous) }
            catch { return }
            guard let self else { return }
            if self.publicationLock.withLock({ self.localReceipt?.stamp == receipt.stamp }) {
                self.setLocalReceipt(nil)
            }
        }
    }

    @MainActor private func renewLocalMembership(_ previous: LocalReceipt, replacingRetired: Bool = false) {
        guard localContext(previous.owner), UIApplication.shared.applicationState == .active,
              previous.expiry > Date(), previous.deadline > ContinuousClock.now,
              UserDefaults.standard.string(forKey: Self.linkedMembershipKey) == previous.uid else { return }
        let currentStamp = publicationLock.withLock { localReceipt?.stamp }
        guard replacingRetired ? currentStamp == nil : currentStamp == previous.stamp else { return }
        let generation = localRestoreGeneration
        // The previous lease only authorizes renewal of the same member. It
        // is not itself a proof after expiration, identity change or restart.
        _ = lane.trade { [self] in
            guard localRestoreGeneration == generation, localContext(previous.owner),
                  UIApplication.shared.applicationState == .active else { return }
            let current = publicationLock.withLock { localReceipt?.stamp }
            guard replacingRetired ? current == nil : current == previous.stamp else { return }
            let outcome = await verifyLocalMembership(owner: previous.owner, expectedUID: previous.uid, visible: {
                self.localRestoreGeneration == generation &&
                    UIApplication.shared.applicationState == .active &&
                    previous.deadline > ContinuousClock.now &&
                    self.publicationLock.withLock { replacingRetired ? self.localReceipt == nil : self.localReceipt?.stamp == previous.stamp }
            })
            if localRestoreGeneration == generation, outcome != .success,
               publicationLock.withLock({ localReceipt?.stamp == previous.stamp }) {
                setLocalReceipt(nil)
            }
        }
    }

    // Explicit restore only: no purchase, SDK transfer or change to old
    // account binding. The system restore sheet may temporarily deactivate
    // the app; the same local owner/visible page is checked again afterward.
    @MainActor func localCommerce(owner: BearyRevenueOwner, purchase: BearyPlusProduct?,
                                  visible: @escaping @MainActor () -> Bool,
                                  completion: @escaping @MainActor (LocalResult) -> Void) {
        guard purchase == nil, localContext(owner), visible(),
              UIApplication.shared.applicationState == .active else { completion(.failed); return }
        // A new explicit restore supersedes the old lease and all renewal
        // callbacks, even if the FIFO is temporarily busy or the user cancels.
        localRestoreGeneration = UUID()
        let generation = localRestoreGeneration
        setLocalReceipt(nil)
        observeLocalRestore()
        guard lane.trade({ [self] in
            guard localRestoreGeneration == generation, localContext(owner), visible() else { completion(.failed); return }
            do {
                try await StoreKit.AppStore.sync()
                guard localRestoreGeneration == generation, localContext(owner), visible(),
                      UIApplication.shared.applicationState == .active else {
                    completion(.unconfirmed); return
                }
                let result = await verifyLocalMembership(owner: owner, expectedUID: nil, visible: {
                    self.localRestoreGeneration == generation && visible()
                })
                completion(result)
            } catch StoreKitError.userCancelled {
                completion(.cancelled)
            } catch {
                completion(.unconfirmed)
            }
        }) else { completion(.failed); return }
    }

    @MainActor private func verifyLocalMembership(owner: BearyRevenueOwner, expectedUID: String?,
                                                  visible: @escaping @MainActor () -> Bool) async -> LocalResult {
        guard localContext(owner), visible(), UIApplication.shared.applicationState == .active,
              let proofs = await localProofs(), let selected = proofs.first,
              localContext(owner), visible(), UIApplication.shared.applicationState == .active else { return .unconfirmed }

        let savedUID = UserDefaults.standard.string(forKey: Self.linkedMembershipKey)
        // Installation IDs (including local- identifiers) are never compared
        // to a server UID. Only a previously verified member binding may veto.
        guard expectedUID == nil || savedUID == expectedUID else { return .unconfirmed }
        var uid: String?
        var expiry = Date.distantFuture
        do {
            for (proof, signed) in proofs {
                guard localContext(owner), visible(), UIApplication.shared.applicationState == .active else { return .unconfirmed }
                let reply = try await BearyVerifiedPurchaseResolver.resolve(signed)
                guard localContext(owner), visible(), UIApplication.shared.applicationState == .active,
                      uid == nil || uid == reply.uid,
                      savedUID == nil || savedUID == reply.uid,
                      expectedUID == nil || expectedUID == reply.uid else { return .unconfirmed }
                uid = reply.uid
                expiry = min(expiry, Date(timeIntervalSince1970: Double(reply.expiresAt) / 1000),
                             proof.expiry ?? .distantFuture)
            }
        } catch { return .unconfirmed }

        guard let uid, let fresh = await localProofs(), fresh.map({ $0.0 }) == proofs.map({ $0.0 }),
              localContext(owner), visible(), UIApplication.shared.applicationState == .active,
              expiry > Date(), UserDefaults.standard.string(forKey: Self.linkedMembershipKey) == savedUID else {
            return .unconfirmed
        }
        // Persist only the server-verified UID for identity consistency, not
        // proof or grant. A different legitimate UID never silently replaces it.
        UserDefaults.standard.set(uid, forKey: Self.linkedMembershipKey)
        let receipt = LocalReceipt(stamp: UUID(), owner: owner, uid: uid, plan: selected.0.plan,
            proofs: fresh.map { $0.0 }, expiry: expiry,
            deadline: ContinuousClock.now.advanced(by: .seconds(min(600, expiry.timeIntervalSinceNow))))
        setLocalReceipt(receipt)
        return .success
    }
}
