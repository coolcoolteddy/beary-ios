import Foundation
import UIKit

/// Markdown 导出：本地日记 → 每篇一个 .md 文件＋图片 → zip → 分享。
/// 只读本地落盘（BearyDiaryBookStore.localEntries），不走登录、不走服务端；
/// 未登录也能导（游客读 -1 号桶）。JSON 导出（设置里“导出我的数据”）不动。
/// 视频日记 v1 不导出（只导文字＋图片）；编辑器不加 Markdown 功能。
enum BearyMarkdownExport {

    enum ExportError: Error {
        case empty
        case buildFailed
    }

    /// 导出结果：zip URL＋完整度（缺图数、未包含视频的篇数），
    /// 调用方须把不完整说清，备份场景不静默缺失。
    struct ExportReport {
        var zipURL: URL
        var missingImages: Int
        var videosNotIncluded: Int
    }

    /// 导出全部本地日记，打成一个 zip；完成时在主线程回调结果报告。
    /// 图片逐张经 BearyImageLoader 取原图（内存→磁盘→网络），失败的图跳过、
    /// 正文里不留它的引用并计入 missingImages；图片全失败也不影响正文导出。
    static func exportAll(accountId: Int, completion: @escaping (Result<ExportReport, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            // 暗格篇不进导出（2026-12-09 暗格）：导出是整库打包，暗格内容不得混进去。
            let entries = BearyDiaryBookStore.localEntries(accountId: accountId).filter { !$0.isArchived }
            guard !entries.isEmpty else {
                DispatchQueue.main.async { completion(.failure(ExportError.empty)) }
                return
            }
            Builder(entries: entries).run { result in
                DispatchQueue.main.async { completion(result) }
            }
        }
    }

    /// 本次导出会包含的上锁篇数（与 exportAll 同一过滤口径：暗格排除、
    /// 上锁包含）。调用方据此在导出前走 Face ID 并明说篇数，导出不得
    /// 绕过上锁。同步读盘，调用方须在后台队列调。
    static func lockedCount(accountId: Int) -> Int {
        BearyDiaryBookStore.localEntries(accountId: accountId)
            .filter { !$0.isArchived && $0.isFaceLocked }.count
    }

    /// 一次导出的构建状态机：图片下载（异步）→ 写 .md → 打包 → 清暂存。
    /// 图片先落暂存盘再读回打包，不常驻内存；.md 只在内存里拼。
    private final class Builder {
        let entries: [Entry]
        let stagingDir: URL
        let imagesDir: URL
        /// 串行队列：图片写盘、计数、map 与收尾全走这里，不另加锁。
        let ioQueue = DispatchQueue(label: "beary.markdown-export.io")
        var imageFileByKey: [String: String] = [:]
        var imageCounter = 0
        var requestedImageKeys: Set<String> = []

        init(entries: [Entry]) {
            self.entries = entries
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
                "beary-markdown-" + UUID().uuidString, isDirectory: true)
            stagingDir = dir
            imagesDir = dir.appendingPathComponent("images", isDirectory: true)
        }

        func run(completion: @escaping (Result<ExportReport, Error>) -> Void) {
            do {
                try FileManager.default.createDirectory(at: imagesDir, withIntermediateDirectories: true)
            } catch {
                completion(.failure(ExportError.buildFailed))
                return
            }
            var keys: [String] = []
            var seen = Set<String>()
            for entry in entries {
                for key in entry.images ?? [] where !key.isEmpty && seen.insert(key).inserted {
                    keys.append(key)
                }
            }
            requestedImageKeys = Set(keys)
            let group = DispatchGroup()
            for key in keys {
                guard let url = BearyImageURLs.imageURL(key: key, thumb: false) else { continue }
                group.enter()
                // 回调持有 self 直至收尾跑完，不存在中途释放导致 completion 丢包。
                BearyImageLoader.shared.loadImageData(url: url) { result in
                    self.ioQueue.async {
                        if case .success(let data) = result {
                            self.imageCounter += 1
                            let name = String(format: "%03d.%@", self.imageCounter, Self.fileExtension(forImageKey: key))
                            let fileURL = self.imagesDir.appendingPathComponent(name)
                            if (try? data.write(to: fileURL, options: .atomic)) != nil {
                                self.imageFileByKey[key] = "images/" + name
                            }
                        }
                        group.leave()
                    }
                }
            }
            group.notify(queue: ioQueue) {
                completion(self.finish())
            }
        }

        /// 收尾（ioQueue 上跑）：先读回图片验可读，再拼 .md、打包、清暂存。
        /// 读盘失败的图片从引用表里剔掉，.md 里不留断链。
        private func finish() -> Result<ExportReport, Error> {
            var files: [(name: String, data: Data)] = []
            var availableImageFileByKey: [String: String] = [:]
            for (key, relativePath) in imageFileByKey {
                let fileURL = stagingDir.appendingPathComponent(relativePath)
                guard let data = try? Data(contentsOf: fileURL) else { continue }
                availableImageFileByKey[key] = relativePath
                files.append((name: relativePath, data: data))
            }
            let dateTimeFormatter = DateFormatter()
            dateTimeFormatter.locale = Locale(identifier: "en_US_POSIX")
            dateTimeFormatter.dateFormat = "yyyy-MM-dd HH:mm"
            let dayFormatter = DateFormatter()
            dayFormatter.locale = Locale(identifier: "en_US_POSIX")
            dayFormatter.dateFormat = "yyyy-MM-dd"
            var usedNames = Set<String>()
            for entry in entries {
                let date = Self.entryDate(entry)
                dateTimeFormatter.timeZone = entry.diaryTimeZone
                dayFormatter.timeZone = entry.diaryTimeZone
                let dayString = dayFormatter.string(from: date)
                let title = convertInlineTokens(in: entry.title ?? "", entry: entry, imageFileByKey: availableImageFileByKey)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                var baseName = dayString
                if !title.isEmpty {
                    baseName += "-" + Self.sanitizedFileNameComponent(title)
                } else if let id = entry.id, !id.isEmpty {
                    baseName += "-" + String(id.prefix(8))
                }
                var fileName = baseName + ".md"
                var suffix = 2
                while usedNames.contains(fileName) {
                    fileName = baseName + "-\(suffix).md"
                    suffix += 1
                }
                usedNames.insert(fileName)
                let text = markdownDocument(for: entry, date: date, title: title,
                                            dateTimeFormatter: dateTimeFormatter,
                                            imageFileByKey: availableImageFileByKey)
                guard let data = text.data(using: .utf8) else {
                    cleanup()
                    return .failure(ExportError.buildFailed)
                }
                files.append((name: fileName, data: data))
            }
            guard let zip = Self.zip(files: files) else {
                cleanup()
                return .failure(ExportError.buildFailed)
            }
            let zipURL = Self.zipFileURL()
            do {
                try zip.write(to: zipURL, options: .atomic)
            } catch {
                cleanup()
                return .failure(ExportError.buildFailed)
            }
            cleanup()
            let missingImages = requestedImageKeys.subtracting(availableImageFileByKey.keys).count
            let videosNotIncluded = entries.filter { !($0.videoKey ?? "").isEmpty }.count
            return .success(ExportReport(
                zipURL: zipURL, missingImages: missingImages,
                videosNotIncluded: videosNotIncluded))
        }

        private func cleanup() {
            try? FileManager.default.removeItem(at: stagingDir)
        }

        /// 一篇的 .md 全文：标题、日期、正文、图片、标签五段，空段不留空行。
        private func markdownDocument(for entry: Entry, date: Date, title: String,
                                      dateTimeFormatter: DateFormatter,
                                      imageFileByKey: [String: String]) -> String {
            dateTimeFormatter.timeZone = entry.diaryTimeZone
            let dateLine = dateTimeFormatter.string(from: date)
            var blocks: [String] = []
            blocks.append("# " + (title.isEmpty ? dateLine : title))
            if !title.isEmpty {
                blocks.append(dateLine)
            }
            let body = convertInlineTokens(in: entry.content ?? "", entry: entry, imageFileByKey: imageFileByKey)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !body.isEmpty {
                blocks.append(body)
            }
            let photoRefs = (entry.images ?? []).compactMap { imageFileByKey[$0] }.map { "![](\($0))" }
            if !photoRefs.isEmpty {
                blocks.append(photoRefs.joined(separator: "\n"))
            }
            let tagLine = (entry.tags ?? []).filter { !$0.isEmpty }.map { "#\($0)" }.joined(separator: " ")
            if !tagLine.isEmpty {
                blocks.append(tagLine)
            }
            return blocks.joined(separator: "\n\n") + "\n"
        }

        /// 正文／标题里的记号转可读文字：[mood:key] → key 本身（40 只内置表情的
        /// key 就是英文名，如 happy）；[gif:rand] → 对应图片的引用，没对应的
        /// 记号留“自定义表情”占位，不留记号原文、不丢内容。末尾手打残段去掉。
        private func convertInlineTokens(in text: String, entry: Entry,
                                         imageFileByKey: [String: String]) -> String {
            var result = text
            if let regex = try? NSRegularExpression(pattern: "\\[gif:([a-z0-9]+)\\]") {
                let matches = regex.matches(in: result, range: NSRange(result.startIndex..., in: result))
                for match in matches.reversed() {
                    guard let randRange = Range(match.range(at: 1), in: result),
                          let fullRange = Range(match.range, in: result) else { continue }
                    let rand = String(result[randRange])
                    let replacement: String
                    if let key = (entry.images ?? []).first(where: { $0.contains("_" + rand + ".") }),
                       let file = imageFileByKey[key] {
                        replacement = "![](\(file))"
                    } else {
                        replacement = NSLocalizedString("settings.markdown_export.custom_emote", comment: "")
                    }
                    result.replaceSubrange(fullRange, with: replacement)
                }
            }
            result = result.replacingOccurrences(of: "\\[mood:([a-z]+)\\]", with: "$1", options: .regularExpression)
            return BearyText.stripTrailingPartialInlineToken(result)
        }

        private static func entryDate(_ entry: Entry) -> Date {
            let ms = entry.createdAt ?? entry.publishAt ?? Int(Date().timeIntervalSince1970 * 1000)
            return Date(timeIntervalSince1970: TimeInterval(ms) / 1000)
        }

        /// 标题进文件名：禁掉路径分隔符与非法字符，超长截断；空标题由调用方补 id。
        private static func sanitizedFileNameComponent(_ title: String) -> String {
            var result = title
            for separator in ["/", "\\", ":", "*", "?", "\"", "<", ">", "|"] {
                result = result.replacingOccurrences(of: separator, with: "-")
            }
            result = result.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            result = result.trimmingCharacters(in: .whitespacesAndNewlines)
            if result.count > 60 {
                result = String(result.prefix(60))
            }
            return result
        }

        private static func fileExtension(forImageKey key: String) -> String {
            let ext = (key as NSString).pathExtension.lowercased()
            switch ext {
            case "jpg", "jpeg", "png", "gif", "heic", "webp":
                return ext
            default:
                return "jpg"
            }
        }

        /// zip 文件名：beary-导出-YYYY-MM-DD-HHmmss-<uuid8>.zip（时间戳＋uuid
        /// 后缀防同名覆盖，沿用 JSON 导出的做法；文案走本地化，英文为 agent 译法）。
        private static func zipFileURL() -> URL {
            let stampFormatter = DateFormatter()
            stampFormatter.locale = Locale(identifier: "en_US_POSIX")
            stampFormatter.dateFormat = "yyyy-MM-dd-HHmmss"
            let stamp = stampFormatter.string(from: Date()) + "-" + String(UUID().uuidString.prefix(8))
            let name = String(format: NSLocalizedString("settings.markdown_export.file_name", comment: ""), stamp)
            return FileManager.default.temporaryDirectory.appendingPathComponent(name)
        }

        // MARK: - 最小 zip 写出（STORED 不压缩）

        /// 只有标准库可用时的最小 zip：本地头＋中央目录＋结束记录，文件名一律
        /// 标 UTF-8（bit 11），中文文件名不乱码；条目超上限返回 nil。
        private static func zip(files: [(name: String, data: Data)]) -> Data? {
            guard files.count < 65535 else { return nil }
            var out = Data()
            var central: [(name: Data, crc: UInt32, size: UInt32, offset: UInt32, time: UInt16, date: UInt16)] = []
            let (dosTime, dosDate) = dosDateTime(Date())
            for file in files {
                guard let nameData = file.name.data(using: .utf8) else { return nil }
                let crc = crc32(file.data)
                let offset = UInt32(out.count)
                out.append(contentsOf: [0x50, 0x4B, 0x03, 0x04])
                out.appendZipUInt16(20)
                out.appendZipUInt16(0x0800)
                out.appendZipUInt16(0)
                out.appendZipUInt16(dosTime)
                out.appendZipUInt16(dosDate)
                out.appendZipUInt32(crc)
                out.appendZipUInt32(UInt32(file.data.count))
                out.appendZipUInt32(UInt32(file.data.count))
                out.appendZipUInt16(UInt16(nameData.count))
                out.appendZipUInt16(0)
                out.append(nameData)
                out.append(file.data)
                central.append((name: nameData, crc: crc, size: UInt32(file.data.count),
                                offset: offset, time: dosTime, date: dosDate))
            }
            let centralOffset = UInt32(out.count)
            for entry in central {
                out.append(contentsOf: [0x50, 0x4B, 0x01, 0x02])
                out.appendZipUInt16(20)
                out.appendZipUInt16(20)
                out.appendZipUInt16(0x0800)
                out.appendZipUInt16(0)
                out.appendZipUInt16(entry.time)
                out.appendZipUInt16(entry.date)
                out.appendZipUInt32(entry.crc)
                out.appendZipUInt32(entry.size)
                out.appendZipUInt32(entry.size)
                out.appendZipUInt16(UInt16(entry.name.count))
                out.appendZipUInt16(0)
                out.appendZipUInt16(0)
                out.appendZipUInt16(0)
                out.appendZipUInt16(0)
                out.appendZipUInt32(0)
                out.appendZipUInt32(entry.offset)
                out.append(entry.name)
            }
            let centralSize = UInt32(out.count) - centralOffset
            out.append(contentsOf: [0x50, 0x4B, 0x05, 0x06])
            out.appendZipUInt16(0)
            out.appendZipUInt16(0)
            out.appendZipUInt16(UInt16(central.count))
            out.appendZipUInt16(UInt16(central.count))
            out.appendZipUInt32(centralSize)
            out.appendZipUInt32(centralOffset)
            out.appendZipUInt16(0)
            return out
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

        private static func crc32(_ data: Data) -> UInt32 {
            var crc: UInt32 = 0xFFFFFFFF
            for byte in data {
                let index = Int((crc ^ UInt32(byte)) & 0xFF)
                crc = crcTable[index] ^ (crc >> 8)
            }
            return crc ^ 0xFFFFFFFF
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
}

private extension Data {
    mutating func appendZipUInt16(_ value: UInt16) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
    }

    mutating func appendZipUInt32(_ value: UInt32) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
        append(UInt8((value >> 16) & 0xFF))
        append(UInt8((value >> 24) & 0xFF))
    }
}
