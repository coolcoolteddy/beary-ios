import UIKit

// O-2 拆分：个人页统计卡首屏磁盘缓存（自 BearyProfileViewController.swift 纯搬移，零行为变化）


// MARK: - 个人页统计卡首屏磁盘缓存（r17-C7，与 BearyProfileCache 同口径，不新增文件）
//
// 缓存最近一次完整语料算出的数字、年度分组与那年今日条目 ID（条目带正文，
// 冷开即可渲染）；只有确认到尾（末页不足 50）才覆盖，失败 / 部分语料
// （含末页游标缺失的截断语料）不写。按账号分桶，读取时校验账号 id 与会话代次
// （退出/401/换号后代次推进，旧快照弃用）；退出/401 时由 SessionManager 清桶。
// 「那年今天」按查看设备时区日期失效：快照存 deviceDate（.current），
// 冷开比对当日，跨日不贴旧日；跨 0 点停留本页时由跨日复核藏旧卡、重拉新语料。
// beijingDate 仍存（写作统计与跨日复核的北京口径）；旧快照无 deviceDate
// 时那年今天按 beijingDate 回退。
enum BearyProfileStatsCache {
    private static let filePrefix = "beary_profile_stats_cache_"

    struct Snapshot: Codable {
        var savedAt: TimeInterval
        var accountId: Int
        var sessionGeneration: Int
        /// 北京时间日期（yyyy-MM-dd，Asia/Shanghai）。
        var beijingDate: String
        /// 查看设备时区日期（yyyy-MM-dd，.current）；那年今日条目按它失效。
        /// Optional：旧快照无此字段时解码为 nil，按 beijingDate 回退。
        var deviceDate: String?
        var total: Int
        var totalChars: Int
        var bestSlotStartHour: Int?
        /// 写得最久的一段（天数）；旧快照无此字段时为 0。
        var longestStreakDays: Int = 0
        /// 最近四周的节奏（平均每周写几天）；旧快照无此字段时为 0。
        var rhythmDaysPerWeek: Double = 0
        /// 当前连续天数与本月篇数（2026-12-14 统计卡加项）；旧快照无此字段时为 0。
        var currentStreakDays: Int = 0
        var thisMonthCount: Int = 0
        var topMoodKey: String?
        var topWeatherKey: String?
        /// 年度分组：年份 → 当年篇数。
        var yearCounts: [String: Int]
        var thisDayYear: Int?
        /// 那年今日条目（最近一年，createdAt 降序；带 ID 与正文）。
        var thisDayEntries: [Entry]
        /// 热力图：按北京日计数（键与 BearyHeatmapView.counts 同款 dayKey）
        /// 与最早一篇时间戳；旧文件无此键时为空，热力图按旧口径不画。
        var dayCounts: [String: Int] = [:]
        var earliestMs: Int? = nil
    }

    private static func fileURL(bucket: String) -> URL? {
        guard let base = FileManager.appSupportDirectory else { return nil }
        return base.appendingPathComponent("\(filePrefix)\(bucket).json")
    }

    private static let ioQueue = DispatchQueue(label: "beary.profileStatsCache.io", qos: .utility)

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


    /// 读取：账号 id 与会话代次双重校验——任一不符即弃用，不递出旧号/旧会话快照。
    static func load(bucket: String, accountId: Int, sessionGeneration: Int, completion: @escaping (Snapshot?) -> Void) {
        let capturedGeneration = generation(for: bucket)
        ioQueue.async {
            var snap: Snapshot?
            if let url = fileURL(bucket: bucket), let data = try? Data(contentsOf: url) {
                let decoder = JSONDecoder()
                decoder.keyDecodingStrategy = .convertFromSnakeCase
                snap = try? decoder.decode(Snapshot.self, from: data)
            }
            let valid = snap?.accountId == accountId && snap?.sessionGeneration == sessionGeneration
            // 那年今日条目带正文直贴卡片：读盘时叠当前上锁／暗格态并
            // 滤掉，存下之后才上锁／进暗格的篇首帧不露（统计数字不动）。
            if valid, var loaded = snap {
                loaded.thisDayEntries = BearyDiaryLock.overlayLocalPrivacyState(loaded.thisDayEntries, accountId: accountId)
                    .filter { $0.isContentVisible }
                snap = loaded
            }
            let result = (capturedGeneration == generation(for: bucket) && valid) ? snap : nil
            DispatchQueue.main.async { completion(result) }
        }
    }

    static func save(bucket: String, snapshot: Snapshot) {
        let capturedGeneration = generation(for: bucket)
        ioQueue.async {
            guard capturedGeneration == generation(for: bucket) else { return }
            guard let url = fileURL(bucket: bucket) else { return }
            let encoder = JSONEncoder()
            encoder.keyEncodingStrategy = .convertToSnakeCase
            guard let data = try? encoder.encode(snapshot) else { return }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
            // 统计快照含那年今日正文、可重算，不进设备备份（每次写后重设）。
            FileManager.excludeFromBackup(url)
        }
    }

    static func purge(bucket: String) {
        bumpGeneration(for: bucket)
        ioQueue.async {
            guard let url = fileURL(bucket: bucket) else { return }
            try? FileManager.default.removeItem(at: url)
        }
    }
}
