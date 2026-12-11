//
//  BearyRevenueCat.swift
//  beary
//
//  Plus 权益唯一来源：RevenueCat（2026-12-11 Li 定全替，取代自搭
//  StoreKit 2 购买／服务端 JWS 验单；BearyPlusStore.swift 已删）。
//  1.0 藏 Plus 期：只接线——configure＋登录绑定＋权益读取，不加任何
//  购买入口、Offering、Paywall 界面。购买／恢复入口在 Plus 页（已藏）。
//
//  公开 API key 可进代码（RevenueCat 公开 key 只标识应用，不可写操作）；
//  密钥与商品出处见 ~/workspace/tmp-checks/revenuecat/SETUP.md。
//

import Foundation
import RevenueCat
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
    case success
    case cancelled
    case pending
    case failure(BearyRevenueCatError)
}

/// RevenueCat 侧错误。verificationFailed／revoked／notLoggedIn／network
/// 只为 Plus 页旧 switch 穷尽而保留——RevenueCat 购买流程不产生它们
/// （购买由 SDK 直接结算，无服务端验单；取消走 .cancelled；匿名也可买）。
enum BearyRevenueCatError: Error {
    case productsUnavailable
    case verificationFailed
    case revoked
    case notLoggedIn
    case network
    case unknown
}

/// Plus 权益唯一来源（RevenueCat）。单例，常驻；状态读写与广播一律在主线程。
final class BearyRevenueCat: NSObject, PurchasesDelegate {

    static let shared = BearyRevenueCat()

    /// RevenueCat 公开 API key（App Store 应用 Beary；公开 key，可进代码）。
    static let apiKey = "appl_AqxeBurlWQZYZbZujvkVLNpqdiZ"
    /// Plus 权益 identifier（RevenueCat 后台 Entitlements → plus）。
    static let plusEntitlementID = "plus"
    /// 早鸟免费永久档商品（RevenueCat 后台未挂权益，只作商品拉取用；
    /// 1.0 藏 Plus 期不展示，保留以备 Plus 上线后恢复）。
    static let freeLifetimeProductID = "plus_lifetime_free"

    static var productIDs: [String] { BearyPlusProduct.allCases.map { $0.productID } }
    static var allProductIDs: [String] { productIDs + [freeLifetimeProductID] }

    /// 缓存的 Plus 权益态（RevenueCat CustomerInfo 同步后）。
    private(set) var isPlusActive = false
    /// 是否已同步过一次 CustomerInfo（未同步前门走服务端 /me 兜底）。
    private(set) var hasSyncedEntitlement = false

    private var isConfigured = false
    private var lastSyncedUserId: String?
    private var cachedProducts: [String: StoreProduct] = [:]
    private var cachedSKProducts: [String: Product] = [:]

    private override init() { super.init() }

    // MARK: - 启动与身份

    /// 冷启动调一次（SceneDelegate）：配好 SDK、挂 delegate、按当前登录态绑身份。
    static func configure() {
        guard !shared.isConfigured else { return }
        shared.isConfigured = true
        Purchases.configure(withAPIKey: apiKey)
        Purchases.shared.delegate = shared
        shared.syncIdentity(userId: SessionManager.shared.currentUser?.id)
    }

    /// 登录态变化时调（SessionManager）：有账号则 logIn(String(id))，
    /// 游客则 logOut（回匿名身份）。幂等：id 不变不重复调；同步失败时
    /// 下次身份变化或 refreshEntitlement 再试。
    func syncIdentity(userId: Int?) {
        let desired = userId.map { String($0) }
        guard desired != lastSyncedUserId else { return }
        lastSyncedUserId = desired
        guard isConfigured else { return }
        Task {
            do {
                let info: CustomerInfo
                if let desired {
                    info = try await Purchases.shared.logIn(desired).customerInfo
                } else {
                    info = try await Purchases.shared.logOut()
                }
                await MainActor.run { self.applyCustomerInfo(info) }
            } catch {
                // 身份同步失败不阻塞登录流程：权益读缓存，下次再试。
                await MainActor.run { self.lastSyncedUserId = nil }
            }
        }
    }

    // MARK: - 权益

    /// 刷新 Plus 权益（RevenueCat CustomerInfo）。失败时回缓存值，不抛错。
    func refreshEntitlement(completion: ((Bool) -> Void)? = nil) {
        guard isConfigured else { completion?(isPlusActive); return }
        Task {
            do {
                let info = try await Purchases.shared.customerInfo()
                let active = await MainActor.run { self.applyCustomerInfo(info) }
                completion?(active)
            } catch {
                await MainActor.run { completion?(self.isPlusActive) }
            }
        }
    }

    /// 应用一份 CustomerInfo：更新缓存权益态，翻转时广播 bearyPlusStatusChanged。
    /// 必须在主线程调用。
    @discardableResult
    private func applyCustomerInfo(_ info: CustomerInfo) -> Bool {
        let active = info.entitlements[Self.plusEntitlementID]?.isActive == true
        let changed = active != isPlusActive
        hasSyncedEntitlement = true
        isPlusActive = active
        if changed {
            NotificationCenter.default.post(name: .bearyPlusStatusChanged, object: nil, userInfo: ["isPlus": active])
        }
        return active
    }

    // MARK: - PurchasesDelegate

    func purchases(_ purchases: Purchases, receivedUpdated customerInfo: CustomerInfo) {
        // 续订／退款／过期等服务端事件推到 SDK 后由 delegate 送达：缓存即更新，
        // 门下次读取即新值；翻转时广播（applyCustomerInfo 内）。
        if Thread.isMainThread {
            _ = applyCustomerInfo(customerInfo)
        } else {
            DispatchQueue.main.async { [weak self] in
                _ = self?.applyCustomerInfo(customerInfo)
            }
        }
    }

    // MARK: - 商品与购买（Plus 页用；1.0 已藏）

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
            let storeProducts = await Purchases.shared.products(Self.allProductIDs)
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

    func freeLifetimeProduct() -> Product? {
        cachedSKProducts[Self.freeLifetimeProductID]
    }

    /// 买一件商品。成功后刷新权益并触发 /me（服务端 webhook 也会同步，
    /// 这里立即刷新是为了 Plus 页当场变态，不等 webhook）。
    func purchase(_ product: Product, completion: @escaping (BearyPlusPurchaseResult) -> Void) {
        Task {
            guard let storeProduct = self.cachedProducts[product.id] else {
                await MainActor.run { completion(.failure(.productsUnavailable)) }
                return
            }
            do {
                let result = try await Purchases.shared.purchase(product: storeProduct)
                if result.userCancelled {
                    await MainActor.run { completion(.cancelled) }
                    return
                }
                if result.transaction == nil {
                    // 家长审批等 deferred 购买：交易稍后经 delegate 送达。
                    await MainActor.run { completion(.pending) }
                    return
                }
                await MainActor.run { _ = self.applyCustomerInfo(result.customerInfo) }
                SessionManager.shared.refreshMe()
                await MainActor.run { completion(.success) }
            } catch {
                let code = (error as NSError).asErrorCode
                await MainActor.run {
                    if code == .productNotAvailableForPurchaseError {
                        completion(.failure(.productsUnavailable))
                    } else {
                        completion(.failure(.unknown))
                    }
                }
            }
        }
    }

    /// 恢复购买：有 Plus 权益回 1（Plus 页按“已恢复”提示），无回 0。
    func restorePurchases(completion: @escaping (Result<Int, BearyRevenueCatError>) -> Void) {
        Task {
            do {
                let info = try await Purchases.shared.restorePurchases()
                let active = await MainActor.run { self.applyCustomerInfo(info) }
                if active {
                    SessionManager.shared.refreshMe()
                }
                await MainActor.run { completion(.success(active ? 1 : 0)) }
            } catch {
                await MainActor.run { completion(.failure(.unknown)) }
            }
        }
    }

    /// 当前订阅档（供 Plus 页升级行）：Plus 权益对应的商品；永久档／无订阅回 nil。
    /// 旧口径“包月与包年同时在期以包年为准”不再需要：同一权益只有一个在期商品。
    func fetchCurrentPlan() async -> BearyPlusProduct? {
        guard isConfigured else { return nil }
        do {
            let info = try await Purchases.shared.customerInfo()
            await MainActor.run { _ = self.applyCustomerInfo(info) }
            guard let pid = info.entitlements[Self.plusEntitlementID]?.productIdentifier else { return nil }
            let plan = BearyPlusProduct.allCases.first { $0.productID == pid }
            return plan == .lifetime ? nil : plan
        } catch {
            return nil
        }
    }
}
