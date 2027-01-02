import UIKit
import CryptoKit
import Security
import StoreKit

// Internal builds retain their isolated endpoint.
// Release TestFlight must pass the existing App Store distribution checks.
enum MCPDevicePilot {
    #if BEARY_INTERNAL_MCP_DEVICE
    static let enabled = true
    private static let approvedSandboxHost: String? = nil

    static var sandbox: URL? {
        guard let host = approvedSandboxHost,
              !host.isEmpty,
              host == host.lowercased(),
              host != "teddyhn.com",
              !host.hasSuffix(".teddyhn.com"),
              host.last != ".",
              host.utf8.allSatisfy({
                  (97...122).contains($0) ||
                  (48...57).contains($0) ||
                  $0 == 45 || $0 == 46
              }),
              let url = URL(
                  string: "https://" + host + "/mcp"
              ),
              url.host == host
        else {
            return nil
        }

        return url
    }

    static let markerPrefix = "beary.mcp.sandbox."
    static let credentialPrefix = "sandbox:"

    #else

    private static var isGenuineTestFlight: Bool {
        #if DEBUG || targetEnvironment(simulator)
        return false
        #else
        return BearyDistributionChannel.isAppStore(
            channel: BearyDistributionChannel.current
        ) &&
        BearyDistributionChannel.isCurrentTestFlight &&
        Bundle.main.appStoreReceiptURL?.lastPathComponent
            == "sandboxReceipt" &&
        Bundle.main.bundleIdentifier == "com.teddyhn.beary"
        #endif
    }

    static var enabled: Bool {
        isGenuineTestFlight
    }

    static var sandbox: URL? {
        guard isGenuineTestFlight else { return nil }
        return URL(string: "https://teddyhn.com/mcp")
    }

    static let markerPrefix = "beary.mcp.testflight."
    static let credentialPrefix = "testflight:"

    #endif
    @MainActor static var accountReady: Bool {
        let manager = SessionManager.shared
        guard let id = manager.currentUser?.id, !manager.authUnknown, !manager.cloudSessionExpired else { return false }
        return manager.handoffLocalOwner() == id && BearyAPI.shared.authAccountId == id
    }
    @MainActor static var hasDevice: Bool {
        enabled && BearyMCPDeviceConnection.shared.hasKey
    }
    @MainActor static var local: Bool {
        sandbox != nil && Bundle.main.appStoreReceiptURL?.lastPathComponent == "sandboxReceipt" &&
            SessionManager.shared.isConfirmedLocalGuest &&
            !SessionManager.shared.authUnknown && !SessionManager.shared.cloudSessionExpired
    }
}

private final class MCPMembershipTransport: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    struct Reply: Decodable {
        let ok: Bool
        let uid: String
        let expiresAt: Int64
        let source: String
        let registrationIntent: String?
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, // local-first: allow isolated Apple membership proof (docs/local-first.md)
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func resolve(
        _ proof: String,
        store: Bool,
        registrationManager: String? = nil
    ) async throws -> Reply {
        guard let base = MCPDevicePilot.sandbox, !Task.isCancelled else { throw Failure.unavailable }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForResource = 20
        let client = URLSession(configuration: configuration, delegate: self, delegateQueue: nil) // local-first: allow isolated Apple membership proof (docs/local-first.md)
        defer { client.invalidateAndCancel() }
        let endpoint = base.appendingPathComponent("membership/v1/resolve")
        var request = URLRequest(url: endpoint) // local-first: allow isolated Apple membership proof (docs/local-first.md)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let key = store ? "transactionJWS" : "appTransactionJWS"
        if let manager = registrationManager {
            guard manager.hasPrefix("bd1_"),
                  manager.utf8.count == 68,
                  manager.dropFirst(4).utf8.allSatisfy({
                      (48...57).contains($0) ||
                      (97...102).contains($0)
                  })
            else {
                throw Failure.denied
            }

            request.setValue(
                "Bearer " + manager,
                forHTTPHeaderField: "Authorization"
            )

            request.setValue(
                "no-store",
                forHTTPHeaderField: "Cache-Control"
            )

            request.httpBody = try JSONSerialization.data(
                withJSONObject: [
                    key: proof,
                    "registrationIntent": true
                ] as [String: Any]
            )
        } else {
            request.httpBody = try JSONEncoder().encode(
                [key: proof]
            )
        }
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
        if registrationManager != nil {
            guard let intent = reply.registrationIntent,
                  !intent.isEmpty,
                  intent.utf8.count <= 2048,
                  intent.utf8.allSatisfy({
                      (33...126).contains($0)
                  })
            else {
                throw Failure.denied
            }
        }
        return reply
    }
}

// The same signed-purchase verification is used for a user-initiated
// local Plus restore. The base selection is a build/receipt check only;
// no device token, pairing, registration intent or MCP authorization is used.
enum BearyVerifiedPurchaseResolver {
    @MainActor static func resolve(_ signedPurchase: String) async throws -> (uid: String, expiresAt: Int64) {
        guard BearyRevenueCat.canRestoreLocalMembership else { throw Failure.unavailable }
        let reply = try await MCPMembershipTransport().resolve(signedPurchase, store: true)
        return (uid: reply.uid, expiresAt: reply.expiresAt)
    }
}

// Preserve the original management item for revoke. A second local-only
// item exists solely until an interrupted pairing can show its client key.
private enum MCPDeviceVault {
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.teddyhn.beary.mcp.device.v1",
         kSecAttrAccount as String: "management",
         kSecAttrSynchronizable as String: false]
    }

    private static func isolatedQuery() throws -> [String: Any] {
        guard let host = MCPDevicePilot.sandbox?.host else { throw Failure.storage }
        var q = query
        #if BEARY_INTERNAL_MCP_DEVICE
        q[kSecAttrService as String] =
            "com.teddyhn.beary.mcp.sandbox." + host
        #else
        guard host == "teddyhn.com" else {
            throw Failure.storage
        }

        q[kSecAttrService as String] =
            "com.teddyhn.beary.mcp.testflight.device.v1"
        #endif
        return q
    }

    static func read(client: Bool = false, legacy: Bool = false) throws -> String? {
        var q = legacy ? query : (try isolatedQuery())
        if client { q[kSecAttrAccount as String] = "pending-client" }
        q[kSecReturnData as String] = true
        var value: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = value as? Data,
              let key = String(data: data, encoding: .utf8), key.hasPrefix(client ? "bk1_" : "bd1_"),
              key.utf8.count == 68, key.dropFirst(4).allSatisfy({ "0123456789abcdef".contains($0) })
        else { throw Failure.storage }
        return key
    }

    static func insert(_ key: String, client: Bool = false) throws {
        var q = try isolatedQuery()
        if client { q[kSecAttrAccount as String] = "pending-client" }
        q[kSecValueData as String] = Data(key.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(q as CFDictionary, nil) == errSecSuccess else { throw Failure.storage }
    }

    static func remove(client: Bool = false, legacy: Bool = false) throws {
        var q = legacy ? query : (try isolatedQuery())
        if client { q[kSecAttrAccount as String] = "pending-client" }
        let status = SecItemDelete(q as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.storage }
    }

    static func generate(_ prefix: String) throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, 32, &bytes) == errSecSuccess else { throw Failure.storage }
        return prefix + bytes.map { String(format: "%02x", $0) }.joined()
    }

    static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

private enum Failure: Error {
    case storage, membership, denied, unavailable
}

private final class MCPDeviceTransport: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static let shared = MCPDeviceTransport()
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 20
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    enum Route: String {
        case pair
        case status
        case claim
        case result
        case revoke
        case challenge
        case registrationChallenge = "registration-challenge"
        case registrationComplete = "registration-complete"
    }
    typealias JSON = [String: Any]

    @MainActor func start(_ route: Route, token: String, body: JSON, legacy: Bool = false,
                          completion: @escaping @MainActor (Result<JSON, Error>) -> Void) throws -> URLSessionDataTask {
        guard MCPDevicePilot.enabled else { throw Failure.unavailable }
        let url: URL
        if legacy {
            guard route == .revoke, body.isEmpty else { throw Failure.denied }
            url = URL(string: "https://teddyhn.com/mcp/device/v1/revoke")!
        } else {
            guard let base = MCPDevicePilot.sandbox else { throw Failure.unavailable }
            url = base.appendingPathComponent("device/v1/" + route.rawValue)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let task = session.dataTask(with: request) { data, response, error in
            let result = Result<JSON, Error> {
                if route == .registrationComplete,
                   let transportError = error as? URLError {
                    throw transportError
                }
                guard error == nil, let http = response as? HTTPURLResponse, http.url == url else {
                    throw Failure.unavailable
                }
                if http.statusCode == 401 || http.statusCode == 403 { throw Failure.denied }
                guard http.statusCode == 200, let data, data.count <= 1_048_576,
                      let object = try JSONSerialization.jsonObject(with: data) as? JSON,
                      let ok = object["ok"] as? NSNumber, CFGetTypeID(ok) == CFBooleanGetTypeID(),
                      ok.boolValue else { throw Failure.unavailable }
                return object
            }
            DispatchQueue.main.async { completion(result) }
        }
        task.resume()
        return task
    }
}

@MainActor
final class BearyMCPDeviceConnection: NSObject {
    static let shared = BearyMCPDeviceConnection()
    static let changed = Notification.Name("bearyMCPDeviceState")
    private typealias JSON = [String: Any]
    private(set) var legacy = false
    private var verifiedUID: String?
    var displayUID: String? {
        guard !legacy, state == "online", MCPDevicePilot.local, let expiresAt, expiresAt > Date(),
              !BearyPaths.restoreAdmission.blocked, !BearyLocalClearDurableState.hasUnresolved,
              activeOwner == BearyBookmarkStore.currentOwner(), permit?.isCurrent == true else { return nil }
        return verifiedUID
    }
    private let marker =
        MCPDevicePilot.markerPrefix + "installation.v2"
    private let retiredMarker = "beary.mcp.device.installation.v1"
    private let retiredPurchaseMarker = "beary.mcp.device.purchase.v1"
    private var generation = UUID()
    private var pending: URLSessionDataTask?
    private var work: Task<Void, Never>?
    private var subscriptionChanges: Task<Void, Never>?
    private var activeOwner: BearyBookmarkProjection.Owner?
    private var permit: BearyAppLockReadAuthority.Permit?
    private weak var window: UIWindow?
    private var token: String?
    private let purchaseMarker =
        MCPDevicePilot.markerPrefix + "purchase.v2"
    private var needsRebind = false
    private var resuming = false
    private(set) var useBeta = false
    private var expiration: Task<Void, Never>?
    private(set) var scope: String?
    private(set) var state = "idle"
    private(set) var busy = false
    private(set) var expiresAt: Date?
    private let pendingMarker =
        MCPDevicePilot.markerPrefix + "unrevealed.v1"

    private let memberMarker =
        MCPDevicePilot.markerPrefix + "member.v1"
    private(set) var awaitingReveal = false
    var hasKey: Bool { token != nil }
    var canResume: Bool { scope != nil && !busy && state != "online" }
    private let confirmedRevokeMarker =
        "beary.mcp.device.confirmedRevocation.v1"

    private let firstRequestMarker =
        "beary.mcp.device.firstConfirmedRequest.v1"

    private var firstRequestEvent: String?

    var needsRevokeCleanup: Bool {
        guard let target = revocationTarget else {
            return false
        }

        return UserDefaults.standard.string(
            forKey: confirmedRevokeMarker
        ) == target
    }

    var canEnrollDevice: Bool {
        MCPDevicePilot.local &&
        !legacy &&
        !needsRevokeCleanup &&
        BearyMCPDeviceEnrollment.hardwareAvailable &&
        BearyMCPAppAttest.supported
    }

    var hasCompletedFirstRequest: Bool {
        guard !legacy,
              !needsRevokeCleanup,
              displayUID != nil,
              let target = revocationTarget
        else {
            return false
        }

        return UserDefaults.standard.string(
            forKey: firstRequestMarker
        ) == target
    }

    func consumeFirstValidRequest() -> Bool {
        guard let target = revocationTarget,
              firstRequestEvent == target,
              hasCompletedFirstRequest,
              displayUID != nil
        else {
            return false
        }

        firstRequestEvent = nil
        return true
    }

    private func recordFirstRequest(
        run: UUID,
        managementToken: String
    ) {
        do {
            try check(run)
        } catch {
            return
        }

        guard token == managementToken,
              displayUID != nil,
              state == "online",
              !needsRevokeCleanup,
              !hasCompletedFirstRequest,
              let target = revocationTarget
        else {
            return
        }

        UserDefaults.standard.set(
            target,
            forKey: firstRequestMarker
        )

        firstRequestEvent = target
        BearyBroadcast.post(name: Self.changed, object: self)
    }

    private func restoreConfirmedRevocation() -> Bool {
        guard needsRevokeCleanup else { return false }

        scope = nil
        awaitingReveal = false
        resuming = false
        needsRebind = false
        firstRequestEvent = nil
        state = "revoked"
        return true
    }

    private override init() {
        super.init()
        guard MCPDevicePilot.enabled else { return }
        reload()
        if !legacy && !needsRevokeCleanup && (SessionManager.shared.currentUser != nil || BearyLocalClearDurableState.hasUnresolved) {
            forgetRetry()
            UserDefaults.standard.removeObject(forKey: marker)
            UserDefaults.standard.removeObject(forKey: purchaseMarker)
            scope = nil
            if hasKey { state = needsRebind ? "rebind" : "retired" }
        }
        let nc = NotificationCenter.default
        for name in [UIApplication.willResignActiveNotification, BearyAppLockManager.didInstallLock,
                     BearyAppLockManager.privateReadsRetired, UIApplication.protectedDataWillBecomeUnavailableNotification] {
            nc.addObserver(self, selector: #selector(pause), name: name, object: nil)
        }
        for name in [UIApplication.didBecomeActiveNotification, BearyAppLockManager.privateReadsActivated] {
            nc.addObserver(self, selector: #selector(wake), name: name, object: nil)
        }
        for name in [Notification.Name.bearyUserDidChange, BearyAPI.authEpochDidChange] {
            nc.addObserver(self, selector: #selector(ownerEvent), name: name, object: nil)
        }
        nc.addObserver(self, selector: #selector(invalidate), name: BearyLocalClearDurableState.didBeginNotification, object: nil)
    }

    private func reload() {
        do {
            scope = nil
            awaitingReveal = false
            if let existing = try MCPDeviceVault.read(legacy: true) {
                // Never present a legacy capability to the sandbox, or rebind it.
                legacy = true
                token = existing
                if restoreConfirmedRevocation() { return }
                state = "paused"
                return
            }
            legacy = false
            guard MCPDevicePilot.sandbox != nil else { token = nil; state = "idle"; return }
            token = try MCPDeviceVault.read()
            if restoreConfirmedRevocation() { return }
            if let token {
                let defaults = UserDefaults.standard
                // Old or unknown markers can never become current authority.
                // The unchanged Keychain service lets the user revoke them.
                let stamp = defaults.string(forKey: marker)
                let purchase = defaults.string(forKey: purchaseMarker)
                let hasLegacy = defaults.object(forKey: retiredMarker) != nil ||
                    defaults.object(forKey: retiredPurchaseMarker) != nil
                if !hasLegacy {
                    for candidate in ["read", "write"] {
                        for beta in [false, true] where binding(token, candidate, beta) == stamp {
                            let validPurchase = beta ? defaults.object(forKey: purchaseMarker) == nil :
                                isV2Digest(purchase)
                            guard validPurchase else { continue }
                            scope = candidate
                            useBeta = beta
                        }
                    }
                }
                if let stamp = defaults.string(forKey: pendingMarker) {
                    scope = nil
                    if !hasLegacy, let client = try MCPDeviceVault.read(client: true) {
                        for candidate in ["read", "write"] {
                            for beta in [false, true] where binding(token + ":" + client, candidate, beta) == stamp {
                                scope = candidate
                                useBeta = beta
                                awaitingReveal = true
                            }
                        }
                    }
                }
                needsRebind = scope == nil
            }
            state = token == nil ? "idle" : (needsRebind ? "rebind" : "paused")
        } catch { state = "storage" }
    }

    private func binding(_ key: String, _ permission: String, _ beta: Bool) -> String {
        v2Digest(key + ":" + permission + (beta ? ":beta" : ":store"))
    }

    private func v2Digest(_ material: String) -> String {
        "v2:" + MCPDeviceVault.digest("v2:" + material)
    }

    private func isV2Digest(_ stamp: String?) -> Bool {
        guard let stamp, stamp.hasPrefix("v2:"), stamp.utf8.count == 67 else { return false }
        return stamp.dropFirst(3).allSatisfy { "0123456789abcdef".contains($0) }
    }

    private func publish(_ value: String, busy: Bool = false) {
        self.busy = busy
        state = value
        BearyBroadcast.post(name: Self.changed, object: self)
    }

    private func stop() {
        generation = UUID()
        work?.cancel()
        work = nil
        expiration?.cancel()
        expiration = nil
        subscriptionChanges?.cancel()
        subscriptionChanges = nil
        pending?.cancel()
        pending = nil
        verifiedUID = nil
        expiresAt = nil
        permit = nil
        busy = false
    }

    @objc private func ownerEvent() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.ownerEvent() }
            return
        }
        if legacy { publish(state); return }
        if SessionManager.shared.currentUser != nil ||
            (activeOwner != nil && activeOwner != BearyBookmarkStore.currentOwner()) { invalidate() }
        else if !MCPDevicePilot.local { resuming = false; pause() }
    }

    private func forgetRetry() {
        awaitingReveal = false
        UserDefaults.standard.removeObject(forKey: pendingMarker)
        try? MCPDeviceVault.remove(client: true)
    }

    @objc private func invalidate() {
        if legacy { return }
        if needsRevokeCleanup {
            stop()
            publish("revoked")
            return
        }
        forgetRetry()
        resuming = false
        activeOwner = nil
        UserDefaults.standard.removeObject(forKey: marker)
        UserDefaults.standard.removeObject(forKey: purchaseMarker)
        scope = nil
        if state == "revoking" { return }
        stop()
        publish(hasKey ? (needsRebind ? "rebind" : "retired") : "idle")
    }

    @objc private func pause() {
        if needsRevokeCleanup {
            stop()
            publish("revoked")
            return
        }
        guard state != "revoking", state != "storage" || hasKey else { return }
        stop()
        publish(hasKey ? (needsRebind ? "rebind" : (scope == nil ? "retired" : "paused")) : "idle")
    }

    @objc private func wake() {
        if state == "storage", !hasKey {
            reload()
            if SessionManager.shared.currentUser != nil || BearyLocalClearDurableState.hasUnresolved {
                invalidate()
            } else {
                publish(state)
            }
            return
        }
        guard !awaitingReveal, resuming, canResume, state == "paused", let window, capture(window) != nil else { return }
        resume(on: window)
    }

    private func capture(_ window: UIWindow) -> BearyAppLockReadAuthority.Permit? {
        guard UIApplication.shared.applicationState == .active, UIApplication.shared.isProtectedDataAvailable,
              !BearyLocalClearDurableState.hasUnresolved, MCPDevicePilot.local else { return nil }
        let owner = BearyAppLockOwner(id: SessionManager.localAccountId,
                                     generation: SessionManager.shared.currentSessionGeneration)
        return BearyAppLockManager.shared.capturePrivateRead(on: window, owner: owner)
    }

    private func current(_ run: UUID) -> Bool {
        generation == run && permit?.isCurrent == true && UIApplication.shared.applicationState == .active &&
        UIApplication.shared.isProtectedDataAvailable && !BearyAppLockManager.shared.isLocked
    }

    private func check(_ run: UUID) throws {
        guard current(run), !BearyPaths.restoreAdmission.blocked, activeOwner == BearyBookmarkStore.currentOwner(),
              MCPDevicePilot.local, !BearyLocalClearDurableState.hasUnresolved
        else { throw Failure.unavailable }
    }

    private struct Proof {
        let field: String
        let jws: String
        let expires: Date
        let purchase: String
        var member = ""
    }

    private func matches(_ proof: Proof, token: String) -> Bool {
        guard (proof.field == "appTransactionJWS") == useBeta else { return false }
        // For a beta grant only the server can compare verified AppTransaction
        // identity with its original proofRef. A purchase date is not identity.
        if useBeta { return true }
        return UserDefaults.standard.string(forKey: purchaseMarker) ==
            v2Digest(token + ":" + proof.purchase)
    }

    private func membership(run: UUID, allowBeta: Bool, matching expectedToken: String?) async throws -> Proof {
        let resolver = MCPMembershipTransport()
        func verified(_ input: Proof) async throws -> Proof {
            try check(run)
            let reply = try await resolver.resolve(input.jws, store: input.field == "transactionJWS")
            try check(run)
            let defaults = UserDefaults.standard
            let linked = "beary.membership.resolved.v1"
            guard defaults.object(forKey: linked) == nil || defaults.string(forKey: linked) == reply.uid
            else { throw Failure.denied }
            if let expectedToken {
                guard defaults.string(forKey: memberMarker) == v2Digest(expectedToken + ":" + reply.uid)
                else { throw Failure.denied }
            }
            var result = Proof(field: input.field, jws: input.jws,
                               expires: min(input.expires, Date(timeIntervalSince1970: Double(reply.expiresAt) / 1000)),
                               purchase: input.purchase)
            result.member = reply.uid
            return result
        }
        // A signed sandbox app proof still needs the server’s pre-existing beta grant.
        if allowBeta {
            let signed = try await AppTransaction.shared
            try Task.checkCancellation()
            if case .verified(let app) = signed, app.environment == .sandbox {
                return try await verified(Proof(field: "appTransactionJWS", jws: signed.jwsRepresentation, expires: .distantFuture, purchase: ""))
            }
            throw Failure.membership
        }

        var proofs: [Proof] = []
        for await verification in StoreKit.Transaction.currentEntitlements {
            try Task.checkCancellation()
            guard case .verified(let tx) = verification, !tx.isUpgraded, tx.revocationDate == nil,
                  tx.purchaseDate <= Date(), tx.environment == .sandbox else { continue }
            let source = "sandbox:"
            let proof: Proof
            switch tx.productID {
            case "plus1mon", "plus1year":
                guard tx.productType == .autoRenewable, let expiry = tx.expirationDate, expiry > Date() else { continue }
                proof = Proof(field: "transactionJWS", jws: verification.jwsRepresentation, expires: expiry,
                              purchase: source + "sub:" + String(tx.originalID))
            case "plus_lifetime":
                guard tx.productType == .nonConsumable, tx.expirationDate == nil else { continue }
                proof = Proof(field: "transactionJWS", jws: verification.jwsRepresentation, expires: .distantFuture,
                              purchase: source + "life:" + String(tx.originalID))
            default: continue
            }
            proofs.append(proof)
        }
        guard !proofs.isEmpty, proofs.count == 1 ||
                (proofs.count == 2 && proofs.filter({ $0.purchase.hasPrefix("sandbox:life:") }).count == 1)
        else { throw Failure.membership }
        let selected: Proof
        if let expectedToken {
            guard let match = proofs.first(where: { matches($0, token: expectedToken) }) else { throw Failure.denied }
            selected = match
        } else {
            selected = proofs.first(where: { $0.purchase.hasPrefix("sandbox:life:") }) ?? proofs[0]
        }
        let result = try await verified(selected)
        if let other = proofs.first(where: { $0.purchase != selected.purchase }) {
            let secondary = try await verified(other)
            guard result.member == secondary.member else { throw Failure.denied }
            return Proof(field: result.field, jws: result.jws, expires: min(result.expires, secondary.expires),
                         purchase: result.purchase, member: result.member)
        }
        return result
    }

    private func verifiedStatus(_ token: String, proof: Proof) async throws -> JSON {
        let beta = proof.field == "appTransactionJWS"
        let reply = try await send(.status, token, beta ? ["appTransactionJWS": proof.jws] : [:])
        if beta {
            guard let value = reply["bindingVerified"] as? NSNumber,
                  CFGetTypeID(value) == CFBooleanGetTypeID(), value.boolValue else { throw Failure.denied }
        }
        return reply
    }


    private func send(_ route: MCPDeviceTransport.Route, _ token: String, _ body: JSON = [:]) async throws -> JSON {
        try await withCheckedThrowingContinuation { continuation in
            do {
                pending = try MCPDeviceTransport.shared.start(route, token: token, body: body, legacy: legacy) {
                    continuation.resume(with: $0)
                }
            } catch { continuation.resume(throwing: error) }
        }
    }

    var revocationTarget: String? {
        token.map {
            v2Digest(
                (legacy
                    ? "legacy:"
                    : MCPDevicePilot.credentialPrefix) + $0
            )
        }
    }

    func revoke(_ target: String) {
        guard MCPDevicePilot.enabled,
              let managementToken = token,
              target == revocationTarget,
              state != "revoking"
        else {
            return
        }

        if needsRevokeCleanup {
            retryRevokeCleanup(target)
            return
        }

        if legacy {
            stop()
        } else {
            invalidate()
        }

        let run = generation
        publish("revoking", busy: true)

        work = Task {
            guard generation == run else { return }

            do {
                _ = try await send(.revoke, managementToken)
            } catch {
                guard generation == run,
                      target == revocationTarget,
                      token == managementToken
                else {
                    return
                }

                publish("unknown")
                return
            }

            guard generation == run,
                  target == revocationTarget,
                  token == managementToken
            else {
                return
            }

            UserDefaults.standard.set(
                target,
                forKey: confirmedRevokeMarker
            )

            finishConfirmedRevocation(
                target: target,
                managementToken: managementToken
            )
        }
    }

    func retryRevokeCleanup(_ target: String) {
        guard needsRevokeCleanup,
              target == revocationTarget,
              let managementToken = token
        else {
            return
        }

        finishConfirmedRevocation(
            target: target,
            managementToken: managementToken
        )
    }

    private func finishConfirmedRevocation(
        target: String,
        managementToken: String
    ) {
        guard needsRevokeCleanup,
              target == revocationTarget,
              token == managementToken
        else {
            return
        }

        scope = nil
        awaitingReveal = false
        resuming = false
        needsRebind = false
        firstRequestEvent = nil
        verifiedUID = nil
        expiresAt = nil

        if !legacy {
            if let identifier = try?
                BearyMCPDeviceEnrollment.localDeviceID(
                    managementToken: managementToken
                ) {
                try? BearyMCPDeviceEnrollment.removeRevokedKey(
                    managementToken: managementToken,
                    expectedDeviceID: identifier
                )
            }

            try? BearyMCPAppAttest.removeRevokedRecord(
                managementToken: managementToken
            )
        }

        do {
            try MCPDeviceVault.remove(legacy: legacy)
        } catch {
            publish("revoked")
            return
        }

        let defaults = UserDefaults.standard

        defaults.removeObject(forKey: confirmedRevokeMarker)

        if defaults.string(forKey: firstRequestMarker) == target {
            defaults.removeObject(forKey: firstRequestMarker)
        }

        token = nil

        if legacy {
            try? MCPDeviceVault.remove(
                client: true,
                legacy: true
            )

            for suffix in [
                "installation.v2",
                "purchase.v2",
                "unrevealed.v1",
                "member.v1",
                "installation.v1",
                "purchase.v1"
            ] {
                defaults.removeObject(
                    forKey: "beary.mcp.device." + suffix
                )
            }

            legacy = false
            reload()

            if hasKey || state == "storage" {
                publish(state)
            } else {
                publish("revoked")
            }

            return
        }

        defaults.removeObject(forKey: memberMarker)
        publish("revoked")
    }

    func resume(on window: UIWindow) {
        guard !needsRevokeCleanup else { return }
        guard !awaitingReveal, let scope, canResume else { return }
        start(scope, window: window, reveal: nil)
    }

    func pair(scope: String, beta: Bool, on window: UIWindow, reveal: @escaping (String) -> Bool) {
        guard !legacy, !busy, MCPDevicePilot.local, scope == "read" || scope == "write" else { return }
        guard canEnrollDevice else {
            publish("failed")
            return
        }
        if hasKey {
            guard awaitingReveal, self.scope == scope, useBeta == beta else { return }
            start(scope, window: window, reveal: reveal)
            return
        }
        do {
            guard try MCPDeviceVault.read() == nil else { reload(); publish(state); return }
        } catch { publish("storage"); return }
        // No legacy metadata is changed by sandbox pairing.
        needsRebind = false
        useBeta = beta
        start(scope, window: window, reveal: reveal)
    }

    func leavePairing() {
        if state == "pairing" { pause() }
    }

    private func start(_ requested: String, window: UIWindow, reveal: ((String) -> Bool)?) {
        guard !legacy, let access = capture(window) else { publish("failed"); return }
        stop()
        self.window = window
        activeOwner = BearyBookmarkStore.currentOwner()
        permit = access
        let run = generation
        publish(reveal == nil ? "checking" : "pairing", busy: true)
        subscriptionChanges = Task {
            for await change in StoreKit.Transaction.updates {
                guard generation == run else { return }
                if case .verified(let transaction) = change,
                   !["plus1mon", "plus1year", "plus_lifetime"].contains(transaction.productID) { continue }
                // Even an unverified update can retire, never grant, access.
                resuming = false
                pause()
                return
            }
        }
        work = Task {
            do {
                try check(run)
                let proof = try await membership(run: run, allowBeta: useBeta, matching: token)
                try check(run)
                if let reveal {
                    try await create(requested, proof: proof, run: run, reveal: reveal)
                } else {
                    guard let token, scope == requested else { throw Failure.storage }
                    guard matches(proof, token: token) else { throw Failure.denied }
                    let status = try await verifiedStatus(token, proof: proof)
                    try check(run)
                    expiresAt = try expiry(status, requested, proof)
                    UserDefaults.standard.set(v2Digest(token + ":" + proof.member), forKey: memberMarker)
                }
                guard let end = expiresAt else { throw Failure.denied }
                try installExpiry(end, run: run)
                verifiedUID = proof.member
                resuming = true
                publish("online", busy: true)
                poll(run)
            } catch { fail(error, run) }
        }
    }

    private func create(_ requested: String, proof: Proof, run: UUID, reveal: (String) -> Bool) async throws {
        guard proof.expires > Date(), !proof.member.isEmpty else { throw Failure.denied }
        let defaults = UserDefaults.standard
        let management: String
        let client: String
        if let token {
            guard awaitingReveal, requested == scope, matches(proof, token: token),
                  let saved = try MCPDeviceVault.read(client: true),
                  defaults.string(forKey: pendingMarker) == binding(token + ":" + saved, requested, useBeta),
                  defaults.string(forKey: memberMarker) == v2Digest(token + ":" + proof.member)
            else { throw Failure.storage }
            management = token
            client = saved
        } else {
            management = try MCPDeviceVault.generate("bd1_")
            client = try MCPDeviceVault.generate("bk1_")
            try BearyMCPDeviceEnrollment.prepareNewKey(
                managementToken: management
            )
            try MCPDeviceVault.remove(client: true)
            try MCPDeviceVault.insert(client, client: true)
            defaults.set(v2Digest(management + ":" + proof.member), forKey: memberMarker)
            if useBeta { defaults.removeObject(forKey: purchaseMarker) }
            else { defaults.set(v2Digest(management + ":" + proof.purchase), forKey: purchaseMarker) }
            defaults.set(binding(management + ":" + client, requested, useBeta), forKey: pendingMarker)
            try MCPDeviceVault.insert(management)
            token = management
            scope = requested
            awaitingReveal = true
            publish("pairing", busy: true)
        }
        try check(run)
        guard proof.expires > Date() else { throw Failure.denied }
        guard canEnrollDevice,
              let kind = BearyMCPEnrollmentEvidence.Kind(
                  rawValue: proof.field
              )
        else {
            throw Failure.unavailable
        }

        let evidence = BearyMCPEnrollmentEvidence(
            kind: kind,
            signedEvidence: proof.jws,
            validUntil: proof.expires
        )

        let authorization: BearyMCPDeviceEnrollment
            .AuthorizationCheck = { [weak self] in
                guard let self else {
                    throw Failure.unavailable
                }

                try self.check(run)

                guard self.canEnrollDevice,
                      self.token == management,
                      self.awaitingReveal,
                      self.scope == requested,
                      self.matches(proof, token: management),
                      UserDefaults.standard.string(
                          forKey: self.memberMarker
                      ) == self.v2Digest(
                          management + ":" + proof.member
                      )
                else {
                    throw Failure.denied
                }
            }

        let transport = MCPRegistrationTransport(
            connection: self,
            managementToken: management,
            expectedMember: proof.member,
            evidence: evidence,
            authorization: authorization
        )

        let attestor = BearyMCPAppAttest(
            managementToken: management,
            authorize: authorization
        )

        let enrollment = BearyMCPDeviceEnrollment(
            transport: transport,
            trustedEvidence: attestor
        )

        let signed = try await enrollment.preparePair(
            managementToken: management,
            clientToken: client,
            scope: requested,
            evidence: evidence,
            authorization: authorization
        )

        try authorization()

        let signedBody = try signed.requestBody()

        let reply = try await send(
            .pair,
            management,
            signedBody
        )
        try check(run)
        _ = try expiry(reply, requested, proof)
        let status = try await verifiedStatus(management, proof: proof)
        try check(run)
        expiresAt = try expiry(status, requested, proof)
        guard reveal(client) else { throw Failure.unavailable }
        defaults.set(binding(management, requested, useBeta), forKey: marker)
        forgetRetry()
    }

    private func deadline(_ response: JSON) throws -> Date {
        guard let number = response["expiresAt"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.isFinite else { throw Failure.unavailable }
        let date = Date(timeIntervalSince1970: number.doubleValue / 1000)
        guard date > Date() else { throw Failure.denied }
        return date
    }

    private func expiry(_ reply: JSON, _ requested: String, _ proof: Proof) throws -> Date {
        guard reply["scope"] as? String == requested, proof.expires > Date() else { throw Failure.denied }
        return min(try deadline(reply), proof.expires)
    }

    private func installExpiry(_ end: Date, run: UUID) throws {
        guard current(run), end > Date() else { throw Failure.denied }
        expiration?.cancel()
        expiresAt = end
        expiration = Task {
            while generation == run && !Task.isCancelled {
                let remaining = end.timeIntervalSinceNow
                if remaining <= 0 { fail(Failure.denied, run); return }
                try? await Task.sleep(nanoseconds: UInt64(min(remaining, 3600) * 1_000_000_000))
            }
        }
    }

    // The server's rolling proof TTL is shorter than many real memberships.
    // Refresh in the serial poll, not a second concurrent network task. A
    // response received after the prior grant has expired must never reopen it.
    private func refresh(_ run: UUID, token: String, scope: String, previous: Date) async throws -> Date {
        try check(run)
        guard previous > Date() else { throw Failure.denied }
        let proof = try await membership(run: run, allowBeta: useBeta, matching: token)
        try check(run)
        guard previous > Date(), matches(proof, token: token), proof.expires > Date() else {
            throw Failure.denied
        }
        let status = try await verifiedStatus(token, proof: proof)
        try check(run)
        guard previous > Date(), proof.expires > Date() else { throw Failure.denied }
        let end = try expiry(status, scope, proof)
        try installExpiry(end, run: run)
        verifiedUID = proof.member
        publish("online", busy: true)
        return end
    }

    private func fail(_ error: Error, _ run: UUID) {
        guard generation == run else { return }
        resuming = false
        stop()
        switch error {
        case Failure.membership: publish("membership")
        case Failure.denied: publish("denied")
        case Failure.storage: publish("storage")
        default: publish("failed")
        }
    }

    private func poll(_ run: UUID, delay: Bool = false) {
        work = Task {
            do {
                if delay { try await Task.sleep(nanoseconds: 6_000_000_000) }
                try check(run)
                guard let token, let scope, var limit = expiresAt, limit > Date() else { throw Failure.denied }
                if limit.timeIntervalSinceNow <= 60 {
                    limit = try await refresh(run, token: token, scope: scope, previous: limit)
                }
                try check(run)
                guard limit > Date() else { throw Failure.denied }
                let reply = try await send(.claim, token)
                try check(run)
                guard limit > Date() else { throw Failure.denied }
                if reply["command"] is NSNull { poll(run, delay: true); return }
                guard let command = reply["command"] as? JSON,
                      let id = command["id"] as? String, !id.isEmpty, id.utf8.count <= 256,
                      let lease = command["lease"] as? String, !lease.isEmpty, lease.utf8.count <= 512,
                      let type = command["type"] as? String,
                      let payload = command["payload"] as? JSON,
                      let permission = command["scope"] as? String,
                      permission == scope || (permission == "read" && scope == "write"),
                      type == "search_diary_entries" || type == "get_entry" ||
                        (type == "create_diary_entry" && permission == "write")
                else { throw Failure.denied }
                let leaseExpiry = try deadline(command)
                let refreshed = try await refresh(run, token: token, scope: scope, previous: limit)
                let end = min(leaseExpiry, refreshed)
                guard end > Date() else { throw Failure.denied }
                execute(run, id: id, type: type, payload: payload, scope: permission,
                        token: token, lease: lease, end: end)
            } catch { fail(error, run) }
        }
    }

    private func execute(_ run: UUID, id: String, type: String, payload: JSON, scope: String,
                         token: String, lease: String, end: Date) {
        // Fail closed if an interrupted executor never calls back.
        work = Task {
            let seconds = max(0, min(end.timeIntervalSinceNow, 60))
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            if !Task.isCancelled { fail(Failure.unavailable, run) }
        }
        var submitted = false
        BearyMCPDeviceCommands.execute(id: id, type: type, payload: payload, scope: scope, admitted: { [weak self] in
            guard let self, !submitted, end > Date() else { return false }
            do { try self.check(run); return true } catch { return false }
        }, completion: { [weak self] result in
            // Called inside the command's final visibility fence. No queue
            // hop, diary locks, or session/keychain reads before task.resume.
            guard let self, !submitted, self.current(run), end > Date() else { return }
            submitted = true
            do {
                self.pending = try MCPDeviceTransport.shared.start(.result, token: token,
                    body: ["id": id, "lease": lease, "result": result]) { response in
                    guard self.generation == run else { return }
                    self.work?.cancel()
                    switch response {
                    case .success:
                        if result["ok"] as? Bool == true {
                            self.recordFirstRequest(
                                run: run,
                                managementToken: token
                            )
                        }
                        guard self.generation == run else {
                            return
                        }
                        self.poll(run)
                    case .failure(let error): self.fail(error, run)
                    }
                }
            } catch {
                DispatchQueue.main.async { self.fail(error, run) }
            }
        })
    }
}

@MainActor
private final class MCPRegistrationTransport:
    BearyMCPEnrollmentTransport {

    private weak var connection: BearyMCPDeviceConnection?

    private let managementToken: String
    private let expectedMember: String
    private let approvedEvidence: BearyMCPEnrollmentEvidence
    private let authorization:
        BearyMCPDeviceEnrollment.AuthorizationCheck

    init(
        connection: BearyMCPDeviceConnection,
        managementToken: String,
        expectedMember: String,
        evidence: BearyMCPEnrollmentEvidence,
        authorization: @escaping
            BearyMCPDeviceEnrollment.AuthorizationCheck
    ) {
        self.connection = connection
        self.managementToken = managementToken
        self.expectedMember = expectedMember
        self.approvedEvidence = evidence
        self.authorization = authorization
    }

    private func validate(
        _ evidence: BearyMCPEnrollmentEvidence
    ) throws {
        try Task.checkCancellation()
        try authorization()
        try approvedEvidence.validate()
        try evidence.validate()

        guard !expectedMember.isEmpty,
              evidence.kind == approvedEvidence.kind,
              evidence.signedEvidence ==
                approvedEvidence.signedEvidence,
              evidence.validUntil ==
                approvedEvidence.validUntil
        else {
            throw BearyMCPEnrollmentError.identityChanged
        }
    }

    private func perform<Response: Decodable>(
        _ route: MCPDeviceTransport.Route,
        body: [String: Any],
        as type: Response.Type
    ) async throws -> Response {
        try validate(approvedEvidence)

        guard let connection else {
            throw Failure.unavailable
        }

        let response = try await connection.enrollmentRequest(
            route: route,
            managementToken: managementToken,
            body: body
        )

        try validate(approvedEvidence)

        let data = try JSONSerialization.data(
            withJSONObject: response
        )

        return try JSONDecoder().decode(type, from: data)
    }

    func registrationChallenge(
        evidence: BearyMCPEnrollmentEvidence
    ) async throws -> BearyMCPRegistrationChallenge {
        try validate(evidence)

        let resolver = MCPMembershipTransport()

        let reply = try await resolver.resolve(
            evidence.signedEvidence,
            store: evidence.kind == .purchase,
            registrationManager: managementToken
        )

        try validate(evidence)

        guard reply.ok,
              reply.uid == expectedMember,
              reply.source == (
                  evidence.kind == .purchase
                    ? "store"
                    : "testflight"
              ),
              reply.expiresAt > Int64(Date.nowMs),
              let registrationIntent = reply.registrationIntent,
              !registrationIntent.isEmpty
        else {
            throw Failure.denied
        }

        // Intentionally local to this single request.
        // No persistent storage and no reuse on retry.
        let challenge = try await perform(
            .registrationChallenge,
            body: [
                "registrationIntent": registrationIntent
            ],
            as: BearyMCPRegistrationChallenge.self
        )

        try validate(evidence)

        guard reply.expiresAt > Int64(Date.nowMs),
              challenge.expiresAt > Int64(Date.nowMs),
              challenge.expiresAt <= reply.expiresAt
        else {
            throw BearyMCPEnrollmentError.expired
        }

        return challenge
    }

    func completeRegistration(
        evidence: BearyMCPEnrollmentEvidence,
        request: BearyMCPRegistrationRequest
    ) async throws -> BearyMCPRegistrationReceipt {
        try validate(evidence)

        guard request.challengeID ==
                request.deviceEvidence.challengeID
        else {
            throw BearyMCPEnrollmentError.invalidChallenge
        }

        let encoded = try JSONEncoder().encode(request)

        guard let body = try JSONSerialization.jsonObject(
            with: encoded
        ) as? [String: Any] else {
            throw Failure.denied
        }

        let receipt = try await perform(
            .registrationComplete,
            body: body,
            as: BearyMCPRegistrationReceipt.self
        )

        try validate(evidence)

        guard receipt.registered,
              receipt.deviceID ==
                request.deviceEvidence.deviceID
        else {
            throw BearyMCPEnrollmentError.keyMismatch
        }

        return receipt
    }

    func pairChallenge(
        managementToken: String,
        intent: BearyMCPPairIntent
    ) async throws -> BearyMCPIntentChallenge {
        try validate(intent.evidence)

        guard managementToken == self.managementToken else {
            throw BearyMCPEnrollmentError.identityChanged
        }

        return try await perform(
            .challenge,
            body: intent.challengeBody,
            as: BearyMCPIntentChallenge.self
        )
    }
}

extension BearyMCPDeviceConnection {
    fileprivate func enrollmentRequest(
        route: MCPDeviceTransport.Route,
        managementToken: String,
        body: [String: Any]
    ) async throws -> [String: Any] {
        try Task.checkCancellation()

        guard canEnrollDevice,
              !legacy,
              !needsRevokeCleanup,
              awaitingReveal,
              managementToken == token
        else {
            throw Failure.denied
        }

        switch route {
        case .registrationChallenge:
            guard body.count == 1,
                  let intent = body["registrationIntent"] as? String,
                  !intent.isEmpty
            else {
                throw Failure.denied
            }

        case .registrationComplete:
            guard body.count == 2,
                  let challengeID = body["challengeID"] as? String,
                  let device = body["deviceEvidence"]
                    as? [String: Any],
                  device.count == 5,
                  device["challengeID"] as? String == challengeID,
                  device["deviceID"] is String,
                  device["keySPKI"] is String,
                  device["assertion"] is String,
                  device["trustedDeviceEvidence"] is String
            else {
                throw Failure.denied
            }

        case .challenge:
            guard body["purpose"] as? String == "pair" else {
                throw Failure.denied
            }

        default:
            throw Failure.denied
        }

        return try await send(
            route,
            managementToken,
            body
        )
    }
}
