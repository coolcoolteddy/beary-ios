import Foundation
import MetricKit
import UIKit

// MARK: - MetricKit 本地收集（专家 48 条第 8 条，2026-12-20 定版）
//
// 只收 crash / hang / launch 三类诊断，系统回递后按白名单字段重建为
// 本地 JSON，写 Application Support 下独立目录（不进任何同步目录、
// 排除备份），保留 14 天 / 20 份 / 合计 5MB 封顶轮转。本文件没有任何
// 网络代码：记录只在本机，用户在反馈页主动导出反馈包时才随包外发。
// MetricKit 无选择性订阅，指标 payload 与 cpu / disk 诊断一律丢弃不落盘。
// 诊断由系统隔天回递，刚发生的问题可能还没有记录，文案不承诺当场有诊断。
// 设置页「记录诊断日志」开关关闭时不写入（与 DiagFile 同一开关）。

final class BearyMetricKitCollector: NSObject, MXMetricManagerSubscriber {
    static let shared = BearyMetricKitCollector()

    static let maxAgeDays = 14
    static let maxFiles = 20
    static let maxTotalBytes = 5 * 1024 * 1024

    private let queue = DispatchQueue(label: "beary.metrickit.io", qos: .utility)
    private var started = false
    private let startLock = NSLock()

    /// 冷启动调用一次（SceneDelegate）。重复调用无副作用。
    static func start() {
        shared.startOnce()
    }

    private func startOnce() {
        startLock.lock()
        let already = started
        started = true
        startLock.unlock()
        guard !already else { return }
        MXMetricManager.shared.add(self)
        queue.async { Self.prune(now: Date()) }
    }

    // 指标 payload（电量 / 性能聚合等）不在收集范围，直接丢弃。
    func didReceive(_ payloads: [MXMetricPayload]) {}

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        // 开关关闭时不落盘；订阅保留，重开开关后下一次回递即可记录。
        guard let ticket = BearyDiagnosticRecordingGate.shared.capture() else { return }
        let records = payloads.flatMap { Self.records(from: $0) }
        guard !records.isEmpty else { return }
        queue.async {
            BearyDiagnosticRecordingGate.shared.withWrite(ticket) {
                Self.write(records: records, now: Date())
                Self.prune(now: Date())
            }
        }
    }

    // MARK: 白名单重建（不存原始 JSON，不带路径 / 标识 / 用户内容）

    private static func records(from payload: MXDiagnosticPayload) -> [[String: Any]] {
        let formatter = ISO8601DateFormatter()
        let begin = formatter.string(from: payload.timeStampBegin)
        let end = formatter.string(from: payload.timeStampEnd)
        var out: [[String: Any]] = []
        for crash in payload.crashDiagnostics ?? [] {
            var record: [String: Any] = [
                "type": "crash",
                "begin": begin,
                "end": end,
            ]
            if let value = crash.exceptionType { record["exceptionType"] = value.intValue }
            if let value = crash.exceptionCode { record["exceptionCode"] = value.intValue }
            if let value = crash.signal { record["signal"] = value.intValue }
            if let reason = crash.terminationReason {
                // terminationReason 是字符串（如 "Namespace SIGNAL, Code 0xb"），
                // 只解析留 namespace + code；原文其余部分与
                // virtualMemoryRegionInfo 可能含路径，一律不收。
                // namespace 只收字母数字下划线、code 只收十六进制，
                // 解析不出就不记这两项。
                let parts = reason.split(separator: ",", maxSplits: 1)
                if parts.count == 2 {
                    let ns = parts[0].trimmingCharacters(in: .whitespaces)
                    let code = parts[1].trimmingCharacters(in: .whitespaces)
                    if ns.hasPrefix("Namespace ") {
                        let name = String(ns.dropFirst("Namespace ".count))
                        if !name.isEmpty,
                           name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) {
                            record["terminationNamespace"] = name
                        }
                    }
                    if code.hasPrefix("Code ") {
                        let value = String(code.dropFirst("Code ".count))
                        if value.hasPrefix("0x"), value.count > 2,
                           value.dropFirst(2).allSatisfy({ $0.isHexDigit }) {
                            record["terminationCode"] = value
                        }
                    }
                }
            }
            if let tree = sanitizedCallStackTree(crash.callStackTree) {
                record["callStackTree"] = tree
            }
            out.append(record)
        }
        for hang in payload.hangDiagnostics ?? [] {
            var record: [String: Any] = [
                "type": "hang",
                "begin": begin,
                "end": end,
                "hangDurationSeconds": hang.hangDuration.converted(to: .seconds).value,
            ]
            if let tree = sanitizedCallStackTree(hang.callStackTree) {
                record["callStackTree"] = tree
            }
            out.append(record)
        }
        for launch in payload.appLaunchDiagnostics ?? [] {
            out.append([
                "type": "launch",
                "begin": begin,
                "end": end,
                "launchDurationSeconds": launch.launchDuration.converted(to: .seconds).value,
            ])
        }
        // cpuException / diskWriteException 不在收集范围，丢弃。
        return out
    }

    /// 调用栈只留符号化需要的字段（二进制名 / UUID / 偏移 / 地址 / 子帧），
    /// 其余键递归剔除。
    private static let callStackKeys: Set<String> = [
        "callStacks", "callStackRootFrames", "subFrames", "binaryName",
        "binaryUUID", "offsetIntoBinaryTextSegment", "address",
        "callStackPerThread", "sampleCount",
    ]

    private static func sanitizedCallStackTree(_ tree: MXCallStackTree) -> Any? {
        guard let object = try? JSONSerialization.jsonObject(with: tree.jsonRepresentation()) else {
            return nil
        }
        return sanitize(object)
    }

    private static func sanitize(_ value: Any) -> Any {
        if let dict = value as? [String: Any] {
            var out: [String: Any] = [:]
            for (key, element) in dict where callStackKeys.contains(key) {
                out[key] = sanitize(element)
            }
            return out
        }
        if let array = value as? [Any] {
            return array.map { sanitize($0) }
        }
        return value
    }

    // MARK: 本地存储（非同步、排除备份、封顶轮转）

    static var directoryURL: URL? {
        BearyPaths.appSupport?
            .appendingPathComponent("BearyMetricKitDiagnostics", isDirectory: true)
    }

    private static func ensureDirectory() -> URL? {
        guard let dir = directoryURL else { return nil }
        do {
            try FileManager.ensureDirectory(at: dir)
        } catch {
            return nil
        }
        excludeFromBackup(dir)
        return dir
    }

    private static func excludeFromBackup(_ url: URL) {
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutable = url
        try? mutable.setResourceValues(values)
    }

    private static func write(records: [[String: Any]], now: Date) {
        guard let dir = ensureDirectory() else { return }
        var data = try? JSONSerialization.data(withJSONObject: records, options: [.sortedKeys])
        if let current = data, current.count > maxTotalBytes {
            // 单份超封顶先去掉调用栈再试；仍超则整份不写，不突破 5MB。
            let stripped = records.map { record -> [String: Any] in
                var copy = record
                copy.removeValue(forKey: "callStackTree")
                return copy
            }
            data = try? JSONSerialization.data(withJSONObject: stripped, options: [.sortedKeys])
        }
        guard let finalData = data, finalData.count <= maxTotalBytes else { return }
        let stamp = Int(now.timeIntervalSince1970)
        let name = "metrickit-\(stamp)-\(UUID().uuidString.prefix(8)).json"
        let url = dir.appendingPathComponent(name)
        do {
            try finalData.writeAtomically(to: url)
            excludeFromBackup(url)
        } catch {
            return
        }
    }

    /// 轮转：超 14 天删、超 20 份删最旧、合计超 5MB 删最旧。
    /// 调用方须在 queue 上（start / 写入 / 导出前共用）。
    static func prune(now: Date) {
        guard let dir = directoryURL,
              let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else {
            return
        }
        var files: [(url: URL, date: Date, size: Int)] = []
        for name in names where name.hasPrefix("metrickit-") && name.hasSuffix(".json") {
            let url = dir.appendingPathComponent(name)
            let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
            let date = attrs?[.modificationDate] as? Date ?? .distantPast
            let size = (attrs?[.size] as? NSNumber)?.intValue ?? 0
            files.append((url, date, size))
        }
        let cutoff = now.addingTimeInterval(-Double(maxAgeDays) * 24 * 3600)
        files.sort { $0.date > $1.date }
        var keptCount = 0
        var keptBytes = 0
        for file in files {
            let expired = file.date < cutoff
            let overCount = keptCount >= maxFiles
            let overBytes = keptBytes + file.size > maxTotalBytes
            if expired || overCount || overBytes {
                try? FileManager.default.removeItem(at: file.url)
            } else {
                keptCount += 1
                keptBytes += file.size
            }
        }
    }

    /// 导出用：合并全部保留记录为一个 JSON 数组（旧到新）。
    /// 同步读盘，调用方须在后台队列。无记录返回 nil。
    static func exportData() -> Data? {
        // 与写入 / 轮转同队列串行，导出读到的清单不会被并发轮转删一半。
        return shared.queue.sync { exportDataLocked() }
    }

    private static func exportDataLocked() -> Data? {
        prune(now: Date())
        guard let dir = directoryURL,
              let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else {
            return nil
        }
        let sorted = names
            .filter { $0.hasPrefix("metrickit-") && $0.hasSuffix(".json") }
            .sorted()
        var merged: [Any] = []
        for name in sorted {
            let url = dir.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: url),
                  data.count <= maxTotalBytes,
                  let array = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else {
                continue
            }
            merged.append(contentsOf: array)
        }
        guard !merged.isEmpty else { return nil }
        return try? JSONSerialization.data(
            withJSONObject: merged,
            options: [.sortedKeys, .prettyPrinted]
        )
    }

    static func storedFileCount() -> Int {
        guard let dir = directoryURL,
              let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else {
            return 0
        }
        return names.filter { $0.hasPrefix("metrickit-") && $0.hasSuffix(".json") }.count
    }
}

// MARK: - 反馈包白名单组装（专家 48 条第 13 条，2026-12-20 定版）
//
// 不打包原始日志 / 数据库 / 照片：原始日志含条目 id、账号 id、API 路径
// 里的 id 与 handle、文件路径、对端标识等（全仓扫描实证），不可外发。
// 反馈包含白名单诊断文本（版本 / build、系统、机型类别、权益布尔、
// 篇数区间、诊断开关、日志行数）、脱敏 MetricKit 记录与脱敏应用日志
// 尾巴（BearyAppLog.sanitizedTail：路径段白名单、其余标识换占位符，
// 2026-12-21 补——此前包里只有诊断文本，用户反馈无从查）。
// 用户主动分享 / 发送时才生成临时 zip，流程结束即清理（cleanupZip）。

enum BearyFeedbackPackage {
    static let diagnosticsFileName = "diagnostics.txt"
    static let metricKitFileName = "metrickit.json"
    static let appLogFileName = "app-log.txt"

    /// 篇数只给区间，不给精确数；无完整性标记时 unknown，不猜。
    static func entryCountBucket(_ count: Int?) -> String {
        guard let count = count, count >= 0 else { return "unknown" }
        switch count {
        case 0: return "0"
        case 1...10: return "1-10"
        case 11...50: return "11-50"
        case 51...200: return "51-200"
        case 201...1000: return "201-1000"
        default: return "1000+"
        }
    }

    /// 白名单诊断文本。机型只给类别（iPhone / iPad），不给设备名与
    /// 精确型号；权益只给布尔；不含账号、邮箱、条目标识与任何正文。
    static func diagnosticsText(isPlus: Bool, entryCount: Int?, metricKitReports: Int,
                                diagnosticsEnabled: Bool, appLogLines: Int) -> String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown"
        let device = UIDevice.current
        let lines = [
            "app_version: \(version)",
            "build: \(build)",
            "system: \(device.systemName) \(device.systemVersion)",
            "device_category: \(device.model)",
            "plus: \(isPlus)",
            "entry_count_bucket: \(entryCountBucket(entryCount))",
            "metrickit_reports: \(metricKitReports)",
            // 诊断开关状态：metrickit_reports 为 0 时分清是关了开关、
            // 系统还没回递，还是真没发生过崩溃 / 卡顿。
            "diagnostics_enabled: \(diagnosticsEnabled)",
            "app_log_lines: \(appLogLines)",
        ]
        return lines.joined(separator: "\n") + "\n"
    }

    /// 普通反馈正文末尾的一行非敏感上下文（21-20261226-1）：与
    /// diagnostics.txt 同口径，只给版本+构建／系统／机型类别，
    /// 不带权益、篇数、标识符与日记内容；邮件与无邮箱分享共用。
    static func contextLine() -> String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown"
        let device = UIDevice.current
        return String(format: NSLocalizedString("feedback.context_line_format", comment: ""),
                      version, build, device.systemName, device.systemVersion, device.model)
    }

    /// 组装反馈包文件清单。同步读盘（完整性标记只读篇数、不解正文；
    /// MetricKit 只读本地记录），调用方须在后台队列。
    /// isPlus 由调用方在主线程定格传入。
    static func files(isPlus: Bool) -> [(name: String, data: Data)] {
        let entryCount = BearyEntrySyncStore
            .loadCompletion(accountId: BearyEntrySyncStore.localBucketAccountId)?
            .entryCount
        let metricKitData = BearyMetricKitCollector.exportData()
        let appLog = BearyAppLog.sanitizedTail()
        let text = diagnosticsText(
            isPlus: isPlus,
            entryCount: entryCount,
            metricKitReports: BearyMetricKitCollector.storedFileCount(),
            diagnosticsEnabled: DiagFile.isEnabled,
            appLogLines: appLog?.lineCount ?? 0
        )
        var files: [(name: String, data: Data)] = [
            (diagnosticsFileName, Data(text.utf8)),
        ]
        if let appLog = appLog {
            files.append((appLogFileName, appLog.data))
        }
        if let metricKitData = metricKitData {
            files.append((metricKitFileName, metricKitData))
        }
        return files
    }
}
