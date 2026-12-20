import UIKit

// O-2 拆分：个人页磁盘缓存（仅清桶）（自 BearyProfileViewController.swift 纯搬移，零行为变化）

// MARK: - 个人页磁盘缓存（仅清桶：2026-12-07 头全撤后读写已删，
///
/// 旧快照文件仍由 SessionManager 在退出/401 时清掉，枚举只留清桶入口。）
enum BearyProfileCache {
    private static let store = BearySnapshotCacheStore(filePrefix: "beary_profile_cache_", queueLabel: "beary.profileCache.io")

    /// 退出清理：删掉该观看者名下所有他人页分桶（"\(viewerId)_t*"），
    /// 本人桶走既有 purge(bucket:)；在途读写凭代次失效，不重建已清文件。
    static func purgeViewerBuckets(viewerId: Int) {
        let prefix = "\(store.filePrefix)\(viewerId)_t"
        for bucket in store.knownBuckets(withPrefix: "\(viewerId)_t") { store.bumpGeneration(for: bucket) }
        store.perform {
            guard let base = store.baseDirectory else { return }
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: base.path) else { return }
            for name in names where name.hasPrefix(prefix) && name.hasSuffix(".json") {
                try? FileManager.default.removeItem(at: base.appendingPathComponent(name))
            }
        }
    }

    static func purge(bucket: String) {
        store.purge(bucket: bucket)
    }
}
