import Foundation

// 日记快照（2026-11-11 产品冲突清单第 4 条定版）：旧文字版，只含文字、不含照片。
// 服务端 GET /beary/api/entries/:id/snapshots 只返回最近 30 天内产生的版本，
// 星标版长期保留；恢复前服务端先自动存一遍当前版本（不自动加星标）。

// Codable（不只是 Decodable）：同步冲突快照把输掉的本地版以同一模型落盘
// （BearySyncConflictSnapshotStore），列表／对比／恢复到编辑器复用本模型，
// 不另造一套快照形状。
struct BearyEntrySnapshot: Codable {
    var id: Int?
    var entryId: String?
    var content: String?
    var title: String?
    var createdAt: Int?
    var starred: Int?
    /// 星标判定：只认显式 1（与 Entry.isPinned 同款 fail-closed 口径）。
    var isStarred: Bool { starred == 1 }

    /// 正文按句切分：句末标点（。！？!?）与换行均为断句点，空句丢弃，
    /// 句末标点保留。[mood:] 记号先剥掉（预览里它渲染成熊脸图，纯文本
    /// 副行直接露原文会穿帮）；[gif:] 记号按预览口径留原文。
    var bodySentences: [String] {
        let plain = (content ?? "").replacingOccurrences(of: #"\[mood:[^\]]*\]"#, with: "", options: .regularExpression)
        var sentences: [String] = []
        var current = ""
        for ch in plain {
            current.append(ch)
            if "。！？!?".contains(ch) || ch == "\n" {
                let sentence = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !sentence.isEmpty { sentences.append(sentence) }
                current = ""
            }
        }
        let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty { sentences.append(tail) }
        return sentences
    }

    /// 列表副行：正文首句；与上一版本（更旧一条）首句相同时，取本版
    /// 第一句与上一版首句不同的那一句；全版都相同、或正文为空时，
    /// 回落到首句、再回落到固定文案（空快照沿用旧副行）。
    func listSubtitle(previousSnapshot: BearyEntrySnapshot? = nil) -> String {
        let sentences = bodySentences
        guard let first = sentences.first else { return NSLocalizedString("snapshot.list_subtitle_fallback", comment: "") }
        guard let previousFirst = previousSnapshot?.bodySentences.first, previousFirst == first else { return first }
        return sentences.first(where: { $0 != previousFirst }) ?? first
    }

    /// 展示时间：yyyy-MM-dd HH:mm:ss（设备本地时区）；列表首行与预览副行同款。
    /// 服务端 created_at 是毫秒，相对时间（feedTimeString）不进快照展示。
    var displayDateString: String {
        guard let ms = createdAt else { return "" }
        return Self.dateFormatter.string(from: Date(millisecondsSince1970: ms))
    }

    /// 固定格式走 en_US_POSIX，时区跟设备（与截图 23:42:35 同款本地时间）。
    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()
}

struct BearySnapshotListResponse: Decodable {
    var snapshots: [BearyEntrySnapshot]?
}

struct BearySnapshotStarResponse: Decodable {
    var starred: Int?
}

// MARK: - 快照接口（端点均已在 teddy_beary/worker.js 后端核实）

extension BearyAPI {
    /// 快照列表：GET /beary/api/entries/:id/snapshots，仅作者本人可读。
    func fetchSnapshots(entryId: String, completion: @escaping (Result<[BearyEntrySnapshot], APIError>) -> Void) {
        let safe = entryId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? entryId
        request("/beary/api/entries/\(safe)/snapshots") { (result: Result<BearySnapshotListResponse, APIError>) in
            switch result {
            case .success(let resp):
                completion(.success(resp.snapshots ?? []))
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    /// 手动星标开关：POST /beary/api/entries/:id/snapshots/:snapId/star，取反；
    /// 响应带取反后的 starred，调用方以它覆盖本地值。
    func toggleSnapshotStar(entryId: String, snapshotId: Int, completion: @escaping (Result<BearySnapshotStarResponse, APIError>) -> Void) {
        let safe = entryId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? entryId
        request("/beary/api/entries/\(safe)/snapshots/\(snapshotId)/star", method: "POST", completion: completion)
    }

    /// 清空全部快照：DELETE /beary/api/entries/:id/snapshots，仅作者本人。
    /// 删掉该篇全部快照（含已加星标的长期保留版），不可撤销；服务端点位见
    /// beary-snapshot-clear-server.diff，部署前调用会 404、按失败处理。
    func clearSnapshots(entryId: String, completion: @escaping (Result<Void, APIError>) -> Void) {
        let safe = entryId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? entryId
        requestVoid("/beary/api/entries/\(safe)/snapshots", method: "DELETE", completion: completion)
    }
}

// MARK: - 快照列表本地缓存（本地化批3支11：先画本地、后台刷新回填）

/// 快照列表磁盘缓存：按账号桶 + entryId 分文件落盘（正文／标题／时间／
/// 星标／服务端 id 全在 BearyEntrySnapshot 里），进页先画这份、后台拉
/// 服务端回填；拉不到（离线／失败）时继续显缓存，不再整页失败空态。
/// 账号隔离：文件名带账号 id，换号读不到上一个号的快照正文；注销时由
/// SessionManager.clearLocalDataForDeletedAccount 调 purge 整桶清掉。
/// 离线待同步：星标／清空在离线时先本地生效，目标态记在同一份记录里
/// （pendingStarred 记目标星标、pendingClear 记待清空），下次拉到服务端
/// 列表时对账重放——服务端已是目标态就直接销账，不重复取反。
/// 纯 Foundation（本文件同时编进单测 target），账号 id 由调用方传入，
/// 不引用 SessionManager／UIKit。
enum BearySnapshotCache {
    struct Record: Codable {
        var savedAt: TimeInterval
        var snapshots: [BearyEntrySnapshot]
        /// 离线星标待同步：键为服务端快照 id（字符串），值为目标星标。
        var pendingStarred: [String: Bool]?
        /// 离线清空待同步：下次连上先重放 DELETE 再显服务端列表。
        var pendingClear: Bool?
    }

    private static let filePrefix = "beary_snapshot_cache_"
    private static let ioQueue = DispatchQueue(label: "beary.snapshotCache.io", qos: .utility)
    /// 单账号桶文件数上限（与详情缓存同口径 200 篇）：超限删最久未写的。
    private static let maxFilesPerAccount = 200

    /// 代次屏障（同搜索／详情缓存口径）：purge 同步推进代次，purge 前
    /// 排队的写在执行时因代次已变被弃写，不把已清账号的正文写回来。
    private static let generationLock = NSLock()
    private static var generations: [Int: UInt64] = [:]

    private static func generation(for accountId: Int) -> UInt64 {
        generationLock.lock()
        defer { generationLock.unlock() }
        return generations[accountId] ?? 0
    }

    private static func bumpGeneration(for accountId: Int) {
        generationLock.lock()
        generations[accountId, default: 0] += 1
        generationLock.unlock()
    }

    private static func safeEntryId(_ id: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        return id.unicodeScalars.map { allowed.contains($0) ? String($0) : "_" }.joined()
    }

    private static func baseDirectory() -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    }

    private static func fileURL(accountId: Int, entryId: String) -> URL? {
        baseDirectory()?.appendingPathComponent("\(filePrefix)\(accountId)_\(safeEntryId(entryId)).json")
    }

    /// 读缓存（ioQueue 解码、主线程回包）；无文件／损坏／已 purge 回 nil。
    static func load(accountId: Int, entryId: String, completion: @escaping (Record?) -> Void) {
        let capturedGeneration = generation(for: accountId)
        ioQueue.async {
            var record: Record?
            if let url = fileURL(accountId: accountId, entryId: entryId),
               let data = try? Data(contentsOf: url) {
                let decoder = JSONDecoder()
                decoder.keyDecodingStrategy = .convertFromSnakeCase
                record = try? decoder.decode(Record.self, from: data)
            }
            let result = capturedGeneration == generation(for: accountId) ? record : nil
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// 写缓存（异步、原子写）；调用方先应用界面，不等写盘。
    static func save(accountId: Int, entryId: String, record: Record) {
        let capturedGeneration = generation(for: accountId)
        ioQueue.async {
            guard capturedGeneration == generation(for: accountId),
                  let url = fileURL(accountId: accountId, entryId: entryId) else { return }
            let encoder = JSONEncoder()
            encoder.keyEncodingStrategy = .convertToSnakeCase
            guard let data = try? encoder.encode(record) else { return }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
            enforceLimit(accountId: accountId)
        }
    }

    /// 清某账号桶全部快照缓存（注销路径调；退出登录不清，与详情缓存同口径）。
    static func purge(accountId: Int) {
        bumpGeneration(for: accountId)
        ioQueue.async {
            guard let base = baseDirectory() else { return }
            let prefix = "\(filePrefix)\(accountId)_"
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: base.path) else { return }
            for name in names where name.hasPrefix(prefix) {
                try? FileManager.default.removeItem(at: base.appendingPathComponent(name))
            }
        }
    }

    /// 桶内文件数判限（只在 ioQueue 内调）：超限按修改时间删最旧的，
    /// 刚写的这份修改时间最新、不会被自己挤掉。
    private static func enforceLimit(accountId: Int) {
        guard let base = baseDirectory() else { return }
        let prefix = "\(filePrefix)\(accountId)_"
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: base.path) else { return }
        let files = names.filter { $0.hasPrefix(prefix) }.map { name -> (url: URL, modified: Date) in
            let url = base.appendingPathComponent(name)
            let modified = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date ?? .distantPast
            return (url, modified)
        }
        guard files.count > maxFilesPerAccount else { return }
        for victim in files.sorted(by: { $0.modified < $1.modified }).prefix(files.count - maxFilesPerAccount) {
            try? FileManager.default.removeItem(at: victim.url)
        }
    }
}
