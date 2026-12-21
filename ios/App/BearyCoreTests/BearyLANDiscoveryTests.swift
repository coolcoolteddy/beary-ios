import XCTest

// Same-account LAN discovery: pure-logic coverage for tags, instance
// names, candidate filtering, SAS derivation and key-bundle validation.
// Bonjour browsing and the TLS handshake need two real devices and are
// not covered here.

final class BearyLANDiscoveryTests: XCTestCase {

    private let key = Data(repeating: 1, count: 32)
    private let previousKey = Data(repeating: 2, count: 32)

    // Window 1000 starts at unix 600000.
    private var dateInWindow1000: Date {
        Date(timeIntervalSince1970: 600_100)
    }

    func testWindowBoundaries() {
        XCTAssertEqual(
            BearyLANDiscoveryCrypto.window(for: Date(timeIntervalSince1970: 599_999)), 999
        )
        XCTAssertEqual(
            BearyLANDiscoveryCrypto.window(for: Date(timeIntervalSince1970: 600_000)), 1000
        )
        XCTAssertEqual(
            BearyLANDiscoveryCrypto.window(for: Date(timeIntervalSince1970: 600_599)), 1000
        )
    }

    func testTagMatchesPinnedVector() {
        XCTAssertEqual(BearyLANDiscoveryCrypto.tag(key: key, window: 1000), "a74f8f92000617b8")
        XCTAssertEqual(BearyLANDiscoveryCrypto.tag(key: key, window: 999), "52b2e41d53f43c90")
    }

    func testInstanceNameCarriesCurrentAndPreviousWindowTags() {
        let name = BearyLANDiscoveryCrypto.instanceName(
            key: key, rand: "0123abcd", date: dateInWindow1000
        )
        XCTAssertEqual(name, "b-a74f8f92000617b8-52b2e41d53f43c90-0123abcd")
        let parsed = BearyLANDiscoveryCrypto.parseInstanceName(name)
        XCTAssertEqual(parsed?.currentTag, "a74f8f92000617b8")
        XCTAssertEqual(parsed?.previousTag, "52b2e41d53f43c90")
        XCTAssertEqual(parsed?.rand, "0123abcd")
    }

    func testParseRejectsMalformedNames() {
        XCTAssertNil(BearyLANDiscoveryCrypto.parseInstanceName("My iPhone"))
        XCTAssertNil(BearyLANDiscoveryCrypto.parseInstanceName("b-xyz-52b2e41d53f43c90-0123abcd"))
        XCTAssertNil(BearyLANDiscoveryCrypto.parseInstanceName("b-A74F8F92000617B8-52b2e41d53f43c90-0123abcd"))
        XCTAssertNil(BearyLANDiscoveryCrypto.parseInstanceName("b-a74f8f92000617b8-52b2e41d53f43c90-0123abc"))
        XCTAssertNil(BearyLANDiscoveryCrypto.parseInstanceName("b-a74f8f92000617b8-52b2e41d53f43c90-0123abcd-extra"))
    }

    func testMatchAcceptsCurrentAndPreviousWindow() {
        let keys = [BearyLANDiscoveryKey(epoch: 7, key: key)]
        // Advertised in window 999, browsed in window 1000: the
        // advertiser's current tag is the browser's previous window.
        let advertisedEarlier = BearyLANDiscoveryCrypto.instanceName(
            key: key, rand: "aaaa0001", date: Date(timeIntervalSince1970: 599_900)
        )
        XCTAssertEqual(
            BearyLANDiscoveryCrypto.matchedEpoch(
                name: advertisedEarlier, ownRand: "bbbb0002", keys: keys, date: dateInWindow1000
            ),
            7
        )
        // Advertised in window 1001 (clock ahead), browsed in 1000: its
        // previous tag is the browser's current window.
        let advertisedLater = BearyLANDiscoveryCrypto.instanceName(
            key: key, rand: "aaaa0001", date: Date(timeIntervalSince1970: 600_700)
        )
        XCTAssertEqual(
            BearyLANDiscoveryCrypto.matchedEpoch(
                name: advertisedLater, ownRand: "bbbb0002", keys: keys, date: dateInWindow1000
            ),
            7
        )
        // Two windows stale: no match.
        let stale = BearyLANDiscoveryCrypto.instanceName(
            key: key, rand: "aaaa0001", date: Date(timeIntervalSince1970: 598_800)
        )
        XCTAssertNil(
            BearyLANDiscoveryCrypto.matchedEpoch(
                name: stale, ownRand: "bbbb0002", keys: keys, date: dateInWindow1000
            )
        )
    }

    func testMatchAcceptsPreviousEpochAndReportsIt() {
        let keys = [
            BearyLANDiscoveryKey(epoch: 7, key: key),
            BearyLANDiscoveryKey(epoch: 6, key: previousKey),
        ]
        let name = BearyLANDiscoveryCrypto.instanceName(
            key: previousKey, rand: "aaaa0001", date: dateInWindow1000
        )
        XCTAssertEqual(
            BearyLANDiscoveryCrypto.matchedEpoch(
                name: name, ownRand: "bbbb0002", keys: keys, date: dateInWindow1000
            ),
            6
        )
    }

    func testMatchExcludesOwnAdvertisementAndForeignKeys() {
        let keys = [BearyLANDiscoveryKey(epoch: 7, key: key)]
        let own = BearyLANDiscoveryCrypto.instanceName(
            key: key, rand: "bbbb0002", date: dateInWindow1000
        )
        XCTAssertNil(
            BearyLANDiscoveryCrypto.matchedEpoch(
                name: own, ownRand: "bbbb0002", keys: keys, date: dateInWindow1000
            )
        )
        let foreign = BearyLANDiscoveryCrypto.instanceName(
            key: Data(repeating: 9, count: 32), rand: "aaaa0001", date: dateInWindow1000
        )
        XCTAssertNil(
            BearyLANDiscoveryCrypto.matchedEpoch(
                name: foreign, ownRand: "bbbb0002", keys: keys, date: dateInWindow1000
            )
        )
    }

    func testFilterDedupesByRandAndCapsAtEight() {
        let keys = [BearyLANDiscoveryKey(epoch: 7, key: key)]
        var names: [String] = []
        for index in 0..<10 {
            names.append(BearyLANDiscoveryCrypto.instanceName(
                key: key, rand: String(format: "aaaa%04d", index), date: dateInWindow1000
            ))
        }
        names.append(names[0])
        names.append("not-a-discovery-name")
        let filtered = BearyLANDiscoveryCrypto.filterCandidates(
            names: names, ownRand: "bbbb0002", keys: keys, date: dateInWindow1000
        )
        XCTAssertEqual(filtered.count, 8)
        XCTAssertEqual(Set(filtered.map(\.rand)).count, 8)
        XCTAssertTrue(filtered.allSatisfy { $0.epoch == 7 })
    }

    func testSASMatchesPinnedVectorAndIsSixDigits() {
        let code = BearyLANDiscoveryCrypto.sas(
            key: key, epoch: 7,
            initiatorPeerId: "peer-a", listenerPeerId: "peer-b",
            initiatorNonceHex: String(repeating: "00", count: 16),
            listenerNonceHex: String(repeating: "11", count: 16)
        )
        XCTAssertEqual(code, "225972")
        XCTAssertEqual(code.count, 6)
    }

    func testSASBindsOrderEpochAndPeerIds() {
        let base = BearyLANDiscoveryCrypto.sas(
            key: key, epoch: 7,
            initiatorPeerId: "peer-a", listenerPeerId: "peer-b",
            initiatorNonceHex: String(repeating: "00", count: 16),
            listenerNonceHex: String(repeating: "11", count: 16)
        )
        let swapped = BearyLANDiscoveryCrypto.sas(
            key: key, epoch: 7,
            initiatorPeerId: "peer-b", listenerPeerId: "peer-a",
            initiatorNonceHex: String(repeating: "11", count: 16),
            listenerNonceHex: String(repeating: "00", count: 16)
        )
        XCTAssertNotEqual(base, swapped)
        let otherEpoch = BearyLANDiscoveryCrypto.sas(
            key: key, epoch: 8,
            initiatorPeerId: "peer-a", listenerPeerId: "peer-b",
            initiatorNonceHex: String(repeating: "00", count: 16),
            listenerNonceHex: String(repeating: "11", count: 16)
        )
        XCTAssertNotEqual(base, otherEpoch)
        let otherPeer = BearyLANDiscoveryCrypto.sas(
            key: key, epoch: 7,
            initiatorPeerId: "peer-a", listenerPeerId: "peer-c",
            initiatorNonceHex: String(repeating: "00", count: 16),
            listenerNonceHex: String(repeating: "11", count: 16)
        )
        XCTAssertNotEqual(base, otherPeer)
    }

    func testDerivedPSKIsDeterministicAndKeySensitive() {
        let first = BearyLANDiscoveryCrypto.derivePSK(key: key)
        XCTAssertEqual(first.count, 32)
        XCTAssertEqual(first, BearyLANDiscoveryCrypto.derivePSK(key: key))
        XCTAssertNotEqual(first, BearyLANDiscoveryCrypto.derivePSK(key: previousKey))
        XCTAssertNotEqual(first, key)
    }

    func testTLSIdentityCarriesEpoch() {
        XCTAssertEqual(
            String(data: BearyLANDiscoveryCrypto.tlsIdentity(epoch: 7), encoding: .utf8),
            "lan-disc-v1-7"
        )
    }

    func testNonceRoundTripAndLengthGate() {
        let nonce = BearyLANDiscoveryCrypto.randomNonceHex()
        XCTAssertEqual(nonce.count, 32)
        let base64 = BearyLANDiscoveryCrypto.nonceBase64(fromHex: nonce)
        XCTAssertNotNil(base64)
        XCTAssertEqual(BearyLANDiscoveryCrypto.nonceHex(fromBase64: base64), nonce)
        XCTAssertNil(BearyLANDiscoveryCrypto.nonceHex(
            fromBase64: Data(repeating: 1, count: 15).base64EncodedString()
        ))
        XCTAssertNil(BearyLANDiscoveryCrypto.nonceHex(fromBase64: "not base64!"))
        XCTAssertNil(BearyLANDiscoveryCrypto.nonceHex(fromBase64: nil))
    }

    func testResponseBundleValidation() throws {
        let currentB64 = key.base64EncodedString()
        let previousB64 = previousKey.base64EncodedString()
        let json = """
        {"ok":true,"epoch":7,"expires_at":1893456000,"keys":[
          {"epoch":7,"key_b64":"\(currentB64)"},
          {"epoch":6,"key_b64":"\(previousB64)"},
          {"epoch":5,"key_b64":"\(currentB64)"}
        ]}
        """
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let response = try decoder.decode(
            BearyLANDiscoveryResponse.self, from: Data(json.utf8)
        )
        let bundle = response.bundle()
        XCTAssertEqual(bundle?.epoch, 7)
        XCTAssertEqual(bundle?.keys.map(\.epoch), [7, 6])
        XCTAssertEqual(bundle?.currentKey?.key, key)
        XCTAssertEqual(bundle?.expiresAt, Date(timeIntervalSince1970: 1_893_456_000))
    }

    func testResponseBundleRejectsBadPayloads() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let shortKey = Data(repeating: 1, count: 16).base64EncodedString()
        let cases = [
            #"{"ok":false,"epoch":7,"keys":[]}"#,
            #"{"ok":true,"epoch":0,"keys":[{"epoch":0,"key_b64":"\#(key.base64EncodedString())"}]}"#,
            #"{"ok":true,"epoch":-9223372036854775808,"keys":[]}"#,
            #"{"ok":true,"epoch":7,"keys":[{"epoch":6,"key_b64":"\#(key.base64EncodedString())"}]}"#,
            #"{"ok":true,"epoch":7,"keys":[{"epoch":7,"key_b64":"\#(shortKey)"}]}"#,
            #"{"ok":true,"keys":[]}"#,
        ]
        for text in cases {
            let response = try decoder.decode(
                BearyLANDiscoveryResponse.self, from: Data(text.utf8)
            )
            XCTAssertNil(response.bundle(), text)
        }
    }
}
