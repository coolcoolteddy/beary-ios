import UIKit

// O-2 拆分：单篇详情磁盘缓存 enum BearyDetailCache（自 BearyDetailViewController.swift 纯搬移，零行为变化）

// MARK: - 单篇详情磁盘缓存（与原首页缓存同口径）
///
/// 看过单篇的正文按账号分桶、按篇分文件；id 直达（搜索/消息/深链/引用卡）
/// 网络拉不到时先显这份旧正文。占位/拉黑态不写盘；进详情的可见性门仍由
/// routeFetchedEntry 把关（仅好友篇离线直达时仍重验互关、失败落占位）。
/// 退出/401 时由 SessionManager 清桶。
/// 每桶另有一份浏览时间索引（beary_detail_cache_<bucket>.index.json，
/// 键为 entryKey、值为 lastViewedAt）：判限只读索引，不再全量解码快照；
/// 索引缺失的旧文件才回落解码一次。
enum BearyDetailCache {
    private static let filePrefix = "beary_detail_cache_"

    struct Snapshot: Codable {
        /// 保留字段：旧文件只有它；新写盘时与 confirmedAt 同值（旧读者仍可读到确认时间）。
        var savedAt: TimeInterval
        /// 上次服务端确认（后台补齐／重试成功时刷新；浏览不刷新）。
        /// 旧文件缺失时回落 savedAt。
        var confirmedAt: TimeInterval? = nil
        /// 上次浏览（进页只刷新它；清理按它挑最久未看的快照）。
        /// 旧文件缺失时回落 savedAt。
        var lastViewedAt: TimeInterval? = nil
        var entry: Entry

        /// 有效确认时间（旧文件 confirmedAt 缺失时取 savedAt）。
        var effectiveConfirmedAt: TimeInterval { confirmedAt ?? savedAt }
        /// 有效上次浏览（旧文件 lastViewedAt 缺失时取 savedAt）。
        var effectiveLastViewedAt: TimeInterval { lastViewedAt ?? savedAt }
    }

    /// 桶：登录账号 id，未登录记 local 桶（未登录看过的公开篇也能离线再看）。
    static func bucket() -> String {
        if let uid = SessionManager.shared.currentUser?.id { return "\(uid)" }
        return "local"
    }

    private static func safeEntryId(_ id: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        return id.unicodeScalars.map { allowed.contains($0) ? String($0) : "_" }.joined()
    }

    private static func fileURL(bucket: String, entryId: String) -> URL? {
        guard let base = FileManager.appSupportDirectory else { return nil }
        return base.appendingPathComponent("\(filePrefix)\(bucket)_\(safeEntryId(entryId)).json")
    }

    /// 浏览时间索引：每桶一份，键为 entryKey、值为 lastViewedAt。
    /// 判限只读它，不再逐文件解码快照。
    private static func indexURL(bucket: String) -> URL? {
        guard let base = FileManager.appSupportDirectory else { return nil }
        return base.appendingPathComponent("\(filePrefix)\(bucket).index.json")
    }

    /// 从快照文件名取 entryKey（safeEntryId 后的部分，去掉 .json 后缀）；
    /// 名字不合格式（索引文件本身等）返回 nil。
    private static func entryKey(fromFileName name: String, bucket: String) -> String? {
        let prefix = "\(filePrefix)\(bucket)_"
        guard name.hasPrefix(prefix), name.hasSuffix(".json") else { return nil }
        let key = name.dropFirst(prefix.count).dropLast(".json".count)
        return key.isEmpty ? nil : String(key)
    }

    /// 读索引（ioQueue 内同步用；缺失或损坏即空表，不抛）。
    private static func loadIndex(bucket: String) -> [String: TimeInterval] {
        guard let url = indexURL(bucket: bucket),
              let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: TimeInterval].self, from: data)) ?? [:]
    }

    /// 写索引（ioQueue 内同步用；编码失败即跳过，不抛）。
    private static func saveIndex(_ index: [String: TimeInterval], bucket: String) {
        guard let url = indexURL(bucket: bucket),
              let data = try? JSONEncoder().encode(index) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
        // 详情缓存含正文副本、可由本地归档重建，不进设备备份（每次写后重设）。
        FileManager.excludeFromBackup(url)
    }

    private static let ioQueue = DispatchQueue(label: "beary.detailCache.io", qos: .utility)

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

    static func load(bucket: String, entryId: String, completion: @escaping (Snapshot?) -> Void) {
        let capturedGeneration = generation(for: bucket)
        ioQueue.async {
            var snap: Snapshot?
            if let url = fileURL(bucket: bucket, entryId: entryId), let data = try? Data(contentsOf: url) {
                let decoder = JSONDecoder()
                decoder.keyDecodingStrategy = .convertFromSnakeCase
                snap = try? decoder.decode(Snapshot.self, from: data)
            }
            // 快照旧副本叠当前上锁／暗格态：开页验锁本就查日文件，
            // 叠回后详情页的暗格切后台关页与菜单锁态也不吃过期标记。
            if var loaded = snap {
                let accountId = Int(bucket) ?? SessionManager.localAccountId
                if let overlaid = BearyDiaryLock.overlayLocalPrivacyState([loaded.entry], accountId: accountId).first {
                    loaded.entry = overlaid
                }
                snap = loaded
            }
            let result = capturedGeneration == generation(for: bucket) ? snap : nil
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// 只写内容态：占位/无 id 的篇不写盘。
    /// 确认态写盘（后台补齐／重试成功时调）：刷新确认时间与正文；上次浏览
    /// 原样保留（后台补齐未必是用户在看，浏览时间只由 markViewed 刷新）。
    static func save(bucket: String, entry: Entry) {
        guard let entryId = entry.id, !entryId.isEmpty, entry.placeholder != true else { return }
        let capturedGeneration = generation(for: bucket)
        ioQueue.async {
            guard capturedGeneration == generation(for: bucket) else { return }
            guard let url = fileURL(bucket: bucket, entryId: entryId) else { return }
            let now = Date().timeIntervalSince1970
            let lastViewed = loadSnapshot(at: url)?.effectiveLastViewedAt ?? now
            let snap = Snapshot(savedAt: now, confirmedAt: now, lastViewedAt: lastViewed, entry: entry)
            writeSnapshot(snap, to: url)
            var index = loadIndex(bucket: bucket)
            index[safeEntryId(entryId)] = lastViewed
            saveIndex(index, bucket: bucket)
            enforceLimits(bucket: bucket)
        }
    }

    /// 浏览记次（进页时调）：只刷新上次浏览，确认时间与正文一字不动；
    /// 无快照时才建一份（首看即确认时间，之后再看只动 lastViewedAt）。
    static func markViewed(bucket: String, entry: Entry) {
        guard let entryId = entry.id, !entryId.isEmpty, entry.placeholder != true else { return }
        let capturedGeneration = generation(for: bucket)
        ioQueue.async {
            guard capturedGeneration == generation(for: bucket) else { return }
            guard let url = fileURL(bucket: bucket, entryId: entryId) else { return }
            let now = Date().timeIntervalSince1970
            var isNew = false
            if var existing = loadSnapshot(at: url) {
                existing.lastViewedAt = now
                writeSnapshot(existing, to: url)
            } else {
                let snap = Snapshot(savedAt: now, confirmedAt: now, lastViewedAt: now, entry: entry)
                writeSnapshot(snap, to: url)
                isNew = true
            }
            var index = loadIndex(bucket: bucket)
            index[safeEntryId(entryId)] = now
            saveIndex(index, bucket: bucket)
            if isNew {
                enforceLimits(bucket: bucket)
            }
        }
    }

    /// 读盘解码（ioQueue 内同步用；失败即 nil，不抛）。
    private static func loadSnapshot(at url: URL) -> Snapshot? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try? decoder.decode(Snapshot.self, from: data)
    }

    /// 编码写盘（ioQueue 内同步用）。
    private static func writeSnapshot(_ snap: Snapshot, to url: URL) {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        guard let data = try? encoder.encode(snap) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
        // 详情缓存含正文副本、可由本地归档重建，不进设备备份（每次写后重设）。
        FileManager.excludeFromBackup(url)
    }

    /// 单账号桶上限：200 篇／20MB；超限先清最久未看的快照（按
    /// lastViewedAt 升序删，直到计数与体积都回落到上限内）。
    static let maxSnapshotsPerBucket = 200
    static let maxSnapshotBytesPerBucket = 20 * 1024 * 1024

    /// 桶内清理（只在 ioQueue 内调用，与 save/markViewed 同队列串行）。
    /// 判限只读浏览时间索引：索引缺失的旧文件才回落解码一次（解出的值顺手
    /// 回填索引，下次不再解码），再回落文件修改时间；淘汰后把已删键与已
    /// 不存在文件的键从索引里清掉并写回。删除失败不扣账：字节与条数只按
    /// 实际删掉的算（㉗）。
    private static func enforceLimits(bucket: String) {
        guard let base = FileManager.appSupportDirectory else { return }
        let prefix = "\(filePrefix)\(bucket)_"
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: base.path) else { return }
        var index = loadIndex(bucket: bucket)
        var files: [(url: URL, key: String, size: Int, lastViewed: TimeInterval)] = []
        var totalBytes = 0
        var indexDirty = false
        for name in names where name.hasPrefix(prefix) {
            guard let key = entryKey(fromFileName: name, bucket: bucket) else { continue }
            let url = base.appendingPathComponent(name)
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
            let size = (attributes?[.size] as? NSNumber)?.intValue ?? 0
            let lastViewed: TimeInterval
            if let known = index[key] {
                lastViewed = known
            } else {
                lastViewed = loadSnapshot(at: url)?.effectiveLastViewedAt
                    ?? (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
                index[key] = lastViewed
                indexDirty = true
            }
            files.append((url: url, key: key, size: size, lastViewed: lastViewed))
            totalBytes += size
        }
        guard files.count > maxSnapshotsPerBucket || totalBytes > maxSnapshotBytesPerBucket else {
            if indexDirty { saveIndex(index, bucket: bucket) }
            return
        }
        files.sort { $0.lastViewed < $1.lastViewed }
        var remainingCount = files.count
        var cursor = 0
        while (remainingCount > maxSnapshotsPerBucket || totalBytes > maxSnapshotBytesPerBucket) && cursor < files.count {
            let victim = files[cursor]
            do {
                try FileManager.default.removeItem(at: victim.url)
                totalBytes -= victim.size
                remainingCount -= 1
                index.removeValue(forKey: victim.key)
            } catch {
                // 删除失败：账目不动，只跳过该文件继续往后删（㉗）。
            }
            cursor += 1
        }
        // 索引只保留仍在盘上的文件：删掉已不存在文件的过期键。
        let liveKeys = Set(files.map { $0.key })
        let staleKeys = index.keys.filter { !liveKeys.contains($0) }
        for key in staleKeys {
            index.removeValue(forKey: key)
        }
        saveIndex(index, bucket: bucket)
    }

    /// 清某账号桶下全部单篇快照（按文件名前缀枚举删除）。
    static func purge(bucket: String) {
        bumpGeneration(for: bucket)
        ioQueue.async {
            guard let base = FileManager.appSupportDirectory else { return }
            let prefix = "\(filePrefix)\(bucket)_"
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: base.path) else { return }
            for name in names where name.hasPrefix(prefix) {
                try? FileManager.default.removeItem(at: base.appendingPathComponent(name))
            }
            if let indexURL = indexURL(bucket: bucket) {
                try? FileManager.default.removeItem(at: indexURL)
            }
        }
    }

    /// R22-B2：单篇失效——删除成功后按账号＋日记 ID 删该篇快照；代次＋1 使
    /// 删除前已排队的写盘／读盘一律作废（写盘不再把旧正文写回来），恢复后
    /// 新回包经 save 重建快照；与 purge 同走串行 ioQueue，删与写顺序有保证。
    static func invalidate(bucket: String, entryId: String) {
        bumpGeneration(for: bucket)
        ioQueue.async {
            guard let url = fileURL(bucket: bucket, entryId: entryId) else { return }
            try? FileManager.default.removeItem(at: url)
            var index = loadIndex(bucket: bucket)
            index.removeValue(forKey: safeEntryId(entryId))
            saveIndex(index, bucket: bucket)
        }
    }
}
