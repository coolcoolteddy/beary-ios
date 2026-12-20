import CryptoKit
import Foundation
import Security

// 同步端到端加密片 1/4：主密钥、钥匙串存放与恢复码（2026-12-18 方案）。
// 本片只加模块与单测，默认关、不接任何同步路径；开启流程与 transport
// 接入在后续片。密钥永不上传明文，云端只存密文（容器格式见
// BearySyncEncryptionContainer.swift）。

/// 256 位同步主密钥。只在本机生成、只存本机钥匙串，不走 iCloud
/// 钥匙串同步（2026-12-20 Li 定）；新设备靠恢复码或 PAKE 传钥恢复，
/// 离线备份是恢复码（BearySyncRecoveryCode）。
struct BearySyncMasterKey {
    /// 原始 32 字节。模块内可见：容器加密、恢复码编解码都要用；
    /// 不要把这份 Data 写进日志、同步清单或任何云端文件。
    let data: Data

    init?(data: Data) {
        guard data.count == 32 else { return nil }
        self.data = data
    }

    /// 首次开启加密时在本机生成（系统安全随机源）。
    static func generate() -> BearySyncMasterKey {
        let key = SymmetricKey(size: .bits256)
        let bytes = key.withUnsafeBytes { Data(Array($0)) }
        // SymmetricKey(.bits256) 恒为 32 字节，init 不会失败。
        return BearySyncMasterKey(data: bytes)!
    }

    var symmetricKey: SymmetricKey {
        SymmetricKey(data: data)
    }

    /// 密钥标识：SHA-256(主密钥) 前 8 字节。写进每个密文文件头与云端
    /// 清单，只用来核对多设备是不是同一把钥匙，不泄露密钥本身。
    var keyID: Data {
        SHA256.hash(data: data).withUnsafeBytes { Data(Array($0.prefix(8))) }
    }

    var keyIDHex: String {
        keyID.map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - 钥匙串存放

extension BearySyncMasterKey {
    enum KeychainError: Error, Equatable {
        /// SecItem 返回的 OSStatus（如锁屏后首次解锁前的
        /// errSecInteractionNotAllowed，调用方应顺延同步轮次、不报错给用户）。
        case status(OSStatus)
        /// 钥匙串里存的不是 32 字节（数据损坏或被别的版本写坏）。
        case malformedStoredKey
    }

    private static let keychainService = "com.teddyhn.beary.sync-encryption"
    private static let keychainAccount = "master-key"

    /// 从钥匙串读主密钥；从没存过返回 nil。
    /// 只认本机不可同步条目。旧版存的 iCloud 钥匙串同步条目若还在，
    /// 先把同一把钥匙落成本机条目、再删同步条目（迁移），不让钥匙
    /// 继续随 iCloud 走；迁移失败不删旧条目，下次读再试。
    static func loadFromKeychain() throws -> BearySyncMasterKey? {
        let local = try load(synchronizable: false)
        let legacy = try load(synchronizable: true)
        guard let legacy else { return local }
        if local == nil {
            do { try legacy.saveToKeychain() } catch { return legacy }
        }
        let deleteQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecAttrSynchronizable as String: true,
        ]
        _ = SecItemDelete(deleteQuery as CFDictionary)
        return local ?? legacy
    }

    private static func load(synchronizable: Bool) throws -> BearySyncMasterKey? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecAttrSynchronizable as String: synchronizable,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let stored = item as? Data else {
            throw KeychainError.status(status)
        }
        guard let key = BearySyncMasterKey(data: stored) else {
            throw KeychainError.malformedStoredKey
        }
        return key
    }

    /// 只存本机钥匙串（不可同步）：新设备不自动拿到，靠恢复码或
    /// PAKE 传钥。访问控制取 AfterFirstUnlockThisDeviceOnly；
    /// 锁屏后首次解锁前读不到，同步轮次顺延即可。
    func saveToKeychain() throws {
        let identity: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: Self.keychainAccount,
        ]
        var addQuery = identity
        addQuery[kSecAttrSynchronizable as String] = false
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        addQuery[kSecValueData as String] = data
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        if addStatus == errSecSuccess { return }
        guard addStatus == errSecDuplicateItem else {
            throw KeychainError.status(addStatus)
        }
        var matchQuery = identity
        matchQuery[kSecAttrSynchronizable as String] = false
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let updateStatus = SecItemUpdate(matchQuery as CFDictionary,
                                         attributes as CFDictionary)
        guard updateStatus == errSecSuccess else {
            throw KeychainError.status(updateStatus)
        }
    }

    /// 从钥匙串删除主密钥（关闭加密时不删、再开复用同一把；
    /// 只有换密钥迁移完成或用户明确要求时才走这里）。
    static func deleteFromKeychain() throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.status(status)
        }
    }
}

// MARK: - 恢复码

/// 恢复码即主密钥本身的离线备份：24 组 × 4 位 Crockford Base32
/// （字母表去掉易混 I/L/O/U），组间用连字符连接，共 96 字符。
///
/// 位布局（每组 4 字符 = 20 位）：
/// - 第 1–23 组：高 12 位是主密钥位流的连续分片（23×12=276 位 =
///   256 位密钥 + 20 位零填充），低 8 位是该组的 CRC-8 校验
///   （输入为组序号字节 + 12 位分片的大端 2 字节）。输错任何一组，
///   当场能指出是哪一组不对。
/// - 第 24 组：高 16 位是主密钥的 CRC-16/CCITT-FALSE，低 4 位是
///   CRC-8(组序号 + CRC-16 两字节) 的低半字节，同样能定位本组输错。
///
/// 解码容错：大小写不敏感，连字符/空格/换行可有可无，
/// O 按 0、I/L 按 1 认（手抄常见混淆）；U 不在字母表内、直接报错定位。
enum BearySyncRecoveryCode {
    enum DecodeError: Error, Equatable {
        /// 去掉分隔符后不是 96 字符。
        case invalidLength
        /// 某组里有字母表外的字符（组号从 1 起，与展示一致）。
        case invalidCharacter(group: Int)
        /// 这些组的组内校验对不上（组号从 1 起、升序）——输错就在这几组。
        case groupChecksumMismatch(groups: [Int])
        /// 组内校验全过但末组 CRC-16 与解出的密钥对不上
        /// （错位恰好骗过组校验，或整串不是同一把钥匙的恢复码）。
        case crcMismatch
    }

    static let groupCount = 24
    static let groupLength = 4

    static func encode(_ key: BearySyncMasterKey) -> String {
        let chunks = keyChunks(of: key.data)
        var groups: [String] = []
        groups.reserveCapacity(groupCount)
        for index in 0..<23 {
            let chunk = chunks[index]
            let check = BearySyncChecksum.crc8(
                [UInt8(index), UInt8(chunk >> 8), UInt8(chunk & 0xFF)])
            groups.append(groupString(value: (UInt32(chunk) << 8) | UInt32(check)))
        }
        let crc = BearySyncChecksum.crc16([UInt8](key.data))
        let check4 = BearySyncChecksum.crc8(
            [23, UInt8(crc >> 8), UInt8(crc & 0xFF)]) & 0x0F
        groups.append(groupString(value: (UInt32(crc) << 4) | UInt32(check4)))
        return groups.joined(separator: "-")
    }

    static func decode(_ code: String) throws -> BearySyncMasterKey {
        let normalized = normalize(code)
        guard normalized.count == groupCount * groupLength else {
            throw DecodeError.invalidLength
        }
        var values: [UInt32] = []
        values.reserveCapacity(groupCount)
        for group in 0..<groupCount {
            var value: UInt32 = 0
            for offset in 0..<groupLength {
                let char = normalized[group * groupLength + offset]
                guard let digit = BearyCrockfordBase32.value(of: char) else {
                    throw DecodeError.invalidCharacter(group: group + 1)
                }
                value = (value << 5) | UInt32(digit)
            }
            values.append(value)
        }

        var mismatched: [Int] = []
        var chunks: [UInt16] = []
        chunks.reserveCapacity(23)
        for index in 0..<23 {
            let chunk = UInt16(values[index] >> 8)
            let storedCheck = UInt8(values[index] & 0xFF)
            let expected = BearySyncChecksum.crc8(
                [UInt8(index), UInt8(chunk >> 8), UInt8(chunk & 0xFF)])
            if storedCheck != expected { mismatched.append(index + 1) }
            chunks.append(chunk)
        }
        let storedCRC = UInt16(values[23] >> 4)
        let storedCheck4 = UInt8(values[23] & 0x0F)
        let expectedCheck4 = BearySyncChecksum.crc8(
            [23, UInt8(storedCRC >> 8), UInt8(storedCRC & 0xFF)]) & 0x0F
        if storedCheck4 != expectedCheck4 { mismatched.append(groupCount) }
        guard mismatched.isEmpty else {
            throw DecodeError.groupChecksumMismatch(groups: mismatched)
        }

        let (keyData, paddingIsZero) = keyData(fromChunks: chunks)
        guard paddingIsZero else {
            // 填充位非零只可能来自骗过组校验的输错；填充位落在第 22、23 组。
            throw DecodeError.groupChecksumMismatch(groups: [22, 23])
        }
        guard BearySyncChecksum.crc16([UInt8](keyData)) == storedCRC,
              let key = BearySyncMasterKey(data: keyData) else {
            throw DecodeError.crcMismatch
        }
        return key
    }

    /// 主密钥位流切成 23 片 12 位（大端位序），末尾补 20 位零。
    private static func keyChunks(of data: Data) -> [UInt16] {
        var chunks: [UInt16] = []
        chunks.reserveCapacity(23)
        var accumulator: UInt32 = 0
        var accumulatedBits = 0
        for byte in data {
            accumulator = (accumulator << 8) | UInt32(byte)
            accumulatedBits += 8
            while accumulatedBits >= 12 {
                accumulatedBits -= 12
                chunks.append(UInt16((accumulator >> accumulatedBits) & 0xFFF))
            }
        }
        // 256 位切完剩 4 位，补零凑满最后一片；再补一片全零到 23 片。
        if accumulatedBits > 0 {
            chunks.append(UInt16((accumulator << (12 - accumulatedBits)) & 0xFFF))
        }
        while chunks.count < 23 { chunks.append(0) }
        return chunks
    }

    private static func keyData(fromChunks chunks: [UInt16]) -> (Data, Bool) {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(32)
        var accumulator: UInt32 = 0
        var accumulatedBits = 0
        for chunk in chunks {
            accumulator = (accumulator << 12) | UInt32(chunk)
            accumulatedBits += 12
            while accumulatedBits >= 8, bytes.count < 32 {
                accumulatedBits -= 8
                bytes.append(UInt8((accumulator >> accumulatedBits) & 0xFF))
            }
        }
        // 32 字节取完后剩下的 20 位是编码时补的零填充。
        let paddingMask: UInt32 = accumulatedBits >= 32
            ? UInt32.max : (UInt32(1) << accumulatedBits) - 1
        let paddingIsZero = (accumulator & paddingMask) == 0
        return (Data(bytes), paddingIsZero)
    }

    private static func groupString(value: UInt32) -> String {
        var chars: [Character] = []
        for shift in [15, 10, 5, 0] {
            chars.append(BearyCrockfordBase32.alphabet[Int((value >> shift) & 31)])
        }
        return String(chars)
    }

    private static func normalize(_ code: String) -> [Character] {
        var result: [Character] = []
        result.reserveCapacity(groupCount * groupLength)
        for char in code.uppercased() {
            switch char {
            case "-", " ", "\t", "\n", "\r":
                continue
            case "O":
                result.append("0")
            case "I", "L":
                result.append("1")
            default:
                result.append(char)
            }
        }
        return result
    }
}

// MARK: - 校验与字母表

/// CRC-8/SMBUS（poly 0x07、init 0x00）与 CRC-16/CCITT-FALSE
/// （poly 0x1021、init 0xFFFF）。只做输错检测，不做安全用途。
enum BearySyncChecksum {
    static func crc8(_ bytes: [UInt8]) -> UInt8 {
        var crc: UInt8 = 0
        for byte in bytes {
            crc ^= byte
            for _ in 0..<8 {
                crc = (crc & 0x80) != 0 ? (crc << 1) ^ 0x07 : crc << 1
            }
        }
        return crc
    }

    static func crc16(_ bytes: [UInt8]) -> UInt16 {
        var crc: UInt16 = 0xFFFF
        for byte in bytes {
            crc ^= UInt16(byte) << 8
            for _ in 0..<8 {
                crc = (crc & 0x8000) != 0 ? (crc << 1) ^ 0x1021 : crc << 1
            }
        }
        return crc
    }
}

/// Crockford Base32：字母表 0-9 A-Z 去掉 I/L/O/U，大端位序、无填充。
/// 恢复码与加密文件名共用这一套编解码。
enum BearyCrockfordBase32 {
    static let alphabet: [Character] = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")

    static func value(of char: Character) -> UInt8? {
        alphabet.firstIndex(of: char).map { UInt8($0) }
    }

    static func encode(_ data: Data) -> String {
        var result: [Character] = []
        result.reserveCapacity((data.count * 8 + 4) / 5)
        var accumulator: UInt32 = 0
        var accumulatedBits = 0
        for byte in data {
            accumulator = (accumulator << 8) | UInt32(byte)
            accumulatedBits += 8
            while accumulatedBits >= 5 {
                accumulatedBits -= 5
                result.append(alphabet[Int((accumulator >> accumulatedBits) & 31)])
            }
        }
        if accumulatedBits > 0 {
            result.append(alphabet[Int((accumulator << (5 - accumulatedBits)) & 31)])
        }
        return String(result)
    }

    /// 解码失败返回 nil：字母表外字符、长度不可能、末尾填充位非零都算失败。
    /// 大小写不敏感（云端文件名可能被服务端改大小写）。
    static func decode(_ string: String) -> Data? {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(string.count * 5 / 8)
        var accumulator: UInt32 = 0
        var accumulatedBits = 0
        for char in string.uppercased() {
            guard let digit = value(of: char) else { return nil }
            accumulator = (accumulator << 5) | UInt32(digit)
            accumulatedBits += 5
            if accumulatedBits >= 8 {
                accumulatedBits -= 8
                bytes.append(UInt8((accumulator >> accumulatedBits) & 0xFF))
            }
        }
        // 合法编码末尾只剩 0–4 位零填充；剩 5 位以上说明长度本身不可能。
        guard accumulatedBits < 5 else { return nil }
        let paddingMask: UInt32 = accumulatedBits == 0
            ? 0 : (UInt32(1) << accumulatedBits) - 1
        guard (accumulator & paddingMask) == 0 else { return nil }
        return Data(bytes)
    }
}
