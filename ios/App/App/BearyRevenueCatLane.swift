import Foundation

/// Value-only identity. No cookies, transaction data or SDK objects cross this boundary.
struct BearyRevenueOwner: Equatable {
    let accountId: Int?
    let session: Int
    let epoch: Int
}

/// One page refresh. Replacing the batch drops all results, even for the same owner.
final class BearyIntroEligibility<Plan: Hashable> {
    let owner: BearyRevenueOwner
    private var results: [Plan: Bool] = [:]

    init(owner: BearyRevenueOwner) { self.owner = owner }

    subscript(plan: Plan) -> Bool? { results[plan] }

    func record(_ eligible: Bool, for plan: Plan, from batch: BearyIntroEligibility,
                pageOwner: BearyRevenueOwner, current: BearyRevenueOwner,
                productID: String, currentProductID: String?) -> Bool {
        guard self === batch, owner == pageOwner, owner == current,
              productID == currentProductID else { return false }
        results[plan] = eligible
        return true
    }
}

/// Only signOutLocally creates this short-lived authorization. A nil owner alone never does.
struct BearyRevenueExit: Equatable {
    let previousID: Int
    let destination: BearyRevenueOwner

    func permits(current: BearyRevenueOwner, sdk: BearyRevenueIdentity, local: Bool) -> Bool {
        local && destination == current && destination.accountId == nil && previousID > 0
            && !sdk.anonymous && sdk.appUserID == String(previousID)
    }
}

/// One presented confirmation. Never persisted or reconstructed from a display UID.
struct BearyRestoreDisconnect: Equatable {
    let owner: BearyRevenueOwner
    let sdk: BearyRevenueIdentity
    let revision: Int

    func permits(current: BearyRevenueOwner, live: BearyRevenueIdentity, revision: Int, local: Bool) -> Bool {
        local && owner.accountId == nil && current == owner && self.revision == revision
            && !sdk.anonymous && !sdk.appUserID.isEmpty && live == sdk
    }
}

struct BearyLocalProofID: Equatable {
    let id: UInt64
    let product: String
    let expiry: Date?

    static func ordered(_ ids: [Self], lifetime: String) -> [Self]? {
        guard ids.count <= 2 else { return nil }
        if ids.count == 2 {
            guard ids[0].id != ids[1].id, ids.filter({ $0.product == lifetime }).count == 1 else { return nil }
            if ids[1].product == lifetime { return [ids[1], ids[0]] }
        }
        return ids
    }

    static func agrees(uid: String, linked: String?, secondary: String?) -> Bool {
        (linked == nil || linked == uid) && (secondary == nil || secondary == uid)
    }
}

struct BearyRevenueIdentity: Equatable {
    let appUserID: String
    let anonymous: Bool

    func matches(_ owner: BearyRevenueOwner) -> Bool {
        guard !appUserID.isEmpty else { return false }
        guard let id = owner.accountId else { return anonymous }
        return id > 0 && !anonymous && appUserID == String(id)
    }
}

/// Identity changes, entitlement reads and trades run on one FIFO through
/// completion. Invalidation never waits for a purchase sheet or network.
@MainActor
final class BearyRevenueCatLane {
    struct Ticket: Equatable {
        let owner: BearyRevenueOwner
        let generation: Int
    }

    private(set) var generation = 0
    private(set) var requested: Ticket?
    private var bound: BearyRevenueIdentity?
    private var tail: Task<Void, Never>?
    private var trading = false

    func enqueue(_ work: @escaping @MainActor () async -> Void) {
        let previous = tail
        tail = Task { @MainActor in
            await previous?.value
            await work()
        }
    }

    /// A second explicit operation must never be replayed later as a new charge.
    @discardableResult
    func trade(_ work: @escaping @MainActor () async -> Void) -> Bool {
        guard !trading else { return false }
        trading = true
        enqueue {
            defer { self.trading = false }
            await work()
        }
        return true
    }

    func invalidate() {
        generation += 1
        requested = nil
        bound = nil
    }

    /// nil means the same binding is ready or already being established.
    func request(_ owner: BearyRevenueOwner, sdk: BearyRevenueIdentity) -> Ticket? {
        if requested?.owner == owner, bound == nil || bound == sdk { return nil }
        generation += 1
        let ticket = Ticket(owner: owner, generation: generation)
        requested = ticket
        bound = nil
        return ticket
    }

    /// Called only with the SDK response to this exact logIn/logOut/read.
    /// No older completion (including failure) may release a newer request.
    func finish(_ ticket: Ticket, current: BearyRevenueOwner?, success: BearyRevenueIdentity?) -> Bool {
        guard requested == ticket, bound == nil else { return false }
        guard ticket.owner == current, let success, success.matches(ticket.owner) else {
            invalidate()
            return false
        }
        bound = success
        return true
    }

    func isBound(_ ticket: Ticket, current: BearyRevenueOwner?, sdk: BearyRevenueIdentity) -> Bool {
        requested == ticket && ticket.owner == current && bound == sdk && sdk.matches(ticket.owner)
    }

    func accepts(_ ticket: Ticket, current: BearyRevenueOwner?, sdk: BearyRevenueIdentity) -> Bool {
        ticket.owner.accountId != nil && isBound(ticket, current: current, sdk: sdk)
    }
}

/// A free CTA, including its lifetime option, can never become an upgrade.
enum BearyChargeIntent {
    case join(productID: String)
    /// 服务端授予在期、无商店订阅时购买：member 口径只认商店权益
    /// 快照（调用方传入），服务端授予本身不算已订阅，防重扣仍拦
    /// 已有商店订阅／永久档的人重复买。
    case grantJoin(productID: String)
    case upgrade(ticket: BearyRevenueCatLane.Ticket, from: String)

    var isGrantJoin: Bool {
        if case .grantJoin = self { return true }
        return false
    }

    func permits(origin: BearyRevenueCatLane.Ticket, productID: String, lifetimeID: String,
                 member: Bool, permanent: Bool, subscriptionID: String?) -> Bool {
        guard !permanent else { return false }
        switch self {
        case .join(let selected), .grantJoin(let selected):
            return selected == productID && !member && subscriptionID == nil
        case .upgrade(let ticket, let source):
            return ticket == origin && productID == lifetimeID && member && source == subscriptionID
        }
    }
}

/// The original subscription can still renew after Plus switches to lifetime.
/// This UI reminder is never evidence of a sale or an entitlement.
struct BearyUpgradeReminder {
    let origin: BearyRevenueCatLane.Ticket
    let sourceID: String

    init?(intent: BearyChargeIntent, origin: BearyRevenueCatLane.Ticket, lifetime: Bool,
          monthlyID: String, yearlyID: String) {
        guard lifetime, case .upgrade(let ticket, let source) = intent,
              ticket == origin, source == monthlyID || source == yearlyID else { return nil }
        self.origin = ticket
        self.sourceID = source
    }
}

/// Transient exact Apple transaction identity. Never persist or log it.
struct BearySale: Equatable {
    let productID: String
    let transactionID: String
    let sandbox: Bool

    init?(productID: String, transactionID: String?, sandbox: Bool) {
        guard !productID.isEmpty, let transactionID, !transactionID.isEmpty else { return nil }
        self.productID = productID
        self.transactionID = transactionID
        self.sandbox = sandbox
    }

    func isNew(for selected: String, knownIDs: Set<String>) -> Bool {
        productID == selected && !knownIDs.contains(transactionID)
    }
}

/// Membership can also come from a gift. Only use a known store's
/// active purchase record for restore. This alone never proves a new sale.
enum BearyReceiptEvidence {
    static func purchasedID(activeID: String?, knownPurchaseStore: Bool,
                            purchasedIDs: Set<String>) -> String? {
        guard knownPurchaseStore, let activeID, !activeID.isEmpty,
              purchasedIDs.contains(activeID) else { return nil }
        return activeID
    }
}

enum BearyRestoreOutcome: Equatable {
    case restored, empty, unconfirmed

    /// A server grant never proves a sale. Incomplete evidence can only
    /// suppress the empty-state diagnosis, never create a new entitlement.
    static func resolve(confirmed: Bool, serverPlus: Bool?, purchaseEvidence: Bool) -> Self {
        if confirmed { return .restored }
        return serverPlus == false && !purchaseEvidence ? .empty : .unconfirmed
    }
}
