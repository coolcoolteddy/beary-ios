import Foundation

// ===== 本人主动离线保存：编排层 =====
//
// 存储核见 BearyOfflineSaveStore.swift。本文件只做编排：
//   - 本人门控：只保存作者是当前账号的日记（isMine 或 authorId == 当前用户 id），
//     他人篇一律拒绝（调用方详情页 ⋯ 菜单只在 isAuthor 时才露出入口，这里是第二道门）；
//   - 取图：原图字节走 BearyImageLoader.fetchRawData（磁盘命中即复用、不重复下载，
//     未命中走一次网络下载并按图片口径验 HTTP 2xx + image/* MIME + 可解码探针）；
//   - 续传：已在盘上的图片不再下载，只补缺失的；中途退出残留 pending 记录，
//     进离线保存页时扫一遍自动续传一次（resumePendingEntries，M1.5 B2），
//     续传失败的落盘结算为 partial（失败态），不再靠再次手动保存才续传；
//   - 批量：以本地已同步的日记归档（BearyEntrySyncStore.loadAllEntries）为源，
//     只取本人篇、跳过已 complete 的篇，逐篇顺序保存并报进度。
//
// 实况视频（liveVideos）本批不存：只存文字 JSON 与静态原图字节；
// 离线打开实况篇时静态帧仍在，视频需联网。后续要补时走 BearyLivePhotoLoader
// 的 mov 原字节，同一目录结构可扩展，不改存储核口径。

enum BearyOfflineSaveError: Error {
    case notLoggedIn
    case notMine
    case missingId
    case entryWriteFailed
}

struct BearyOfflineSaveOutcome {
    var savedImages: Int
    var failedKeys: [String]
    var totalBytes: Int64
    /// complete = 全部图片在盘；partial = 部分图片缺失。
    var status: String
}

struct BearyOfflineSaveBatchResult {
    var saved: Int
    var partial: Int
    var failed: Int
    var skipped: Int
}

final class BearyOfflineSaveManager {
    static let shared = BearyOfflineSaveManager()

    /// 清单与写盘只走这条串行队列；网络取图回调回本队列再写盘，删除也走本队列，
    /// 不跨线程碰清单。
    private let queue = DispatchQueue(label: "com.beary.offline-save")

    private init() {}

    var currentAccountId: Int? {
        SessionManager.shared.currentUser?.id ?? BearyImageLoader.shared.currentAccountId
    }

    func isOwnEntry(_ entry: Entry) -> Bool {
        guard let accountId = currentAccountId else { return false }
        return entry.isMine == true || entry.authorId == accountId
    }

    func record(for entryId: String) -> BearyOfflineSaveRecord? {
        guard let accountId = currentAccountId else { return nil }
        return BearyOfflineSaveStore.record(accountId: accountId, entryId: entryId)
    }

    /// 同步读清单：只在后台队列（写盘路径）或测试里调；主线程走下面的异步版。
    func isSaved(entryId: String) -> Bool {
        record(for: entryId)?.isComplete == true
    }

    /// 同步读清单：只在后台队列或测试里调；主线程走下面的异步版。
    func savedRecords() -> [BearyOfflineSaveRecord] {
        guard let accountId = currentAccountId else { return [] }
        return BearyOfflineSaveStore.savedRecords(accountId: accountId)
    }

    /// 同步算占用（递归枚举整桶字节＋读清单）：只在后台队列或测试里调；
    /// 主线程走下面的异步版。
    func usage() -> (bytes: Int64, entryCount: Int) {
        guard let accountId = currentAccountId else { return (0, 0) }
        return BearyOfflineSaveStore.usage(accountId: accountId)
    }

    // MARK: - 清单异步读（后台读＋ A2 内存缓存）

    /// 预热清单缓存（详情页／设置页进页时调）：后台读盘进缓存，主线程读清单
    /// 时只命中内存；未登录时不读盘。
    func warmManifestCache() {
        guard let accountId = currentAccountId else { return }
        // A2 缓存：后台读一次进缓存（读盘只在首次），之后同步读只命中内存。
        DispatchQueue.global(qos: .utility).async {
            _ = BearyOfflineSaveStore.loadManifest(accountId: accountId)
        }
    }

    /// 内存里的保存态（A2 缓存命中时直接返回；未预热时同步读一次进缓存后返回，
    /// 不以 false 冒充未保存；未登录回 nil）。
    func cachedIsSaved(entryId: String) -> Bool? {
        guard let accountId = currentAccountId else { return nil }
        return record(for: entryId)?.isComplete
    }

    /// 异步版 isSaved：清单在后台读，结果回主线程；未登录回 false。
    func isSaved(entryId: String, completion: @escaping (Bool) -> Void) {
        guard let accountId = currentAccountId else {
            DispatchQueue.main.async { completion(false) }
            return
        }
        queue.async {
            let saved = BearyOfflineSaveStore.record(accountId: accountId, entryId: entryId)?.isComplete == true
            DispatchQueue.main.async { completion(saved) }
        }
    }

    /// 异步版 savedRecords：清单在后台读，结果回主线程；未登录回 []。
    func savedRecords(completion: @escaping ([BearyOfflineSaveRecord]) -> Void) {
        guard let accountId = currentAccountId else {
            DispatchQueue.main.async { completion([]) }
            return
        }
        queue.async {
            let records = BearyOfflineSaveStore.savedRecords(accountId: accountId)
            DispatchQueue.main.async { completion(records) }
        }
    }

    /// 异步版 usage：整桶字节枚举＋清单读都在本队列（后台）做，结果回主线程；
    /// 读到之前调用方留旧文案，不先写“未保存”。未登录回 (0, 0)。
    func usage(completion: @escaping ((bytes: Int64, entryCount: Int)) -> Void) {
        guard let accountId = currentAccountId else {
            DispatchQueue.main.async { completion((0, 0)) }
            return
        }
        queue.async {
            let result = BearyOfflineSaveStore.usage(accountId: accountId)
            DispatchQueue.main.async { completion(result) }
        }
    }

    // MARK: - 单篇保存

    /// 逐篇标记离线保存：先写文字 JSON（失败即整体失败），再逐张补图片原字节。
    /// 清单两次写盘（pending 与 finalize 各一次 upsert）失败同样整体失败
    /// （.entryWriteFailed），不报成功；调用方详情页已按 .failure 弹
    /// “离线保存失败，请重试”，批量侧计 failed。
    /// 完成回调一律回主线程；成功也可能带 failedKeys（partial，文字已存、部分图缺失）。
    func save(entry: Entry, completion: @escaping (Result<BearyOfflineSaveOutcome, BearyOfflineSaveError>) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { return }
            guard let accountId = self.currentAccountId else {
                self.completeOnMain(.failure(.notLoggedIn), completion: completion)
                return
            }
            guard self.isOwnEntry(entry) else {
                self.completeOnMain(.failure(.notMine), completion: completion)
                return
            }
            guard let entryId = entry.id, !entryId.isEmpty else {
                self.completeOnMain(.failure(.missingId), completion: completion)
                return
            }
            guard BearyOfflineSaveStore.saveEntryJSON(accountId: accountId, entry: entry) else {
                self.completeOnMain(.failure(.entryWriteFailed), completion: completion)
                return
            }
            let keys = entry.images ?? []
            let title = BearyEntryTitle.displayTitle(for: entry, maxLength: 24, skipEmptyLines: false)
            // A2：单篇保存的两次清单写（pending 与 finalize 各一次 upsert）
            // 并作一批：其间只改内存缓存，finalize 结算后一次落盘。
            // 批量时外层 saveAllOwnEntries 另开一批，整批 N 篇只落盘一次。
            BearyOfflineSaveStore.beginManifestBatch(accountId: accountId)
            // 先记 pending：中途退出/崩溃后残留，下次保存凭它续传未下载的图片。
            let pending = BearyOfflineSaveRecord(
                entryId: entryId, title: title, createdAtMs: entry.createdAt,
                savedAt: Date().timeIntervalSince1970,
                imageCount: keys.count, downloadedCount: 0, failedKeys: [],
                totalBytes: BearyOfflineSaveStore.entryJSONByteCount(accountId: accountId, entryId: entryId),
                status: "pending")
            // G1：清单写失败即整体失败——pending 记不进去时不继续下载图片，
            // 否则文字＋图片落了盘、清单里却没有，详情页 isSaved 为 false、
            // 设置列表也不显示，用户以为没保存。
            guard BearyOfflineSaveStore.upsertRecord(accountId: accountId, record: pending) else {
                _ = BearyOfflineSaveStore.endManifestBatch(accountId: accountId)
                self.completeOnMain(.failure(.entryWriteFailed), completion: completion)
                return
            }
            if keys.isEmpty {
                guard let outcome = self.finalize(accountId: accountId, entry: entry, downloadedKeys: [], failedKeys: []) else {
                    self.completeOnMain(.failure(.entryWriteFailed), completion: completion)
                    return
                }
                self.completeOnMain(.success(outcome), completion: completion)
                return
            }
            // 已在盘上的图不再下载；只对缺失的发取图，全部回齐后一次性结算。
            var downloadedKeys: [String] = []
            var failedKeys: [String] = []
            let group = DispatchGroup()
            for key in keys {
                if BearyOfflineSaveStore.hasImageData(accountId: accountId, entryId: entryId, key: key) {
                    downloadedKeys.append(key)
                    continue
                }
                guard let url = BearyImageURLs.imageURL(key: key, thumb: false) else {
                    failedKeys.append(key)
                    continue
                }
                group.enter()
                BearyImageLoader.shared.fetchRawData(url: url) { [weak self] data in
                    guard let self = self else { group.leave(); return }
                    self.queue.async {
                        // 入口 JSON 已被中途的移除删掉即本次保存已作废：不再写图，
                        // 否则移除刚删掉的目录会被回包的图片写盘重新建出来，留孤儿文件。
                        guard BearyOfflineSaveStore.entryJSONByteCount(accountId: accountId, entryId: entryId) > 0,
                              let data = data,
                              BearyOfflineSaveStore.saveImageData(accountId: accountId, entryId: entryId, key: key, data: data) else {
                            failedKeys.append(key)
                            group.leave()
                            return
                        }
                        downloadedKeys.append(key)
                        group.leave()
                    }
                }
            }
            group.notify(queue: self.queue) { [weak self] in
                guard let self = self else {
                    // Manager 已释放、finalize 跑不到：把本篇开的批量合上，
                    // 脏缓存落盘一次，别让 depth 卡住、后续 upsert 一直不写盘。
                    BearyOfflineSaveStore.endManifestBatch(accountId: accountId)
                    return
                }
                guard let outcome = self.finalize(accountId: accountId, entry: entry, downloadedKeys: downloadedKeys, failedKeys: failedKeys) else {
                    self.completeOnMain(.failure(.entryWriteFailed), completion: completion)
                    return
                }
                self.completeOnMain(.success(outcome), completion: completion)
            }
        }
    }

    /// 结算：按实际落盘情况写回清单记录（complete/partial）并算本篇总字节。
    /// 写完合上本篇开的批量（单篇保存时 depth 回 0、一次落盘；批量时
    /// 外层仍在批内，不写盘，等整批结束再落盘）。
    /// 清单写不进去或复读不到记录时返回 nil（调用方按整体失败报 .entryWriteFailed），
    /// 不按落盘图片结算 complete——否则清单里没有记录，详情页 isSaved 为 false、
    /// 设置列表也不显示，用户以为没保存。
    private func finalize(accountId: Int, entry: Entry, downloadedKeys: [String], failedKeys: [String]) -> BearyOfflineSaveOutcome? {
        guard let entryId = entry.id else {
            _ = BearyOfflineSaveStore.endManifestBatch(accountId: accountId)
            return BearyOfflineSaveOutcome(savedImages: 0, failedKeys: failedKeys, totalBytes: 0, status: "partial")
        }
        let keys = entry.images ?? []
        // 串行队列只串行清单读-改-写：保存中途的移除仍可能落在两次队列块之间
        // （图片下载的网络空档）。入口 JSON 已被删即本次保存已作废，不再把记录
        // 写回清单，避免“清单称 complete、磁盘上却没有文件”的孤儿记录。
        guard BearyOfflineSaveStore.entryJSONByteCount(accountId: accountId, entryId: entryId) > 0 else {
            return BearyOfflineSaveOutcome(savedImages: 0, failedKeys: keys, totalBytes: 0, status: "partial")
        }
        var totalBytes = BearyOfflineSaveStore.entryJSONByteCount(accountId: accountId, entryId: entryId)
        for key in downloadedKeys {
            totalBytes += BearyOfflineSaveStore.imageByteCount(accountId: accountId, entryId: entryId, key: key)
        }
        let status = failedKeys.isEmpty ? "complete" : "partial"
        let previous = BearyOfflineSaveStore.record(accountId: accountId, entryId: entryId)
        let record = BearyOfflineSaveRecord(
            entryId: entryId,
            title: BearyEntryTitle.displayTitle(for: entry, maxLength: 24, skipEmptyLines: false),
            createdAtMs: entry.createdAt,
            savedAt: previous?.savedAt ?? Date().timeIntervalSince1970,
            imageCount: keys.count,
            downloadedCount: downloadedKeys.count,
            failedKeys: failedKeys,
            totalBytes: totalBytes,
            status: status)
        // G1：清单写失败即整体失败；写完复读一次确认记录在位且状态一致，
        // 写盘谎报成功（或写后清单仍读不到）也不结算 complete。
        guard BearyOfflineSaveStore.upsertRecord(accountId: accountId, record: record),
              BearyOfflineSaveStore.record(accountId: accountId, entryId: entryId)?.status == status else {
            _ = BearyOfflineSaveStore.endManifestBatch(accountId: accountId)
            return nil
        }
        _ = BearyOfflineSaveStore.endManifestBatch(accountId: accountId)
        return BearyOfflineSaveOutcome(savedImages: downloadedKeys.count, failedKeys: failedKeys, totalBytes: totalBytes, status: status)
    }

    private func completeOnMain(_ result: Result<BearyOfflineSaveOutcome, BearyOfflineSaveError>, completion: @escaping (Result<BearyOfflineSaveOutcome, BearyOfflineSaveError>) -> Void) {
        DispatchQueue.main.async { completion(result) }
    }

    // MARK: - 批量保存

    /// 批量：以本地已同步归档为源，只取本人篇、跳过已 complete 的篇，逐篇顺序保存。
    /// progress(done,total) 与 completion 一律回主线程；单篇失败只计 failed，不中断整批。
    func saveAllOwnEntries(progress: ((Int, Int) -> Void)? = nil, completion: @escaping (BearyOfflineSaveBatchResult) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { return }
            guard let accountId = self.currentAccountId else {
                DispatchQueue.main.async { completion(BearyOfflineSaveBatchResult(saved: 0, partial: 0, failed: 0, skipped: 0)) }
                return
            }
            // A2：整批只落盘一次——其间每篇的 pending/finalize 两次 upsert
            // 只改内存缓存，末篇结算后 endManifestBatch 一次写盘。
            BearyOfflineSaveStore.beginManifestBatch(accountId: accountId)
            let all = BearyEntrySyncStore.loadAllEntries(accountId: accountId) ?? []
            let own = all.filter { $0.isMine == true || $0.authorId == accountId }
            let total = own.count
            var result = BearyOfflineSaveBatchResult(saved: 0, partial: 0, failed: 0, skipped: 0)
            var done = 0
            let group = DispatchGroup()
            // 顺序链：一次只跑一篇，清单写盘不交错；progress 在每篇结算后报。
            func saveNext(index: Int) {
                guard index < own.count else {
                    _ = BearyOfflineSaveStore.endManifestBatch(accountId: accountId)
                    DispatchQueue.main.async { completion(result) }
                    return
                }
                let entry = own[index]
                if let entryId = entry.id,
                   BearyOfflineSaveStore.record(accountId: accountId, entryId: entryId)?.isComplete == true {
                    result.skipped += 1
                    done += 1
                    DispatchQueue.main.async { progress?(done, total) }
                    saveNext(index: index + 1)
                    return
                }
                group.enter()
                self.save(entry: entry) { single in
                    switch single {
                    case .success(let outcome):
                        if outcome.status == "complete" { result.saved += 1 } else { result.partial += 1 }
                    case .failure:
                        result.failed += 1
                    }
                    done += 1
                    DispatchQueue.main.async { progress?(done, total) }
                    group.leave()
                }
                // save 的完成回调在主线程：等它回来再继续下一篇，避免并发写清单。
                group.notify(queue: self.queue) {
                    saveNext(index: index + 1)
                }
            }
            saveNext(index: 0)
        }
    }

    // MARK: - 续传 pending（M1.5 B2）

    /// 续传开关：默认开；遇问题可一键关掉，回到“只靠手动保存／批量才续传”。
    /// 本仓无远程 flag 基建，故为编译期静态开关，不走服务端下发。
    static var isPendingResumeEnabled = true

    /// 扫一遍 pending 记录逐篇续传：入口在离线保存页首次出现时调一次（只扫
    /// status == "pending" 的篇；complete/partial 不动）。
    /// 每篇复用单篇 save：已在盘图片靠 hasImageData 跳过、只补缺失的，
    /// 结算仍走 finalize（成功变 complete/partial——即失败态），
    /// 不改 save 的并发与原子写语义；逐篇顺序跑，清单写盘不交错。
    /// 离线文字 JSON 与同步归档里都找不到该篇时，记录留 pending、计 failed
    /// （下次进页再试，用户也可点“移除”），不静默删记录。
    /// progress(done,total) 与 completion 一律回主线程；无 pending 时
    /// completion 立即回全 0，调用方不弹任何提示。
    func resumePendingEntries(progress: ((Int, Int) -> Void)? = nil, completion: @escaping (BearyOfflineSaveBatchResult) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { return }
            guard BearyOfflineSaveManager.isPendingResumeEnabled,
                  let accountId = self.currentAccountId else {
                DispatchQueue.main.async { completion(BearyOfflineSaveBatchResult(saved: 0, partial: 0, failed: 0, skipped: 0)) }
                return
            }
            let pending = BearyOfflineSaveStore.savedRecords(accountId: accountId).filter { $0.status == "pending" }
            let total = pending.count
            var result = BearyOfflineSaveBatchResult(saved: 0, partial: 0, failed: 0, skipped: 0)
            var done = 0
            let group = DispatchGroup()
            // 顺序链：一次只跑一篇，saveAllOwnEntries 同款写法；
            // save 的完成回调在主线程，等它回来再继续下一篇。
            func resumeNext(index: Int) {
                guard index < pending.count else {
                    DispatchQueue.main.async { completion(result) }
                    return
                }
                let record = pending[index]
                // 续传源：先认离线存的文字 JSON（正是中断那篇的快照）；
                // JSON 丢了再退回同步归档找同一篇；两处都没有才留 pending。
                var entry = BearyOfflineSaveStore.loadEntry(accountId: accountId, entryId: record.entryId)
                if entry == nil,
                   let archived = BearyEntrySyncStore.loadAllEntries(accountId: accountId)?.first(where: { $0.id == record.entryId }) {
                    entry = archived
                }
                guard let entry = entry else {
                    result.failed += 1
                    done += 1
                    DispatchQueue.main.async { progress?(done, total) }
                    resumeNext(index: index + 1)
                    return
                }
                group.enter()
                self.save(entry: entry) { single in
                    switch single {
                    case .success(let outcome):
                        if outcome.status == "complete" { result.saved += 1 } else { result.partial += 1 }
                    case .failure:
                        result.failed += 1
                    }
                    done += 1
                    DispatchQueue.main.async { progress?(done, total) }
                    group.leave()
                }
                group.notify(queue: self.queue) {
                    resumeNext(index: index + 1)
                }
            }
            resumeNext(index: 0)
        }
    }

    // MARK: - 删除

    /// 删单篇离线副本（文字 + 图片 + 清单记录）；已同步的日记与 Caches 缓存不受影响。
    /// 与 save/finalize 共用同一条串行队列：清单读-改-写不在主线程与批量保存交错，
    /// 移除读到的旧清单不会覆盖批量刚写入的记录。完成回调回主线程。
    func remove(entryId: String, completion: ((Bool) -> Void)? = nil) {
        queue.async { [weak self] in
            guard let self = self else { return }
            guard let accountId = self.currentAccountId else {
                DispatchQueue.main.async { completion?(false) }
                return
            }
            let removed = BearyOfflineSaveStore.removeEntry(accountId: accountId, entryId: entryId)
            DispatchQueue.main.async { completion?(removed) }
        }
    }

    /// 清除本账号全部离线保存；其他账号的桶不动，已同步的日记不受影响。
    /// 同样走串行队列：批量保存进行中清除会排队，等本批在队里的写盘块跑完再删整桶。
    func removeAll(completion: ((Bool) -> Void)? = nil) {
        queue.async { [weak self] in
            guard let self = self else { return }
            guard let accountId = self.currentAccountId else {
                DispatchQueue.main.async { completion?(false) }
                return
            }
            let cleared = BearyOfflineSaveStore.removeAll(accountId: accountId)
            DispatchQueue.main.async { completion?(cleared) }
        }
    }

}
