import UIKit

// O-2 拆分：个人页磁盘缓存（仅清桶）（自 BearyProfileViewController.swift 纯搬移，零行为变化）



// MARK: - 个人页磁盘缓存（仅清桶：2026-12-07 头全撤后读写已删，
///
/// 旧快照文件仍由 SessionManager 在退出/401 时清掉，枚举只留清桶入口。）
enum BearyProfileCache {
    private static let filePrefix = "beary_profile_cache_"


    private static func fileURL(bucket: String) -> URL? {
        guard let base = FileManager.appSupportDirectory else { return nil }
        return base.appendingPathComponent("\(filePrefix)\(bucket).json")
    }

    private static let ioQueue = DispatchQueue(label: "beary.profileCache.io", qos: .utility)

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


    /// 退出清理：删掉该观看者名下所有他人页分桶（"\(viewerId)_t*"），
    /// 本人桶走既有 purge(bucket:)；在途读写凭代次失效，不重建已清文件。
    static func purgeViewerBuckets(viewerId: Int) {
        let prefix = "\(filePrefix)\(viewerId)_t"
        generationLock.lock()
        let knownBuckets = generations.keys.filter { $0.hasPrefix("\(viewerId)_t") }
        generationLock.unlock()
        for bucket in knownBuckets { bumpGeneration(for: bucket) }
        ioQueue.async {
            guard let base = FileManager.appSupportDirectory else { return }
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: base.path) else { return }
            for name in names where name.hasPrefix(prefix) && name.hasSuffix(".json") {
                try? FileManager.default.removeItem(at: base.appendingPathComponent(name))
            }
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
