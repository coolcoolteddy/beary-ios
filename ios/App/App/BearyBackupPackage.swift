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
        /// 留话条数（不含撤回墓碑）。旧包清单无此键，容缺解 0。
        var pastSelf: Int = 0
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

    // MARK: - 最小 zip 写出（STORED，流式；与 Markdown 导出同口径）

    enum ZipSource {
        case data(Data)
        case file(URL)
    }

    /// 本地头＋中央目录＋结束记录，文件名标 UTF-8。逐文件先
    /// 流式算 CRC＋大小再流式写出；条目或单文件超非 ZIP64
    /// 上限返回 false，调用方删半成品报失败，不出截断坏包。
    static func writeZip(files: [(name: String, source: ZipSource)], to zipURL: URL) -> Bool {
        guard files.count < 65535 else { return false }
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
            header.appendBackupZipUInt16(0x0800)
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
            record.appendBackupZipUInt16(0x0800)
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

// Counts 容缺解码：旧包清单缺后来新增的计数字段（如 pastSelf）
// 时按 0 解，不整包拒绝；合成 Decodable 不用默认值，缺键即抛，
// 故手写。放 extension 保住 memberwise 构造器。
extension BearyBackupPackage.Counts {
    private enum CodingKeys: String, CodingKey {
        case diaries, mediaFiles, comments, snapshots, books, bookmarks
        case drafts, trash, templates, pastSelf, settings, attachments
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
        pastSelf = try container.decodeIfPresent(Int.self, forKey: .pastSelf) ?? 0
        settings = try container.decodeIfPresent(Int.self, forKey: .settings) ?? 0
        attachments = try container.decodeIfPresent(Int.self, forKey: .attachments) ?? 0
    }
}
