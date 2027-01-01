import Foundation

// 日记快照（2026-11-11 产品冲突清单第 4 条定版）：旧文字版，只含文字、不含照片。
// 服务端 GET /beary/api/entries/:id/snapshots 只返回最近 30 天内产生的版本，
// 星标版长期保留；恢复前服务端先自动存一遍当前版本（不自动加星标）。

// Codable（不只是 Decodable）：同步冲突快照把输掉的本地版以同一模型落盘
// （BearySyncConflictSnapshotStore），列表／对比／恢复到编辑器复用本模型，
// 不另造一套快照形状。
struct BearyEntrySnapshot: Codable, Equatable {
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
                let sentence = current.trimmed
                if !sentence.isEmpty { sentences.append(sentence) }
                current = ""
            }
        }
        let tail = current.trimmed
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

    /// 展示时间：年月日＋时分（设备本地时区）；列表首行与预览副行同款。
    /// 服务端 created_at 是毫秒，相对时间（feedTimeString）不进快照展示。
    var displayDateString: String {
        guard let ms = createdAt, ms > 0 else { return "—" }
        // 2026-12-15 日期按语言习惯；2026-12-18 Li 定不带秒，中文
        // 「2026年12月15日 18:23」、非中文走 App 语言模板，时区跟
        // 设备不变。语言判定走 BearyLanguageResolver 单源
        // （2026-12-21 第18项：跟 App 内语言，不跟系统 locale）。
        let formatter = DateFormatter()
        let selection = BearyLanguageResolver.currentSelection
        formatter.locale = selection.locale
        if selection.isChinese {
            formatter.dateFormat = "yyyy年M月d日 HH:mm"
        } else {
            formatter.setLocalizedDateFormatFromTemplate("yyyyMMMMdjmm")
        }
        return formatter.string(from: Date(millisecondsSince1970: ms))
    }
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
        let safe = entryId.urlPathEscaped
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
        let safe = entryId.urlPathEscaped
        request("/beary/api/entries/\(safe)/snapshots/\(snapshotId)/star", method: "POST", completion: completion)
    }

    /// 清空全部快照：DELETE /beary/api/entries/:id/snapshots，仅作者本人。
    /// 删掉该篇全部快照（含已加星标的长期保留版），不可撤销；服务端点位见
    /// beary-snapshot-clear-server.diff，部署前调用会 404、按失败处理。
    func clearSnapshots(entryId: String, completion: @escaping (Result<Void, APIError>) -> Void) {
        let safe = entryId.urlPathEscaped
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
        /// 离线清空待同步：下次连上先重放 DELETE；只藏服务端正 id，
        /// 清空后新生成的负 id 本地快照保留显示、不随账抹掉。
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
        id.sanitizedFileStem(replacingWith: "_")
    }

    private static func baseDirectory() -> URL? {
        BearyPaths.appSupport
    }

    private static func fileURL(accountId: Int, entryId: String) -> URL? {
        baseDirectory()?.appendingPathComponent("\(filePrefix)-1_\(safeEntryId(entryId)).json")
    }

    /// 读缓存（ioQueue 解码、主线程回包）；无文件／损坏／已 purge 回 nil。
    static func load(accountId: Int, entryId: String, completion: @escaping (Record?) -> Void) {
        let capturedGeneration = generation(for: accountId)
        ioQueue.async {
            var record: Record?
            if let url = fileURL(accountId: accountId, entryId: entryId),
               let data = try? Data(contentsOf: url) {
                let decoder = BearyJSON.decoder
                record = try? decoder.decode(Record.self, from: data)
            }
            let result = capturedGeneration == generation(for: accountId) ? record : nil
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// A command can disclose/restore only a verified physical cache version.
    /// The normal UI load/repair behavior is unchanged.
    struct MCPReadReceipt: Equatable {
        let accountId: Int
        let entryId: String
        let generation: UInt64
        let digest: String?
    }

    struct MCPReadSnapshot {
        let snapshots: [BearyEntrySnapshot]
        let receipt: MCPReadReceipt
    }

    /// Pure receipt decoder, shared by production and synthetic fixtures.
    static func verifiedMCPRecord(_ data: Data, entryId: String, nowMs: Int) -> [BearyEntrySnapshot]? {
        guard !entryId.isEmpty, safeEntryId(entryId) == entryId,
              !BearyStoreSchema.isNewerThanSupported(data),
              let record = try? BearyJSON.decoder.decode(Record.self, from: data),
              record.snapshots.allSatisfy({ $0.entryId == entryId }) else { return nil }
        var snapshots = pruned(record.snapshots, nowMs: nowMs)
        if record.pendingClear == true { snapshots = snapshots.filter { ($0.id ?? 0) < 0 } }
        snapshots.sort { ($0.createdAt ?? 0) > ($1.createdAt ?? 0) }
        return snapshots
    }

    private static func readMCPSnapshotLocked(accountId: Int, entryId: String,
                                               expectedGeneration: UInt64) -> MCPReadSnapshot? {
        // Reject aliasing sanitized IDs; cache storage is a shared physical
        // bucket. Unknown/mismatched snapshot ownership never authorizes MCP.
        guard !entryId.isEmpty, safeEntryId(entryId) == entryId,
              generation(for: accountId) == expectedGeneration,
              let url = fileURL(accountId: accountId, entryId: entryId) else { return nil }
        let data: Data
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular else { return nil }
            data = try Data(contentsOf: url)
        } catch let error as NSError where error.domain == NSCocoaErrorDomain
            && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
            guard generation(for: accountId) == expectedGeneration else { return nil }
            return MCPReadSnapshot(snapshots: [], receipt: MCPReadReceipt(accountId: accountId,
                entryId: entryId, generation: expectedGeneration, digest: nil))
        } catch { return nil }
        guard let snapshots = verifiedMCPRecord(data, entryId: entryId, nowMs: Date.nowMs),
              generation(for: accountId) == expectedGeneration else { return nil }
        return MCPReadSnapshot(snapshots: snapshots, receipt: MCPReadReceipt(accountId: accountId,
            entryId: entryId, generation: expectedGeneration, digest: BearyCrypto.sha256Hex(data)))
    }

    /// MCP's existing background command queue only: wait for earlier cache
    /// mutations, not for a network callback or main-thread UI.
    static func readForMCP(accountId: Int, entryId: String) -> MCPReadSnapshot? {
        let admission = generation(for: accountId)
        return ioQueue.sync {
            readMCPSnapshotLocked(accountId: accountId, entryId: entryId, expectedGeneration: admission)
        }
    }

    /// A late list response or queued restore must still refer to those same
    /// bytes. Holding the cache queue during the supplied synchronous action
    /// excludes its own clear/star/save writers; callers keep the outer
    /// diary writer and owner/clear gate. It is not a global filesystem lock.
    static func withCurrentMCPRead<T>(_ receipt: MCPReadReceipt,
                                      action: ([BearyEntrySnapshot]) -> T) -> T? {
        ioQueue.sync {
            guard let current = readMCPSnapshotLocked(accountId: receipt.accountId, entryId: receipt.entryId,
                expectedGeneration: receipt.generation), current.receipt == receipt else { return nil }
            return action(current.snapshots)
        }
    }

    /// 写缓存（异步、原子写）；调用方先应用界面，不等写盘。
    static func save(accountId: Int, entryId: String, record: Record) {
        let capturedGeneration = generation(for: accountId)
        ioQueue.async {
            guard capturedGeneration == generation(for: accountId),
                  let url = fileURL(accountId: accountId, entryId: entryId) else { return }
            let encoder = BearyJSON.encoder
            // D23：高版本快照文件只读不写；落盘带 schemaVersion。
            guard BearyStoreSchema.mayWrite(to: url),
                  let data = BearyStoreSchema.encodeObject(record, encoder: encoder) else { return }
            try? FileManager.ensureDirectory(at: url.deletingLastPathComponent())
            try? data.writeAtomically(to: url)
            enforceLimit(accountId: accountId)
        }
    }

    /// 30 天保留（本地化批3 C）：非星标快照超 30 天本地清理，
    /// 星标长期保留；无时间戳的不清（不误杀存量）。
    static func pruned(_ snapshots: [BearyEntrySnapshot], nowMs: Int) -> [BearyEntrySnapshot] {
        let cutoff = nowMs - 30 * 24 * 3600 * 1000
        return snapshots.filter { $0.isStarred || ($0.createdAt ?? nowMs) >= cutoff }
    }

    /// 本地生成快照（本地化批3 C）：编辑保存成功后把旧版落本地
    /// 真源（与服务端旧口径同义：快照是改前文字版）。正文与标题
    /// 与最新一份相同不重复生成（高频保存不膨胀）；本地 id 用
    /// 负毫秒与服务端正 id 区分。读-改-写在 ioQueue 串行，
    /// 原子写；待同步账原样保留。
    static func recordLocalSnapshot(accountId: Int, entryId: String, title: String?, content: String) {
        recordLocalSnapshot(accountId: accountId, entryId: entryId, title: title, content: content,
                            editClearTicket: BearyLocalClearDurableState.captureLocalMutation())
    }

    static func recordLocalSnapshot(accountId: Int, entryId: String, title: String?, content: String,
                                    editClearTicket: BearyLocalClearDurableState.LocalMutationTicket?) {
        let capturedGeneration = generation(for: accountId)
        ioQueue.async {
            _ = recordLocalSnapshotLocked(accountId: accountId, entryId: entryId, title: title, content: content,
                capturedGeneration: capturedGeneration, editClearTicket: editClearTicket, authorized: { true }, didWrite: nil)
        }
    }

    /// The normal editor and MCP update call this from their existing serial
    /// diary writer *before* replacing the primary text. A failed backup
    /// is not a successful edit. The actual old text is verified on disk.
    static func recordLocalSnapshotVerified(accountId: Int, entryId: String, title: String?, content: String,
        editClearTicket: BearyLocalClearDurableState.LocalMutationTicket?,
        authorized: () -> Bool, didWrite: (() -> Void)? = nil) -> Bool {
        let capturedGeneration = generation(for: accountId)
        return ioQueue.sync {
            recordLocalSnapshotLocked(accountId: accountId, entryId: entryId, title: title, content: content,
                capturedGeneration: capturedGeneration, editClearTicket: editClearTicket, authorized: authorized, didWrite: didWrite)
        }
    }

    private static func recordLocalSnapshotLocked(accountId: Int, entryId: String, title: String?, content: String,
        capturedGeneration: UInt64, editClearTicket: BearyLocalClearDurableState.LocalMutationTicket?,
        authorized: () -> Bool, didWrite: (() -> Void)?) -> Bool {
        BearyLocalClearDurableState.withLocalMutation(editClearTicket) {
            func current() -> Bool {
                capturedGeneration == generation(for: accountId) && authorized()
            }
            guard current(), !entryId.isEmpty,
                  let url = fileURL(accountId: accountId, entryId: entryId),
                  BearyStoreSchema.mayWrite(to: url) else { return false }
            var record = Record(savedAt: Date().timeIntervalSince1970, snapshots: [],
                                pendingStarred: nil, pendingClear: nil)
            do {
                let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
                guard attributes[.type] as? FileAttributeType == .typeRegular else { return false }
                let data = try Data(contentsOf: url) // local-first: allow local snapshot JSON only
                guard let existing = try? BearyJSON.decoder.decode(Record.self, from: data),
                      existing.snapshots.allSatisfy({ $0.entryId == nil || $0.entryId == entryId }) else { return false }
                record = existing
            } catch let error as NSError where error.domain == NSCocoaErrorDomain
                && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
                // Only actual absence is an empty record, never a protection or read failure.
                guard !FileManager.default.fileExists(atPath: url.path) else { return false }
            } catch { return false }
            let nowMs = Date.nowMs
            let sorted = record.snapshots.sorted { ($0.createdAt ?? 0) > ($1.createdAt ?? 0) }
            let visible = pruned(sorted, nowMs: nowMs).filter {
                record.pendingClear != true || ($0.id ?? 0) < 0
            }
            if let latest = visible.first, latest.entryId == entryId,
               (latest.content ?? "") == content, (latest.title ?? "") == (title ?? "") {
                return current()
            }
            var localId = -nowMs
            let existingIds = Set(record.snapshots.compactMap { $0.id })
            while existingIds.contains(localId) { localId -= 1 }
            var snapshot = BearyEntrySnapshot()
            snapshot.id = localId
            snapshot.entryId = entryId
            snapshot.content = content
            snapshot.title = title
            snapshot.createdAt = nowMs
            snapshot.starred = 0
            record.snapshots = pruned([snapshot] + sorted, nowMs: nowMs)
            record.savedAt = Date().timeIntervalSince1970
            guard let data = BearyStoreSchema.encodeObject(record, encoder: BearyJSON.encoder), current() else { return false }
            do {
                try FileManager.ensureDirectory(at: url.deletingLastPathComponent())
                guard current(), BearyStoreSchema.mayWrite(to: url) else { return false }
                try data.writeAtomically(to: url)
                // The MCP ledger must know about each durable sub-commit,
                // even if a later proof/write fails.
                didWrite?()
            } catch { return false }
            enforceLimit(accountId: accountId)
            guard current(), let actual = try? Data(contentsOf: url), // local-first: allow local snapshot JSON only
                  actual == data, let verified = try? BearyJSON.decoder.decode(Record.self, from: actual),
                  verified.snapshots.contains(snapshot) else { return false }
            return true
        } ?? false
    }

    /// 导出用同步读全部快照记录（后台队列调）：按文件逐个解码，
    /// entryId 以记录内快照自带的为准（文件名经 safeEntryId 有损，
    /// 不能反推原 id）；无快照的空记录不回。代次已变（purge 在途）
    /// 回空，不把已清账号的正文带进导出文件。
    static func loadAllRecordsSync(accountId: Int) -> [(entryId: String, record: Record)] {
        loadExportRecords(accountId: accountId, requireComplete: false) ?? []
    }

    static func loadExportRecords(accountId: Int, requireComplete: Bool)
        -> [(entryId: String, record: Record)]? {
        let capturedGeneration = generation(for: accountId)
        return ioQueue.sync {
            guard capturedGeneration == generation(for: accountId),
                  let base = baseDirectory() else { return nil }
            let names: [String]
            do {
                names = try FileManager.default.contentsOfDirectory(atPath: base.path)
            } catch let error as NSError
                where error.domain == NSCocoaErrorDomain
                    && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
                return []
            } catch { return nil }
            let prefix = "\(filePrefix)-1_"
            var result: [(entryId: String, record: Record)] = []
            for name in names.sorted() where name.hasPrefix(prefix) && name.hasSuffix(".json") {
                guard let data = try? Data(contentsOf: base.appendingPathComponent(name)),
                      !requireComplete || !BearyStoreSchema.isNewerThanSupported(data),
                      let record = try? BearyJSON.decoder.decode(Record.self, from: data) else {
                    if requireComplete { return nil }
                    continue
                }
                guard let entryId = record.snapshots.compactMap({ $0.entryId }).first,
                      !entryId.isEmpty else {
                    if requireComplete && (!record.snapshots.isEmpty
                        || record.pendingClear == true || record.pendingStarred?.isEmpty == false) { return nil }
                    continue
                }
                result.append((entryId: entryId, record: record))
            }
            return result
        }
    }

    /// 导入合并一组的快照（后台队列调）：与本地记录按快照 id 并集
    /// （无 id 的按创建时间＋标题＋正文判重），同 id 星标取大、正文
    /// 保留本地版；本地待同步账保留，导入的待星标只补本地没有的，
    /// 待清空取或。合并后按 30 天口径修剪、原子写盘。回合并后
    /// 该篇快照总数；写盘失败回 -1。
    @discardableResult
    static func mergeImportedSync(
        accountId: Int, entryId: String, snapshots imported: [BearyEntrySnapshot],
        pendingStarred importedPending: [String: Bool]?, pendingClear importedClear: Bool?
    ) -> Int {
        let capturedGeneration = generation(for: accountId)
        return ioQueue.sync {
            guard capturedGeneration == generation(for: accountId),
                  let url = fileURL(accountId: accountId, entryId: entryId) else { return -1 }
            var record = Record(savedAt: Date().timeIntervalSince1970, snapshots: [],
                                pendingStarred: nil, pendingClear: nil)
            if FileManager.default.fileExists(atPath: url.path) {
                // 文件在却读不出／解不出：不按空记录覆盖写回丢原
                // 数据，直接失败（调用方计未恢复）。
                guard let data = try? Data(contentsOf: url) else { return -1 }
                let decoder = BearyJSON.decoder
                guard let existing = try? decoder.decode(Record.self, from: data)
                else { return -1 }
                record = existing
            }
            var merged = record.snapshots
            // 改号预留本批全部 id，不占用包内后续快照的负 id；
            // 改号映射同步给 pendingStarred 键（键是快照 id 串）。
            var reservedIds = Set(merged.compactMap { $0.id })
                .union(imported.compactMap { $0.id })
            var pendingIdRemap: [String: String] = [:]
            for var snapshot in imported {
                snapshot.entryId = entryId
                // N109/N132：无日期补导入时刻；极值 id 按无 id 判重，不走改号减法。
                if (snapshot.createdAt ?? 0) <= 0 { snapshot.createdAt = Date.nowMs }
                if let sid = snapshot.id, sid < -9_000_000_000_000_000 { snapshot.id = nil }
                // D24：导入快照未来时间戳入库前钳（原始值记侧表）。
                snapshot.createdAt = BearyClockClamp.clampMs(
                    snapshot.createdAt, kind: "snapshot",
                    id: "\(entryId)/\(snapshot.id ?? 0)",
                    field: "createdAt")
                let matchIndex: Int?
                if let snapshotId = snapshot.id {
                    matchIndex = merged.firstIndex { $0.id == snapshotId }
                } else {
                    matchIndex = merged.firstIndex {
                        $0.id == nil && $0.createdAt == snapshot.createdAt
                            && ($0.title ?? "") == (snapshot.title ?? "")
                            && ($0.content ?? "") == (snapshot.content ?? "")
                    }
                }
                if let index = matchIndex {
                    // 负 id 是本机毫秒生成，跨设备同毫秒会撞号：同 id
                    // 但正文／标题不同是两条不同快照，改号并存不吞。
                    // 正 id 是服务端 id，同 id 即同一条，星标取大。
                    let existing = merged[index]
                    if (snapshot.id ?? 0) < 0,
                       (existing.content ?? "") != (snapshot.content ?? "")
                        || (existing.title ?? "") != (snapshot.title ?? "") {
                        // 重导同一包：改号版已在本地（同创建时间＋
                        // 标题＋正文）则不重复追加，幂等。
                        let alreadyImported = merged.first {
                            $0.id != snapshot.id
                                && $0.createdAt == snapshot.createdAt
                                && ($0.title ?? "") == (snapshot.title ?? "")
                                && ($0.content ?? "") == (snapshot.content ?? "")
                        }
                        if let alreadyImported {
                            if let localId = alreadyImported.id,
                               let snapshotId = snapshot.id {
                                pendingIdRemap[String(snapshotId)] = String(localId)
                            }
                        } else {
                            var reassigned = snapshot
                            var newId = (snapshot.id ?? -1).saturatingSubtract(1)
                            while reservedIds.contains(newId), newId > Int.min { newId -= 1 }
                            reservedIds.insert(newId)
                            reassigned.id = newId
                            if let snapshotId = snapshot.id {
                                pendingIdRemap[String(snapshotId)] = String(newId)
                            }
                            merged.append(reassigned)
                        }
                    } else if snapshot.isStarred {
                        merged[index].starred = 1
                    }
                } else {
                    merged.append(snapshot)
                }
            }
            var pending = record.pendingStarred ?? [:]
            for (key, value) in importedPending ?? [:] {
                let remappedKey = pendingIdRemap[key] ?? key
                if pending[remappedKey] == nil {
                    pending[remappedKey] = value
                }
            }
            record.pendingStarred = pending.nilIfEmpty
            record.pendingClear = (record.pendingClear == true || importedClear == true) ? true : nil
            let nowMs = Date.nowMs
            record.snapshots = pruned(merged, nowMs: nowMs)
                .sorted { ($0.createdAt ?? 0) > ($1.createdAt ?? 0) }
            record.savedAt = Date().timeIntervalSince1970
            let encoder = BearyJSON.encoder
            guard BearyStoreSchema.mayWrite(to: url),
                  let data = BearyStoreSchema.encodeObject(record, encoder: encoder) else { return -1 }
            do {
                try FileManager.ensureDirectory(at: url.deletingLastPathComponent())
                try data.writeAtomically(to: url)
            } catch {
                return -1
            }
            enforceLimit(accountId: accountId)
            return record.snapshots.count
        }
    }

    /// 清某账号桶全部快照缓存（注销路径调；退出登录不清，与详情缓存同口径）。
    static func purge(accountId: Int) {
        bumpGeneration(for: accountId)
        ioQueue.async {
            guard let base = baseDirectory() else { return }
            let prefix = "\(filePrefix)-1_"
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
        let prefix = "\(filePrefix)-1_"
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: base.path) else { return }
        let files = names.filter { $0.hasPrefix(prefix) }.map { name -> (url: URL, modified: Date) in
            let url = base.appendingPathComponent(name)
            let modified = FileManager.default.modificationDate(at: url) ?? .distantPast
            return (url, modified)
        }
        guard files.count > maxFilesPerAccount else { return }
        for victim in files.sorted(by: { $0.modified < $1.modified }).prefix(files.count - maxFilesPerAccount) {
            try? FileManager.default.removeItem(at: victim.url)
        }
    }
}

// MARK: - 快照与当前版对比（小细节6，2026-12-15 Li 批准、三方修正版）
//
// 纯 Foundation 引擎：段落对齐（LCS）→ 段内句对齐（LCS）→ 相似句配对
// 只标字级差异片段；低相似拆成删除＋新增。新增句原位淡显、删除句
// 删除线留原位由 UI 层渲染，本层只给段与计数。
// 上限与取消：总字数或对齐表超限时降为段落级（只做段落精确对齐，
// 不再句配对）；isCancelled 在 DP 与配对循环里周期检查，取消回 nil。
// [mood:] 记号先剥掉（与 bodySentences 同口径）：对比正文按纯文本
// 排版算高亮区间，记号渲染成图会让区间错位。

enum BearySnapshotDiff {
    enum SegmentKind {
        case unchanged
        case changed
        case added
        case deleted
        /// 大量连续删除折叠成一段，oldText 为全部被删文字，UI 点按展开。
        case collapsedDeleted
    }

    struct Segment {
        var kind: SegmentKind
        var oldText: String
        var newText: String
        /// changed 时 newText 内真正改动的字级区间（NSString 口径）。
        var highlightRangeInNew: NSRange?
        /// collapsedDeleted 折叠的删除段数。
        var collapsedCount: Int = 0

        var displayText: String {
            switch kind {
            case .deleted, .collapsedDeleted: return oldText
            case .unchanged, .changed, .added: return newText
            }
        }
        var isActionable: Bool { kind != .unchanged }
    }

    struct Result {
        var segments: [Segment]
        var changedCount: Int
        var addedCount: Int
        var deletedCount: Int
        var isNoChange: Bool { changedCount == 0 && addedCount == 0 && deletedCount == 0 }
    }

    /// 超过此总字数降段落级；对齐表（n×m）超过此格数同样降级/放弃句级。
    private static let paragraphOnlyCharLimit = 80_000
    private static let alignCellLimit = 400_000
    private static let paragraphPairThreshold = 0.30
    private static let sentencePairThreshold = 0.40
    /// 连续删除超过此段数或字数折叠。
    private static let collapseSegmentLimit = 3
    private static let collapseCharLimit = 240

    static func compute(old rawOld: String, new rawNew: String,
                        isCancelled: () -> Bool = { false }) -> Result? {
        let old = stripMoodMarkers(rawOld)
        let new = stripMoodMarkers(rawNew)
        if old == new {
            return Result(segments: old.isEmpty ? [] : [Segment(kind: .unchanged, oldText: old, newText: new)],
                          changedCount: 0, addedCount: 0, deletedCount: 0)
        }
        let paragraphOnly = old.count + new.count > paragraphOnlyCharLimit
        let oldParagraphs = splitParagraphs(old)
        let newParagraphs = splitParagraphs(new)
        guard let blocks = align(oldParagraphs, newParagraphs, isCancelled: isCancelled) else {
            // 段落对齐表都超限：整篇按一处改动给，不硬算。
            if isCancelled() { return nil }
            return makeResult([changedSegment(old: old, new: new)])
        }
        var segments: [Segment] = []
        for block in blocks {
            if isCancelled() { return nil }
            switch block {
            case .equal(let text):
                segments.append(Segment(kind: .unchanged, oldText: text, newText: text))
            case .replace(let olds, let news):
                if paragraphOnly {
                    segments += olds.map { Segment(kind: .deleted, oldText: $0, newText: "") }
                    segments += news.map { Segment(kind: .added, oldText: "", newText: $0) }
                } else {
                    guard let paired = pairBlocks(olds: olds, news: news,
                                                  threshold: paragraphPairThreshold,
                                                  isCancelled: isCancelled) else { return nil }
                    for item in paired {
                        switch item {
                        case .pair(let o, let n):
                            guard let inner = sentenceDiff(old: o, new: n, isCancelled: isCancelled) else { return nil }
                            segments += inner
                        case .deleted(let o):
                            segments.append(Segment(kind: .deleted, oldText: o, newText: ""))
                        case .added(let n):
                            segments.append(Segment(kind: .added, oldText: "", newText: n))
                        }
                    }
                }
            }
        }
        return makeResult(segments)
    }

    // MARK: 段内句级

    private static func sentenceDiff(old: String, new: String,
                                     isCancelled: () -> Bool) -> [Segment]? {
        if old == new { return [Segment(kind: .unchanged, oldText: old, newText: new)] }
        let oldSentences = splitSentences(old)
        let newSentences = splitSentences(new)
        guard let blocks = align(oldSentences, newSentences, isCancelled: isCancelled) else {
            return isCancelled() ? nil : [changedSegment(old: old, new: new)]
        }
        var segments: [Segment] = []
        for block in blocks {
            if isCancelled() { return nil }
            switch block {
            case .equal(let text):
                segments.append(Segment(kind: .unchanged, oldText: text, newText: text))
            case .replace(let olds, let news):
                guard let paired = pairBlocks(olds: olds, news: news,
                                              threshold: sentencePairThreshold,
                                              isCancelled: isCancelled) else { return nil }
                for item in paired {
                    switch item {
                    case .pair(let o, let n): segments.append(changedSegment(old: o, new: n))
                    case .deleted(let o): segments.append(Segment(kind: .deleted, oldText: o, newText: ""))
                    case .added(let n): segments.append(Segment(kind: .added, oldText: "", newText: n))
                    }
                }
            }
        }
        return segments
    }

    /// 相似句配对成 changed：公共前后缀之外才是改动片段，只高亮那段。
    private static func changedSegment(old: String, new: String) -> Segment {
        let oldChars = Array(old)
        let newChars = Array(new)
        var prefix = 0
        while prefix < min(oldChars.count, newChars.count), oldChars[prefix] == newChars[prefix] {
            prefix += 1
        }
        var suffix = 0
        while suffix < min(oldChars.count, newChars.count) - prefix,
              oldChars[oldChars.count - 1 - suffix] == newChars[newChars.count - 1 - suffix] {
            suffix += 1
        }
        let head = String(newChars[..<prefix])
        let middle = String(newChars[prefix..<(newChars.count - suffix)])
        let range = NSRange(location: (head as NSString).length,
                            length: (middle as NSString).length)
        return Segment(kind: .changed, oldText: old, newText: new,
                       highlightRangeInNew: range.length > 0 ? range : nil)
    }

    // MARK: 对齐（LCS）与配对

    private enum Block {
        case equal(String)
        case replace(olds: [String], news: [String])
    }

    private enum Paired {
        case pair(old: String, new: String)
        case deleted(String)
        case added(String)
    }

    /// 精确 LCS 对齐；表超限或取消回 nil（调用方降级）。
    private static func align(_ olds: [String], _ news: [String],
                              isCancelled: () -> Bool) -> [Block]? {
        let n = olds.count
        let m = news.count
        if n == 0 { return news.isEmpty ? [] : [.replace(olds: [], news: news)] }
        if m == 0 { return [.replace(olds: olds, news: [])] }
        guard n * m <= alignCellLimit else { return nil }
        var dp = [[Int]](repeating: [Int](repeating: 0, count: m + 1), count: n + 1)
        for i in stride(from: n - 1, through: 0, by: -1) {
            if i % 64 == 0, isCancelled() { return nil }
            for j in stride(from: m - 1, through: 0, by: -1) {
                dp[i][j] = olds[i] == news[j] ? dp[i + 1][j + 1] + 1 : max(dp[i + 1][j], dp[i][j + 1])
            }
        }
        var blocks: [Block] = []
        var pendingOld: [String] = []
        var pendingNew: [String] = []
        func flush() {
            if !pendingOld.isEmpty || !pendingNew.isEmpty {
                blocks.append(.replace(olds: pendingOld, news: pendingNew))
                pendingOld = []
                pendingNew = []
            }
        }
        var i = 0
        var j = 0
        while i < n, j < m {
            if olds[i] == news[j] {
                flush()
                blocks.append(.equal(olds[i]))
                i += 1
                j += 1
            } else if dp[i + 1][j] >= dp[i][j + 1] {
                pendingOld.append(olds[i])
                i += 1
            } else {
                pendingNew.append(news[j])
                j += 1
            }
        }
        while i < n { pendingOld.append(olds[i]); i += 1 }
        while j < m { pendingNew.append(news[j]); j += 1 }
        flush()
        return blocks
    }

    /// 替换块内按相似度贪心配对（保序输出：删除在前、配对/新增按新序）。
    private static func pairBlocks(olds: [String], news: [String], threshold: Double,
                                   isCancelled: () -> Bool) -> [Paired]? {
        var usedOld = Set<Int>()
        var matchForNew: [Int: Int] = [:]
        // 候选对按相似度从高到低贪心占用，避免先到先得配错。
        var candidates: [(score: Double, old: Int, new: Int)] = []
        for (oi, o) in olds.enumerated() {
            if isCancelled() { return nil }
            for (ni, n) in news.enumerated() {
                let score = similarity(o, n)
                if score >= threshold { candidates.append((score, oi, ni)) }
            }
        }
        for candidate in candidates.sorted(by: { $0.score > $1.score }) {
            if usedOld.contains(candidate.old) || matchForNew[candidate.new] != nil { continue }
            usedOld.insert(candidate.old)
            matchForNew[candidate.new] = candidate.old
        }
        var result: [Paired] = []
        for (oi, o) in olds.enumerated() where !usedOld.contains(oi) {
            result.append(.deleted(o))
        }
        for (ni, n) in news.enumerated() {
            if let oi = matchForNew[ni] {
                result.append(.pair(old: olds[oi], new: n))
            } else {
                result.append(.added(n))
            }
        }
        return result
    }

    /// Dice 二元组相似度（去空白后）；短文本回落字符集重合。
    private static func similarity(_ a: String, _ b: String) -> Double {
        let x = a.filter { !$0.isWhitespace }
        let y = b.filter { !$0.isWhitespace }
        if x.isEmpty || y.isEmpty { return 0 }
        if x == y { return 1 }
        // 短句二元组太少、阈值量化失真：4 字内只认包含关系。
        if min(x.count, y.count) <= 4 {
            return (x.contains(y) || y.contains(x)) ? 0.8 : 0
        }
        func bigrams(_ s: String) -> [String: Int] {
            let chars = Array(s)
            guard chars.count > 1 else { return [s: 1] }
            var counts: [String: Int] = [:]
            for i in 0..<(chars.count - 1) {
                counts[String(chars[i...i + 1]), default: 0] += 1
            }
            return counts
        }
        let bx = bigrams(x)
        let by = bigrams(y)
        var overlap = 0
        for (gram, count) in bx { overlap += min(count, by[gram] ?? 0) }
        let total = bx.values.reduce(0, +) + by.values.reduce(0, +)
        return total == 0 ? 0 : 2.0 * Double(overlap) / Double(total)
    }

    // MARK: 切分与收尾

    private static func stripMoodMarkers(_ text: String) -> String {
        text.replacingOccurrences(of: #"\[mood:[^\]]*\]"#, with: "", options: .regularExpression)
    }

    /// 段落切分：换行附在段尾保留，拼回与原文一致。
    private static func splitParagraphs(_ text: String) -> [String] {
        var paragraphs: [String] = []
        var current = ""
        for ch in text {
            current.append(ch)
            if ch == "\n" {
                paragraphs.append(current)
                current = ""
            }
        }
        if !current.isEmpty { paragraphs.append(current) }
        return paragraphs
    }

    /// 句切分：句末标点与换行断句，标点留在句尾，拼回与原文一致。
    private static func splitSentences(_ text: String) -> [String] {
        var sentences: [String] = []
        var current = ""
        for ch in text {
            current.append(ch)
            if "。！？!?…；;".contains(ch) || ch == "\n" {
                sentences.append(current)
                current = ""
            }
        }
        if !current.isEmpty { sentences.append(current) }
        return sentences
    }

    private static func makeResult(_ segments: [Segment]) -> Result {
        var changed = 0
        var added = 0
        var deleted = 0
        for segment in segments {
            switch segment.kind {
            case .changed: changed += 1
            case .added: added += 1
            case .deleted: deleted += 1
            case .unchanged, .collapsedDeleted: break
            }
        }
        return Result(segments: collapseDeletions(segments),
                      changedCount: changed, addedCount: added, deletedCount: deleted)
    }

    /// 大量连续删除折叠成一段（点按展开在 UI 层），避免删除线刷屏。
    private static func collapseDeletions(_ segments: [Segment]) -> [Segment] {
        var result: [Segment] = []
        var run: [Segment] = []
        func flushRun() {
            let chars = run.reduce(0) { $0 + $1.oldText.count }
            if run.count > collapseSegmentLimit || chars > collapseCharLimit {
                result.append(Segment(kind: .collapsedDeleted,
                                      oldText: run.map(\.oldText).joined(),
                                      newText: "", collapsedCount: run.count))
            } else {
                result += run
            }
            run = []
        }
        for segment in segments {
            if segment.kind == .deleted {
                run.append(segment)
            } else {
                flushRun()
                result.append(segment)
            }
        }
        flushRun()
        return result
    }
}
