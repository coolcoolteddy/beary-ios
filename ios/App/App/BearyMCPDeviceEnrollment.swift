import Foundation
import CryptoKit
import Security

enum BearyMCPEnrollmentError: Error {
    case unavailable
    case invalidEvidence
    case invalidChallenge
    case expired
    case identityChanged
    case keyUnavailable
    case keyMismatch
    case denied
    case storage(OSStatus)
}

struct BearyMCPEnrollmentEvidence: Sendable {
    enum Kind: String, Sendable {
        case purchase = "transactionJWS"
        case testFlight = "appTransactionJWS"
    }

    let kind: Kind
    let signedEvidence: String
    let validUntil: Date

    func validate() throws {
        guard !signedEvidence.isEmpty,
              signedEvidence.utf8.count <= 65_536,
              validUntil > Date()
        else {
            throw BearyMCPEnrollmentError.invalidEvidence
        }
    }
}

struct BearyMCPRegistrationChallenge: Decodable, Sendable {
    let purpose: String
    let challengeID: String
    let issuedAt: Int64
    let expiresAt: Int64
}

struct BearyMCPRegistrationReceipt: Decodable, Sendable {
    let registered: Bool
    let deviceID: String
}

struct BearyMCPIntentChallenge: Decodable, Sendable {
    let nonce: String
    let context: String
    let until: Int64
}

struct BearyMCPRegistrationProof: Encodable, Sendable {
    let challengeID: String
    let deviceID: String
    let keySPKI: String
    let assertion: String
    let trustedDeviceEvidence: Data
}

struct BearyMCPRegistrationRequest: Encodable, Sendable {
    let challengeID: String
    let deviceEvidence: BearyMCPRegistrationProof

    init(proof: BearyMCPRegistrationProof) {
        challengeID = proof.challengeID
        deviceEvidence = proof
    }
}

struct BearyMCPPairIntent: Sendable {
    let deviceID: String
    let keyHash: String
    let scope: String
    let evidence: BearyMCPEnrollmentEvidence

    var challengeBody: [String: String] {
        [
            "purpose": "pair",
            "deviceID": deviceID,
            "keyHash": keyHash,
            "scope": scope,
            evidence.kind.rawValue: evidence.signedEvidence
        ]
    }
}

struct BearyMCPSignedPair: Sendable {
    let intent: BearyMCPPairIntent
    let nonce: String
    let assertion: String
    let authorizeUntil: Int64

    func requestBody() throws -> [String: String] {
        try intent.evidence.validate()

        guard authorizeUntil > MCPEnrollmentEncoding.nowMS else {
            throw BearyMCPEnrollmentError.expired
        }

        return [
            "deviceID": intent.deviceID,
            "keyHash": intent.keyHash,
            "scope": intent.scope,
            "nonce": nonce,
            "assertion": assertion,
            intent.evidence.kind.rawValue:
                intent.evidence.signedEvidence
        ]
    }
}

// This transport must be backed by approved authenticated routes.
// It cannot issue local success receipts.
@MainActor
protocol BearyMCPEnrollmentTransport: AnyObject {
    func registrationChallenge(
        evidence: BearyMCPEnrollmentEvidence
    ) async throws -> BearyMCPRegistrationChallenge

    func completeRegistration(
        evidence: BearyMCPEnrollmentEvidence,
        request: BearyMCPRegistrationRequest
    ) async throws -> BearyMCPRegistrationReceipt

    func pairChallenge(
        managementToken: String,
        intent: BearyMCPPairIntent
    ) async throws -> BearyMCPIntentChallenge
}

// Implemented only by the approved device-evidence provider.
// This interface does not establish identity on its own.
@MainActor
protocol BearyMCPTrustedDeviceEvidence: AnyObject {
    func evidence(
        for registrationMessage: Data,
        identity: BearyMCPEnrollmentEvidence
    ) async throws -> Data
}

private enum MCPEnrollmentEncoding {
    static let registrationPurpose =
        "mcp-device-registration-v1"

    static let maximumLifetimeMS: Int64 = 60_000

    static var nowMS: Int64 {
        Int64(Date().timeIntervalSince1970 * 1000)
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data)
            .map { String(format: "%02x", $0) }
            .joined()
    }

    static func digest(_ text: String) -> String {
        digest(Data(text.utf8))
    }

    static func isDigest(_ value: String) -> Bool {
        value.utf8.count == 64 &&
        value.utf8.allSatisfy {
            (48...57).contains($0) ||
            (97...102).contains($0)
        }
    }

    static func isCanonicalUUID(_ value: String) -> Bool {
        UUID(uuidString: value)?
            .uuidString.lowercased() == value
    }

    static func compactArray(_ fields: [Any]) throws -> Data {
        guard JSONSerialization.isValidJSONObject(fields) else {
            throw BearyMCPEnrollmentError.invalidChallenge
        }

        return try JSONSerialization.data(
            withJSONObject: fields,
            options: [.withoutEscapingSlashes]
        )
    }

    static func registrationMessage(
        challenge: BearyMCPRegistrationChallenge,
        evidence: BearyMCPEnrollmentEvidence,
        deviceID: String
    ) throws -> Data {
        let now = nowMS

        guard challenge.purpose == registrationPurpose,
              isCanonicalUUID(challenge.challengeID),
              isDigest(deviceID),
              challenge.issuedAt > 0,
              challenge.issuedAt <= now,
              challenge.expiresAt > now,
              challenge.expiresAt > challenge.issuedAt,
              challenge.expiresAt - challenge.issuedAt
                <= maximumLifetimeMS
        else {
            throw BearyMCPEnrollmentError.invalidChallenge
        }

        try evidence.validate()

        return try compactArray([
            registrationPurpose,
            challenge.challengeID,
            challenge.issuedAt,
            challenge.expiresAt,
            evidence.kind.rawValue,
            digest(evidence.signedEvidence),
            deviceID
        ])
    }

    static func pairContext(
        managementToken: String,
        intent: BearyMCPPairIntent
    ) throws -> String {
        guard managementToken.hasPrefix("bd1_"),
              isDigest(intent.deviceID),
              isDigest(intent.keyHash),
              intent.scope == "read" || intent.scope == "write"
        else {
            throw BearyMCPEnrollmentError.denied
        }

        let managerHash = digest(managementToken)

        guard managerHash != intent.keyHash else {
            throw BearyMCPEnrollmentError.denied
        }

        let encoded = try compactArray([
            "beary.intent.v2",
            "pair",
            managerHash,
            intent.deviceID,
            intent.evidence.kind.rawValue,
            digest(intent.evidence.signedEvidence),
            intent.keyHash,
            intent.scope
        ])

        return digest(encoded)
    }

    static func pairMessage(
        challenge: BearyMCPIntentChallenge,
        expectedContext: String
    ) throws -> Data {
        let now = nowMS

        guard isCanonicalUUID(challenge.nonce),
              isDigest(challenge.context),
              challenge.context == expectedContext,
              challenge.until > now,
              challenge.until - now <= maximumLifetimeMS
        else {
            throw BearyMCPEnrollmentError.invalidChallenge
        }

        return try compactArray([
            "beary.intent.v2",
            challenge.nonce,
            challenge.context,
            challenge.until
        ])
    }
}

// A distinct local signing key is associated with the pending
// management-token tuple. The bearer itself isn't a device ID.
private struct MCPEnrollmentKey {
    private typealias PrivateKey =
        SecureEnclave.P256.Signing.PrivateKey

    private let privateKey: PrivateKey

    let deviceID: String
    let publicSPKI: Data

    private init(_ key: PrivateKey) {
        privateKey = key
        publicSPKI = key.publicKey.derRepresentation
        deviceID = MCPEnrollmentEncoding.digest(publicSPKI)
    }

    private static func query(
        managementToken: String
    ) throws -> [String: Any] {
        guard managementToken.hasPrefix("bd1_"),
              managementToken.utf8.count > 4
        else {
            throw BearyMCPEnrollmentError.keyUnavailable
        }

        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String:
                "beary.mcp.device.enrollment.p256.v1",
            kSecAttrAccount as String:
                MCPEnrollmentEncoding.digest(managementToken),
            kSecAttrSynchronizable as String: false
        ]
    }

    static func load(
        managementToken: String
    ) throws -> MCPEnrollmentKey? {
        var request = try query(
            managementToken: managementToken
        )

        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(
            request as CFDictionary,
            &result
        )

        if status == errSecItemNotFound {
            return nil
        }

        guard status == errSecSuccess else {
            throw BearyMCPEnrollmentError.storage(status)
        }

        guard let representation = result as? Data else {
            throw BearyMCPEnrollmentError.keyUnavailable
        }

        let key = try PrivateKey(
            dataRepresentation: representation
        )

        return MCPEnrollmentKey(key)
    }

    static func prepareNew(
        managementToken: String
    ) throws -> MCPEnrollmentKey {
        guard SecureEnclave.isAvailable else {
            throw BearyMCPEnrollmentError.unavailable
        }

        if let existing = try load(
            managementToken: managementToken
        ) {
            return existing
        }

        var accessError: Unmanaged<CFError>?

        guard let access = SecAccessControlCreateWithFlags(
            nil,
            kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            [.privateKeyUsage],
            &accessError
        ) else {
            _ = accessError?.takeRetainedValue()

            throw BearyMCPEnrollmentError.keyUnavailable
        }

        let generated = try PrivateKey(
            accessControl: access
        )

        var request = try query(
            managementToken: managementToken
        )

        request[kSecAttrAccessible as String] =
            kSecAttrAccessibleWhenUnlockedThisDeviceOnly

        request[kSecValueData as String] =
            generated.dataRepresentation

        let status = SecItemAdd(
            request as CFDictionary,
            nil
        )

        guard status == errSecSuccess ||
              status == errSecDuplicateItem
        else {
            throw BearyMCPEnrollmentError.storage(status)
        }

        guard let stored = try load(
            managementToken: managementToken
        ) else {
            throw BearyMCPEnrollmentError.keyUnavailable
        }

        if status == errSecSuccess {
            guard stored.publicSPKI ==
                    generated.publicKey.derRepresentation
            else {
                throw BearyMCPEnrollmentError.keyMismatch
            }
        }

        return stored
    }

    static func remove(
        managementToken: String
    ) throws {
        let request = try query(
            managementToken: managementToken
        )

        let status = SecItemDelete(
            request as CFDictionary
        )

        guard status == errSecSuccess ||
              status == errSecItemNotFound
        else {
            throw BearyMCPEnrollmentError.storage(status)
        }
    }

    func sign(_ message: Data) throws -> String {
        let signature = try privateKey.signature(
            for: message
        )

        let raw = signature.rawRepresentation

        guard raw.count == 64 else {
            throw BearyMCPEnrollmentError.denied
        }

        return raw.base64EncodedString()
    }
}

@MainActor
final class BearyMCPDeviceEnrollment {
    typealias AuthorizationCheck = @MainActor () throws -> Void

    private let transport: any BearyMCPEnrollmentTransport
    private let trustedEvidence: any BearyMCPTrustedDeviceEvidence

    init(
        transport: any BearyMCPEnrollmentTransport,
        trustedEvidence: any BearyMCPTrustedDeviceEvidence
    ) {
        self.transport = transport
        self.trustedEvidence = trustedEvidence
    }

    static var hardwareAvailable: Bool {
        SecureEnclave.isAvailable
    }

    // Call only when creating a new pending credential tuple.
    // An existing pending tuple must never silently receive a new key.
    static func prepareNewKey(
        managementToken: String
    ) throws {
        _ = try MCPEnrollmentKey.prepareNew(
            managementToken: managementToken
        )
    }

    // Invoke after the server has confirmed credential revocation.
    static func removeRevokedKey(
        managementToken: String,
        expectedDeviceID: String
    ) throws {
        guard let current = try MCPEnrollmentKey.load(
            managementToken: managementToken
        ) else {
            return
        }

        guard current.deviceID == expectedDeviceID else {
            throw BearyMCPEnrollmentError.keyMismatch
        }

        try MCPEnrollmentKey.remove(
            managementToken: managementToken
        )
    }

    static func localDeviceID(
        managementToken: String
    ) throws -> String? {
        try MCPEnrollmentKey.load(
            managementToken: managementToken
        )?.deviceID
    }

    private func validate(
        evidence: BearyMCPEnrollmentEvidence,
        authorization: AuthorizationCheck
    ) throws {
        try Task.checkCancellation()
        try authorization()
        try evidence.validate()
    }

    private func register(
        key: MCPEnrollmentKey,
        evidence: BearyMCPEnrollmentEvidence,
        authorization: AuthorizationCheck
    ) async throws {
        for attempt in 0...1 {
            try validate(
                evidence: evidence,
                authorization: authorization
            )

            let challenge = try await transport
                .registrationChallenge(evidence: evidence)

            try validate(
                evidence: evidence,
                authorization: authorization
            )

            let message = try MCPEnrollmentEncoding
                .registrationMessage(
                    challenge: challenge,
                    evidence: evidence,
                    deviceID: key.deviceID
                )

            let attestation = try await trustedEvidence
                .evidence(
                    for: message,
                    identity: evidence
                )

            try validate(
                evidence: evidence,
                authorization: authorization
            )

            guard !attestation.isEmpty,
                  challenge.expiresAt >
                    MCPEnrollmentEncoding.nowMS
            else {
                throw BearyMCPEnrollmentError.expired
            }

            let signature = try key.sign(message)

            let proof = BearyMCPRegistrationProof(
                challengeID: challenge.challengeID,
                deviceID: key.deviceID,
                keySPKI: key.publicSPKI.base64EncodedString(),
                assertion: signature,
                trustedDeviceEvidence: attestation
            )

            try validate(
                evidence: evidence,
                authorization: authorization
            )

            guard challenge.expiresAt >
                    MCPEnrollmentEncoding.nowMS
            else {
                throw BearyMCPEnrollmentError.expired
            }

            do {
                let receipt = try await transport
                    .completeRegistration(
                        evidence: evidence,
                        request: BearyMCPRegistrationRequest(proof: proof)
                    )

                try validate(
                    evidence: evidence,
                    authorization: authorization
                )

                guard receipt.registered,
                      receipt.deviceID == key.deviceID
                else {
                    throw BearyMCPEnrollmentError.keyMismatch
                }

                return
            } catch let error as URLError
                where attempt == 0 &&
                    (
                        error.code == .timedOut ||
                        error.code == .networkConnectionLost
                    ) {
                try validate(
                    evidence: evidence,
                    authorization: authorization
                )

                // Retry with a fresh challenge and the same key.
                continue
            }
        }

        throw BearyMCPEnrollmentError.denied
    }

    func preparePair(
        managementToken: String,
        clientToken: String,
        scope: String,
        evidence: BearyMCPEnrollmentEvidence,
        authorization: AuthorizationCheck
    ) async throws -> BearyMCPSignedPair {
        try validate(
            evidence: evidence,
            authorization: authorization
        )

        guard managementToken.hasPrefix("bd1_"),
              clientToken.hasPrefix("bk1_"),
              clientToken.utf8.count > 4,
              scope == "read" || scope == "write"
        else {
            throw BearyMCPEnrollmentError.denied
        }

        guard let key = try MCPEnrollmentKey.load(
            managementToken: managementToken
        ) else {
            throw BearyMCPEnrollmentError.keyUnavailable
        }

        try await register(
            key: key,
            evidence: evidence,
            authorization: authorization
        )

        try validate(
            evidence: evidence,
            authorization: authorization
        )

        let intent = BearyMCPPairIntent(
            deviceID: key.deviceID,
            keyHash: MCPEnrollmentEncoding.digest(clientToken),
            scope: scope,
            evidence: evidence
        )

        let context = try MCPEnrollmentEncoding.pairContext(
            managementToken: managementToken,
            intent: intent
        )

        let challenge = try await transport.pairChallenge(
            managementToken: managementToken,
            intent: intent
        )

        try validate(
            evidence: evidence,
            authorization: authorization
        )

        let message = try MCPEnrollmentEncoding.pairMessage(
            challenge: challenge,
            expectedContext: context
        )

        let signature = try key.sign(message)

        try validate(
            evidence: evidence,
            authorization: authorization
        )

        guard challenge.until > MCPEnrollmentEncoding.nowMS else {
            throw BearyMCPEnrollmentError.expired
        }

        return BearyMCPSignedPair(
            intent: intent,
            nonce: challenge.nonce,
            assertion: signature,
            authorizeUntil: challenge.until
        )
    }
}
