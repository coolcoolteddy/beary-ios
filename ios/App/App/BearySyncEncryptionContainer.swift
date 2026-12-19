import CryptoKit
import Foundation

// 同步端到端加密片 1/4：BEARYENC v1 密文容器与文件名加密。
// 本片只加模块与单测，默认关、不接任何同步路径（transport 接入在片 2）。
//
// 容器布局 v1（多字节整数一律大端）：
//   魔数      8 字节  "BEARYENC"
//   版本      1 字节  1
//   标志      1 字节  bit0 = 分块；其余位保留、必须为 0
//   keyID     8 字节  SHA-256(主密钥) 前 8 字节（见 BearySyncMasterKey）
//   nonce    12 字节  每文件独立随机
//   块大小    4 字节  仅分块时有：明文块大小（默认 8MB）
//   载荷      非分块：AES-256-GCM 密文 + 16 字节 tag（nonce 已在头里）
//             分块：逐块记录 [4 字节密文长][密文 + tag]，
//                   除末块外每块明文恰为块大小
//
// 明文超过块大小（默认 8MB）才分块；分块逐块 GCM、流式加解密不整文件
// 进内存。第 i 块的 nonce = 头 nonce 末 4 字节与 i 异或（大端 UInt32），
// 块数上限 2^32。
//
// 附加认证数据 AAD = 文件头字节 + 4 字节逻辑路径长 + 逻辑路径 UTF-8
// （分块再加 8 字节块序号 + 1 字节是否末块）。逻辑路径如
// "entries/<id>.json"：云端把文件张冠李戴换位、截断末块、调换块序，
// 解密都会认证失败。文件头本身也在 AAD 里，改 keyID/标志/块大小同样失败。
//
// 兼容判定（迁移期双读）：读文件先看魔数——有魔数按 v1 解密，无魔数
// 按旧明文读；写一律写密文（片 2 接入）。明文本身恰好以 "BEARYENC"
// 开头会被当密文，JSON/媒体载荷不会撞上。

enum BearySyncEncryptionContainer {
    enum ContainerError: Error, Equatable {
        /// 没有 BEARYENC 魔数（双读判定下这就是旧明文）。
        case notEncrypted
        /// 魔数在但版本不是 1。
        case unsupportedVersion(UInt8)
        /// 头不完整、标志位非法、块大小非法或记录长度非法。
        case malformed
        /// 头里的 keyID 与手头主密钥对不上（这台设备没有对应的钥匙）。
        case keyMismatch(containerKeyIDHex: String)
        /// GCM 认证失败：密文/文件头被改、逻辑路径不对，或块被调换。
        case authenticationFailed
        /// 分块载荷在末块之前就结束了（恰好截在块边界上则表现为
        /// authenticationFailed：末块标志进 AAD，截断后对不上）。
        case truncated
        /// 临时文件创建失败等本地 IO 问题。
        case ioFailed
        /// 文件名加密后超过 255 字符（云端文件名上限）。
        case fileNameTooLong
    }

    /// 分块阈值与默认块大小：明文超过 8MB 才分块。
    static let defaultChunkSize = 8 * 1024 * 1024
    /// 解密时接受的块大小上限，防损坏文件头诱导超大内存分配。
    static let maxChunkSize = 64 * 1024 * 1024

    private static let magic: [UInt8] = Array("BEARYENC".utf8)
    private static let version: UInt8 = 1
    private static let flagChunked: UInt8 = 0x01
    private static let headerSize = 8 + 1 + 1 + 8 + 12
    private static let tagSize = 16
    // 域分隔串拼出来写：整串字面量会被资产检查误判成缺失的资产集名。
    private static let fileNameDomain = ["beary", "sync", "filename", "v1"].joined(separator: "-")

    /// 文件头解析结果（清单核对、迁移判定用，不解密也能读）。
    struct Header: Equatable {
        let version: UInt8
        let keyIDHex: String
        let isChunked: Bool
        /// 分块时的明文块大小；非分块为 nil。
        let chunkSize: Int?
        /// 文件头总长（载荷起点）。
        let headerLength: Int
    }

    // MARK: - 双读判定

    /// 数据是否以 BEARYENC 魔数开头。只看魔数，不验版本与完整性。
    static func isEncrypted(_ data: Data) -> Bool {
        data.count >= magic.count && [UInt8](data.prefix(magic.count)) == magic
    }

    /// 文件是否以 BEARYENC 魔数开头（只读前 8 字节）。
    static func isEncryptedFile(at url: URL) throws -> Bool {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let head = try handle.read(upToCount: magic.count) ?? Data()
        return isEncrypted(head)
    }

    /// 解析文件头；无魔数返回 nil（旧明文），魔数在但头坏了抛错。
    static func inspectHeader(_ data: Data) throws -> Header? {
        guard isEncrypted(data) else { return nil }
        return try parseHeader([UInt8](data.prefix(headerSize + 4))).header
    }

    // MARK: - Data 加解密（小载荷；大媒体走下面的流式文件版）

    static func encrypt(_ plaintext: Data,
                        key: BearySyncMasterKey,
                        logicalPath: String,
                        chunkSize: Int = defaultChunkSize) throws -> Data {
        try encrypt(plaintext, key: key, logicalPath: logicalPath,
                    chunkSize: chunkSize, nonce: nil)
    }

    /// nonce 注入只给单测向量用，生产路径恒为随机。
    static func encrypt(_ plaintext: Data,
                        key: BearySyncMasterKey,
                        logicalPath: String,
                        chunkSize: Int,
                        nonce: Data?) throws -> Data {
        precondition(chunkSize > 0 && chunkSize <= maxChunkSize)
        let baseNonce = try nonce.map { try AES.GCM.Nonce(data: $0) } ?? AES.GCM.Nonce()
        let chunked = plaintext.count > chunkSize
        let header = makeHeader(key: key, nonce: baseNonce,
                                chunked: chunked, chunkSize: chunkSize)
        var output = Data(header)
        if !chunked {
            output.append(try seal(plaintext, key: key, nonce: baseNonce,
                                   aad: aad(header: header, logicalPath: logicalPath,
                                            chunkIndex: nil, isLast: false)))
            return output
        }
        let bytes = [UInt8](plaintext)
        var offset = 0
        var index: UInt64 = 0
        while offset < bytes.count {
            let end = min(offset + chunkSize, bytes.count)
            let isLast = end == bytes.count
            let sealed = try seal(Data(bytes[offset..<end]), key: key,
                                  nonce: chunkNonce(base: baseNonce, index: index),
                                  aad: aad(header: header, logicalPath: logicalPath,
                                           chunkIndex: index, isLast: isLast))
            output.append(bigEndian32(UInt32(sealed.count)))
            output.append(sealed)
            offset = end
            index += 1
        }
        return output
    }

    static func decrypt(_ container: Data,
                        key: BearySyncMasterKey,
                        logicalPath: String) throws -> Data {
        let bytes = [UInt8](container)
        let (header, baseNonce) = try parseHeader(bytes)
        try checkKeyID(header, key: key)
        let headerBytes = Array(bytes[..<header.headerLength])
        guard header.isChunked, let chunkSize = header.chunkSize else {
            let payload = Data(bytes[header.headerLength...])
            return try open(payload, key: key, nonce: baseNonce,
                            aad: aad(header: headerBytes, logicalPath: logicalPath,
                                     chunkIndex: nil, isLast: false))
        }
        var plaintext = Data()
        var offset = header.headerLength
        var index: UInt64 = 0
        while true {
            guard offset < bytes.count else { throw ContainerError.truncated }
            guard bytes.count - offset >= 4 else { throw ContainerError.truncated }
            let recordLength = Int(readBigEndian32(bytes, at: offset))
            offset += 4
            guard recordLength >= tagSize,
                  recordLength <= chunkSize + tagSize else {
                throw ContainerError.malformed
            }
            guard bytes.count - offset >= recordLength else {
                throw ContainerError.truncated
            }
            let isLast = offset + recordLength == bytes.count
            if !isLast, recordLength != chunkSize + tagSize {
                throw ContainerError.malformed
            }
            let chunk = try open(Data(bytes[offset..<(offset + recordLength)]),
                                 key: key,
                                 nonce: chunkNonce(base: baseNonce, index: index),
                                 aad: aad(header: headerBytes, logicalPath: logicalPath,
                                          chunkIndex: index, isLast: isLast))
            plaintext.append(chunk)
            offset += recordLength
            index += 1
            if isLast { return plaintext }
        }
    }

    /// 迁移期双读：有魔数解密、无魔数原样返回旧明文。
    static func decryptOrPlaintext(_ data: Data,
                                   key: BearySyncMasterKey,
                                   logicalPath: String) throws -> Data {
        guard isEncrypted(data) else { return data }
        return try decrypt(data, key: key, logicalPath: logicalPath)
    }

    // MARK: - 流式文件加解密（大媒体不整文件进内存）

    /// 加密文件到目标路径。先写同目录临时文件、成功才替换目标，
    /// 失败不留半成品、原目标不动。
    static func encryptFile(at source: URL,
                            to destination: URL,
                            key: BearySyncMasterKey,
                            logicalPath: String,
                            chunkSize: Int = defaultChunkSize) throws {
        precondition(chunkSize > 0 && chunkSize <= maxChunkSize)
        let reader = try FileHandle(forReadingFrom: source)
        defer { try? reader.close() }
        // 多读 1 字节判定是否超过块大小（决定分块与否）。
        var pending = try readFully(reader, upTo: chunkSize + 1)
        let chunked = pending.count > chunkSize
        let baseNonce = AES.GCM.Nonce()
        let header = makeHeader(key: key, nonce: baseNonce,
                                chunked: chunked, chunkSize: chunkSize)
        try writeAtomically(to: destination) { writer in
            try writer.write(contentsOf: Data(header))
            if !chunked {
                try writer.write(contentsOf: seal(
                    pending, key: key, nonce: baseNonce,
                    aad: aad(header: header, logicalPath: logicalPath,
                             chunkIndex: nil, isLast: false)))
                return
            }
            var index: UInt64 = 0
            while true {
                // pending 里至多 chunkSize+1 字节；补读到能判定末块为止。
                while pending.count <= chunkSize {
                    let more = try readFully(reader, upTo: chunkSize + 1 - pending.count)
                    if more.isEmpty { break }
                    pending.append(more)
                }
                let isLast = pending.count <= chunkSize
                let take = isLast ? pending.count : chunkSize
                let chunk = pending.prefix(take)
                let sealed = try seal(Data(chunk), key: key,
                                      nonce: chunkNonce(base: baseNonce, index: index),
                                      aad: aad(header: header, logicalPath: logicalPath,
                                               chunkIndex: index, isLast: isLast))
                try writer.write(contentsOf: bigEndian32(UInt32(sealed.count)))
                try writer.write(contentsOf: sealed)
                if isLast { return }
                pending = Data(pending.dropFirst(take))
                index += 1
            }
        }
    }

    /// 解密文件到目标路径，语义同 encryptFile（临时文件 + 成功替换）。
    /// 旧明文文件（无魔数）抛 notEncrypted，双读判定由调用方先做。
    static func decryptFile(at source: URL,
                            to destination: URL,
                            key: BearySyncMasterKey,
                            logicalPath: String) throws {
        let reader = try FileHandle(forReadingFrom: source)
        defer { try? reader.close() }
        let head = try readFully(reader, upTo: headerSize + 4)
        let (header, baseNonce) = try parseHeader([UInt8](head))
        try checkKeyID(header, key: key)
        let headerBytes = Array([UInt8](head)[..<header.headerLength])
        var pending = Data(head.dropFirst(header.headerLength))
        try writeAtomically(to: destination) { writer in
            guard header.isChunked, let chunkSize = header.chunkSize else {
                while true {
                    let more = try readFully(reader, upTo: defaultChunkSize)
                    if more.isEmpty { break }
                    pending.append(more)
                    // 非分块载荷本应不超过块大小量级，超限按损坏处理，
                    // 防伪造文件把整文件读进内存。
                    guard pending.count <= maxChunkSize + tagSize else {
                        throw ContainerError.malformed
                    }
                }
                try writer.write(contentsOf: open(
                    pending, key: key, nonce: baseNonce,
                    aad: aad(header: headerBytes, logicalPath: logicalPath,
                             chunkIndex: nil, isLast: false)))
                return
            }
            var index: UInt64 = 0
            while true {
                while pending.count < 4 {
                    let more = try readFully(reader, upTo: 4 - pending.count)
                    if more.isEmpty { throw ContainerError.truncated }
                    pending.append(more)
                }
                let recordLength = Int(readBigEndian32([UInt8](pending), at: 0))
                guard recordLength >= tagSize,
                      recordLength <= chunkSize + tagSize else {
                    throw ContainerError.malformed
                }
                while pending.count < 4 + recordLength {
                    let more = try readFully(
                        reader, upTo: 4 + recordLength - pending.count)
                    if more.isEmpty { throw ContainerError.truncated }
                    pending.append(more)
                }
                let record = Data(pending[4..<(4 + recordLength)])
                pending = Data(pending.dropFirst(4 + recordLength))
                if pending.isEmpty {
                    let more = try readFully(reader, upTo: 1)
                    pending.append(more)
                }
                let isLast = pending.isEmpty
                if !isLast, recordLength != chunkSize + tagSize {
                    throw ContainerError.malformed
                }
                let chunk = try open(record, key: key,
                                     nonce: chunkNonce(base: baseNonce, index: index),
                                     aad: aad(header: headerBytes,
                                              logicalPath: logicalPath,
                                              chunkIndex: index, isLast: isLast))
                try writer.write(contentsOf: chunk)
                if isLast { return }
                index += 1
            }
        }
    }

    // MARK: - 文件名加密

    /// 云端文件名加密：原名 AES-256-GCM 后 Crockford Base32。
    /// 目录只保留粗粒度分桶（entries/media/meta），bucket 进 AAD，
    /// 密文名被挪到别的分桶解不开。
    ///
    /// nonce 由 HMAC(主密钥, 域分隔 + bucket + 原名) 派生、确定性：
    /// 同一原名在同一分桶永远得到同一密文名，增量同步不用靠清单
    /// 做名字映射（清单仍管哈希与逻辑名对照）。代价是服务商能看出
    /// 「还是同一个文件」——稳定文件名本来就暴露这一点；不同原名
    /// nonce 不同，不存在 GCM nonce 复用问题。
    static func encryptFileName(_ name: String,
                                bucket: String,
                                key: BearySyncMasterKey) throws -> String {
        guard !name.isEmpty else { throw ContainerError.malformed }
        let nonce = fileNameNonce(name: name, bucket: bucket, key: key)
        let sealed = try seal(Data(name.utf8), key: key, nonce: nonce,
                              aad: fileNameAAD(bucket: bucket))
        var payload = nonce.withUnsafeBytes { Data(Array($0)) }
        payload.append(sealed)
        let encoded = BearyCrockfordBase32.encode(payload)
        guard encoded.count <= 255 else { throw ContainerError.fileNameTooLong }
        return encoded
    }

    static func decryptFileName(_ encoded: String,
                                bucket: String,
                                key: BearySyncMasterKey) throws -> String {
        guard let payload = BearyCrockfordBase32.decode(encoded),
              payload.count > 12 + tagSize else {
            throw ContainerError.malformed
        }
        let nonce = try AES.GCM.Nonce(data: payload.prefix(12))
        let plaintext = try open(Data(payload.dropFirst(12)), key: key,
                                 nonce: nonce, aad: fileNameAAD(bucket: bucket))
        guard let name = String(data: plaintext, encoding: .utf8) else {
            throw ContainerError.malformed
        }
        return name
    }

    // MARK: - 逻辑路径 <-> 云端密文路径

    /// 保留明文的分桶名（方案定版）：服务商只看得到文件在哪个
    /// 粗粒度桶里，看不到日记 id、年月与媒体哈希。
    static let fileNameBuckets = ["entries", "trash", "media", "meta"]

    /// 清单引导文件：名字不加密，新设备先找到它才知道云端是否
    /// 加密、keyID 是多少（载荷本身照常加密）。
    static let manifestRelativePath = "meta/manifest.json"

    /// 逻辑相对路径 -> 云端相对路径。entries/trash 密文名再按
    /// 首字符分 32 个子目录：全部平铺在桶根会撞单目录列举上限
    /// （坚果云 750 条截断，截断清单会被同步引擎当成已删）。
    /// media/meta 引擎不整桶列举，平铺。未知布局原样返回，
    /// 不猜、不搬。确定性密文名：同名恒同密文名（相等性泄露
    /// 已接受，保增量去重；只泄露「还是同一个文件」）。
    /// 已识别分桶（及 profile-assets.json）但文件名加密失败
    /// （如密文名超长）回空串哨兵 fail-closed：调用方必须
    /// 整轮失败，绝不回落明文逻辑路径写入——那会把明文名
    /// 落云端并绕过加密。空串不是合法云端路径，误用也只会
    /// 指向分桶根目录而被服务端拒绝，不会写出明文名文件。
    static func remotePath(forLogicalPath logicalPath: String,
                           key: BearySyncMasterKey) -> String {
        if logicalPath == manifestRelativePath { return logicalPath }
        if logicalPath == "profile-assets.json" {
            guard let encoded = try? encryptFileName(
                logicalPath, bucket: "meta", key: key) else {
                return ""
            }
            return "meta/" + encoded
        }
        let parts = logicalPath.split(separator: "/", maxSplits: 1)
        guard parts.count == 2, fileNameBuckets.contains(String(parts[0]))
        else { return logicalPath }
        let bucket = String(parts[0])
        let rest = String(parts[1])
        // 分桶目录本身（rest 为空/以 / 结尾）不是文件，原样
        // 返回供建目录/列举透传；文件加密失败回哨兵。
        guard !rest.isEmpty, !rest.hasSuffix("/") else { return logicalPath }
        guard let encoded = try? encryptFileName(rest, bucket: bucket, key: key)
        else { return "" }
        if bucket == "entries" || bucket == "trash" {
            return bucket + "/" + String(encoded.prefix(1)) + "/" + encoded
        }
        return bucket + "/" + encoded
    }

    /// 云端相对路径 -> 逻辑相对路径。密文名反解成功回逻辑路径；
    /// 旧明文名（迁移期/旧版设备新写）原样返回，调用方按明文名
    /// 双读与迁移；形似密文名但解不开（异钥匙/损坏）回 nil，
    /// 调用方保留不动、绝不当明文名处理。任一段呈密文形状
    /// 但整体布局不符（平铺桶根、子目录对不上首字符、多出
    /// 一段、落在未知分桶等）同样回 nil：那是被挪过位置的
    /// 密文或异物，原样返回会被当旧明文处理、甚至被迁移/
    /// 删除判定误伤；只有真旧明文名才原样返回。非规范路径
    /// （空段、首尾斜杠、. / .. 段）一律回 nil：默认 split
    /// 会吞掉空段，把 meta//密文名、meta/密文名/ 别名成合法
    /// 密文路径进入解密分支，有覆盖/删错风险。
    static func logicalPath(forRemotePath remotePath: String,
                            key: BearySyncMasterKey) -> String? {
        if remotePath == manifestRelativePath { return remotePath }
        let parts = remotePath
            .split(separator: "/", omittingEmptySubsequences: false)
            .map(String.init)
        guard !parts.contains(where: {
            $0.isEmpty || $0 == "." || $0 == ".."
        }) else { return nil }
        let hasCipherShape = parts.contains {
            isEncryptedFileNameShape($0)
        }
        guard let bucket = parts.first, fileNameBuckets.contains(bucket)
        else { return hasCipherShape ? nil : remotePath }
        let name: String
        if bucket == "entries" || bucket == "trash" {
            guard parts.count == 3 else {
                return hasCipherShape ? nil : remotePath
            }
            // 子目录须是密文名首字符，对不上是被挪过位置/异物。
            guard parts[1].count == 1, parts[2].hasPrefix(parts[1]),
                  isEncryptedFileNameShape(parts[2]) else {
                return hasCipherShape ? nil : remotePath
            }
            name = parts[2]
        } else {
            guard parts.count == 2 else {
                return hasCipherShape ? nil : remotePath
            }
            guard isEncryptedFileNameShape(parts[1]) else {
                return remotePath
            }
            name = parts[1]
        }
        guard let rest = try? decryptFileName(name, bucket: bucket, key: key),
              !rest.isEmpty,
              !rest.split(separator: "/", omittingEmptySubsequences: false)
                  .contains(where: { $0.isEmpty || $0 == "." || $0 == ".." })
        else { return nil }
        if bucket == "meta", rest == "profile-assets.json" {
            return rest
        }
        return bucket + "/" + rest
    }

    /// 密文名形状：Crockford Base32 字符集、无扩展名点、够长
    /// （最短原名加密后也超过 48 字符）。旧明文名带 .json 或
    /// 是 64 位小写十六进制媒体哈希，都不撞形状。
    static func isEncryptedFileNameShape(_ name: String) -> Bool {
        guard name.count >= 48 else { return false }
        let alphabet = Set("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
        guard name.uppercased().allSatisfy({ alphabet.contains($0) })
        else { return false }
        let isLowerHex64 = name.count == 64 && name.allSatisfy {
            $0.isNumber || ("a"..."f").contains($0)
        }
        return !isLowerHex64
    }

    private static func fileNameNonce(name: String,
                                      bucket: String,
                                      key: BearySyncMasterKey) -> AES.GCM.Nonce {
        var message = Data(fileNameDomain.utf8)
        message.append(0)
        message.append(Data(bucket.utf8))
        message.append(0)
        message.append(Data(name.utf8))
        let code = HMAC<SHA256>.authenticationCode(for: message,
                                                   using: key.symmetricKey)
        // HMAC-SHA256 输出 32 字节，取前 12 作 nonce 恒合法。
        return try! AES.GCM.Nonce(data: code.withUnsafeBytes { Data(Array($0.prefix(12))) })
    }

    private static func fileNameAAD(bucket: String) -> Data {
        var aad = Data(fileNameDomain.utf8)
        aad.append(0)
        aad.append(Data(bucket.utf8))
        return aad
    }

    // MARK: - 头与 AAD

    private static func makeHeader(key: BearySyncMasterKey,
                                   nonce: AES.GCM.Nonce,
                                   chunked: Bool,
                                   chunkSize: Int) -> [UInt8] {
        var header = magic
        header.append(version)
        header.append(chunked ? flagChunked : 0)
        header.append(contentsOf: key.keyID)
        header.append(contentsOf: nonce.withUnsafeBytes { Array($0) })
        if chunked {
            header.append(contentsOf: [UInt8](bigEndian32(UInt32(chunkSize))))
        }
        return header
    }

    private static func parseHeader(_ bytes: [UInt8]) throws
        -> (header: Header, nonce: AES.GCM.Nonce) {
        guard bytes.count >= magic.count,
              Array(bytes[..<magic.count]) == magic else {
            throw ContainerError.notEncrypted
        }
        guard bytes.count >= headerSize else { throw ContainerError.malformed }
        let version = bytes[8]
        guard version == Self.version else {
            throw ContainerError.unsupportedVersion(version)
        }
        let flags = bytes[9]
        guard flags & ~flagChunked == 0 else { throw ContainerError.malformed }
        let chunked = flags & flagChunked != 0
        let keyIDHex = bytes[10..<18]
            .map { String(format: "%02x", $0) }.joined()
        let nonce = try AES.GCM.Nonce(data: Data(bytes[18..<30]))
        var chunkSize: Int?
        var headerLength = headerSize
        if chunked {
            guard bytes.count >= headerSize + 4 else {
                throw ContainerError.malformed
            }
            let size = Int(readBigEndian32(bytes, at: headerSize))
            guard size > 0, size <= maxChunkSize else {
                throw ContainerError.malformed
            }
            chunkSize = size
            headerLength = headerSize + 4
        }
        let header = Header(version: version, keyIDHex: keyIDHex,
                            isChunked: chunked, chunkSize: chunkSize,
                            headerLength: headerLength)
        return (header, nonce)
    }

    private static func checkKeyID(_ header: Header,
                                   key: BearySyncMasterKey) throws {
        guard header.keyIDHex == key.keyIDHex else {
            throw ContainerError.keyMismatch(containerKeyIDHex: header.keyIDHex)
        }
    }

    private static func aad(header: [UInt8],
                            logicalPath: String,
                            chunkIndex: UInt64?,
                            isLast: Bool) -> Data {
        var aad = Data(header)
        let path = Data(logicalPath.utf8)
        aad.append(bigEndian32(UInt32(path.count)))
        aad.append(path)
        if let chunkIndex {
            aad.append(bigEndian64(chunkIndex))
            aad.append(isLast ? 1 : 0)
        }
        return aad
    }

    private static func chunkNonce(base: AES.GCM.Nonce,
                                   index: UInt64) throws -> AES.GCM.Nonce {
        precondition(index <= UInt64(UInt32.max))
        var bytes = base.withUnsafeBytes { Array($0) }
        let mixed = readBigEndian32(bytes, at: 8) ^ UInt32(index)
        bytes.replaceSubrange(8..<12, with: [UInt8](bigEndian32(mixed)))
        return try AES.GCM.Nonce(data: Data(bytes))
    }

    // MARK: - GCM 与字节工具

    /// 返回密文 + tag（nonce 不重复存，已在文件头或由原名派生）。
    private static func seal(_ plaintext: Data,
                             key: BearySyncMasterKey,
                             nonce: AES.GCM.Nonce,
                             aad: Data) throws -> Data {
        let box = try AES.GCM.seal(plaintext, using: key.symmetricKey,
                                   nonce: nonce, authenticating: aad)
        var sealed = box.ciphertext
        sealed.append(box.tag)
        return sealed
    }

    private static func open(_ sealed: Data,
                             key: BearySyncMasterKey,
                             nonce: AES.GCM.Nonce,
                             aad: Data) throws -> Data {
        guard sealed.count >= tagSize else { throw ContainerError.malformed }
        do {
            let box = try AES.GCM.SealedBox(
                nonce: nonce,
                ciphertext: sealed.dropLast(tagSize),
                tag: sealed.suffix(tagSize))
            return try AES.GCM.open(box, using: key.symmetricKey,
                                    authenticating: aad)
        } catch {
            throw ContainerError.authenticationFailed
        }
    }

    private static func bigEndian32(_ value: UInt32) -> Data {
        Data([UInt8(value >> 24), UInt8((value >> 16) & 0xFF),
              UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)])
    }

    private static func bigEndian64(_ value: UInt64) -> Data {
        var data = Data()
        for shift in stride(from: 56, through: 0, by: -8) {
            data.append(UInt8((value >> shift) & 0xFF))
        }
        return data
    }

    private static func readBigEndian32(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        (UInt32(bytes[offset]) << 24) | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8) | UInt32(bytes[offset + 3])
    }

    /// FileHandle.read(upToCount:) 可能短读，循环补满或到 EOF。
    private static func readFully(_ handle: FileHandle,
                                  upTo count: Int) throws -> Data {
        var data = Data()
        while data.count < count {
            guard let chunk = try handle.read(upToCount: count - data.count),
                  !chunk.isEmpty else { break }
            data.append(chunk)
        }
        return data
    }

    private static func writeAtomically(to destination: URL,
                                        body: (FileHandle) throws -> Void) throws {
        let directory = destination.deletingLastPathComponent()
        let temporary = directory.appendingPathComponent(
            ".bearyenc-tmp-\(UUID().uuidString)")
        let manager = FileManager.default
        guard manager.createFile(atPath: temporary.path, contents: nil) else {
            throw ContainerError.ioFailed
        }
        do {
            let writer = try FileHandle(forWritingTo: temporary)
            do {
                try body(writer)
                try writer.close()
            } catch {
                try? writer.close()
                throw error
            }
            if manager.fileExists(atPath: destination.path) {
                _ = try manager.replaceItemAt(destination, withItemAt: temporary)
            } else {
                try manager.moveItem(at: temporary, to: destination)
            }
        } catch {
            try? manager.removeItem(at: temporary)
            throw error
        }
    }
}
