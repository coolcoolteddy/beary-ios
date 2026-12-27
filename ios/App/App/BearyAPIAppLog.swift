import Foundation
import UIKit

// O-2 拆分：反馈日志（BearyAppLog）（自 BearyAPI.swift 纯搬移，零行为变化）

// MARK: - 反馈日志（2026-10-28 反馈 v3，路线 A：不做后端，走邮件附件）

/// Shared authorization for persistent diagnostic records. Every queued
/// writer carries the epoch from the event, not a fresh permission at write
/// time. The UI may revoke immediately, but acknowledges a setting only
/// after all already-admitted, bounded writes have completed.
final class BearyDiagnosticRecordingGate {
    typealias Ticket = UInt64
    static let defaultsKey = "beary_diag_enabled"
    static let settingDidChange = Notification.Name("bearyDiagnosticRecordingSettingDidChange")
    static let shared = BearyDiagnosticRecordingGate(
        enabled: (UserDefaults.standard.object(forKey: defaultsKey) as? Bool ?? true),
        persist: { enabled in
            UserDefaults.standard.set(enabled, forKey: defaultsKey)
            return (UserDefaults.standard.object(forKey: defaultsKey) as? Bool ?? true)
        })

    private let stateLock = NSLock()
    private let activeWrites = DispatchGroup()
    private let settingQueue: DispatchQueue
    private var enabled: Bool
    private var pending = false
    private var epoch: Ticket = 0
    private let persist: (Bool) -> Bool

    /// The injected persistence callback returns the actual stored setting.
    init(enabled: Bool,
         settingQueue: DispatchQueue = DispatchQueue(label: "beary.diagnostics.setting", qos: .utility),
         persist: @escaping (Bool) -> Bool) {
        self.enabled = enabled
        self.settingQueue = settingQueue
        self.persist = persist
    }

    var settingState: (enabled: Bool, changing: Bool) {
        stateLock.lock()
        defer { stateLock.unlock() }
        return (enabled, pending)
    }

    var committedEnabled: Bool { settingState.enabled }

    private func notifySettingChange() {
        DispatchQueue.main.async {
            BearyBroadcast.post(name: Self.settingDidChange, object: self)
        }
    }

    func capture() -> Ticket? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return enabled && !pending ? epoch : nil
    }

    func isCurrent(_ ticket: Ticket) -> Bool {
        capture() == ticket
    }

    /// Admit under the state lock, then write on the caller's existing I/O
    /// queue without holding any gate lock. The setting drain includes every
    /// admitted write, but does not serialize independent log files.
    @discardableResult
    func withWrite(_ ticket: Ticket, _ body: () -> Void) -> Bool {
        stateLock.lock()
        guard enabled, !pending, epoch == ticket else {
            stateLock.unlock()
            return false
        }
        activeWrites.enter()
        stateLock.unlock()
        defer { activeWrites.leave() }
        body()
        return true
    }

    /// Invalidate old queued events immediately, before draining any active
    /// write. Completion reports the resulting value on settingQueue, never
    /// blocks the main thread on file I/O. A failed change also gets a new epoch.
    @discardableResult
    func setEnabled(_ value: Bool, completion: @escaping (Bool) -> Void) -> Bool {
        stateLock.lock()
        guard !pending else {
            stateLock.unlock()
            return false
        }
        pending = true
        epoch &+= 1
        stateLock.unlock()
        notifySettingChange()
        // No new admissions until this transition resolves; notify is a
        // drain, not a wait, and never holds stateLock over I/O.
        activeWrites.notify(queue: settingQueue) {
            let actual = self.persist(value)
            self.stateLock.lock()
            self.enabled = actual
            self.pending = false
            self.stateLock.unlock()
            self.notifySettingChange()
            completion(actual)
        }
        return true
    }
}

/// App 通用日志：反馈页日志包（zip）的日志来源。只记事件名与 API 方法 /
/// 路径 / 状态码，绝不记用户内容——调用方只能传固定事件名，禁止把正文、
/// 标题、邮箱、token、会话值、错误描述原文拼进事件；API 日志只记 path（不记
/// query、不记 body、不记 header），query 里可能含搜索词等用户输入。
/// 文件 beary-app.log 写 Documents 目录，上限 1MB，超了截旧留新（保留后
/// 512KB、从首个换行处起）；不进设备备份（与 DiagFile 同口径）。
/// 与 DiagFile 走同一记录开关；关闭只停止新落盘，不删除原日志。
/// 反馈包仍走用户主动确认与现有脱敏管线。
/// 原始文件不进反馈包：路径里有条目 / 账号 id 与 handle，2026-12-20 起
/// 反馈包只带 sanitizedTail 的脱敏尾巴（见下），原始日志只留本机。
/// 部署目标 iOS 15.0、Swift 5.0：只用闭包回调，不用 async/await，不用 if-let 简写。
enum BearyAppLog {
    static let fileName = "beary-app.log"
    static let maxBytes = 1_048_576
    private static let keepBytes = 524_288
    private static let queue = DispatchQueue(label: "beary.applog.io", qos: .utility)
    private static var writesSinceTrim = 0
    /// 仅 queue 上使用，串行故安全（DateFormatter 非线程安全，不可跨队列共用）。
    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    static var url: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(fileName)
    }

    /// 固定事件名日志（如 "app launch"、"feedback mail sent"）。
    static func event(_ name: String) {
        let gate = BearyDiagnosticRecordingGate.shared
        guard let ticket = gate.capture() else { return }
        let now = Date()
        queue.async {
            gate.withWrite(ticket) {
                appendLine("\(timeFormatter.string(from: now)) \(name)\n")
                writesSinceTrim += 1
                if writesSinceTrim >= 50 {
                    writesSinceTrim = 0
                    trimIfNeeded()
                }
            }
        }
    }

    /// API 调用日志：只记方法 + path + 状态码（path 本身不含 query，见 perform）。
    static func api(method: String, path: String, status: Int) {
        event("api \(method) \(path) -> \(status)")
    }

    /// 供 zip 打包读取：调用方须在后台队列调用（同步读文件，不上主线程）。
    static func readData() -> Data? {
        return try? Data(contentsOf: url)
    }

    // MARK: - 反馈包脱敏尾巴（2026-12-21：包里没日志，用户反馈无从查）

    /// 脱敏尾巴上限：最近 500 行。够覆盖一次问题前后的接口往返，
    /// 包体积仍小；原始文件上限 1MB 不变。
    static let sanitizedTailMaxLines = 500

    /// 路径字面量白名单：现行全部接口路径的固定段（BearyAPI* 实查）。
    /// 不在表里的段一律换 {id}——条目 / 账号 id、handle、文件名都落这里。
    /// 新增接口时新固定段没进表只会显示 {id}，不泄漏，补表即可。
    private static let knownPathSegments: Set<String> = [
        "api", "account", "apple-login", "google-login", "login-password",
        "me", "passkey", "delete", "list", "login", "login-options",
        "register", "register-options", "plus-testflight-claim", "send-code",
        "settings", "verify", "beary", "books", "assign", "drafts",
        "entries", "archive", "notes", "pin", "unarchive", "unpin",
        "events", "images", "upload", "legal", "logout", "mcp-commands",
        "result", "mcp-inbox", "ack",
        "search", "tags", "trash", "restore", "mcp", "calls", "keys",
    ]

    /// 读原始日志尾巴并逐行脱敏，供反馈包打包。同步读盘，调用方须在
    /// 后台队列；经 queue.sync 排在在途写入之后，刚记的事件不漏。
    /// 无日志返回 nil。返回行数供 diagnostics.txt 明示。
    static func sanitizedTail() -> (data: Data, lineCount: Int)? {
        let raw = queue.sync { try? Data(contentsOf: url) }
        guard let raw = raw, let text = String(data: raw, encoding: .utf8) else {
            return nil
        }
        let lines = sanitizedLines(from: text)
        guard !lines.isEmpty else { return nil }
        let body = lines.joined(separator: "\n") + "\n"
        return (Data(body.utf8), lines.count)
    }

    /// 纯函数脱敏（单测覆盖）：取最近 sanitizedTailMaxLines 行非空行。
    static func sanitizedLines(from text: String) -> [String] {
        let all = text.split(separator: "\n", omittingEmptySubsequences: true)
        return all.suffix(sanitizedTailMaxLines).map { sanitizedLine(String($0)) }
    }

    /// 单行脱敏。行格式「yyyy-MM-dd HH:mm:ss 事件」；时间戳原样保留
    /// （定位问题时序要用），事件部分按 api 行 / 普通事件分别处理。
    /// 认不出时间戳的行整行只留 {line}，不猜、不透传。
    static func sanitizedLine(_ line: String) -> String {
        let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard parts.count == 3, isTimestamp(date: parts[0], time: parts[1]) else {
            return "{line}"
        }
        return "\(parts[0]) \(parts[1]) \(sanitizedEvent(String(parts[2])))"
    }

    private static func isTimestamp(date: Substring, time: Substring) -> Bool {
        let d = date.split(separator: "-")
        let t = time.split(separator: ":")
        guard d.count == 3, t.count == 3 else { return false }
        return (d + t).allSatisfy { !$0.isEmpty && $0.allSatisfy { $0.isNumber } }
    }

    private static func sanitizedEvent(_ event: String) -> String {
        let tokens = event.split(separator: " ").map(String.init)
        // api 行：api 方法 路径 -> 状态码。方法与状态码是固定词 / 数字，
        // 路径逐段过白名单；形状对不上就退回普通事件脱敏。
        if tokens.count == 5, tokens[0] == "api", tokens[3] == "->",
           tokens[1].allSatisfy({ $0.isLetter && $0.isUppercase }),
           tokens[4].allSatisfy({ $0.isNumber }) {
            return "api \(tokens[1]) \(sanitizedPath(tokens[2])) -> \(tokens[4])"
        }
        return tokens.map(sanitizedToken).joined(separator: " ")
    }

    private static func sanitizedPath(_ path: String) -> String {
        // path 本不含 query，仍先截掉 ? 之后，防将来调用方误传。
        let bare = path.split(separator: "?", maxSplits: 1).first.map(String.init) ?? path
        let segments = bare.split(separator: "/", omittingEmptySubsequences: true)
        let mapped = segments.map { knownPathSegments.contains(String($0)) ? String($0) : "{id}" }
        return "/" + mapped.joined(separator: "/")
    }

    /// 普通事件 token：固定事件名是小写字母 / 连字符词，原样保留；
    /// key=value 只留 key（userId=123 → userId={value}）；其余含数字、
    /// 下划线、@、/、. 等的 token 一律换 {x}，id / handle / 路径不透传。
    private static func sanitizedToken(_ token: String) -> String {
        if let eq = token.firstIndex(of: "=") {
            let key = token[..<eq]
            if !key.isEmpty, key.allSatisfy({ $0.isLetter }) {
                return "\(key)={value}"
            }
            return "{x}"
        }
        if !token.isEmpty, token.allSatisfy({ ($0.isLetter && $0.isLowercase) || $0 == "-" }) {
            return token
        }
        return "{x}"
    }

    /// 备份排除标记本进程是否已补（仅 queue 上读写）：首写补一次
    /// 覆盖旧版无标记文件即可，不必每写都 setResourceValues；
    /// 新建与 trim 原子重写后仍各自补，标记不丢。
    private static var didExcludeFromBackup = false

    /// 返回是否补上：失败时调用方不置 didExcludeFromBackup，
    /// 下次写重试，不因一次瞬时失败本进程内永久进备份。
    @discardableResult
    private static func excludeFromBackup(_ u: URL) -> Bool {
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutable = u
        do {
            try mutable.setResourceValues(values)
            return true
        } catch {
            return false
        }
    }

    /// 调用方须在 queue 上（见 event）。
    private static func appendLine(_ line: String) {
        guard let data = line.data(using: .utf8) else { return }
        let u = url
        if FileManager.default.fileExists(atPath: u.path) {
            if let handle = try? FileHandle(forWritingTo: u) {
                handle.seekToEndOfFile()
                handle.write(data)
                try? handle.close()
            }
            if !didExcludeFromBackup {
                didExcludeFromBackup = excludeFromBackup(u)
            }
        } else {
            try? data.writeAtomically(to: u)
            didExcludeFromBackup = excludeFromBackup(u)
        }
    }

    /// 调用方须在 queue 上（见 event）：超上限时保留后 512KB，从首个换行处起。
    private static func trimIfNeeded() {
        let u = url
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: u.path),
              let size = attrs[.size] as? NSNumber, size.intValue > maxBytes else { return }
        guard let data = try? Data(contentsOf: u) else { return }
        let tail = data.suffix(keepBytes)
        if let newlineIndex = tail.firstIndex(of: UInt8(ascii: "\n")) {
            let trimmed = tail[tail.index(after: newlineIndex)...]
            try? Data(trimmed).writeAtomically(to: u)
        } else {
            try? Data(tail).writeAtomically(to: u)
        }
        // atomic 重写会丢资源标记，重写后补回备份排除。
        didExcludeFromBackup = excludeFromBackup(u)
    }
}
