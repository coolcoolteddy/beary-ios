import Foundation
import XCTest

final class BearyLegalNoticeStoreTests: XCTestCase {
    private enum Fixture {
        static let mEn = "synthetic-en"
        static let mLegacy = "synthetic-legacy"
        static let mNewZh = "synthetic-new-zh"
        static let mNewerZh = "synthetic-newer-zh"
        static let mNotice = "synthetic-notice"
        static let mOld = "synthetic-old"
        static let mOther = "synthetic-other"
        static let mPrivacy = "synthetic-privacy"
        static let mSameWording = "synthetic-same-wording"
        static let mTerms = "synthetic-terms"
        static let mZh = "synthetic-zh"
    }

    private func withSyntheticStore(_ body: (BearyLegalNoticeStore, UserDefaults) -> Void) {
        let name = "beary.synthetic.legal.notice.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: name) else {
            XCTFail("isolated defaults fixture unavailable")
            return
        }
        defer { defaults.removePersistentDomain(forName: name) }
        body(BearyLegalNoticeStore(defaults: defaults), defaults)
    }

    private var displayed: BearyLegalNoticeStore.DisplayEvidence {
        .init(completed: true, exactPresenterAndSheet: true,
              pageAndSheetVisible: true, sameDocumentAndLanguage: true, leavingPage: false)
    }

    func testTermsReceiptNeverConsumesPrivacyAndPendingReadDoesNotConsume() {
        withSyntheticStore { store, _ in
            store.record(doc: .privacy, language: "en", version: "p2", message: Fixture.mPrivacy)
            store.record(doc: .terms, language: "en", version: "t2", message: Fixture.mTerms)
            let terms = store.pending(doc: .terms, preferredLanguage: "en")
            XCTAssertEqual(terms?.message, Fixture.mTerms)
            XCTAssertEqual(store.pending(doc: .terms, preferredLanguage: "en")?.message, Fixture.mTerms)
            guard let terms = terms else { return XCTFail("missing pending terms") }
            store.acknowledgeDisplayed(terms, evidence: displayed)
            XCTAssertNil(store.pending(doc: .terms, preferredLanguage: "en"))
            XCTAssertEqual(store.pending(doc: .privacy, preferredLanguage: "en")?.message, Fixture.mPrivacy)
        }
    }

    func testFailedPresentationWrongSheetAndLeavingPageRetainNotice() {
        withSyntheticStore { store, _ in
            store.record(doc: .privacy, language: "zh", version: "v2", message: Fixture.mNotice)
            guard let notice = store.pending(doc: .privacy, preferredLanguage: "zh") else {
                return XCTFail("notice missing")
            }
            let rejected: [BearyLegalNoticeStore.DisplayEvidence] = [
                .init(completed: false, exactPresenterAndSheet: true, pageAndSheetVisible: true, sameDocumentAndLanguage: true, leavingPage: false),
                .init(completed: true, exactPresenterAndSheet: false, pageAndSheetVisible: true, sameDocumentAndLanguage: true, leavingPage: false),
                .init(completed: true, exactPresenterAndSheet: true, pageAndSheetVisible: false, sameDocumentAndLanguage: true, leavingPage: false),
                .init(completed: true, exactPresenterAndSheet: true, pageAndSheetVisible: true, sameDocumentAndLanguage: false, leavingPage: false),
                .init(completed: true, exactPresenterAndSheet: true, pageAndSheetVisible: true, sameDocumentAndLanguage: true, leavingPage: true),
            ]
            for evidence in rejected {
                store.acknowledgeDisplayed(notice, evidence: evidence)
                XCTAssertEqual(store.pending(doc: .privacy, preferredLanguage: "zh")?.message, Fixture.mNotice)
            }
            store.acknowledgeDisplayed(notice, evidence: displayed)
            XCTAssertNil(store.pending(doc: .privacy, preferredLanguage: "zh"))
        }
    }

    func testSameVersionTranslationsAndLanguageFallback() {
        withSyntheticStore { store, _ in
            store.record(doc: .privacy, language: "zh", version: "v2", message: Fixture.mZh)
            XCTAssertEqual(store.pending(doc: .privacy, preferredLanguage: "en")?.message, Fixture.mZh)
            store.record(doc: .privacy, language: "en", version: "v2", message: Fixture.mEn)
            guard let notice = store.pending(doc: .privacy, preferredLanguage: "en") else {
                return XCTFail("notice missing")
            }
            XCTAssertEqual(notice.message, Fixture.mEn)
            store.acknowledgeDisplayed(notice, evidence: displayed)
            XCTAssertNil(store.pending(doc: .privacy, preferredLanguage: "zh"))
            XCTAssertNil(store.pending(doc: .privacy, preferredLanguage: "en"))
        }
    }

    func testDifferentVersionOrLegacyUnknownTranslationStaysPending() {
        withSyntheticStore { store, defaults in
            defaults.set(Fixture.mLegacy, forKey: "beary_legal_change_notice_privacy_zh")
            store.record(doc: .privacy, language: "en", version: "v2", message: Fixture.mEn)
            guard let notice = store.pending(doc: .privacy, preferredLanguage: "en") else {
                return XCTFail("notice missing")
            }
            store.acknowledgeDisplayed(notice, evidence: displayed)
            XCTAssertEqual(store.pending(doc: .privacy, preferredLanguage: "zh")?.message, Fixture.mLegacy)
            store.record(doc: .privacy, language: "zh", version: "v3", message: Fixture.mNewerZh)
            store.record(doc: .privacy, language: "en", version: "v2", message: Fixture.mEn)
            // The already displayed en v2 is ignored; the new zh v3 remains.
            XCTAssertEqual(store.pending(doc: .privacy, preferredLanguage: "en")?.message, Fixture.mNewerZh)
            XCTAssertEqual(store.pending(doc: .privacy, preferredLanguage: "zh")?.message, Fixture.mNewerZh)
        }
    }

    func testLateReceiptsCannotClearNewExactWordingOrNewAlternate() {
        withSyntheticStore { store, _ in
            store.record(doc: .terms, language: "en", version: "v2", message: Fixture.mSameWording)
            store.record(doc: .terms, language: "zh", version: "v2", message: Fixture.mZh)
            guard let old = store.pending(doc: .terms, preferredLanguage: "en") else {
                return XCTFail("old missing")
            }
            // Same text, different version, so a content-only compare is insufficient.
            store.record(doc: .terms, language: "en", version: "v3", message: Fixture.mSameWording)
            store.record(doc: .terms, language: "zh", version: "v3", message: Fixture.mNewZh)
            store.acknowledgeDisplayed(old, evidence: displayed)
            XCTAssertEqual(store.pending(doc: .terms, preferredLanguage: "en")?.message, Fixture.mSameWording)
            XCTAssertEqual(store.pending(doc: .terms, preferredLanguage: "zh")?.message, Fixture.mNewZh)
            guard let updated = store.pending(doc: .terms, preferredLanguage: "en") else {
                return XCTFail("updated notice missing")
            }
            store.acknowledgeDisplayed(updated, evidence: displayed)
            XCTAssertNil(store.pending(doc: .terms, preferredLanguage: "en"))
            // Repeated response for the exact already-displayed version/wording
            // must not manufacture another event, even after the proof was consumed.
            store.record(doc: .terms, language: "en", version: "v3", message: Fixture.mSameWording)
            store.acknowledgeDisplayed(updated, evidence: displayed)
            XCTAssertNil(store.pending(doc: .terms, preferredLanguage: "en"))
        }
    }

    func testAlreadyDisplayedVersionDeduplicatesLateTranslationButChangedKnownWordingRemains() {
        withSyntheticStore { store, defaults in
            store.record(doc: .privacy, language: "en", version: "v2", message: Fixture.mEn)
            XCTAssertNil(defaults.data(forKey: "beary_legal_change_notice_displayed_versions_privacy"))
            guard let first = store.pending(doc: .privacy, preferredLanguage: "en") else {
                return XCTFail("notice missing")
            }
            // A translation may become pending during the display animation.
            store.record(doc: .privacy, language: "zh", version: "v2", message: Fixture.mZh)
            store.acknowledgeDisplayed(first, evidence: displayed)
            XCTAssertNil(store.pending(doc: .privacy, preferredLanguage: "zh"))
            // Filtering a proved duplicate did not clear its different token.
            XCTAssertEqual(defaults.string(forKey: "beary_legal_change_notice_privacy_zh"), Fixture.mZh)
            store.record(doc: .privacy, language: "en", version: "v2", message: Fixture.mEn)
            store.record(doc: .privacy, language: "zh", version: "v2", message: Fixture.mZh)
            XCTAssertNil(store.pending(doc: .privacy, preferredLanguage: "en"))
            // The known translation subsequently changes wording at the same version:
            // do not silently suppress that unexpected new event or a later repeat.
            store.record(doc: .privacy, language: "zh", version: "v2", message: Fixture.mNewZh)
            store.record(doc: .privacy, language: "zh", version: "v2", message: Fixture.mZh)
            XCTAssertEqual(store.pending(doc: .privacy, preferredLanguage: "zh")?.message, Fixture.mNewZh)
            guard let changed = store.pending(doc: .privacy, preferredLanguage: "zh") else {
                return XCTFail("changed notice missing")
            }
            store.acknowledgeDisplayed(changed, evidence: displayed)
            store.record(doc: .privacy, language: "zh", version: "v2", message: Fixture.mNewZh)
            XCTAssertNil(store.pending(doc: .privacy, preferredLanguage: "zh"))
            // The same version label on another document has no display proof.
            store.record(doc: .terms, language: "en", version: "v2", message: Fixture.mEn)
            XCTAssertEqual(store.pending(doc: .terms, preferredLanguage: "en")?.message, Fixture.mEn)
        }
    }

    func testTranslationArrivingAfterReceiptAndBoundedHistory() {
        withSyntheticStore { store, _ in
            store.record(doc: .privacy, language: "en", version: "v0", message: Fixture.mEn)
            guard let shown = store.pending(doc: .privacy, preferredLanguage: "en") else {
                return XCTFail("notice missing")
            }
            store.acknowledgeDisplayed(shown, evidence: displayed)
            store.record(doc: .privacy, language: "zh", version: "v0", message: Fixture.mZh)
            XCTAssertNil(store.pending(doc: .privacy, preferredLanguage: "zh"))
            // Old display versions are bounded. Eviction permits re-display,
            // never silently discards a new or unproved pending notice.
            for n in 1...16 {
                store.record(doc: .privacy, language: "en", version: "v\(n)", message: Fixture.mEn)
                guard let pending = store.pending(doc: .privacy, preferredLanguage: "en") else {
                    return XCTFail("notice missing")
                }
                store.acknowledgeDisplayed(pending, evidence: displayed)
            }
            store.record(doc: .privacy, language: "en", version: "v0", message: Fixture.mEn)
            XCTAssertEqual(store.pending(doc: .privacy, preferredLanguage: "en")?.message, Fixture.mEn)
        }
    }

    func testNewSameVersionContentBeforeCompletionAndDifferentVersionAreNotCleared() {
        withSyntheticStore { store, _ in
            store.record(doc: .privacy, language: "en", version: "v2", message: Fixture.mEn)
            guard let showing = store.pending(doc: .privacy, preferredLanguage: "en") else {
                return XCTFail("notice missing")
            }
            store.record(doc: .privacy, language: "en", version: "v2", message: Fixture.mNewZh)
            store.acknowledgeDisplayed(showing, evidence: displayed)
            XCTAssertEqual(store.pending(doc: .privacy, preferredLanguage: "en")?.message, Fixture.mNewZh)
            guard let changed = store.pending(doc: .privacy, preferredLanguage: "en") else {
                return XCTFail("changed notice missing")
            }
            store.acknowledgeDisplayed(changed, evidence: displayed)
            store.record(doc: .privacy, language: "en", version: "v3", message: Fixture.mNotice)
            store.record(doc: .privacy, language: "en", version: "v2", message: Fixture.mEn)
            // A duplicate from v2 cannot overwrite the already pending v3.
            XCTAssertEqual(store.pending(doc: .privacy, preferredLanguage: "en")?.message, Fixture.mNotice)
        }
    }

    func testCorruptDisplayLedgerCannotSuppressNotice() {
        withSyntheticStore { store, defaults in
            store.record(doc: .privacy, language: "en", version: "v2", message: Fixture.mEn)
            guard let notice = store.pending(doc: .privacy, preferredLanguage: "en") else {
                return XCTFail("notice missing")
            }
            store.acknowledgeDisplayed(notice, evidence: displayed)
            defaults.set(Data([0x00, 0x01]), forKey: "beary_legal_change_notice_displayed_versions_privacy")
            store.record(doc: .privacy, language: "en", version: "v2", message: Fixture.mEn)
            XCTAssertEqual(store.pending(doc: .privacy, preferredLanguage: "en")?.message, Fixture.mEn)
        }
    }

    func testBothKnownTranslationsChangedAtSameVersionRemainIndependent() {
        withSyntheticStore { store, defaults in
            store.record(doc: .terms, language: "en", version: "v2", message: Fixture.mEn)
            store.record(doc: .terms, language: "zh", version: "v2", message: Fixture.mZh)
            guard let first = store.pending(doc: .terms, preferredLanguage: "en") else {
                return XCTFail("initial notice missing")
            }
            store.acknowledgeDisplayed(first, evidence: displayed)
            XCTAssertNil(store.pending(doc: .terms, preferredLanguage: "zh"))
            store.record(doc: .terms, language: "en", version: "v2", message: Fixture.mNotice)
            store.record(doc: .terms, language: "zh", version: "v2", message: Fixture.mNewZh)
            guard let changedEN = store.pending(doc: .terms, preferredLanguage: "en") else {
                return XCTFail("changed en missing")
            }
            XCTAssertEqual(changedEN.message, Fixture.mNotice)
            // The other changed translation is a separate unproved event even
            // though the service reused the same version string.
            store.acknowledgeDisplayed(changedEN, evidence: displayed)
            XCTAssertEqual(defaults.string(forKey: "beary_legal_change_notice_terms_zh"), Fixture.mNewZh)
            guard let changedZH = store.pending(doc: .terms, preferredLanguage: "zh") else {
                return XCTFail("changed zh was consumed")
            }
            XCTAssertEqual(changedZH.message, Fixture.mNewZh)
            store.record(doc: .terms, language: "zh", version: "v2", message: Fixture.mNewerZh)
            store.acknowledgeDisplayed(changedZH, evidence: displayed)
            XCTAssertEqual(store.pending(doc: .terms, preferredLanguage: "zh")?.message, Fixture.mNewerZh)
        }
    }

    func testDuplicateVersionIDsInvalidateLedgerAndDoNotCoalesceUnknownTranslations() {
        withSyntheticStore { store, defaults in
            store.record(doc: .privacy, language: "en", version: "v2", message: Fixture.mEn)
            guard let initial = store.pending(doc: .privacy, preferredLanguage: "en") else {
                return XCTFail("initial notice missing")
            }
            store.acknowledgeDisplayed(initial, evidence: displayed)
            let ledgerKey = "beary_legal_change_notice_displayed_versions_privacy"
            guard let bytes = defaults.data(forKey: ledgerKey),
                  let objects = (try? JSONSerialization.jsonObject(with: bytes)) as? [[String: Any]],
                  let object = objects.first,
                  let corrupt = try? JSONSerialization.data(withJSONObject: [object, object]) else {
                return XCTFail("synthetic ledger fixture missing")
            }
            defaults.set(corrupt, forKey: ledgerKey)
            // Duplicate IDs are not proof even of identical formerly shown text.
            store.record(doc: .privacy, language: "en", version: "v2", message: Fixture.mEn)
            store.record(doc: .privacy, language: "zh", version: "v2", message: Fixture.mNewZh)
            guard let unknownEN = store.pending(doc: .privacy, preferredLanguage: "en") else {
                return XCTFail("corrupt ledger suppressed notice")
            }
            store.acknowledgeDisplayed(unknownEN, evidence: displayed)
            // Repairing the ledger with this real display cannot retroactively
            // label an unknown alternate as one of the initial translations.
            XCTAssertEqual(store.pending(doc: .privacy, preferredLanguage: "zh")?.message, Fixture.mNewZh)
            guard let unknownZH = store.pending(doc: .privacy, preferredLanguage: "zh") else {
                return XCTFail("unknown translation missing")
            }
            store.acknowledgeDisplayed(unknownZH, evidence: displayed)
            XCTAssertNil(store.pending(doc: .privacy, preferredLanguage: "en"))
        }
    }

    func testCorruptLedgerBetweenCaptureAndDisplayRetainsAlternate() {
        withSyntheticStore { store, defaults in
            store.record(doc: .privacy, language: "en", version: "v2", message: Fixture.mEn)
            store.record(doc: .privacy, language: "zh", version: "v2", message: Fixture.mZh)
            guard let first = store.pending(doc: .privacy, preferredLanguage: "en") else {
                return XCTFail("notice missing")
            }
            defaults.set(Data([0xFF]), forKey: "beary_legal_change_notice_displayed_versions_privacy")
            store.acknowledgeDisplayed(first, evidence: displayed)
            XCTAssertEqual(store.pending(doc: .privacy, preferredLanguage: "zh")?.message, Fixture.mZh)
        }
    }

    func testFailedReceiptAndLegacyCannotProveVersion() {
        withSyntheticStore { store, defaults in
            defaults.set(Fixture.mLegacy, forKey: "beary_legal_change_notice_terms_en")
            guard let pending = store.pending(doc: .terms, preferredLanguage: "en") else {
                return XCTFail("legacy missing")
            }
            store.acknowledgeDisplayed(pending, evidence: displayed)
            XCTAssertNil(defaults.data(forKey: "beary_legal_change_notice_displayed_versions_terms"))
            store.record(doc: .terms, language: "en", version: "v2", message: Fixture.mLegacy)
            XCTAssertEqual(store.pending(doc: .terms, preferredLanguage: "en")?.message, Fixture.mLegacy)
            guard let new = store.pending(doc: .terms, preferredLanguage: "en") else {
                return XCTFail("known notice missing")
            }
            let failed = BearyLegalNoticeStore.DisplayEvidence(
                completed: false, exactPresenterAndSheet: true,
                pageAndSheetVisible: true, sameDocumentAndLanguage: true, leavingPage: false)
            store.acknowledgeDisplayed(new, evidence: failed)
            XCTAssertNil(defaults.data(forKey: "beary_legal_change_notice_displayed_versions_terms"))
            XCTAssertEqual(store.pending(doc: .terms, preferredLanguage: "en")?.message, Fixture.mLegacy)
        }
    }

    func testLegacyExactStringCannotClearReplacementOrUnprovedAlternate() {
        withSyntheticStore { store, defaults in
            defaults.set(Fixture.mOld, forKey: "beary_legal_change_notice_terms_en")
            defaults.set(Fixture.mOther, forKey: "beary_legal_change_notice_terms_zh")
            guard let old = store.pending(doc: .terms, preferredLanguage: "en") else {
                return XCTFail("legacy missing")
            }
            store.record(doc: .terms, language: "en", version: "v2", message: Fixture.mOld)
            store.acknowledgeDisplayed(old, evidence: displayed)
            XCTAssertEqual(store.pending(doc: .terms, preferredLanguage: "en")?.message, Fixture.mOld)
            XCTAssertEqual(store.pending(doc: .terms, preferredLanguage: "zh")?.message, Fixture.mOther)
            guard let legacy = store.pending(doc: .terms, preferredLanguage: "zh") else {
                return XCTFail("legacy translation missing")
            }
            store.acknowledgeDisplayed(legacy, evidence: displayed)
            XCTAssertNil(defaults.string(forKey: "beary_legal_change_notice_terms_zh"))
            XCTAssertNotNil(defaults.string(forKey: "beary_legal_change_notice_terms_en"))
        }
    }
}
