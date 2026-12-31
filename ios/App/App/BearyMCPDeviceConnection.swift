import UIKit
import CryptoKit
import Security
import StoreKit

// Only the management capability survives. A leftover Keychain item (including
// after reinstall) has revoke-only authority without a separate installation mark.
private enum MCPDeviceVault {
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.teddyhn.beary.mcp.device.v1",
         kSecAttrAccount as String: "management",
         kSecAttrSynchronizable as String: false]
    }

    static func read() throws -> String? {
        var q = query
        q[kSecReturnData as String] = true
        var value: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = value as? Data,
              let key = String(data: data, encoding: .utf8), key.hasPrefix("bd1_"),
              key.utf8.count == 68, key.dropFirst(4).allSatisfy({ "0123456789abcdef".contains($0) })
        else { throw Failure.storage }
        return key
    }

    static func insert(_ key: String) throws {
        var q = query
        q[kSecValueData as String] = Data(key.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(q as CFDictionary, nil) == errSecSuccess else { throw Failure.storage }
    }

    static func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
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

    enum Route: String { case pair, status, claim, result, revoke }
    typealias JSON = [String: Any]

    @MainActor func start(_ route: Route, token: String, body: JSON,
                          completion: @escaping @MainActor (Result<JSON, Error>) -> Void) throws -> URLSessionDataTask {
        guard let url = URL(string: "https://teddyhn.com/mcp/device/v1/" + route.rawValue) else {
            throw Failure.unavailable
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let task = session.dataTask(with: request) { data, response, error in
            let result = Result<JSON, Error> {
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
    private let marker = "beary.mcp.device.installation.v2"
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
    private let purchaseMarker = "beary.mcp.device.purchase.v2"
    private var needsRebind = false
    private var resuming = false
    private var useBeta = false
    private var expiration: Task<Void, Never>?
    private(set) var scope: String?
    private(set) var state = "idle"
    private(set) var busy = false
    private(set) var expiresAt: Date?
    var hasKey: Bool { token != nil }
    var canResume: Bool { scope != nil && !busy && state != "online" }

    private override init() {
        super.init()
        reload()
        if SessionManager.shared.currentUser != nil || BearyLocalClearDurableState.hasUnresolved {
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
            token = try MCPDeviceVault.read()
            scope = nil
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
        expiresAt = nil
        permit = nil
        busy = false
    }

    @objc private func ownerEvent() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.ownerEvent() }
            return
        }
        if SessionManager.shared.currentUser != nil ||
            (activeOwner != nil && activeOwner != BearyBookmarkStore.currentOwner()) { invalidate() }
    }

    @objc private func invalidate() {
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
        guard state != "revoking" else { return }
        stop()
        publish(hasKey ? (needsRebind ? "rebind" : (scope == nil ? "retired" : "paused")) : "idle")
    }

    @objc private func wake() {
        guard resuming, canResume, state == "paused", let window, capture(window) != nil else { return }
        resume(on: window)
    }

    private func capture(_ window: UIWindow) -> BearyAppLockReadAuthority.Permit? {
        guard UIApplication.shared.applicationState == .active, UIApplication.shared.isProtectedDataAvailable,
              !BearyLocalClearDurableState.hasUnresolved, SessionManager.shared.isConfirmedLocalGuest else { return nil }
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
              SessionManager.shared.isConfirmedLocalGuest, !BearyLocalClearDurableState.hasUnresolved
        else { throw Failure.unavailable }
    }

    private struct Proof {
        let field: String
        let jws: String
        let expires: Date
        let purchase: String
    }

    private func matches(_ proof: Proof, token: String) -> Bool {
        guard (proof.field == "appTransactionJWS") == useBeta else { return false }
        // For a beta grant only the server can compare verified AppTransaction
        // identity with its original proofRef. A purchase date is not identity.
        if useBeta { return true }
        return UserDefaults.standard.string(forKey: purchaseMarker) ==
            v2Digest(token + ":" + proof.purchase)
    }

    private func membership(allowBeta: Bool = false, matching expectedToken: String? = nil) async throws -> Proof {
        // Explicit beta initiation never silently falls back to a paid grant.
        if allowBeta {
            let signed = try await AppTransaction.shared
            try Task.checkCancellation()
            if case .verified(let app) = signed, app.environment == .sandbox || app.environment == .production {
                return Proof(field: "appTransactionJWS", jws: signed.jwsRepresentation, expires: .distantFuture, purchase: "")
            }
            throw Failure.membership
        }

        var selected: Proof?
        for await verification in StoreKit.Transaction.currentEntitlements {
            try Task.checkCancellation()
            guard case .verified(let tx) = verification, !tx.isUpgraded, tx.revocationDate == nil,
                  tx.purchaseDate <= Date(), tx.environment == .sandbox || tx.environment == .production else { continue }
            let source = (tx.environment == .production ? "production:" : "sandbox:")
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
            if let expectedToken, !matches(proof, token: expectedToken) { continue }
            // Lifetime wins for a new pair; ties are deterministic. Resume
            // filters the entire sequence by the previously bound purchase.
            if let previous = selected,
               previous.expires > proof.expires ||
                 (previous.expires == proof.expires && previous.purchase <= proof.purchase) { continue }
            selected = proof
        }
        guard let selected, selected.expires > Date() else { throw Failure.membership }
        return selected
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

    func restore() async -> String {
        do {
            try await AppStore.sync()
            _ = try await membership()
            return "found"
        } catch StoreKitError.userCancelled { return "cancelled" }
        catch Failure.membership { return "membership" }
        catch { return "failed" }
    }

    private func send(_ route: MCPDeviceTransport.Route, _ token: String, _ body: JSON = [:]) async throws -> JSON {
        try await withCheckedThrowingContinuation { continuation in
            do {
                pending = try MCPDeviceTransport.shared.start(route, token: token, body: body) {
                    continuation.resume(with: $0)
                }
            } catch { continuation.resume(throwing: error) }
        }
    }

    func revoke() {
        guard let token, state != "revoking" else { return }
        invalidate() // revoke locally first, including when offline or expired
        let run = generation
        publish("revoking", busy: true)
        work = Task {
            guard generation == run else { return }
            do {
                _ = try await send(.revoke, token)
                guard generation == run else { return }
                try MCPDeviceVault.remove()
                self.token = nil
                // Only a confirmed revoke retires legacy markers. Never
                // upgrade them in place or overwrite them during resume.
                UserDefaults.standard.removeObject(forKey: retiredMarker)
                UserDefaults.standard.removeObject(forKey: retiredPurchaseMarker)
                needsRebind = false
                publish("revoked")
            } catch {
                guard generation == run else { return }
                publish("unknown")
            }
        }
    }

    func resume(on window: UIWindow) {
        guard let scope, canResume else { return }
        start(scope, window: window, reveal: nil)
    }

    func pair(scope: String, allowBeta: Bool, on window: UIWindow, reveal: @escaping (String) -> Bool) {
        guard !hasKey, !busy, scope == "read" || scope == "write" else { return }
        // No device key exists. Remove orphaned marker metadata only as part
        // of the new, explicitly authorized pairing.
        UserDefaults.standard.removeObject(forKey: retiredMarker)
        UserDefaults.standard.removeObject(forKey: retiredPurchaseMarker)
        needsRebind = false
        useBeta = allowBeta
        start(scope, window: window, reveal: reveal)
    }

    func leavePairing() {
        if state == "pairing" { pause() }
    }

    private func start(_ requested: String, window: UIWindow, reveal: ((String) -> Bool)?) {
        guard let access = capture(window) else { publish("failed"); return }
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
                let proof = try await membership(allowBeta: useBeta, matching: reveal == nil ? token : nil)
                try check(run)
                if let reveal {
                    try await create(requested, proof: proof, run: run, reveal: reveal)
                } else {
                    guard let token, scope == requested else { throw Failure.storage }
                    guard matches(proof, token: token) else { throw Failure.denied }
                    let status = try await verifiedStatus(token, proof: proof)
                    try check(run)
                    expiresAt = try expiry(status, requested, proof)
                }
                guard let end = expiresAt else { throw Failure.denied }
                try installExpiry(end, run: run)
                resuming = true
                publish("online", busy: true)
                poll(run)
            } catch { fail(error, run) }
        }
    }

    private func create(_ requested: String, proof: Proof, run: UUID, reveal: (String) -> Bool) async throws {
        let management = try MCPDeviceVault.generate("bd1_")
        let client = try MCPDeviceVault.generate("bk1_")
        let body = ["keyHash": MCPDeviceVault.digest(client), "scope": requested, proof.field: proof.jws]
        // Persist before POST: even a lost response can be retired explicitly.
        try MCPDeviceVault.insert(management)
        token = management
        let reply = try await send(.pair, management, body)
        try check(run)
        _ = try expiry(reply, requested, proof)
        let status = try await verifiedStatus(management, proof: proof)
        try check(run)
        expiresAt = try expiry(status, requested, proof)
        guard reveal(client) else { throw Failure.unavailable }
        scope = requested
        useBeta = proof.field == "appTransactionJWS"
        if useBeta {
            UserDefaults.standard.removeObject(forKey: purchaseMarker)
        } else {
            UserDefaults.standard.set(v2Digest(management + ":" + proof.purchase), forKey: purchaseMarker)
        }
        UserDefaults.standard.set(binding(management, requested, useBeta), forKey: marker)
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
        let proof = try await membership(allowBeta: useBeta, matching: token)
        try check(run)
        guard previous > Date(), matches(proof, token: token), proof.expires > Date() else {
            throw Failure.denied
        }
        let status = try await verifiedStatus(token, proof: proof)
        try check(run)
        guard previous > Date(), proof.expires > Date() else { throw Failure.denied }
        let end = try expiry(status, scope, proof)
        try installExpiry(end, run: run)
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
                    case .success: self.poll(run)
                    case .failure(let error): self.fail(error, run)
                    }
                }
            } catch {
                DispatchQueue.main.async { self.fail(error, run) }
            }
        })
    }
}
