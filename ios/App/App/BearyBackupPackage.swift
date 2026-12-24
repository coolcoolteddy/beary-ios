import CryptoKit
import Foundation

// 真备份包的纯逻辑层（D25）：清单（manifest）编解码、逐文件
// SHA-256 校验、最小 zip 写出（STORED 流式）。只认 Foundation
// 与 CryptoKit，不碰任何 App 存储——本文件同时编进 App 与
// BearyCoreTests 两个 target，清单与校验口径有单测兜底。
// 收集与恢复（读各存储、落盘合并）在 BearyBackup.swift。

enum BearyBackupPackage {

    static let formatName = "beary-backup"
    static let formatVersion = 1
    static let manifestFileName = "manifest.json"
    static let dataFileName = "data.json"

    /// 清单里的逐文件记录：包内相对路径＋字节数＋SHA-256。
    /// 恢复前逐项核对，任一对不上整包拒绝，不部分恢复。
    struct FileRecord: Codable, Equatable {
        var path: String
        var bytes: Int64
        var sha256: String
    }

    /// 各集合计数（清单自带，恢复确认时明说范围，不靠猜）。
    struct Counts: Codable, Equatable {
        var diaries: Int = 0
        var mediaFiles: Int = 0
        var comments: Int = 0
        var snapshots: Int = 0
        var books: Int = 0
        var bookmarks: Int = 0
        var drafts: Int = 0
        var trash: Int = 0
        var templates: Int = 0
        var settings: Int = 0
        var attachments: Int = 0
    }

    struct Manifest: Codable, Equatable {
        var format: String
        var formatVersion: Int
        var exportedAt: String
        /// 加密口径预留：本版恒为 none，可选密码另支落地时
        /// 写 password，旧版读到非 none 必须拒绝而不是乱解。
        var encryption: String
        /// 明示不含什么（恢复确认与分享格式标注同口径）。
        var excludes: [String]
        /// 导出时取不到字节的媒体数：包内明记，恢复时明说，
        /// 不把缺媒体的包冒充完整备份。
        var missingMedia: Int
        var counts: Counts
        var files: [FileRecord]
    }

    enum VerifyFailure: Error, Equatable {
        case manifestUnreadable
        case unsupportedFormat
        case unsupportedVersion(Int)
        case encryptedUnsupported
        case missingFile(String)
        case sizeMismatch(String)
        case hashMismatch(String)
        case unexpectedFile(String)
    }

    static func encodeManifest(_ manifest: Manifest) -> Data? {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(manifest)
    }

    static func decodeManifest(_ data: Data) -> Manifest? {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try? decoder.decode(Manifest.self, from: data)
    }

    /// 流式 SHA-256＋字节数，大视频不整份进内存。
    static func sha256(fileURL: URL) -> (hex: String, bytes: Int64)? {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        var total: Int64 = 0
        do {
            while let chunk = try handle.read(upToCount: 1024 * 1024), !chunk.isEmpty {
                hasher.update(data: chunk)
                total += Int64(chunk.count)
            }
        } catch {
            return nil
        }
        let hex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return (hex, total)
    }

    static func sha256(data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// An export staging source must be actual, nonempty regular bytes.
    /// A content-addressed reference additionally requires the exact SHA.
    static func verifiedExportMediaSize(at url: URL, expectedHash: String?) -> Int64? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size > 0 else { return nil }
        if let expectedHash {
            guard let measured = sha256(fileURL: url), measured.bytes == Int64(size),
                  measured.hex == expectedHash.lowercased() else { return nil }
        }
        return Int64(size)
    }

    /// Exact basename identity, not a prefix scan. Only existing supported
    /// regular source bytes count. This read never creates a directory.
    static func exactVoiceCandidates(directory: URL, stem: String, supported: Set<String>) -> [URL] {
        guard !stem.isEmpty, stem != ".", stem != "..", !stem.contains("/"),
              let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return [] }
        return names.sorted().compactMap { name in
            let basename = (name as NSString).deletingPathExtension
            let ext = (name as NSString).pathExtension.lowercased()
            guard basename == stem, supported.contains(ext) else { return nil }
            let url = directory.appendingPathComponent(name)
            return verifiedExportMediaSize(at: url, expectedHash: nil) != nil ? url : nil
        }
    }

    /// Legacy records without a content hash only authorize their declared
    /// supported extension, or a single unambiguous exact-stem recording.
    static func exactLegacyVoiceCandidate(candidates: [URL], declaredExtension: String?,
                                          supported: Set<String>) -> URL? {
        let matching: [URL]
        if let ext = declaredExtension?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !ext.isEmpty {
            guard supported.contains(ext) else { return nil }
            matching = candidates.filter { $0.pathExtension.lowercased() == ext }
        } else {
            matching = candidates
        }
        return matching.count == 1 ? matching.first : nil
    }

    /// A retained file alone is not an attachment. Removed voices clear
    /// all three metadata fields; legacy entries may still declare duration
    /// or extension without a content key.
    static func expectsExportVoice(key: String?, duration: Int?, declaredExtension: String?) -> Bool {
        let ext = declaredExtension?.trimmingCharacters(in: .whitespacesAndNewlines)
        return key?.isEmpty == false || (duration ?? 0) > 0 || ext?.isEmpty == false
    }

    /// Only writes the caller's private export staging destination.
    /// Even legacy sources without a reference hash need a pre-copy SHA
    /// and byte count; the staged bytes must match that exact snapshot.
    static func stageExportMedia(source: URL, destination: URL, expectedHash: String?,
                                 copy: (URL, URL) throws -> Void = { try FileManager.default.copyItem(at: $0, to: $1) }) -> Bool {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: destination.path),
              let originalSize = verifiedExportMediaSize(at: source, expectedHash: nil),
              let original = sha256(fileURL: source), original.bytes == originalSize,
              expectedHash == nil || original.hex == expectedHash?.lowercased() else { return false }
        do {
            try copy(source, destination)
            if verifiedExportMediaSize(at: destination, expectedHash: original.hex) == originalSize {
                return true
            }
        } catch {
            // A partial staging file, if any, is not the source.
        }
        try? fm.removeItem(at: destination)
        return false
    }

    /// 校验解压产物与清单逐项一致：清单列的每个文件都在、
    /// 字节数与哈希都对；包内多出的文件（清单外）同样拒绝，
    /// 防夹带。manifest.json 本身不在 files 里（自指），
    /// 调用方把它的路径传进 allowedExtra。
    static func verify(
        manifest: Manifest,
        filesOnDisk: [String: URL],
        allowedExtra: Set<String> = [manifestFileName]
    ) -> VerifyFailure? {
        guard manifest.format == formatName else { return .unsupportedFormat }
        guard manifest.formatVersion <= formatVersion else {
            return .unsupportedVersion(manifest.formatVersion)
        }
        guard manifest.encryption == "none" else { return .encryptedUnsupported }
        var listed = Set<String>()
        for record in manifest.files {
            // 路径穿越与绝对路径一律拒绝（包不可信）。
            guard !record.path.isEmpty,
                  !record.path.hasPrefix("/"),
                  !record.path.split(separator: "/").contains("..")
            else { return .unexpectedFile(record.path) }
            guard listed.insert(record.path).inserted else {
                return .unexpectedFile(record.path)
            }
            guard let url = filesOnDisk[record.path] else {
                return .missingFile(record.path)
            }
            guard let measured = sha256(fileURL: url) else {
                return .missingFile(record.path)
            }
            guard measured.bytes == record.bytes else {
                return .sizeMismatch(record.path)
            }
            guard measured.hex == record.sha256.lowercased() else {
                return .hashMismatch(record.path)
            }
        }
        for path in filesOnDisk.keys where !listed.contains(path) && !allowedExtra.contains(path) {
            return .unexpectedFile(path)
        }
        return nil
    }

    // MARK: - 真备份 v1 STORED 容量契约

    /// 元数据仍需 JSON 解码，不能跟随流式媒体无限增大。data.json
    /// 保留原单文件上限；manifest 生成路径短，64 MiB 足够经典 ZIP
    /// 的全部条目。两端共用这些界限，不能导出后才发现无法恢复。
    static let maxManifestBytes = 64 * 1024 * 1024
    static let maxDataBytes = 256 * 1024 * 1024
    private static let maxClassicZipBytes = Int64(UInt32.max)
    private static let maxClassicZipEntries = Int(UInt16.max) - 1
    private static let storedFlags: UInt16 = 0x0800

    struct NativeCapacity: Equatable {
        let localBytes: Int64
        let centralBytes: Int64
        let payloadBytes: Int64
        let entryCount: Int
        var archiveBytes: Int64 { localBytes + centralBytes + 22 }
    }

    /// 与 writeZip 的经典 ZIP 本地头/中央目录精确对账，不将
    /// 第三方解压预算套到本机合法视频。路径与摘要也必须成套。
    static func nativeCapacity(manifest: Manifest, manifestBytes: Int) -> NativeCapacity? {
        guard manifest.format == formatName,
              manifest.formatVersion > 0, manifest.formatVersion <= formatVersion,
              manifest.encryption == "none",
              manifestBytes > 0, manifestBytes <= maxManifestBytes,
              manifest.files.count < maxClassicZipEntries
        else { return nil }
        let manifestNameBytes = Int64(manifestFileName.utf8.count)
        var local = Int64(30) + manifestNameBytes + Int64(manifestBytes)
        var central = Int64(46) + manifestNameBytes
        var payload = Int64(manifestBytes)
        var names = Set([manifestFileName])
        for file in manifest.files {
            let nameBytes = Int64(file.path.utf8.count)
            let components = file.path.split(separator: "/", omittingEmptySubsequences: false)
            guard nameBytes > 0, nameBytes <= Int64(UInt16.max),
                  !file.path.contains("\\"),
                  !components.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
                  names.insert(file.path).inserted,
                  file.bytes >= 0, file.bytes <= maxClassicZipBytes,
                  file.path != dataFileName || file.bytes <= Int64(maxDataBytes),
                  file.sha256.utf8.count == 64,
                  file.sha256.utf8.allSatisfy({
                      (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
                  })
            else { return nil }
            local += 30 + nameBytes + file.bytes
            central += 46 + nameBytes
            payload += file.bytes
            guard local <= maxClassicZipBytes, central <= maxClassicZipBytes else { return nil }
        }
        guard names.contains(dataFileName) else { return nil }
        return NativeCapacity(localBytes: local, centralBytes: central,
                              payloadBytes: payload, entryCount: names.count)
    }

    struct NativeEntry {
        let path: String
        let bodyOffset: Int
        let bytes: Int
    }

    struct NativeArchivePlan {
        let capacity: NativeCapacity
        let entries: [NativeEntry]
    }

    /// 文件扩展名或自称 manifest 不是信任凭据。仅接受现有导出器
    /// 的无压缩经典 ZIP 布局：本地头/中央目录一致、物理区间连续
    /// 无重叠、精确覆盖清单、无尾部夹带。解包输出量不超过输入
    /// 文件自身大小；伪造尺寸/重复指向同一条目/DEFLATE 均无法
    /// 越过第三方预算。真正恢复仍由 verify 校验所有文件 SHA-256。
    static func nativeArchivePlan(
        archiveBytes: Int, read: (Int, Int) -> Data?
    ) -> NativeArchivePlan? {
        func exact(_ offset: Int, _ count: Int) -> Data? {
            guard offset >= 0, count >= 0, offset <= archiveBytes,
                  count <= archiveBytes - offset,
                  let data = read(offset, count), data.count == count else { return nil }
            return data
        }
        func u16(_ data: Data, _ offset: Int) -> Int {
            let start = data.startIndex + offset
            return Int(data[start]) | (Int(data[start + 1]) << 8)
        }
        func u32(_ data: Data, _ offset: Int) -> Int {
            u16(data, offset) | (u16(data, offset + 2) << 16)
        }
        guard archiveBytes >= 22, let end = exact(archiveBytes - 22, 22),
              u32(end, 0) == 0x06054B50, u16(end, 4) == 0, u16(end, 6) == 0,
              u16(end, 8) == u16(end, 10), u16(end, 20) == 0
        else { return nil }
        let count = u16(end, 10)
        let centralBytes = u32(end, 12)
        let centralStart = u32(end, 16)
        guard count >= 2, count <= maxClassicZipEntries,
              centralStart + centralBytes == archiveBytes - 22,
              let first = exact(0, 30), u32(first, 0) == 0x04034B50,
              u16(first, 6) == Int(storedFlags), u16(first, 8) == 0,
              u16(first, 28) == 0,
              u32(first, 18) == u32(first, 22),
              u32(first, 22) > 0, u32(first, 22) <= maxManifestBytes,
              let name = exact(30, u16(first, 26)),
              name == Data(manifestFileName.utf8),
              let manifestData = exact(30 + name.count, u32(first, 22)),
              let manifest = decodeManifest(manifestData),
              let capacity = nativeCapacity(manifest: manifest, manifestBytes: manifestData.count),
              capacity.archiveBytes == Int64(archiveBytes),
              capacity.localBytes == Int64(centralStart),
              capacity.centralBytes == Int64(centralBytes),
              capacity.entryCount == count
        else { return nil }

        // nativeCapacity 已拒绝清单重复键及 manifest 自指。
        var sizes = Dictionary(uniqueKeysWithValues: manifest.files.map { ($0.path, Int($0.bytes)) })
        sizes[manifestFileName] = manifestData.count
        var local = 0
        var central = centralStart
        var entries: [NativeEntry] = []
        for _ in 0..<count {
            guard local < centralStart, central < archiveBytes - 22,
                  let c = exact(central, 46), u32(c, 0) == 0x02014B50,
                  u16(c, 8) == Int(storedFlags), u16(c, 10) == 0,
                  u32(c, 20) == u32(c, 24), u16(c, 30) == 0,
                  u16(c, 32) == 0, u16(c, 34) == 0,
                  u32(c, 42) == local,
                  let header = exact(local, 30), u32(header, 0) == 0x04034B50,
                  u16(header, 6) == Int(storedFlags), u16(header, 8) == 0,
                  u32(header, 14) == u32(c, 16),
                  u32(header, 18) == u32(c, 20), u32(header, 22) == u32(c, 24),
                  u16(header, 26) == u16(c, 28), u16(header, 28) == 0,
                  let localName = exact(local + 30, u16(header, 26)),
                  let centralName = exact(central + 46, u16(c, 28)),
                  localName == centralName,
                  let path = String(data: localName, encoding: .utf8),
                  let bytes = sizes.removeValue(forKey: path), bytes == u32(c, 24)
            else { return nil }
            let body = local + 30 + localName.count
            guard body <= centralStart, bytes <= centralStart - body else { return nil }
            entries.append(NativeEntry(path: path, bodyOffset: body, bytes: bytes))
            local = body + bytes
            central += 46 + localName.count
        }
        guard local == centralStart, central == archiveBytes - 22,
              sizes.isEmpty else { return nil }
        return NativeArchivePlan(capacity: capacity, entries: entries)
    }

    /// 只执行已通过物理布局校验的计划，临时文件名不用包内路径；
    /// 逐块写盘，磁盘不足/读取截断立即失败。调用方统一清理目录，
    /// 不将部分产物交给恢复。
    static func extractNativeArchive(
        plan: NativeArchivePlan, to directory: URL, availableBytes: Int64?,
        read: (Int, Int) -> Data?
    ) -> [String: URL]? {
        if let availableBytes, availableBytes < plan.capacity.payloadBytes { return nil }
        var files: [String: URL] = [:]
        for (index, entry) in plan.entries.enumerated() {
            let url = directory.appendingPathComponent("entry-\(index)")
            guard FileManager.default.createFile(atPath: url.path, contents: nil),
                  let output = try? FileHandle(forWritingTo: url) else { return nil }
            var cursor = 0
            var ok = true
            while cursor < entry.bytes && ok {
                autoreleasepool {
                    let count = min(1024 * 1024, entry.bytes - cursor)
                    guard let data = read(entry.bodyOffset + cursor, count), data.count == count else {
                        ok = false
                        return
                    }
                    do {
                        try output.write(contentsOf: data)
                        cursor += count
                    } catch {
                        ok = false
                    }
                }
            }
            do { try output.close() } catch { ok = false }
            guard ok, cursor == entry.bytes else { return nil }
            files[entry.path] = url
        }
        return files
    }

    // MARK: - 最小 zip 写出（STORED，流式；与 Markdown 导出同口径）

    enum ZipSource {
        case data(Data)
        case file(URL)
    }

    /// 本地头＋中央目录＋结束记录，文件名标 UTF-8。逐文件先
    /// 流式算 CRC＋大小再流式写出；条目或单文件超非 ZIP64
    /// 上限返回 false，调用方删半成品报失败，不出截断坏包。
    static func writeZip(files: [(name: String, source: ZipSource)], to zipURL: URL) -> Bool {
        guard files.count <= maxClassicZipEntries else { return false }
        guard FileManager.default.createFile(atPath: zipURL.path, contents: nil),
              let out = try? FileHandle(forWritingTo: zipURL) else { return false }
        defer { try? out.close() }
        var central: [(name: Data, crc: UInt32, size: UInt32, offset: UInt32)] = []
        let (dosTime, dosDate) = dosDateTime(Date())
        var offset: UInt64 = 0
        func write(_ data: Data) -> Bool {
            do {
                try out.write(contentsOf: data)
                offset += UInt64(data.count)
                return true
            } catch {
                return false
            }
        }
        for file in files {
            guard let nameData = file.name.data(using: .utf8),
                  offset <= UInt64(UInt32.max) else { return false }
            let entryOffset = UInt32(offset)
            let crc: UInt32
            let size: UInt64
            switch file.source {
            case .data(let data):
                crc = crc32(data)
                size = UInt64(data.count)
            case .file(let fileURL):
                guard let measured = crc32(fileURL: fileURL) else { return false }
                crc = measured.crc
                size = measured.size
            }
            guard size <= UInt64(UInt32.max) else { return false }
            var header = Data()
            header.append(contentsOf: [0x50, 0x4B, 0x03, 0x04])
            header.appendBackupZipUInt16(20)
            header.appendBackupZipUInt16(storedFlags)
            header.appendBackupZipUInt16(0)
            header.appendBackupZipUInt16(dosTime)
            header.appendBackupZipUInt16(dosDate)
            header.appendBackupZipUInt32(crc)
            header.appendBackupZipUInt32(UInt32(size))
            header.appendBackupZipUInt32(UInt32(size))
            header.appendBackupZipUInt16(UInt16(nameData.count))
            header.appendBackupZipUInt16(0)
            header.append(nameData)
            guard write(header) else { return false }
            switch file.source {
            case .data(let data):
                guard write(data) else { return false }
            case .file(let fileURL):
                guard let input = try? FileHandle(forReadingFrom: fileURL) else { return false }
                var written: UInt64 = 0
                var ok = true
                var done = false
                while !done {
                    // 每块一个 autoreleasepool（R3 审计 18-M01）：
                    // 大文件逐块读写的临时 Data 不攒到整包结束。
                    autoreleasepool {
                        let chunk = input.readData(ofLength: 1024 * 1024)
                        if chunk.isEmpty {
                            done = true
                        } else if !write(chunk) {
                            ok = false
                            done = true
                        } else {
                            written += UInt64(chunk.count)
                        }
                    }
                }
                try? input.close()
                guard ok, written == size else { return false }
            }
            central.append((name: nameData, crc: crc, size: UInt32(size), offset: entryOffset))
        }
        guard offset <= UInt64(UInt32.max) else { return false }
        let centralOffset = UInt32(offset)
        for entry in central {
            var record = Data()
            record.append(contentsOf: [0x50, 0x4B, 0x01, 0x02])
            record.appendBackupZipUInt16(20)
            record.appendBackupZipUInt16(20)
            record.appendBackupZipUInt16(storedFlags)
            record.appendBackupZipUInt16(0)
            record.appendBackupZipUInt16(dosTime)
            record.appendBackupZipUInt16(dosDate)
            record.appendBackupZipUInt32(entry.crc)
            record.appendBackupZipUInt32(entry.size)
            record.appendBackupZipUInt32(entry.size)
            record.appendBackupZipUInt16(UInt16(entry.name.count))
            record.appendBackupZipUInt16(0)
            record.appendBackupZipUInt16(0)
            record.appendBackupZipUInt16(0)
            record.appendBackupZipUInt16(0)
            record.appendBackupZipUInt32(0)
            record.appendBackupZipUInt32(entry.offset)
            record.append(entry.name)
            guard write(record) else { return false }
        }
        let centralSize = UInt64(offset) - UInt64(centralOffset)
        guard centralSize <= UInt64(UInt32.max) else { return false }
        var end = Data()
        end.append(contentsOf: [0x50, 0x4B, 0x05, 0x06])
        end.appendBackupZipUInt16(0)
        end.appendBackupZipUInt16(0)
        end.appendBackupZipUInt16(UInt16(central.count))
        end.appendBackupZipUInt16(UInt16(central.count))
        end.appendBackupZipUInt32(UInt32(centralSize))
        end.appendBackupZipUInt32(centralOffset)
        end.appendBackupZipUInt16(0)
        return write(end)
    }

    private static let crcTable: [UInt32] = {
        (0..<256).map { i in
            var c = UInt32(i)
            for _ in 0..<8 {
                c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
            }
            return c
        }
    }()

    private static func crc32Update(_ crc: UInt32, bytes: UnsafeRawBufferPointer) -> UInt32 {
        var value = crc
        for byte in bytes {
            let index = Int((value ^ UInt32(byte)) & 0xFF)
            value = crcTable[index] ^ (value >> 8)
        }
        return value
    }

    private static func crc32(_ data: Data) -> UInt32 {
        let crc = data.withUnsafeBytes { crc32Update(0xFFFFFFFF, bytes: $0) }
        return crc ^ 0xFFFFFFFF
    }

    private static func crc32(fileURL: URL) -> (crc: UInt32, size: UInt64)? {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return nil }
        defer { try? handle.close() }
        var crc: UInt32 = 0xFFFFFFFF
        var size: UInt64 = 0
        var done = false
        while !done {
            autoreleasepool {
                let chunk = handle.readData(ofLength: 1024 * 1024)
                if chunk.isEmpty {
                    done = true
                } else {
                    crc = chunk.withUnsafeBytes { crc32Update(crc, bytes: $0) }
                    size += UInt64(chunk.count)
                }
            }
        }
        return (crc ^ 0xFFFFFFFF, size)
    }

    private static func dosDateTime(_ date: Date) -> (time: UInt16, date: UInt16) {
        let components = Calendar(identifier: .gregorian).dateComponents(
            [.year, .month, .day, .hour, .minute, .second], from: date)
        let year = max(1980, components.year ?? 1980)
        let dosDate = UInt16(((year - 1980) << 9) | ((components.month ?? 1) << 5) | (components.day ?? 1))
        let dosTime = UInt16(((components.hour ?? 0) << 11) | ((components.minute ?? 0) << 5) | ((components.second ?? 0) / 2))
        return (dosTime, dosDate)
    }
}

private extension Data {
    mutating func appendBackupZipUInt16(_ value: UInt16) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
    }

    mutating func appendBackupZipUInt32(_ value: UInt32) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
        append(UInt8((value >> 16) & 0xFF))
        append(UInt8((value >> 24) & 0xFF))
    }
}

// Counts 容缺解码：旧包清单缺后来新增的计数字段（如 attachments）
// 时按 0 解，不整包拒绝；合成 Decodable 不用默认值，缺键即抛，
// 故手写。放 extension 保住 memberwise 构造器。
extension BearyBackupPackage.Counts {
    private enum CodingKeys: String, CodingKey {
        case diaries, mediaFiles, comments, snapshots, books, bookmarks
        case drafts, trash, templates, settings, attachments
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        diaries = try container.decodeIfPresent(Int.self, forKey: .diaries) ?? 0
        mediaFiles = try container.decodeIfPresent(Int.self, forKey: .mediaFiles) ?? 0
        comments = try container.decodeIfPresent(Int.self, forKey: .comments) ?? 0
        snapshots = try container.decodeIfPresent(Int.self, forKey: .snapshots) ?? 0
        books = try container.decodeIfPresent(Int.self, forKey: .books) ?? 0
        bookmarks = try container.decodeIfPresent(Int.self, forKey: .bookmarks) ?? 0
        drafts = try container.decodeIfPresent(Int.self, forKey: .drafts) ?? 0
        trash = try container.decodeIfPresent(Int.self, forKey: .trash) ?? 0
        templates = try container.decodeIfPresent(Int.self, forKey: .templates) ?? 0
        settings = try container.decodeIfPresent(Int.self, forKey: .settings) ?? 0
        attachments = try container.decodeIfPresent(Int.self, forKey: .attachments) ?? 0
    }
}
