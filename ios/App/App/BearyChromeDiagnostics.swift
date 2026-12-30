import UIKit

// O-2 拆分：诊断埋点（自 SceneDelegate.swift 纯搬移，零行为变化）

// 诊断埋点（81 包起）：定位“点加号后整个 App 全卡住”的主线程卡死位置。
// 只记日志不改业务逻辑；用户无 Mac 看不到 NSLog 控制台，改走文件埋点。
// 文件 Documents/beary-diag.log，每行 "HH:mm:ss.SSS stage"，只保留最后 200 行。
// 94 包起诊断常驻：设置页通用分区“诊断日志”行点进专门页面看全部日志，
// 启动弹窗不再弹；写入改后台串行队列（见 mark），主线程只取时间戳并入队。
enum DiagFile {
    static let fileName = "beary-diag.log"
    static let maxLines = 200
    /// D2：诊断日志总开关（设置页通用分区“诊断日志”行上方）。
    /// 默认开（未存过值时为 true），保持现有行为不变；关时 DiagFile 不再写入。
    /// 与消息角标开关同款取值口径：object(forKey:) as? Bool ?? true。
    static let enabledDefaultsKey = BearyDiagnosticRecordingGate.defaultsKey
    static var isEnabled: Bool {
        BearyDiagnosticRecordingGate.shared.committedEnabled
    }
    static var url: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(fileName)
    }

    /// 94 包：写入改后台串行队列——主线程只取时间戳并入队，不再同步
    /// 开文件/全量读文件；appendLine/trimIfNeeded 只在 diagQueue 上跑。
    /// （81 包同步写是为卡死前落盘留证；整页编辑器已绕开 sheet 卡死路径，
    /// 诊断常驻后后台写是正确取舍；看门狗静默事件仍由后台循环记入。）
    private static let diagQueue = DispatchQueue(label: "beary.diag.io", qos: .utility)
    private static var writesSinceTrim = 0
    /// 仅 diagQueue 上使用，串行故安全（DateFormatter 非线程安全，不可跨队列共用）。
    private static let diagTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    static func mark(_ stage: String) {
        // D2：开关关闭时不写入；关着启动时也不启动看门狗（看门狗只写日志）。
        guard let ticket = BearyDiagnosticRecordingGate.shared.capture() else { return }
        ensureWatchdogStarted(ticket: ticket)
        enqueueLine(ticket: ticket, stage: stage, now: Date())
    }

    private static func enqueueLine(ticket: BearyDiagnosticRecordingGate.Ticket, stage: String,
                                    now: Date, silenceBeat: TimeInterval? = nil) {
        diagQueue.async {
            BearyDiagnosticRecordingGate.shared.withWrite(ticket) {
                let suffix = silenceBeat.map {
                    " since=" + diagTimeFormatter.string(from: Date(timeIntervalSince1970: $0))
                } ?? ""
                appendLine("\(diagTimeFormatter.string(from: now)) \(stage)\(suffix)\n")
                writesSinceTrim += 1
                if writesSinceTrim >= 50 {
                    writesSinceTrim = 0
                    trimIfNeeded()
                }
            }
        }
    }

    /// 备份排除标记本进程是否已补（仅 diagQueue 上读写）：旧版无标记
    /// 文件靠首写补一次即可，不必每写都 setResourceValues 改元数据；
    /// 新建文件与 trim 原子重写后仍各自补（见 appendLine else 与
    /// trimIfNeeded），标记不会因省掉重复补而丢失。
    private static var didExcludeFromBackup = false

    /// 文件追加（调用方须在 diagQueue 上）。
    /// Only called from enqueueLine under the shared write permit.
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

    /// D2：诊断日志不进 iCloud/设备备份（与草稿文件同款口径）。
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

    // 主线程心跳看门狗（86 包起，94 包起常驻供诊断页用）。
    // 低频口径（2026-12-19 Li 定，正式包耗电优先）：主线程 250ms Timer
    // （common modes，滑动时也不停，tolerance 50ms 让系统合并唤醒）只写
    // 时间戳、不碰 UI；后台线程每 250ms 查一次，心跳陈旧超 750ms 即记
    // watchdog-main-silent（附最后心跳时间戳），同一静默段 2 秒时再补记
    // 一次。阈值取 3 倍心跳间隔：正常心跳最陈旧约 250ms＋tolerance，
    // 750ms 不误报；真卡顿时最迟约 1 秒记下，仍抓得住秒级卡死，
    // 唤醒次数降为旧口径（50/100ms）的约 1/5 与 1/2.5。
    // 停止路径：开关变更后 Timer 与后台循环各自核旧票据自行退出，
    // watchdogStarted 复位，ensureWatchdogStarted 可重入（重开再起新一代）。
    // diagLock 只保护心跳/启动态等内存状态，不再罩文件 I/O（写全走 diagQueue）。
    static let diagLock = NSLock()
    private static var heartbeat: TimeInterval = 0
    private static var watchdogStarted = false
    /// 看门狗代次（diagLock 保护）：每次启动 +1；Timer 闭包与后台循环各持
    /// 自己启动时的代次，代次对不上即 stale 实例，自行退出且不碰当前态——
    /// 关开关后重开的瞬间，旧实例的退出动作不会误杀新实例。
    private static var watchdogGeneration = 0
    private static var watchdogTicket: BearyDiagnosticRecordingGate.Ticket?
    private static var heartbeatTimer: Timer?
    private static var silenceStart: TimeInterval?
    private static var silenceSupplementLogged = false

    private static func ensureWatchdogStarted(ticket: BearyDiagnosticRecordingGate.Ticket) {
        diagLock.lock()
        guard BearyDiagnosticRecordingGate.shared.isCurrent(ticket) else {
            diagLock.unlock()
            return
        }
        let already = watchdogStarted && watchdogTicket == ticket
        var generation = watchdogGeneration
        if !already {
            watchdogStarted = true
            watchdogTicket = ticket
            silenceStart = nil
            silenceSupplementLogged = false
            heartbeat = Date().timeIntervalSince1970
            watchdogGeneration += 1
            generation = watchdogGeneration
        }
        diagLock.unlock()
        guard !already else { return }
        let startTimer = {
            diagLock.lock()
            let current = generation == watchdogGeneration
                && BearyDiagnosticRecordingGate.shared.isCurrent(ticket)
            diagLock.unlock()
            guard current else { return }
            let timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { t in
                diagLock.lock()
                // 关闭路径：开关关了（或已被新一代看门狗取代），本 Timer 在主线程
                // 自行失效——Timer 必须在安装它的线程上 invalidate，后台线程做不安全，
                // 所以不在循环里跨线程停它，等它自己下一次 tick（≤250ms）时停。
                // 是当前代时把 watchdogStarted 复位，ensureWatchdogStarted 才能重开。
                if !BearyDiagnosticRecordingGate.shared.isCurrent(ticket) || generation != watchdogGeneration {
                    if generation == watchdogGeneration {
                        watchdogStarted = false
                        if heartbeatTimer === t { heartbeatTimer = nil }
                        silenceStart = nil
                        silenceSupplementLogged = false
                    }
                    diagLock.unlock()
                    t.invalidate()
                    return
                }
                heartbeat = Date().timeIntervalSince1970
                diagLock.unlock()
            }
            // tolerance 让系统把这次唤醒与邻近定时器合并，省电；心跳
            // 最迟晚 50ms，750ms 阈值已留足余量，不误报。
            diagLock.lock()
            let stillCurrent = generation == watchdogGeneration
                && BearyDiagnosticRecordingGate.shared.isCurrent(ticket)
            if stillCurrent { heartbeatTimer = timer }
            diagLock.unlock()
            guard stillCurrent else { timer.invalidate(); return }
            timer.tolerance = 0.05
            RunLoop.main.add(timer, forMode: .common)
        }
        if Thread.isMainThread {
            startTimer()
        } else {
            DispatchQueue.main.async(execute: startTimer)
        }
        DispatchQueue.global(qos: .background).async { watchdogLoop(generation: generation, ticket: ticket) }
    }

    private static func watchdogLoop(generation: Int, ticket: BearyDiagnosticRecordingGate.Ticket) {
        while true {
            Thread.sleep(forTimeInterval: 0.25)
            let now = Date().timeIntervalSince1970
            // 锁内只读/写内存状态，文件写一律入 diagQueue。
            diagLock.lock()
            // 关闭路径：开关关了（或已被新一代看门狗取代），本循环退出；
            // 是当前代时把 watchdogStarted 复位，ensureWatchdogStarted 才能重开。
            // 每次循环核对原始记录票据，关闭或重开均作废旧实例，
            // 关后 ≤250ms 内退出；Timer 侧同理自查（≤250ms），不跨线程 invalidate。
            if !BearyDiagnosticRecordingGate.shared.isCurrent(ticket) || generation != watchdogGeneration {
                if generation == watchdogGeneration {
                    watchdogStarted = false
                    silenceStart = nil
                    silenceSupplementLogged = false
                }
                diagLock.unlock()
                return
            }
            let beat = heartbeat
            var silenceBeat: TimeInterval? = nil
            var supplement = false
            if now - beat > 0.75 {
                if silenceStart == nil {
                    silenceStart = beat
                    silenceBeat = beat
                } else if !silenceSupplementLogged, now - (silenceStart ?? now) >= 2.0 {
                    silenceSupplementLogged = true
                    supplement = true
                }
            } else {
                silenceStart = nil
                silenceSupplementLogged = false
            }
            diagLock.unlock()
            if let beatValue = silenceBeat {
                enqueueLine(ticket: ticket, stage: "watchdog-main-silent", now: Date(), silenceBeat: beatValue)
            } else if supplement {
                enqueueLine(ticket: ticket, stage: "watchdog-main-silent still-silent 2s", now: Date())
            }
        }
    }

    /// 读日志（调用方须在 diagQueue 上；trim 与 linesAsync 共用）。
    private static func lines() -> [String] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.components(separatedBy: "\n").filter { !$0.isEmpty }
    }

    /// 节流裁剪（调用方须在 diagQueue 上）：每 50 次写入才检查一次，
    /// 不再每次 mark 全量读文件；超限才保留最后 maxLines 行。
    private static func trimIfNeeded() {
        // Called together with appendLine under the shared write permit.
        // atomic 重写会丢资源标记，重写后补回备份排除。
        let ls = lines()
        guard ls.count > maxLines + 20 else { return }
        let kept = ls.suffix(maxLines).joined(separator: "\n") + "\n"
        try? kept.write(to: url, atomically: true, encoding: .utf8)
        didExcludeFromBackup = excludeFromBackup(url)
    }

    /// 诊断页读日志：走写入队列读，回调回主线程（与写入串行，无撕裂）。
    static func linesAsync(completion: @escaping ([String]) -> Void) {
        diagQueue.async {
            let ls = lines()
            DispatchQueue.main.async { completion(ls) }
        }
    }

    /// FIFO with append, trim and reads. Later writes belong to the next log.
    static func clearAsync(completion: @escaping @MainActor @Sendable (Result<Void, Error>) -> Void) {
        DiagnosticClearFIFO.enqueue(on: diagQueue, remove: {
            try FileManager.default.removeItem(at: url)
        }, reset: {
            writesSinceTrim = 0
            didExcludeFromBackup = false
        }, completion: completion)
    }
}

enum DiagnosticClearFIFO {
    static func enqueue(on queue: DispatchQueue,
                        remove: @escaping @Sendable () throws -> Void,
                        reset: @escaping @Sendable () -> Void,
                        completion: @escaping @MainActor @Sendable (Result<Void, Error>) -> Void) {
        queue.async {
            let result: Result<Void, Error>
            do {
                try remove()
                result = .success(())
            } catch CocoaError.fileNoSuchFile {
                result = .success(())
            } catch {
                result = .failure(error)
            }
            if case .success = result { reset() }
            DispatchQueue.main.async { completion(result) }
        }
    }
}
