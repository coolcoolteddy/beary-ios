import UIKit

// O-2 拆分：本人相册首屏照片索引快照（自 BearyProfilePhotosViewController.swift 纯搬移，零行为变化）

// MARK: - 本人相册首屏照片索引快照（r17-C6，与原首页缓存同口径，不新增文件）
//
// 缓存首屏的「日记 ID＋图片 key＋顺序」＋索引指向的日记（只为灯箱
// “查看日记”解析 Entry；缩略图本身不落盘，走现有 BearyImageLoader
// 图片缓存）。只缓存本人页；按账号分桶，读取时校验账号 id 与会话代次
// （退出/401/换号后代次推进，旧快照弃用）；退出/401 时由 SessionManager 清桶。
enum BearyProfilePhotosCache {
    private static let store = BearySnapshotCacheStore(filePrefix: "beary_profile_photos_cache_", queueLabel: "beary.profilePhotosCache.io")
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

    /// 读取：账号 id 与会话代次双重校验——任一不符即弃用，不递出旧号/旧会话快照。
    static func load(accountId: Int, sessionGeneration: Int, authorId: Int, completion: @escaping (Snapshot?) -> Void) {
        store.load(bucket: "\(accountId)", transform: { (snap: Snapshot?) -> Snapshot? in
            let valid = snap?.accountId == accountId
                && snap?.sessionGeneration == sessionGeneration
                && snap?.authorId == authorId
            guard valid, var loaded = snap else { return nil }
            // 快照恢复直贴网格、绕过新鲜路的过滤：读盘时叠当前上锁／
            // 暗格态并滤掉，存下之后才上锁／进暗格的照片首帧不露。
            loaded.entries = BearyDiaryLock.overlayLocalPrivacyState(loaded.entries, accountId: accountId)
                .filter { $0.isContentVisible }
            let keptIds = Set(loaded.entries.compactMap { $0.id })
            loaded.items = loaded.items.filter { keptIds.contains($0.entryId) }
            return loaded
        }, completion: completion)
    }

    static func save(accountId: Int, sessionGeneration: Int, authorId: Int, items: [PhotoIndexItem], entries: [Entry], hasMore: Bool) {
        let snap = Snapshot(savedAt: Date().timeIntervalSince1970, accountId: accountId, sessionGeneration: sessionGeneration, authorId: authorId, items: items, entries: entries, hasMore: hasMore)
        store.save(bucket: "\(accountId)", value: snap)
    }

    static func purge(bucket: String) {
        store.purge(bucket: bucket)
    }
}
