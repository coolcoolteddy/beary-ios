import Foundation
import CryptoKit

/// Pending display receipts, not acceptance of legal terms.
/// Preserve the existing per-document/per-language string keys. A companion
/// proof ties new notices to an exact event and version; legacy strings remain
/// readable but no historical version is invented for them.
final class BearyLegalNoticeStore {
    enum Doc: String {
        case privacy
        case terms
    }

    fileprivate struct Record: Equatable {
        let language: String
        let message: String
        let proof: [String: String]?

        var version: String? { proof?["version"] }
    }

    struct Snapshot {
        fileprivate let doc: Doc
        fileprivate let primary: Record
        fileprivate let sameVersionAlternate: Record?
        fileprivate let ledgerTrustedAtCapture: Bool
        var message: String { primary.message }
    }

    /// The UI supplies this only from the sheet's real presentation completion.
    /// A scheduled/failed presentation, an unrelated sheet or a departing page
    /// cannot consume the pending event.
    struct DisplayEvidence {
        let completed: Bool
        let exactPresenterAndSheet: Bool
        let pageAndSheetVisible: Bool
        let sameDocumentAndLanguage: Bool
        let leavingPage: Bool

        var permitsReceipt: Bool {
            completed && exactPresenterAndSheet && pageAndSheetVisible
                && sameDocumentAndLanguage && !leavingPage
        }
    }

    /// This ledger only proves the notice for a version was actually displayed.
    /// Translations of that same version therefore need not display again.
    /// Keep exact known messages so an unexpected same-version wording change
    /// in an already-known language remains pending rather than silently lost.
    private struct DisplayedVersion: Codable, Equatable {
        let version: String
        var knownMessageDigests: [String: [String]]
        // A corrupt prior ledger cannot prove this was the first notice for
        // its version. In that case each unseen language must itself display.
        var allowsUnseenTranslationDedup: Bool
    }

    private static let retainedDisplayedVersions = 16
    private static let retainedMessagesPerLanguage = 4
    private static let maxReceiptVersionBytes = 256
    private static let maxReceiptLedgerBytes = 64 * 1024
    private static let lock = NSLock()
    private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    private func messageKey(_ doc: Doc, _ language: String) -> String {
        "beary_legal_change_notice_\(doc.rawValue)_\(language)"
    }

    private func proofKey(_ doc: Doc, _ language: String) -> String {
        "beary_legal_change_notice_proof_\(doc.rawValue)_\(language)"
    }

    private func displayedVersionsKey(_ doc: Doc) -> String {
        "beary_legal_change_notice_displayed_versions_\(doc.rawValue)"
    }

    /// Nil is uncertain, distinct from a genuinely absent ledger. Never
    /// guess which of duplicate version IDs represented an actual display.
    private func displayedVersions(_ doc: Doc) -> [DisplayedVersion]? {
        guard let raw = defaults.object(forKey: displayedVersionsKey(doc)) else { return [] }
        guard let bytes = raw as? Data, bytes.count <= Self.maxReceiptLedgerBytes,
              let decoded = try? JSONDecoder().decode([DisplayedVersion].self, from: bytes),
              decoded.count <= Self.retainedDisplayedVersions,
              Set(decoded.map(\.version)).count == decoded.count
        else { return nil }
        // Reject the whole ledger for invalid evidence, rather than inferring
        // an apparently missing version from a partially decoded ledger.
        guard decoded.allSatisfy({ item in
            !item.version.isEmpty && item.version.utf8.count <= Self.maxReceiptVersionBytes
                && !item.knownMessageDigests.isEmpty
                && item.knownMessageDigests.allSatisfy { language, messages in
                    (language == "zh" || language == "en") && !messages.isEmpty
                        && messages.count <= Self.retainedMessagesPerLanguage
                        && messages.allSatisfy { digest in
                            digest.utf8.count == 64 && digest.utf8.allSatisfy {
                                (48...57).contains($0) || (97...102).contains($0)
                            }
                        }
                }
        }) else { return nil }
        return decoded
    }

    private func saveDisplayedVersions(_ records: [DisplayedVersion], doc: Doc) {
        guard let encoded = try? JSONEncoder().encode(records),
              encoded.count <= Self.maxReceiptLedgerBytes else { return }
        defaults.set(encoded, forKey: displayedVersionsKey(doc))
    }

    private func messageDigest(_ message: String) -> String {
        SHA256.hash(data: Data(message.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// No new version receipt is created here. A translation can only use
    /// a version that has a real prior display receipt. Remember its actual
    /// wording to distinguish a later changed message in that language.
    private func isAlreadyDisplayed(version: String?, language: String, message: String,
                                    records: inout [DisplayedVersion]) -> Bool {
        guard let version = version,
              let index = records.lastIndex(where: { $0.version == version }) else { return false }
        let digest = messageDigest(message)
        if let known = records[index].knownMessageDigests[language] {
            return known.contains(digest)
        }
        guard records[index].allowsUnseenTranslationDedup else { return false }
        records[index].knownMessageDigests[language] = [digest]
        return true
    }

    /// Only called for a successfully presented snapshot. Add/move the actual
    /// shown version, never an unknown legacy notice or minor cache update.
    private func recordDisplayed(_ item: Record, records: inout [DisplayedVersion],
                                 allowsUnseenTranslationDedup: Bool) {
        guard let version = item.version, version.utf8.count <= Self.maxReceiptVersionBytes else { return }
        var displayed = DisplayedVersion(version: version, knownMessageDigests: [:],
                                         allowsUnseenTranslationDedup: allowsUnseenTranslationDedup)
        if let index = records.lastIndex(where: { $0.version == version }) {
            displayed = records.remove(at: index)
            if !allowsUnseenTranslationDedup {
                displayed.allowsUnseenTranslationDedup = false
            }
        }
        var known = displayed.knownMessageDigests[item.language] ?? []
        let digest = messageDigest(item.message)
        known.removeAll { $0 == digest }
        known.append(digest)
        displayed.knownMessageDigests[item.language] = Array(known.suffix(Self.retainedMessagesPerLanguage))
        records.append(displayed)
        if records.count > Self.retainedDisplayedVersions {
            records.removeFirst(records.count - Self.retainedDisplayedVersions)
        }
    }

    /// The payload is written to the pre-existing string key, so downgraded
    /// readers still see it. If the companion is incomplete or mismatched
    /// after interruption, treat the string as legacy, not as proved metadata.
    func record(doc: Doc, language: String, version: String, message: String) {
        guard language == "zh" || language == "en", !version.isEmpty, !message.isEmpty else { return }
        Self.lock.lock()
        defer { Self.lock.unlock() }
        var records = displayedVersions(doc) ?? []
        let before = records
        if isAlreadyDisplayed(version: version, language: language, message: message, records: &records) {
            if records != before { saveDisplayedVersions(records, doc: doc) }
            // A late repeat must not overwrite a genuinely newer pending event.
            return
        }
        if let prior = read(doc, language),
           prior.message == message, prior.version == version {
            // The same pending event may be observed by multiple refreshes.
            return
        }
        let proof = ["version": version, "message": message, "token": UUID().uuidString]
        defaults.set(proof, forKey: proofKey(doc, language))
        defaults.set(message, forKey: messageKey(doc, language))
    }

    private func read(_ doc: Doc, _ language: String) -> Record? {
        guard let message = defaults.string(forKey: messageKey(doc, language)), !message.isEmpty else { return nil }
        let candidate = defaults.dictionary(forKey: proofKey(doc, language)) as? [String: String]
        let proof: [String: String]?
        if let candidate = candidate, candidate["message"] == message,
           let token = candidate["token"], UUID(uuidString: token) != nil,
           let version = candidate["version"], !version.isEmpty {
            proof = candidate
        } else {
            proof = nil
        }
        return Record(language: language, message: message, proof: proof)
    }

    /// Do not consume a pending event merely for opening a document. Keep the
    /// original current language preference with fallback, coalesce languages if
    /// both snapshots prove the same version. Unknown historical strings or
    /// different versions remain independently pending.
    func pending(doc: Doc, preferredLanguage: String) -> Snapshot? {
        guard preferredLanguage == "zh" || preferredLanguage == "en" else { return nil }
        Self.lock.lock()
        defer { Self.lock.unlock() }
        let alternateLanguage = preferredLanguage == "zh" ? "en" : "zh"
        let loadedRecords = displayedVersions(doc)
        var records = loadedRecords ?? []
        let before = records
        // A matching version/translation could have been written during the
        // display animation, before its receipt was committed. Filter now
        // rather than consuming a different pending token on opening the page.
        func eligible(_ item: Record?) -> Record? {
            guard let item = item else { return nil }
            if isAlreadyDisplayed(version: item.version, language: item.language,
                                  message: item.message, records: &records) {
                return nil
            }
            return item
        }
        let preferred = eligible(read(doc, preferredLanguage))
        let alternate = eligible(read(doc, alternateLanguage))
        if records != before { saveDisplayedVersions(records, doc: doc) }
        guard let primary = preferred ?? alternate else { return nil }
        let sameVersionAlternate: Record?
        if loadedRecords != nil, let version = primary.version,
           !records.contains(where: { $0.version == version }),
           let alternate = alternate, alternate.language != primary.language, alternate.version == version {
            sameVersionAlternate = alternate
        } else {
            sameVersionAlternate = nil
        }
        return Snapshot(doc: doc, primary: primary, sameVersionAlternate: sameVersionAlternate,
                        ledgerTrustedAtCapture: loadedRecords != nil)
    }

    /// Clear only the precise shown event and any equally proved translation.
    /// If another response replaces a pending notice in between, even with
    /// the same visible wording, its new version/token is not cleared.
    func acknowledgeDisplayed(_ snapshot: Snapshot, evidence: DisplayEvidence) {
        guard evidence.permitsReceipt else { return }
        Self.lock.lock()
        defer { Self.lock.unlock() }
        let loadedRecords = displayedVersions(snapshot.doc)
        var records = loadedRecords ?? []
        let before = records
        // If the ledger became uncertain during presentation, retain any
        // alternate token. The shown primary is still real display evidence.
        let ledgerTrusted = snapshot.ledgerTrustedAtCapture && loadedRecords != nil
        let alreadyProvedVersion = snapshot.primary.version.map { version in
            records.contains { $0.version == version }
        } ?? false
        let alternate = ledgerTrusted && !alreadyProvedVersion ? snapshot.sameVersionAlternate : nil
        let items = [snapshot.primary, alternate].compactMap { $0 }
        for item in items {
            recordDisplayed(item, records: &records,
                            allowsUnseenTranslationDedup: ledgerTrusted)
        }
        if records != before { saveDisplayedVersions(records, doc: snapshot.doc) }
        for item in items {
            guard read(snapshot.doc, item.language) == item else { continue }
            defaults.removeObject(forKey: messageKey(snapshot.doc, item.language))
            if item.proof != nil {
                defaults.removeObject(forKey: proofKey(snapshot.doc, item.language))
            }
        }
    }
}
