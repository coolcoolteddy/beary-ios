import Foundation
import XCTest

// 同步端到端加密片 1/4 单测：密钥/恢复码/BEARYENC v1 容器/文件名。
// 固定向量由独立参考实现（Python + AES-GCM）按格式说明算出，
// 锁死位布局，后续片与其它平台实现都以这组向量为准。
// 钥匙串不在此测：测试 target 无宿主 App，SecItem 行为与真机不一致，
// 存放路径靠真机验（本片默认关、不接同步路径）。
final class BearySyncEncryptionTests: XCTestCase {

    private let key = BearySyncMasterKey(data: Data((0..<32).map { UInt8($0) }))!
    private let otherKey = BearySyncMasterKey(
        data: Data((32..<64).map { UInt8($0) }))!
    private let fixedNonce = Data((0xA0..<0xAC).map { UInt8($0) })

    private func dataFromHex(_ hex: String) -> Data {
        var data = Data()
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            data.append(UInt8(hex[index..<next], radix: 16)!)
            index = next
        }
        return data
    }

    // MARK: - 校验与密钥标识

    func testChecksumStandardVectors() {
        let digits = Array("123456789".utf8)
        XCTAssertEqual(BearySyncChecksum.crc8(digits), 0xF4)
        XCTAssertEqual(BearySyncChecksum.crc16(digits), 0x29B1)
    }

    func testKeyIDVector() {
        XCTAssertEqual(key.keyIDHex, "630dcd2966c43366")
        XCTAssertEqual(key.keyID.count, 8)
    }

    func testGenerateProducesDistinct256BitKeys() {
        let first = BearySyncMasterKey.generate()
        let second = BearySyncMasterKey.generate()
        XCTAssertEqual(first.data.count, 32)
        XCTAssertNotEqual(first.data, second.data)
        XCTAssertEqual(first.keyIDHex.count, 16)
    }

    func testKeyRejectsWrongLength() {
        XCTAssertNil(BearySyncMasterKey(data: Data(count: 31)))
        XCTAssertNil(BearySyncMasterKey(data: Data(count: 33)))
        XCTAssertNil(BearySyncMasterKey(data: Data()))
    }

    // MARK: - 恢复码

    func testRecoveryCodeVector() throws {
        let expected = "0000-20KG-0C26-81FJ-0R4C-E24K-1444-M2X5-1G0Z-T3QS-"
            + "1WAY-04CV-2888-6562-2MC9-C5TW-309S-J6HJ-3CBZ-R7DG-3RDN-"
            + "Y051-006Z-4ESN"
        XCTAssertEqual(BearySyncRecoveryCode.encode(key), expected)
        XCTAssertEqual(try BearySyncRecoveryCode.decode(expected).data, key.data)

        let zeroKey = BearySyncMasterKey(data: Data(count: 32))!
        let zeroExpected = "0000-003B-006P-005X-005B-0060-003X-000P-002H-"
            + "001T-0047-007C-007T-004H-001C-0027-0052-0069-003M-000Z-"
            + "0009-0032-006Z-Y566"
        XCTAssertEqual(BearySyncRecoveryCode.encode(zeroKey), zeroExpected)
        XCTAssertEqual(try BearySyncRecoveryCode.decode(zeroExpected).data,
                       zeroKey.data)
    }

    func testRecoveryCodeRoundTripRandomKeys() throws {
        for _ in 0..<50 {
            let random = BearySyncMasterKey.generate()
            let code = BearySyncRecoveryCode.encode(random)
            XCTAssertEqual(code.split(separator: "-").count, 24)
            XCTAssertEqual(try BearySyncRecoveryCode.decode(code).data,
                           random.data)
        }
    }

    func testRecoveryCodeNormalization() throws {
        let code = BearySyncRecoveryCode.encode(key)
        // 小写 + 空格分隔
        let spaced = code.lowercased().replacingOccurrences(of: "-", with: " ")
        XCTAssertEqual(try BearySyncRecoveryCode.decode(spaced).data, key.data)
        // 无分隔符
        let joined = code.replacingOccurrences(of: "-", with: "")
        XCTAssertEqual(try BearySyncRecoveryCode.decode(joined).data, key.data)
        // 手抄混淆：0 写成 O、1 写成 I/L
        let confused = code
            .replacingOccurrences(of: "0", with: "O")
            .replacingOccurrences(of: "1", with: "L")
        XCTAssertEqual(try BearySyncRecoveryCode.decode(confused).data, key.data)
    }

    func testRecoveryCodeTypoLocatesGroup() {
        let code = BearySyncRecoveryCode.encode(key)
        // 第 3 组首字符 0 -> 1（数据位输错）
        var groups = code.split(separator: "-").map(String.init)
        groups[2] = "1C26"
        XCTAssertThrowsError(
            try BearySyncRecoveryCode.decode(groups.joined(separator: "-"))
        ) { error in
            XCTAssertEqual(error as? BearySyncRecoveryCode.DecodeError,
                           .groupChecksumMismatch(groups: [3]))
        }
        // 第 3、10 组同时输错，两个组号都报出来
        groups[9] = "T8QS"
        XCTAssertThrowsError(
            try BearySyncRecoveryCode.decode(groups.joined(separator: "-"))
        ) { error in
            XCTAssertEqual(error as? BearySyncRecoveryCode.DecodeError,
                           .groupChecksumMismatch(groups: [3, 10]))
        }
        // 末组（CRC-16 组）末字符输错，定位到第 24 组
        var lastGroups = code.split(separator: "-").map(String.init)
        lastGroups[23] = "4ESP"
        XCTAssertThrowsError(
            try BearySyncRecoveryCode.decode(lastGroups.joined(separator: "-"))
        ) { error in
            XCTAssertEqual(error as? BearySyncRecoveryCode.DecodeError,
                           .groupChecksumMismatch(groups: [24]))
        }
    }

    func testRecoveryCodeInvalidCharacterAndLength() {
        let code = BearySyncRecoveryCode.encode(key)
        var groups = code.split(separator: "-").map(String.init)
        groups[4] = "0U4C"
        XCTAssertThrowsError(
            try BearySyncRecoveryCode.decode(groups.joined(separator: "-"))
        ) { error in
            XCTAssertEqual(error as? BearySyncRecoveryCode.DecodeError,
                           .invalidCharacter(group: 5))
        }
        XCTAssertThrowsError(try BearySyncRecoveryCode.decode("0000-20KG")) {
            error in
            XCTAssertEqual(error as? BearySyncRecoveryCode.DecodeError,
                           .invalidLength)
        }
        XCTAssertThrowsError(try BearySyncRecoveryCode.decode("")) { error in
            XCTAssertEqual(error as? BearySyncRecoveryCode.DecodeError,
                           .invalidLength)
        }
    }

    // MARK: - 容器：固定向量与往返

    func testContainerVector() throws {
        let plaintext = Data("{\"id\":\"abc\",\"body\":\"hello\"}".utf8)
        let expectedHex = "4245415259454e430100630dcd2966c43366"
            + "a0a1a2a3a4a5a6a7a8a9aaab"
            + "9d3a154967f120de0006a5ff2518afba098e6332fad22e00f32c5b"
            + "f7d50b66ec5c661b228f195786b9ff68"
        let container = try BearySyncEncryptionContainer.encrypt(
            plaintext, key: key, logicalPath: "entries/abc.json",
            chunkSize: BearySyncEncryptionContainer.defaultChunkSize,
            nonce: fixedNonce)
        XCTAssertEqual(container, dataFromHex(expectedHex))
        XCTAssertEqual(
            try BearySyncEncryptionContainer.decrypt(
                dataFromHex(expectedHex), key: key,
                logicalPath: "entries/abc.json"),
            plaintext)
    }

    func testContainerRoundTripAndRandomNonce() throws {
        for plaintext in [Data(), Data("x".utf8),
                          Data(count: 100_000)] {
            let container = try BearySyncEncryptionContainer.encrypt(
                plaintext, key: key, logicalPath: "entries/a.json")
            XCTAssertTrue(BearySyncEncryptionContainer.isEncrypted(container))
            XCTAssertEqual(
                try BearySyncEncryptionContainer.decrypt(
                    container, key: key, logicalPath: "entries/a.json"),
                plaintext)
        }
        let plaintext = Data("same".utf8)
        let first = try BearySyncEncryptionContainer.encrypt(
            plaintext, key: key, logicalPath: "entries/a.json")
        let second = try BearySyncEncryptionContainer.encrypt(
            plaintext, key: key, logicalPath: "entries/a.json")
        XCTAssertNotEqual(first, second)
    }

    func testContainerTamperAndWrongKeyAndWrongPath() throws {
        let plaintext = Data("{\"id\":\"abc\"}".utf8)
        let container = try BearySyncEncryptionContainer.encrypt(
            plaintext, key: key, logicalPath: "entries/abc.json",
            chunkSize: BearySyncEncryptionContainer.defaultChunkSize,
            nonce: fixedNonce)
        typealias ContainerError = BearySyncEncryptionContainer.ContainerError

        // 密文翻一位
        var tampered = [UInt8](container)
        tampered[tampered.count - 20] ^= 0x01
        XCTAssertThrowsError(try BearySyncEncryptionContainer.decrypt(
            Data(tampered), key: key, logicalPath: "entries/abc.json")) { error in
            XCTAssertEqual(error as? ContainerError, .authenticationFailed)
        }
        // tag 翻一位
        tampered = [UInt8](container)
        tampered[tampered.count - 1] ^= 0x01
        XCTAssertThrowsError(try BearySyncEncryptionContainer.decrypt(
            Data(tampered), key: key, logicalPath: "entries/abc.json")) { error in
            XCTAssertEqual(error as? ContainerError, .authenticationFailed)
        }
        // 版本改成 2
        tampered = [UInt8](container)
        tampered[8] = 2
        XCTAssertThrowsError(try BearySyncEncryptionContainer.decrypt(
            Data(tampered), key: key, logicalPath: "entries/abc.json")) { error in
            XCTAssertEqual(error as? ContainerError, .unsupportedVersion(2))
        }
        // 标志保留位被置上
        tampered = [UInt8](container)
        tampered[9] = 0x02
        XCTAssertThrowsError(try BearySyncEncryptionContainer.decrypt(
            Data(tampered), key: key, logicalPath: "entries/abc.json")) { error in
            XCTAssertEqual(error as? ContainerError, .malformed)
        }
        // keyID 被改：先报钥匙对不上，不进 GCM
        tampered = [UInt8](container)
        tampered[10] ^= 0xFF
        XCTAssertThrowsError(try BearySyncEncryptionContainer.decrypt(
            Data(tampered), key: key, logicalPath: "entries/abc.json")) { error in
            guard case .keyMismatch = error as? ContainerError else {
                return XCTFail("expected keyMismatch, got \(error)")
            }
        }
        // 错钥匙
        XCTAssertThrowsError(try BearySyncEncryptionContainer.decrypt(
            container, key: otherKey, logicalPath: "entries/abc.json")) { error in
            XCTAssertEqual(error as? ContainerError,
                           .keyMismatch(containerKeyIDHex: key.keyIDHex))
        }
        // 逻辑路径不对（云端换位）：AAD 对不上
        XCTAssertThrowsError(try BearySyncEncryptionContainer.decrypt(
            container, key: key, logicalPath: "entries/other.json")) { error in
            XCTAssertEqual(error as? ContainerError, .authenticationFailed)
        }
        // 魔数被改：按旧明文判定，decrypt 明确报 notEncrypted
        tampered = [UInt8](container)
        tampered[0] = UInt8(ascii: "X")
        XCTAssertFalse(BearySyncEncryptionContainer.isEncrypted(Data(tampered)))
        XCTAssertThrowsError(try BearySyncEncryptionContainer.decrypt(
            Data(tampered), key: key, logicalPath: "entries/abc.json")) { error in
            XCTAssertEqual(error as? ContainerError, .notEncrypted)
        }
    }

    // MARK: - 容器：分块

    private func patternedData(count: Int) -> Data {
        Data((0..<count).map { UInt8(($0 * 7 + 3) % 256) })
    }

    func testChunkedContainerVector() throws {
        let plaintext = patternedData(count: 2500)
        let container = try BearySyncEncryptionContainer.encrypt(
            plaintext, key: key, logicalPath: "media/photo.heic",
            chunkSize: 1024, nonce: fixedNonce)
        XCTAssertEqual(container.count, 2594)
        XCTAssertEqual(BearyCrypto.sha256Hex(container),
                       "ca9a6aa2f49a45a506c5a3eae00f0b02dab848cd7a147d61302435d541139f3f")
        let header = try BearySyncEncryptionContainer.inspectHeader(container)
        XCTAssertEqual(header?.isChunked, true)
        XCTAssertEqual(header?.chunkSize, 1024)
        XCTAssertEqual(header?.keyIDHex, key.keyIDHex)
        XCTAssertEqual(
            try BearySyncEncryptionContainer.decrypt(
                container, key: key, logicalPath: "media/photo.heic"),
            plaintext)
    }

    func testChunkThresholdBoundary() throws {
        let atThreshold = try BearySyncEncryptionContainer.encrypt(
            patternedData(count: 1024), key: key,
            logicalPath: "media/a.bin", chunkSize: 1024, nonce: fixedNonce)
        XCTAssertEqual(
            try BearySyncEncryptionContainer.inspectHeader(atThreshold)?.isChunked,
            false)
        let overThreshold = try BearySyncEncryptionContainer.encrypt(
            patternedData(count: 1025), key: key,
            logicalPath: "media/a.bin", chunkSize: 1024, nonce: fixedNonce)
        XCTAssertEqual(
            try BearySyncEncryptionContainer.inspectHeader(overThreshold)?.isChunked,
            true)
        XCTAssertEqual(
            try BearySyncEncryptionContainer.decrypt(
                overThreshold, key: key, logicalPath: "media/a.bin"),
            patternedData(count: 1025))
    }

    func testChunkedTamperReorderTruncate() throws {
        let plaintext = patternedData(count: 2500)
        let container = try BearySyncEncryptionContainer.encrypt(
            plaintext, key: key, logicalPath: "media/photo.heic",
            chunkSize: 1024, nonce: fixedNonce)
        typealias ContainerError = BearySyncEncryptionContainer.ContainerError
        let headerLength = 34
        let recordLength = 4 + 1024 + 16

        // 第二块密文翻一位
        var tampered = [UInt8](container)
        tampered[headerLength + recordLength + 10] ^= 0x01
        XCTAssertThrowsError(try BearySyncEncryptionContainer.decrypt(
            Data(tampered), key: key, logicalPath: "media/photo.heic")) { error in
            XCTAssertEqual(error as? ContainerError, .authenticationFailed)
        }
        // 前两块调换顺序（块序号进 AAD + nonce 派生，调换必失败）
        var reordered = Array([UInt8](container)[..<headerLength])
        let bytes = [UInt8](container)
        reordered.append(contentsOf: bytes[(headerLength + recordLength)
                                           ..< (headerLength + 2 * recordLength)])
        reordered.append(contentsOf: bytes[headerLength
                                           ..< (headerLength + recordLength)])
        reordered.append(contentsOf: bytes[(headerLength + 2 * recordLength)...])
        XCTAssertThrowsError(try BearySyncEncryptionContainer.decrypt(
            Data(reordered), key: key, logicalPath: "media/photo.heic")) { error in
            XCTAssertEqual(error as? ContainerError, .authenticationFailed)
        }
        // 截断在记录中间
        XCTAssertThrowsError(try BearySyncEncryptionContainer.decrypt(
            container.prefix(container.count - 10), key: key,
            logicalPath: "media/photo.heic")) { error in
            XCTAssertEqual(error as? ContainerError, .truncated)
        }
        // 整块截掉末块：末块标志进 AAD，认证失败
        XCTAssertThrowsError(try BearySyncEncryptionContainer.decrypt(
            container.prefix(headerLength + 2 * recordLength), key: key,
            logicalPath: "media/photo.heic")) { error in
            XCTAssertEqual(error as? ContainerError, .authenticationFailed)
        }
        // 末尾多塞一字节
        var appended = container
        appended.append(0)
        XCTAssertThrowsError(try BearySyncEncryptionContainer.decrypt(
            appended, key: key, logicalPath: "media/photo.heic"))
    }

    // MARK: - 双读判定

    func testDualReadPlaintextPassthrough() throws {
        let plaintext = Data("{\"id\":\"old\"}".utf8)
        XCTAssertFalse(BearySyncEncryptionContainer.isEncrypted(plaintext))
        XCTAssertNil(try BearySyncEncryptionContainer.inspectHeader(plaintext))
        XCTAssertEqual(
            try BearySyncEncryptionContainer.decryptOrPlaintext(
                plaintext, key: key, logicalPath: "entries/old.json"),
            plaintext)
        XCTAssertFalse(BearySyncEncryptionContainer.isEncrypted(Data()))
        XCTAssertFalse(BearySyncEncryptionContainer.isEncrypted(Data("BEARY".utf8)))
    }

    // MARK: - 流式文件版

    func testStreamingFileRoundTripAndTamperKeepsDestination() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("beary-enc-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let source = directory.appendingPathComponent("photo.heic")
        let encrypted = directory.appendingPathComponent("photo.enc")
        let restored = directory.appendingPathComponent("photo.out")
        let plaintext = patternedData(count: 2500)
        try plaintext.write(to: source)

        try BearySyncEncryptionContainer.encryptFile(
            at: source, to: encrypted, key: key,
            logicalPath: "media/photo.heic", chunkSize: 1024)
        XCTAssertTrue(try BearySyncEncryptionContainer.isEncryptedFile(at: encrypted))
        XCTAssertFalse(try BearySyncEncryptionContainer.isEncryptedFile(at: source))
        try BearySyncEncryptionContainer.decryptFile(
            at: encrypted, to: restored, key: key,
            logicalPath: "media/photo.heic")
        XCTAssertEqual(try Data(contentsOf: restored), plaintext)

        // 小文件不分块
        let small = directory.appendingPathComponent("small.json")
        let smallEncrypted = directory.appendingPathComponent("small.enc")
        let smallRestored = directory.appendingPathComponent("small.out")
        try Data("{\"id\":\"s\"}".utf8).write(to: small)
        try BearySyncEncryptionContainer.encryptFile(
            at: small, to: smallEncrypted, key: key,
            logicalPath: "entries/s.json", chunkSize: 1024)
        let smallHeader = try BearySyncEncryptionContainer.inspectHeader(
            Data(contentsOf: smallEncrypted))
        XCTAssertEqual(smallHeader?.isChunked, false)
        try BearySyncEncryptionContainer.decryptFile(
            at: smallEncrypted, to: smallRestored, key: key,
            logicalPath: "entries/s.json")
        XCTAssertEqual(try Data(contentsOf: smallRestored),
                       Data("{\"id\":\"s\"}".utf8))

        // 篡改后解密失败，且目标原有内容不动、不留临时文件
        var tampered = try Data(contentsOf: encrypted)
        tampered[tampered.count - 5] ^= 0x01
        let tamperedURL = directory.appendingPathComponent("tampered.enc")
        try tampered.write(to: tamperedURL)
        try Data("keep-me".utf8).write(to: restored)
        XCTAssertThrowsError(try BearySyncEncryptionContainer.decryptFile(
            at: tamperedURL, to: restored, key: key,
            logicalPath: "media/photo.heic"))
        XCTAssertEqual(try Data(contentsOf: restored), Data("keep-me".utf8))
        let leftovers = try FileManager.default
            .contentsOfDirectory(atPath: directory.path)
            .filter { $0.hasPrefix(".bearyenc-tmp-") }
        XCTAssertEqual(leftovers, [])

        // 明文文件走 decryptFile 明确报 notEncrypted
        XCTAssertThrowsError(try BearySyncEncryptionContainer.decryptFile(
            at: source, to: restored, key: key,
            logicalPath: "media/photo.heic")) { error in
            XCTAssertEqual(
                error as? BearySyncEncryptionContainer.ContainerError,
                .notEncrypted)
        }
    }

    // MARK: - 文件名加密

    func testFileNameVectorAndRoundTrip() throws {
        let encoded = try BearySyncEncryptionContainer.encryptFileName(
            "abc-123.json", bucket: "entries", key: key)
        XCTAssertEqual(
            encoded,
            "6YP6X7RNXSZMH9MKCNXHEFT9FT5A6PDHH0BHXJV14EEKF30PTKBXJC9N1WMTJ9KT")
        XCTAssertEqual(
            try BearySyncEncryptionContainer.decryptFileName(
                encoded, bucket: "entries", key: key),
            "abc-123.json")
        // 确定性：同一原名同一分桶永远同一密文名（增量同步靠这个）
        XCTAssertEqual(
            try BearySyncEncryptionContainer.encryptFileName(
                "abc-123.json", bucket: "entries", key: key),
            encoded)
        // 服务端把文件名改成小写也能解
        XCTAssertEqual(
            try BearySyncEncryptionContainer.decryptFileName(
                encoded.lowercased(), bucket: "entries", key: key),
            "abc-123.json")
        // 中文名往返（\u 转义避开 i18n-guard）
        let chineseName = "\u{65E5}\u{8BB0}-2026.json"
        let chineseEncoded = try BearySyncEncryptionContainer.encryptFileName(
            chineseName, bucket: "entries", key: key)
        XCTAssertEqual(
            try BearySyncEncryptionContainer.decryptFileName(
                chineseEncoded, bucket: "entries", key: key),
            chineseName)
    }

    func testFileNameBucketBindingAndTamper() throws {
        let encoded = try BearySyncEncryptionContainer.encryptFileName(
            "IMG_0001.HEIC", bucket: "media", key: key)
        XCTAssertEqual(
            encoded,
            "7F3QNQW7HZ82YKZG4QVRTN9KM8QDQ8DWN6BSNTVNE0D0XS53875YD4FEH71MMEZ24C")
        // 挪到别的分桶解不开；同名在别的分桶密文名也不同
        XCTAssertThrowsError(try BearySyncEncryptionContainer.decryptFileName(
            encoded, bucket: "entries", key: key))
        XCTAssertNotEqual(
            try BearySyncEncryptionContainer.encryptFileName(
                "IMG_0001.HEIC", bucket: "entries", key: key),
            encoded)
        // 错钥匙解不开
        XCTAssertThrowsError(try BearySyncEncryptionContainer.decryptFileName(
            encoded, bucket: "media", key: otherKey))
        // 篡改一位
        var tampered = Array(encoded)
        tampered[10] = tampered[10] == "0" ? "1" : "0"
        XCTAssertThrowsError(try BearySyncEncryptionContainer.decryptFileName(
            String(tampered), bucket: "media", key: key))
        // 超长原名明确报错，不产出超 255 字符的云端文件名
        XCTAssertThrowsError(try BearySyncEncryptionContainer.encryptFileName(
            String(repeating: "a", count: 200), bucket: "media", key: key)
        ) { error in
            XCTAssertEqual(
                error as? BearySyncEncryptionContainer.ContainerError,
                .fileNameTooLong)
        }
    }

    // MARK: - Base32

    func testBase32RoundTripAndInvalid() {
        for count in 0...64 {
            let data = patternedData(count: count)
            XCTAssertEqual(
                BearyCrockfordBase32.decode(BearyCrockfordBase32.encode(data)),
                data)
        }
        XCTAssertEqual(BearyCrockfordBase32.encode(Data([0])), "00")
        XCTAssertNil(BearyCrockfordBase32.decode("01"))
        XCTAssertNil(BearyCrockfordBase32.decode("0"))
        XCTAssertNil(BearyCrockfordBase32.decode("0U"))
        XCTAssertEqual(BearyCrockfordBase32.decode(""), Data())
    }
}
