import Foundation

// 快照磁盘缓存共用核：详情／个人页／相册／统计／搜索五套缓存同形部分
// （分桶文件命名、串行 IO 队列、代次屏障、snake_case 编解码、原子写盘、
// 清桶）只留这一份；各缓存只留自己的快照结构与校验／过滤口径。
// 文件名前缀、队列标签、JSON 键名与收口前逐一相同，旧快照文件照读。

/// 一套快照缓存的磁盘核。每个缓存持有一个实例，代次表互不共享，
/// 与收口前各 enum 各自一份 generations 的隔离口径一致。
final class BearySnapshotCacheStore {
    let filePrefix: String
    private let ioQueue: DispatchQueue

    init(filePrefix: String, queueLabel: String) {
        self.filePrefix = filePrefix
        self.ioQueue = DispatchQueue(label: queueLabel, qos: .utility)
    }

    /// Application Support 基目录（取不到时 nil，各调用点保留自己的 else）。
    var baseDirectory: URL? {
        BearyPaths.appSupport
    }

    /// 分桶文件：<filePrefix><bucket>.json。
    func fileURL(bucket: String) -> URL? {
        url(suffix: "\(bucket).json")
    }

    /// 同前缀的附属文件（如详情缓存的 <bucket>_<entryId>.json、
    /// <bucket>.index.json）：suffix 接在 filePrefix 之后。
    func url(suffix: String) -> URL? {
        guard let base = baseDirectory else { return nil }
        return base.appendingPathComponent("\(filePrefix)\(suffix)")
    }

    // MARK: - 代次屏障

    /// purge 同步推进代次、删除进 ioQueue；purge 前排队的读写在执行／
    /// 回包时因代次已变被弃，不再重新创建刚删除的旧账号缓存，
    /// 也不把旧快照递给调用方。
    private let generationLock = NSLock()
    private var generations: [String: UInt64] = [:]

    func generation(for bucket: String) -> UInt64 {
        generationLock.lock()
        defer { generationLock.unlock() }
        return generations[bucket] ?? 0
    }

    func bumpGeneration(for bucket: String) {
        generationLock.lock()
        generations[bucket, default: 0] += 1
        generationLock.unlock()
    }

    /// 已知（曾推进过代次的）桶中以 prefix 开头的那些。
    func knownBuckets(withPrefix prefix: String) -> [String] {
        generationLock.lock()
        defer { generationLock.unlock() }
        return generations.keys.filter { $0.hasPrefix(prefix) }
    }

    // MARK: - 队列

    /// 无代次守卫地进 IO 队列（清桶枚举删除用：代次已在入队前推进）。
    func perform(_ work: @escaping () -> Void) {
        ioQueue.async(execute: work)
    }

    /// 带代次守卫地进 IO 队列：入队时记代次，执行时代次已变即弃
    /// （读-改-写、详情 save/markViewed 这类多步写用）。
    func perform(bucket: String, _ work: @escaping () -> Void) {
        let capturedGeneration = generation(for: bucket)
        ioQueue.async {
            guard capturedGeneration == self.generation(for: bucket) else { return }
            work()
        }
    }

    // MARK: - 读写

    /// 读盘解码（ioQueue 内同步用；文件缺失／损坏即 nil，不抛）。
    /// snakeCase 与收口前各缓存一致：快照走 convertFromSnakeCase；
    /// 详情浏览时间索引的键是 entryKey 原样，须传 false 不转换。
    func read<T: Decodable>(_ type: T.Type, from url: URL?, snakeCase: Bool = true) -> T? {
        guard let url = url, let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        if snakeCase {
            decoder.keyDecodingStrategy = .convertFromSnakeCase
        }
        return try? decoder.decode(type, from: data)
    }

    /// 编码写盘（ioQueue 内同步用）：原子写＋不进设备备份
    /// （快照含正文副本、可由本地归档重算重建，每次写后重设排除）。
    func write<T: Encodable>(_ value: T, to url: URL?, snakeCase: Bool = true,
                             ifCurrent: () -> Bool = { true }) {
        guard let url = url else { return }
        let encoder = JSONEncoder()
        if snakeCase {
            encoder.keyEncodingStrategy = .convertToSnakeCase
        }
        guard let data = try? encoder.encode(value) else { return }
        try? FileManager.ensureDirectory(at: url.deletingLastPathComponent())
        // Encoding a full history can outlive its source.
        guard ifCurrent() else { return }
        try? data.writeAtomically(to: url)
        FileManager.excludeFromBackup(url)
    }

    /// 读分桶快照：IO 队列读盘解码，transform 在队列内做校验／过滤
    /// （返回 nil 即弃用），代次已变同样弃用；回包到主线程。
    func load<T: Decodable>(bucket: String, transform: @escaping (T?) -> T?, completion: @escaping (T?) -> Void) {
        load(bucket: bucket, url: fileURL(bucket: bucket), transform: transform, completion: completion)
    }

    /// 同上，文件不是分桶文件时用（如详情按篇分文件，代次仍按桶记）。
    func load<T: Decodable>(bucket: String, url: URL?, transform: @escaping (T?) -> T?, completion: @escaping (T?) -> Void) {
        let capturedGeneration = generation(for: bucket)
        ioQueue.async {
            let decoded: T? = self.read(T.self, from: url)
            let transformed = transform(decoded)
            let result = capturedGeneration == self.generation(for: bucket) ? transformed : nil
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// 写分桶快照：带代次守卫，purge 后排队的写不重建已清文件。
    func save<T: Encodable>(bucket: String, value: T) {
        perform(bucket: bucket) {
            self.write(value, to: self.fileURL(bucket: bucket))
        }
    }

    /// 清分桶文件：同步推进代次，删除进 IO 队列与在途读写串行。
    func purge(bucket: String) {
        bumpGeneration(for: bucket)
        perform {
            guard let url = self.fileURL(bucket: bucket) else { return }
            try? FileManager.default.removeItem(at: url)
        }
    }
}
