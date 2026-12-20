import UIKit

// O-2 拆分：本人相册首屏照片索引快照（自 BearyProfilePhotosViewController.swift 纯搬移，零行为变化）

// MARK: - 本人相册首屏照片索引快照（r17-C6，与原首页缓存同口径，不新增文件）
//
// 缓存首屏的「日记 ID＋图片 key＋顺序」＋索引指向的日记（只为灯箱
// “查看日记”解析 Entry；缩略图本身不落盘，走现有 BearyImageLoader
// 图片缓存）。只缓存本人页；按账号分桶，读取时校验账号 id 与会话代次
// （退出/401/换号后代次推进，旧快照弃用）；退出/401 时由 SessionManager 清桶。
enum BearyProfilePhotosCache {
    private static let filePrefix = "beary_profile_photos_cache_"
    static let snapshotPhotoLimit = 60

    struct PhotoIndexItem: Codable {
        var entryId: String
        var imageKey: String
    }

    struct Snapshot: Codable {
        var savedAt: TimeInterval
        var accountId: Int
        var sessionGeneration: Int
        var authorId: Int
        var items: [PhotoIndexItem]
        var entries: [Entry]
        var hasMore: Bool
    }

    private static func fileURL(bucket: String) -> URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        return base.appendingPathComponent("\(filePrefix)\(bucket).json")
    }

    private static let ioQueue = DispatchQueue(label: "beary.profilePhotosCache.io", qos: .utility)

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
    static func load(accountId: Int, sessionGeneration: Int, authorId: Int, completion: @escaping (Snapshot?) -> Void) {
        let bucket = "\(accountId)"
        let capturedGeneration = generation(for: bucket)
        ioQueue.async {
            var snap: Snapshot?
            if let url = fileURL(bucket: bucket), let data = try? Data(contentsOf: url) {
                let decoder = JSONDecoder()
                decoder.keyDecodingStrategy = .convertFromSnakeCase
                snap = try? decoder.decode(Snapshot.self, from: data)
            }
            let valid = snap?.accountId == accountId
                && snap?.sessionGeneration == sessionGeneration
                && snap?.authorId == authorId
            // 快照恢复直贴网格、绕过新鲜路的过滤：读盘时叠当前上锁／
            // 暗格态并滤掉，存下之后才上锁／进暗格的照片首帧不露。
            if valid, var loaded = snap {
                loaded.entries = BearyDiaryLock.overlayLocalPrivacyState(loaded.entries, accountId: accountId)
                    .filter { $0.isContentVisible }
                let keptIds = Set(loaded.entries.compactMap { $0.id })
                loaded.items = loaded.items.filter { keptIds.contains($0.entryId) }
                snap = loaded
            }
            let result = (capturedGeneration == generation(for: bucket) && valid) ? snap : nil
            DispatchQueue.main.async { completion(result) }
        }
    }

    static func save(accountId: Int, sessionGeneration: Int, authorId: Int, items: [PhotoIndexItem], entries: [Entry], hasMore: Bool) {
        let bucket = "\(accountId)"
        let snap = Snapshot(savedAt: Date().timeIntervalSince1970, accountId: accountId, sessionGeneration: sessionGeneration, authorId: authorId, items: items, entries: entries, hasMore: hasMore)
        let capturedGeneration = generation(for: bucket)
        ioQueue.async {
            guard capturedGeneration == generation(for: bucket) else { return }
            guard let url = fileURL(bucket: bucket) else { return }
            let encoder = JSONEncoder()
            encoder.keyEncodingStrategy = .convertToSnakeCase
            guard let data = try? encoder.encode(snap) else { return }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
            // 相册首屏快照含条目、可重建，不进设备备份（每次写后重设）。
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
