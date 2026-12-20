import UIKit

// O-2 拆分：时间线月历快照落盘（自 BearyTimelineViewController.swift 纯搬移，零行为变化）

/// r17-C1 月历快照落盘：按「账号 + 北京时间年月」存服务端月历响应原样
/// （days 日计数 + monthTotal + streak，streak 是服务端算的、本地不重算）。
/// 目录：Application Support / beary_calendar_snapshot_<uid>/，文件 <YYYY-MM>.json。
/// 存在即「该月已确认」（days 为空/全 0 就是确认当月为空），缺失/损坏才是
/// 「这个月没缓存」——圆点层用 calendarCache 有无区分，落盘层用文件有无区分。
/// 退出/401 清理走 SessionManager.purgeLocalSnapshotsForCurrentAccount。
enum BearyCalendarSnapshotStore {
    static let directoryPrefix = "beary_calendar_snapshot"

    private static let ioQueue = DispatchQueue(label: "beary.calendarSnapshot.io", qos: .utility)
    /// 审计 22 项同款代次（见 BearyTimelineCache）：purge 推进代次、删除进
    /// ioQueue；purge 前排队的写被弃写、读改发 nil。另有 SessionManager 的
    /// 会话代次（load completion 处验），两者各司其职：本地代次拦 purge
    /// 前的旧任务，会话代次拦跨会话（登出/切号/401）的旧回包。
    private static let generationLock = NSLock()
    private static var generations: [String: UInt64] = [:]

    private static func generation(for bucket: String) -> UInt64 {
        generationLock.lock()
        defer { generationLock.unlock() }
        return generations[bucket] ?? 0
    }

    private static func bumpGeneration(for bucket: String) {
        generationLock.lock()
        generations[bucket, default: 0] += 1
        generationLock.unlock()
    }

    /// 快照体：服务端响应原样 + 落盘时的北京日（跨日恢复时 streak 作废的依据）
    /// + 落盘时间戳。
    struct Snapshot: Codable {
        var savedAt: TimeInterval
        var savedDayKey: String
        var response: BearyCalendarMonthResponse
    }

    private static func fileURL(accountId: Int, monthKey: String) -> URL? {
        guard let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        return dir.appendingPathComponent("\(directoryPrefix)_\(accountId)").appendingPathComponent("\(monthKey).json")
    }

    /// 读盘（异步，ioQueue 上读 + 解码，主线程回包）：文件缺失/损坏发 nil；
    /// 回包前验两道——本地 purge 代次（期间 purge 过即 nil）与调用方传入的
    /// 会话代次（SessionManager.currentSessionGeneration，期间登出/切号/
    /// 401 即 nil）。
    static func load(accountId: Int, monthKey: String, sessionGeneration: Int, completion: @escaping (Snapshot?) -> Void) {
        let bucket = "\(accountId)"
        let capturedLocal = generation(for: bucket)
        ioQueue.async {
            var result: Snapshot?
            if let url = fileURL(accountId: accountId, monthKey: monthKey),
               let data = try? Data(contentsOf: url),
               let snap = try? JSONDecoder().decode(Snapshot.self, from: data) {
                result = snap
            }
            if capturedLocal != generation(for: bucket) { result = nil }
            let captured = result
            DispatchQueue.main.async {
                // 会话代次是真凭据：读盘期间登出/切号/401 都会 +1，旧回包一律丢弃。
                guard SessionManager.shared.currentUser?.id == accountId,
                      SessionManager.shared.currentSessionGeneration == sessionGeneration else {
                    completion(nil)
                    return
                }
                completion(captured)
            }
        }
    }

    /// 写盘（异步，不卡主线程）：编码/建目录/原子写任一步失败记一条日志
    /// （调用方在 fetch 成功处调，失败不影响内存态，下次成功再写）。
    /// purge 前已排队的写被代次屏障弃写。
    static func save(accountId: Int, monthKey: String, response: BearyCalendarMonthResponse) {
        let bucket = "\(accountId)"
        let capturedLocal = generation(for: bucket)
        let dayKey = BearyBeijingDay.todayComponents().map { BearyBeijingDay.dayKey(year: $0.year, month: $0.month, day: $0.day) } ?? ""
        let snap = Snapshot(savedAt: Date().timeIntervalSince1970, savedDayKey: dayKey, response: response)
        ioQueue.async {
            guard capturedLocal == generation(for: bucket) else { return }
            guard let url = fileURL(accountId: accountId, monthKey: monthKey),
                  let data = try? JSONEncoder().encode(snap) else {
                BearyLog.debug(tag: "BearyCalendarSnapshot", "encode failed month=%@", monthKey)
                return
            }
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
                // 月历快照可重拉，不进设备备份；目录与文件都设，不假设继承。
                FileManager.excludeFromBackup(url.deletingLastPathComponent())
                FileManager.excludeFromBackup(url)
            } catch {
                BearyLog.debug(tag: "BearyCalendarSnapshot", "write failed month=%@ error=%@", monthKey, error as NSError)
            }
        }
    }

    /// 退出/401 清理：只删传入账号的桶，不碰其他账号；删除进 ioQueue，
    /// 代次屏障先弃写 purge 前排队的读写。
    static func purge(accountId: Int) {
        let bucket = "\(accountId)"
        bumpGeneration(for: bucket)
        ioQueue.async {
            guard let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.appendingPathComponent("\(directoryPrefix)_\(accountId)", isDirectory: true) else { return }
            try? FileManager.default.removeItem(at: dir)
        }
    }
}
