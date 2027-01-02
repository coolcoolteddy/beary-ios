import Foundation
import CryptoKit
import DeviceCheck
import Security

@MainActor
final class BearyMCPAppAttest: BearyMCPTrustedDeviceEvidence {
    private struct Record: Codable {
        let keyID: String
        var attestation: Data?
        var attestedHash: Data?
        var attestationStarted: Bool?
    }

    private struct Evidence: Encodable {
        let keyID: String
        let attestation: Data
        let attestedHash: Data
        let assertion: Data
    }

    private let service = DCAppAttestService.shared
    private let account: String
    private let authorize: @MainActor () throws -> Void

    init(
        managementToken: String,
        authorize: @escaping @MainActor () throws -> Void
    ) {
        account = SHA256.hash(data: Data(managementToken.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        self.authorize = authorize
    }

    static var supported: Bool {
        DCAppAttestService.shared.isSupported
    }

    private static func query(
        account: String
    ) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String:
                "beary.mcp.device.attestation.v1",
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false
        ]
    }

    private func read() throws -> Record? {
        var request = Self.query(account: account)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(
            request as CFDictionary,
            &item
        )

        if status == errSecItemNotFound {
            return nil
        }

        guard status == errSecSuccess,
              let data = item as? Data else {
            throw BearyMCPEnrollmentError.storage(status)
        }

        let record = try JSONDecoder().decode(
            Record.self,
            from: data
        )

        guard !record.keyID.isEmpty,
              (record.attestation == nil) ==
                (record.attestedHash == nil)
        else {
            throw BearyMCPEnrollmentError.keyUnavailable
        }

        return record
    }

    private func insert(_ record: Record) throws {
        var request = Self.query(account: account)
        request[kSecValueData as String] =
            try JSONEncoder().encode(record)
        request[kSecAttrAccessible as String] =
            kSecAttrAccessibleWhenUnlockedThisDeviceOnly

        let status = SecItemAdd(
            request as CFDictionary,
            nil
        )

        guard status == errSecSuccess else {
            throw BearyMCPEnrollmentError.storage(status)
        }
    }

    private func markAttestationStarted(
        _ record: Record
    ) throws {
        guard let current = try read(),
              current.keyID == record.keyID,
              current.attestation == nil,
              current.attestationStarted != true
        else {
            throw BearyMCPEnrollmentError.keyMismatch
        }

        var updated = current
        updated.attestationStarted = true

        let attributes: [String: Any] = [
            kSecValueData as String:
                try JSONEncoder().encode(updated)
        ]

        let status = SecItemUpdate(
            Self.query(account: account) as CFDictionary,
            attributes as CFDictionary
        )

        guard status == errSecSuccess else {
            throw BearyMCPEnrollmentError.storage(status)
        }
    }

    private func saveAttestation(_ record: Record) throws {
        guard let current = try read(),
              current.keyID == record.keyID,
              current.attestation == nil else {
            throw BearyMCPEnrollmentError.keyMismatch
        }

        let values: [String: Any] = [
            kSecValueData as String:
                try JSONEncoder().encode(record)
        ]

        let status = SecItemUpdate(
            Self.query(account: account) as CFDictionary,
            values as CFDictionary
        )

        guard status == errSecSuccess else {
            throw BearyMCPEnrollmentError.storage(status)
        }
    }

    private func check() throws {
        try Task.checkCancellation()
        try authorize()

        guard service.isSupported else {
            throw BearyMCPEnrollmentError.unavailable
        }
    }

    private func localRecord() async throws -> Record {
        if let existing = try read() {
            return existing
        }

        try check()

        let keyID = try await service.generateKey()

        try check()

        guard !keyID.isEmpty else {
            throw BearyMCPEnrollmentError.keyUnavailable
        }

        let record = Record(
            keyID: keyID,
            attestation: nil,
            attestedHash: nil
        )

        try insert(record)
        return record
    }

    func evidence(
        for registrationMessage: Data,
        identity: BearyMCPEnrollmentEvidence
    ) async throws -> Data {
        try check()
        try identity.validate()

        guard !registrationMessage.isEmpty else {
            throw BearyMCPEnrollmentError.invalidChallenge
        }

        let requestHash = Data(
            SHA256.hash(data: registrationMessage)
        )

        var record = try await localRecord()

        try check()

        if record.attestation == nil {
            guard record.attestationStarted != true else {
                throw BearyMCPEnrollmentError.keyUnavailable
            }

            try markAttestationStarted(record)
            record.attestationStarted = true

            try check()

            let attestation = try await service.attestKey(
                record.keyID,
                clientDataHash: requestHash
            )

            guard !attestation.isEmpty else {
                throw BearyMCPEnrollmentError.invalidEvidence
            }

            record.attestation = attestation
            record.attestedHash = requestHash

            try saveAttestation(record)
        }

        try check()
        try identity.validate()

        guard let attestation = record.attestation,
              let attestedHash = record.attestedHash,
              attestedHash.count == 32 else {
            throw BearyMCPEnrollmentError.invalidEvidence
        }

        let assertion = try await service.generateAssertion(
            record.keyID,
            clientDataHash: requestHash
        )

        try check()
        try identity.validate()

        guard !assertion.isEmpty else {
            throw BearyMCPEnrollmentError.invalidEvidence
        }

        return try JSONEncoder().encode(
            Evidence(
                keyID: record.keyID,
                attestation: attestation,
                attestedHash: attestedHash,
                assertion: assertion
            )
        )
    }

    static func removeRevokedRecord(
        managementToken: String
    ) throws {
        let identifier = SHA256.hash(
            data: Data(managementToken.utf8)
        )
        .map { String(format: "%02x", $0) }
        .joined()

        let status = SecItemDelete(
            query(account: identifier) as CFDictionary
        )

        guard status == errSecSuccess ||
                status == errSecItemNotFound else {
            throw BearyMCPEnrollmentError.storage(status)
        }
    }
}
