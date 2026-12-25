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
    /// 交易已完成但 Plus 权益未到账（CustomerInfo 里 plus 未激活，
    /// 重查 RevenueCat 与 /me 后仍未确认）：调用方只给「已购买，
    /// 正在确认」态，不演解锁、不当已开通。权益晚到时经
    /// bearyPlusStatusChanged 广播翻转。
    case confirming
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
    static var productIDs: [String] { BearyPlusProduct.allCases.map { $0.productID } }

    /// 权益快照变化广播（Plus 页到期行刷新用；权益翻转仍走
    /// bearyPlusStatusChanged，本通知只管快照内容变化，
    /// 如已开通期间取消续费、willRenew 翻转）。
    static let entitlementSnapshotDidUpdateNotification = Notification.Name("BearyPlusEntitlementSnapshotDidUpdate")

    /// 缓存的 Plus 权益态（RevenueCat CustomerInfo 同步后）。
    private(set) var isPlusActive = false
    /// 缓存的在期权益快照（到期行四态判定用）；无在期权益为 nil。
    private(set) var entitlementSnapshot: BearyPlusEntitlementSnapshot?
    /// 是否已同步过一次 CustomerInfo（未同步前门走服务端 /me 兜底）。
    private(set) var hasSyncedEntitlement = false

    // MCP is an online privilege. Publish a minimal, owner-bound entitlement
    // receipt for its background execution lanes; never inherit an anonymous
    // SDK identity, developer overrides, or an expired active cached bit.
    static let mcpEntitlementDidChangeNotification = Notification.Name("bearyMCPEntitlementDidChange")
    private struct MCPSDKIdentity: Equatable {
        let accountId: Int
        let authEpoch: Int
        let sessionGeneration: Int
        let sdkGeneration: Int

        func ownerIsCurrent() -> Bool {
            SessionManager.shared.isCurrentAuthSession(accountId: accountId, epoch: authEpoch)
                && SessionManager.shared.currentSessionGeneration == sessionGeneration
        }
    }

    // SDK identity proof is produced only on main, after successful logIn.
    private var mcpSDKIdentity: MCPSDKIdentity?
    private let mcpEntitlementLock = NSLock()
    private var mcpEntitlement: (identity: MCPSDKIdentity, expiration: Date?)?

    func hasCurrentMCPEntitlement(accountId: Int, now: Date) -> Bool {
        mcpEntitlementLock.lock()
        let receipt = mcpEntitlement
        mcpEntitlementLock.unlock()
        guard let receipt, receipt.identity.accountId == accountId,
              receipt.identity.ownerIsCurrent() else { return false }
        return receipt.expiration.map { $0 > now } ?? true
    }

    private func publishMCPEntitlement(identity: MCPSDKIdentity?, active: Bool, expiration: Date?) {
        mcpEntitlementLock.lock()
        let previous = mcpEntitlement
        let next = active ? identity.map { (identity: $0, expiration: expiration) } : nil
        mcpEntitlement = next
        let changed = previous?.identity != next?.identity || previous?.expiration != next?.expiration
        mcpEntitlementLock.unlock()
        if changed {
            DispatchQueue.main.async {
                BearyBroadcast.post(name: Self.mcpEntitlementDidChangeNotification, object: nil)
            }
        }
    }

    private var isConfigured = false
    private var lastSyncedUserId: String?
    /// 是否已真正发起过一次身份同步。冷启动游客 desired 为 nil、
    /// 与 lastSyncedUserId 初值同为 nil，靠本标记保证首同步照常发起
    /// （logOut 回匿名），不让 SDK 持久化的旧账号身份留着。
    private var identitySyncStarted = false
    /// 身份同步在途（logIn/logOut 未回包）：期间 refreshEntitlement／
    /// delegate 送达的 CustomerInfo 可能还是旧身份的，一律不应用，
    /// 防刚清掉的旧权益被写回；同步回包本身负责立新身份权益。
    private var identitySyncInFlight = false
    /// 身份同步代次：每次发起同步递增。回包／在途 refresh 只认发起时
    /// 的代次，快速连切（A→B→A）时旧代次回包一律丢弃，不误清在途
    /// 标记、不把旧身份权益写回。
    private var identitySyncGeneration = 0
    /// 上一次身份同步任务：新同步等它收尾再发 logIn/logOut，SDK 内部
    /// 身份按发起序落地，不靠并发回包序（快速连切 A→B→C 终态为 C）。
    private var identitySyncTask: Task<Void, Never>?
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
    /// 游客则 logOut（回匿名身份）。幂等：id 不变不重复调（首同步
    /// 除外，见 identitySyncStarted）；同步失败时下次身份变化或
    /// refreshEntitlement 再试。须在主线程调（状态读写口径同类注释；
    /// SessionManager 与 configure 均在主线程）。
    func syncIdentity(userId: Int?) {
        let desired = userId.map { String($0) }
        let mcpOwnerNeedsProof = userId != nil && mcpSDKIdentity?.ownerIsCurrent() != true
        guard desired != lastSyncedUserId || !identitySyncStarted
            || (mcpOwnerNeedsProof && !identitySyncInFlight) else { return }
        // 登出／切号先清缓存权益再异步同步（2026-12-13 Plus 阶段3
        // 修支C）：logIn/logOut 回包前，游客／新账号不得短暂继承旧
        // 账号 Plus 态。清后 hasSyncedEntitlement 为 false，门回落
        // /me 三字段（游客为 nil 即非 Plus、新账号读自己的 /me），
        // 回包后 applyCustomerInfo 再立新身份权益。
        let wasPlusActive = isPlusActive
        mcpSDKIdentity = nil
        publishMCPEntitlement(identity: nil, active: false, expiration: nil)
        hasSyncedEntitlement = false
        isPlusActive = false
        if entitlementSnapshot != nil {
            entitlementSnapshot = nil
            NotificationCenter.default.post(name: Self.entitlementSnapshotDidUpdateNotification, object: nil)
        }
        // 广播值走统一门并集口径：服务端授予的 Plus 不因清 RevenueCat
        // 缓存被广播成非 Plus（2026-12-13 年度回顾误判同源）。
        if wasPlusActive && !SessionManager.shared.isPlus {
            BearyBroadcast.post(name: .bearyPlusStatusChanged, object: nil, userInfo: ["isPlus": false])
        }
        lastSyncedUserId = desired
        // 未 configure 时不立 identitySyncStarted：configure() 会再调
        // 一次 syncIdentity，届时才真正发起，不被幂等守卫吞掉。
        guard isConfigured else { return }
        identitySyncStarted = true
        identitySyncInFlight = true
        identitySyncGeneration += 1
        let generation = identitySyncGeneration
        let requestedMCPIdentity = userId.map { MCPSDKIdentity(accountId: $0,
            authEpoch: BearyAPI.shared.authEpoch, sessionGeneration: SessionManager.shared.currentSessionGeneration,
            sdkGeneration: generation) }
        let previousTask = identitySyncTask
        identitySyncTask = Task {
            await previousTask?.value
            do {
                let info: CustomerInfo
                if let desired {
                    info = try await Purchases.shared.logIn(desired).customerInfo
                } else if Purchases.shared.isAnonymous {
                    // 已是匿名身份（冷启动游客）：logOut 对匿名身份会
                    // 抛错，直接取匿名身份自己的 CustomerInfo 应用。
                    info = try await Purchases.shared.customerInfo()
                } else {
                    info = try await Purchases.shared.logOut()
                }
                await MainActor.run {
                    // 快速连切时旧代次回包晚到：丢弃，不把旧账号权益
                    // 写回新身份，在途标记留给当前代次收尾。
                    guard self.identitySyncGeneration == generation else { return }
                    self.identitySyncInFlight = false
                    // desired is not proof. The SDK login must have completed
                    // successfully under the same owner and actual SDK user ID.
                    if let requestedMCPIdentity, requestedMCPIdentity.ownerIsCurrent(),
                       Purchases.shared.appUserID == String(requestedMCPIdentity.accountId) {
                        self.mcpSDKIdentity = requestedMCPIdentity
                    } else {
                        self.mcpSDKIdentity = nil
                    }
                    self.applyCustomerInfo(info, mcpProof: self.mcpSDKIdentity)
                }
            } catch {
                // 身份同步失败不阻塞登录流程：缓存已清、门走 /me
                // 兜底。复位 identitySyncStarted 使下次 syncIdentity
                // （同身份的 /me 回包或身份变化）能重试——只复位
                // lastSyncedUserId 时游客 desired 为 nil 会与复位值
                // 同值、被幂等守卫永久拦住。旧代次失败不碰标记。
                await MainActor.run {
                    guard self.identitySyncGeneration == generation else { return }
                    self.identitySyncStarted = false
                    self.identitySyncInFlight = false
                    self.mcpSDKIdentity = nil
                    self.publishMCPEntitlement(identity: nil, active: false, expiration: nil)
                }
            }
        }
    }

    // MARK: - 权益

    /// 刷新 Plus 权益（RevenueCat CustomerInfo）。失败时回缓存值，不抛错。
    /// 身份同步在途时不应用拉到的 CustomerInfo（可能还是旧身份的，
    /// 见 identitySyncInFlight），回当前缓存值；同步回包会立新权益。
    func refreshEntitlement(completion: ((Bool) -> Void)? = nil) {
        // completion 恒在主线程回调（成功/失败/未配置三出口同口径，
        // 调用方改 UI 不用再自理线程；广播线程契约同 BearyBroadcast）。
        guard isConfigured else {
            let active = isPlusActive
            if Thread.isMainThread { completion?(active) }
            else { DispatchQueue.main.async { completion?(active) } }
            return
        }
        // 拍下发起时代次：refresh 在途期间发生身份切换时，拉到的
        // CustomerInfo 可能还是旧身份的，代次变了就不应用。
        let generation = identitySyncGeneration
        let mcpProof = mcpSDKIdentity
        Task {
            do {
                let info = try await Purchases.shared.customerInfo()
                let active = await MainActor.run {
                    (self.identitySyncInFlight || self.identitySyncGeneration != generation)
                        ? self.isPlusActive
                        : self.applyCustomerInfo(info, mcpProof: mcpProof)
                }
                await MainActor.run { completion?(active) }
            } catch {
                await MainActor.run { completion?(self.isPlusActive) }
            }
        }
    }

    /// 应用一份 CustomerInfo：更新缓存权益态，翻转时广播 bearyPlusStatusChanged。
    /// 必须在主线程调用。
    @discardableResult
    private func applyCustomerInfo(_ info: CustomerInfo, mcpProof: MCPSDKIdentity? = nil) -> Bool {
        let entitlement = info.entitlements[Self.plusEntitlementID]
        let active = entitlement?.isActive == true
        let snapshot: BearyPlusEntitlementSnapshot? = active ? entitlement.map {
            BearyPlusEntitlementSnapshot(
                productID: $0.productIdentifier,
                expirationDate: $0.expirationDate,
                willRenew: $0.willRenew,
                isTrial: $0.periodType == .trial,
                hasBillingIssue: $0.billingIssueDetectedAt != nil)
        } : nil
        // 翻转与广播值都按统一门并集口径算：RevenueCat 无权益但服务端
        // 已授予时，统一态仍是 Plus，不广播假的非 Plus。
        let wasPlus = SessionManager.shared.isPlus
        // Only the generation-checked identity/refresh requests can grant a
        // remote MCP entitlement. Unbound delegate and old purchase/restore
        // callbacks may revoke it conservatively but can never grant it.
        if let mcpProof, mcpProof == mcpSDKIdentity, mcpProof.sdkGeneration == identitySyncGeneration,
           !identitySyncInFlight, mcpProof.ownerIsCurrent(), Purchases.shared.appUserID == String(mcpProof.accountId) {
            publishMCPEntitlement(identity: mcpProof, active: active, expiration: snapshot?.expirationDate)
        } else if !active {
            publishMCPEntitlement(identity: nil, active: false, expiration: nil)
        }
        hasSyncedEntitlement = true
        isPlusActive = active
        if entitlementSnapshot != snapshot {
            entitlementSnapshot = snapshot
            NotificationCenter.default.post(name: Self.entitlementSnapshotDidUpdateNotification, object: nil)
        }
        let isPlus = SessionManager.shared.isPlus
        if isPlus != wasPlus {
            BearyBroadcast.post(name: .bearyPlusStatusChanged, object: nil, userInfo: ["isPlus": isPlus])
        }
        return active
    }

    // MARK: - PurchasesDelegate

    func purchases(_ purchases: Purchases, receivedUpdated customerInfo: CustomerInfo) {
        // 续订／退款／过期等服务端事件推到 SDK 后由 delegate 送达：缓存即更新，
        // 门下次读取即新值；翻转时广播（applyCustomerInfo 内）。
        // 身份同步在途时不应用（可能还是旧身份的，见
        // identitySyncInFlight）；同步回包本身负责立新身份权益。
        if Thread.isMainThread {
            if !identitySyncInFlight {
                _ = applyCustomerInfo(customerInfo)
            }
        } else {
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.identitySyncInFlight else { return }
                _ = self.applyCustomerInfo(customerInfo)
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

    /// 买一件商品。交易完成不等于权益到账：须校验 CustomerInfo 里
    /// plus 权益 isActive（或统一门并集已确认 Plus）才回 .success；
    /// 未到账先 refreshEntitlement／refreshMe 重查一轮，仍未确认回
    /// .confirming，调用方不演解锁。服务端 webhook 晚到时权益经
    /// delegate／/me 翻转广播。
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
                let active = await MainActor.run { self.applyCustomerInfo(result.customerInfo) }
                if active {
                    SessionManager.shared.refreshMe()
                    await MainActor.run { completion(.success) }
                    return
                }
                // 交易在、权益未激活（后台权益未挂／同步延迟等）：
                // 重查 RevenueCat 权益，再查 /me（webhook 可能已落
                // 服务端）；任一确认 Plus 才算成功，都没有回
                // .confirming，不把未到账演成已解锁。
                self.refreshEntitlement { refreshedActive in
                    DispatchQueue.main.async {
                        if refreshedActive || SessionManager.shared.isPlus {
                            SessionManager.shared.refreshMe()
                            completion(.success)
                            return
                        }
                        SessionManager.shared.refreshMe { _ in
                            completion(SessionManager.shared.isPlus ? .success : .confirming)
                        }
                    }
                }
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

    /// 恢复购买：确认 Plus 回 1（Plus 页按“已恢复”提示），无回 0。
    /// 判定与购买／统一门同口径（并集）：RevenueCat plus 权益
    /// isActive，或服务端 /me 已确认 Plus（后台授予／webhook 已落
    /// 服务端而 CustomerInfo 未激活时不误报没找到）。
    func restorePurchases(completion: @escaping (Result<Int, BearyRevenueCatError>) -> Void) {
        Task {
            do {
                let info = try await Purchases.shared.restorePurchases()
                let active = await MainActor.run { self.applyCustomerInfo(info) }
                if active {
                    SessionManager.shared.refreshMe()
                    await MainActor.run { completion(.success(1)) }
                    return
                }
                await MainActor.run {
                    SessionManager.shared.refreshMe { _ in
                        completion(.success(SessionManager.shared.isPlus ? 1 : 0))
                    }
                }
            } catch {
                await MainActor.run { completion(.failure(.unknown)) }
            }
        }
    }

    /// 当前权益档（含永久）：Plus 权益对应的商品；无权益回 nil。
    /// 同一权益只有一个在期商品。
    func fetchEntitlementPlan() async -> BearyPlusProduct? {
        guard isConfigured else { return nil }
        do {
            let info = try await Purchases.shared.customerInfo()
            await MainActor.run { _ = self.applyCustomerInfo(info) }
            // 只认激活中的权益：过期权益仍带 productIdentifier，
            // 不查 isActive 会把已过期订阅当在期、误显永久入口
            // （与主线权益快照只缓存在期权益同口径）。
            guard let entitlement = info.entitlements[Self.plusEntitlementID],
                  entitlement.isActive else { return nil }
            let pid = entitlement.productIdentifier
            return BearyPlusProduct.allCases.first { $0.productID == pid }
        } catch {
            return nil
        }
    }

    /// 当前订阅档（供 Plus 页升级行）：永久档／无订阅回 nil。
    func fetchCurrentPlan() async -> BearyPlusProduct? {
        let plan = await fetchEntitlementPlan()
        return plan == .lifetime ? nil : plan
    }
}
