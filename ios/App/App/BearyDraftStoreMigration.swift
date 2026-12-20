import Foundation

// O-2 拆分：账号迁移与旧数据迁移（自 BearyDraftFiles.swift 纯搬移，零行为变化）

/// v2 旧结构（仅用于首次读取迁移；字段与旧单槽 BearyDraft 一致）。
private struct BearyDraftV2Data: Decodable {
    var content: String
    var images: [BearyDraftImageItem]
    var clientReq: String
    var updatedAt: TimeInterval
}

/// v1 旧结构（仅用于首次读取迁移；字段与旧 NativeDraft 一致）。
private struct BearyDraftV1Data: Decodable {
    var content: String
    var imageKeys: [String]
    var updatedAt: TimeInterval
}

extension BearyDraftStore {

    /// 账号隔离 1 号：切换账号时调用。分桶路径随 currentAccountId 自动切换，
    /// 本存储无内存态故无需清内存；返回 true = 本次把旧全局 v3 文件迁移到了
    /// 该账号名下（调用方据此首启一次 toast 明示，之后旧文件已消失不再触发）。
    /// 旧全局图片目录一并合并进该账号图片目录（全部移走且目录为空才删旧目录，
    /// 任一失败/重名跳过即保留旧目录 + 记诊断日志，不在登录流程弹 toast）。
    /// S1：主线程只提交账号（同步改内存态 currentAccountId），旧文件迁移
    ///（旧图排除属性 sweep + 旧图目录合并 + 旧全局 v3 文件迁移）按捕获账号
    /// 进入后台串行队列 ioQueue，完成后主线程回调 onLegacyMigrated（true =
    /// 本次把旧全局 v3 文件迁移到了该账号名下，调用方据此 toast 一次；未迁
    /// 移时不回调）。同步 Bool 返回已取消：旧签名在主线程同步做文件迁移才
    /// 需要它；现迁移在后台排队，toast 改由完成回调驱动，调用方不得再按返
    /// 回值判断。迁移未完成时草稿入口由读路径兜底：loadAllResult 在目标文
    /// 件缺失时先读穿旧全局 v3 文件，旧草稿不会在窗口内误显为空；迁移任务
    /// 与 ioQueue 内写任务同队列串行，不插队。
    static func setAccount(_ id: Int?, onLegacyMigrated: ((Bool) -> Void)? = nil) {
        // 单桶（2026-12-15）：草稿不认账号，恒本地桶；入参只作触发旧迁移。
        currentAccountId = SessionManager.localAccountId
        let id = SessionManager.localAccountId
        ioQueue.async {
            let migrated = Self.migrateLegacyFiles(for: id)
            if migrated {
                DispatchQueue.main.async { onLegacyMigrated?(true) }
            }
        }
    }

    /// 后台迁移本体（ioQueue 内执行，调用方须已捕获账号）：
    /// sweep（幂等）→ 旧图目录合并 → 旧全局 v3 文件迁移 → 本地桶合并。
    /// 审计三轮第 2 项（setAccount 协调）：已排队写任务在 ioQueue 内持 writeLock
    /// 做读改写；本函数的文件迁移持同一把锁执行，不插队到同账号排队写任务之前。
    /// 捕获账号已使跨账号任务互不干扰，本锁只补同账号同文件的竞态；目录与文件
    /// 路径一律用捕获账号算，执行中不再重读 currentAccountId。
    private static func migrateLegacyFiles(for accountId: Int) -> Bool {
        // 审计 A 批：登录/切号时跑一次旧图排除备份属性 sweep（幂等，见函数注释）。
        BearyDraftImageStore.sweepClearExcludedFromBackupIfNeeded()
        writeLock.lock()
        defer { writeLock.unlock() }
        // 2026-10-29 修：图片目录合并从 JSON 迁移条件里拆出来——每次切号都跑，旧目录存在就重试，
        // 不再因 JSON 已迁走而跳过（此前失败留下的旧图再无重试机会）。
        mergeLegacyImageDir(for: accountId)
        var migrated = false
        if let legacyURL = legacyGlobalFileURL(),
           FileManager.default.fileExists(atPath: legacyURL.path),
           let targetURL = fileURL(for: accountId) {
            if !FileManager.default.fileExists(atPath: targetURL.path) {
                do {
                    try FileManager.default.moveItem(at: legacyURL, to: targetURL)
                    // B5：旧全局文件落进本账号桶即一次提交，旧快照失效。
                    noteCommittedWrite()
                    migrated = true
                } catch {
                    if let data = try? Data(contentsOf: legacyURL),
                       let drafts = BearyStoreSchema.decodeArrayStrict(BearyDraft.self, from: data, decoder: JSONDecoder()),
                       saveAll(drafts, forAccount: accountId) {
                        try? FileManager.default.removeItem(at: legacyURL)
                        migrated = true
                    }
                }
            } else if let legacyData = try? Data(contentsOf: legacyURL),
                      let legacyDrafts = BearyStoreSchema.decodeArrayStrict(BearyDraft.self, from: legacyData, decoder: JSONDecoder()),
                      let targetData = try? Data(contentsOf: targetURL),
                      let targetDrafts = BearyStoreSchema.decodeArrayStrict(BearyDraft.self, from: targetData, decoder: JSONDecoder()),
                      saveAll(mergedDrafts(target: targetDrafts, incoming: legacyDrafts), forAccount: accountId) {
                // 目标已有草稿时旧全局文件此前 stranded 不动、永不并入；
                // 与游客桶同口径并集＋冲突副本，写成才删旧源。
                noteCommittedWrite()
                try? FileManager.default.removeItem(at: legacyURL)
                migrated = true
            }
        }
        // 本地免登：登录/切号时把未登录本地桶的草稿并入本号桶（见 mergeLocalDraftBucket）。
        if accountId != SessionManager.localAccountId, mergeLocalDraftBucket(into: accountId) {
            migrated = true
        }
        return migrated
    }

    /// 草稿并集（游客桶／旧全局文件共用）：目标列表为底逐条并入。
    /// 同 id 内容相同（JSON sortedKeys 编码一致）去重；不同内容
    /// updatedAt 新者为主、同戳目标为主，输家换新 draftId＋新
    /// clientReq 追加为冲突副本——旧口径目标优先静默丢游客版，
    /// 同 id 编辑过的一版就此消失。冲突副本不改标题（不新造文案），
    /// updatedAt 保留输家原值，草稿箱按时间序自然排位。
    static func mergedDrafts(target: [BearyDraft], incoming: [BearyDraft]) -> [BearyDraft] {
        var result = target
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        func sameContent(_ a: BearyDraft, _ b: BearyDraft) -> Bool {
            guard let dataA = try? encoder.encode(a),
                  let dataB = try? encoder.encode(b) else { return false }
            return dataA == dataB
        }
        for draft in incoming {
            guard let index = result.firstIndex(where: { $0.draftId == draft.draftId }) else {
                result.append(draft)
                continue
            }
            let existing = result[index]
            var existingBody = existing
            var draftBody = draft
            existingBody.updatedAt = 0
            draftBody.updatedAt = 0
            if sameContent(existingBody, draftBody) {
                // 只差时间戳：留新者，不造内容相同的冲突副本。
                if draft.updatedAt > existing.updatedAt {
                    result[index] = draft
                }
                continue
            }
            var loser = draft.updatedAt > existing.updatedAt ? existing : draft
            if draft.updatedAt > existing.updatedAt {
                result[index] = draft
            }
            // 重试幂等：输家副本已在结果里（内容同、id 已换新）
            // 就不再造一份，整桶重试不累积冲突草稿。
            var loserBody = loser
            loserBody.draftId = ""
            loserBody.clientReq = ""
            loserBody.updatedAt = 0
            let copyExists = result.contains { candidate in
                guard candidate.draftId != draft.draftId else { return false }
                var candidateBody = candidate
                candidateBody.draftId = ""
                candidateBody.clientReq = ""
                candidateBody.updatedAt = 0
                return sameContent(candidateBody, loserBody)
            }
            if copyExists { continue }
            loser.draftId = newDraftId()
            loser.clientReq = newClientReq()
            result.append(loser)
        }
        return result
    }

    /// 单桶迁移：存量账号草稿整库并入单桶（mergedDrafts 并集＋冲突副本），
    /// 草稿图目录逐文件拷入（目标同名优先），源不删。调用方须已持 writeLock
    /// 或在启动迁移串行上下文调用。
    @discardableResult
    static func mergeLegacyDraftBucket(from sourceAccountId: Int) -> Bool {
        if sourceAccountId == SessionManager.localAccountId { return true }
        guard let base = FileManager.appSupportDirectory else { return false }
        let sourceURL = base.appendingPathComponent("beary_draft_v3_\(sourceAccountId).json")
        var ok = true
        if FileManager.default.fileExists(atPath: sourceURL.path) {
            guard let sourceData = try? Data(contentsOf: sourceURL),
                  let sourceDrafts = BearyStoreSchema.decodeArrayStrict(BearyDraft.self, from: sourceData, decoder: JSONDecoder()) else { return false }
            if !sourceDrafts.isEmpty {
                var targetDrafts: [BearyDraft] = []
                if let targetURL = fileURL(for: SessionManager.localAccountId),
                   FileManager.default.fileExists(atPath: targetURL.path) {
                    guard let targetData = try? Data(contentsOf: targetURL),
                          let decoded = BearyStoreSchema.decodeArrayStrict(BearyDraft.self, from: targetData, decoder: JSONDecoder()) else { return false }
                    targetDrafts = decoded
                }
                guard saveAll(mergedDrafts(target: targetDrafts, incoming: sourceDrafts),
                              forAccount: SessionManager.localAccountId) else { return false }
                noteCommittedWrite()
            }
        }
        let sourceImageDir = base.appendingPathComponent("beary_draft_images_\(sourceAccountId)", isDirectory: true)
        if FileManager.default.fileExists(atPath: sourceImageDir.path),
           let targetImageDir = BearyDraftImageStore.directory(forAccount: SessionManager.localAccountId) {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: sourceImageDir.path) else { return false }
            for name in names {
                let destination = targetImageDir.appendingPathComponent(name)
                if FileManager.default.fileExists(atPath: destination.path) { continue }
                do {
                    try FileManager.default.createDirectory(at: targetImageDir, withIntermediateDirectories: true)
                    try FileManager.default.copyItem(at: sourceImageDir.appendingPathComponent(name), to: destination)
                } catch {
                    try? FileManager.default.removeItem(at: destination)
                    ok = false
                }
            }
        }
        return ok
    }

    /// 本地免登：未登录本地桶（localAccountId）的草稿并入本号桶。
    /// 调用方须已持 writeLock（与 migrateLegacyFiles 同款）。
    /// 目标文件缺失时整文件移入（旧全局迁移同款）；目标已有时按
    /// mergedDrafts 并集＋冲突副本；任一文件解不出即不动、不删源
    /// 文件，下次切号再跑即重试。写盘成功才删源。
    /// 图片目录只在草稿合并成功后并（见 mergeLocalImageDir），免得图先走了、草稿还在旧桶。
    static func mergeLocalDraftBucket(into accountId: Int) -> Bool {
        // 单桶后源即活桶，自并会删活草稿；恒空操作。
        return true
        guard let localURL = fileURL(for: SessionManager.localAccountId),
              FileManager.default.fileExists(atPath: localURL.path),
              let targetURL = fileURL(for: accountId) else { return false }
        guard let localData = try? Data(contentsOf: localURL),
              let localDrafts = BearyStoreSchema.decodeArrayStrict(BearyDraft.self, from: localData, decoder: JSONDecoder()),
              !localDrafts.isEmpty else { return false }
        if !FileManager.default.fileExists(atPath: targetURL.path) {
            do {
                try FileManager.default.moveItem(at: localURL, to: targetURL)
                noteCommittedWrite()
                mergeLocalImageDir(for: accountId)
                return true
            } catch {
                // 移入失败时回落到解码合并（目标可能刚被并发写出）。
                guard let targetData = try? Data(contentsOf: targetURL),
                      let targetDrafts = BearyStoreSchema.decodeArrayStrict(BearyDraft.self, from: targetData, decoder: JSONDecoder()) else { return false }
                guard saveAll(mergedDrafts(target: targetDrafts, incoming: localDrafts), forAccount: accountId) else { return false }
                noteCommittedWrite()
                try? FileManager.default.removeItem(at: localURL)
                mergeLocalImageDir(for: accountId)
                return true
            }
        }
        guard let targetData = try? Data(contentsOf: targetURL),
              let targetDrafts = BearyStoreSchema.decodeArrayStrict(BearyDraft.self, from: targetData, decoder: JSONDecoder()) else { return false }
        guard saveAll(mergedDrafts(target: targetDrafts, incoming: localDrafts), forAccount: accountId) else { return false }
        noteCommittedWrite()
        try? FileManager.default.removeItem(at: localURL)
        mergeLocalImageDir(for: accountId)
        return true
    }

    /// 本地免登：未登录本地桶的图片目录并入本号桶（旧全局图片合并同款：逐个移入、
    /// 重名跳过、仅当源目录已空才删源目录；失败留待下次切号重试）。
    private static func mergeLocalImageDir(for accountId: Int) {
        guard let sourceDir = BearyDraftImageStore.directory(forAccount: SessionManager.localAccountId),
              let names = try? FileManager.default.contentsOfDirectory(atPath: sourceDir.path),
              let targetDir = BearyDraftImageStore.directory(forAccount: accountId) else { return }
        try? FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true, attributes: nil)
        for name in names {
            let src = sourceDir.appendingPathComponent(name)
            let dst = targetDir.appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath: dst.path) {
                try? FileManager.default.moveItem(at: src, to: dst)
            }
        }
        let remaining = (try? FileManager.default.contentsOfDirectory(atPath: sourceDir.path)) ?? []
        if remaining.isEmpty {
            try? FileManager.default.removeItem(at: sourceDir)
        } else {
            DiagFile.mark("draft-migrate local images retained: \(remaining.count) files")
        }
    }

    /// 旧全局图片目录合并（2026-10-29 从 setAccount 拆出独立函数）：旧全局目录文件逐个移入账号目录；
    /// 审计 A 批：仅当旧目录已空（全部移走）才删旧目录——重名跳过与移走失败的文件都会留在旧目录，
    /// 此时保留旧目录 + 记诊断日志，不在登录流程弹 toast；下次切号再跑即重试。
    private static func mergeLegacyImageDir(for accountId: Int) {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
        let legacyDir = base.appendingPathComponent(BearyDraftImageStore.directoryName, isDirectory: true)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: legacyDir.path),
              let targetDir = BearyDraftImageStore.directory(forAccount: accountId) else { return }
        try? FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true, attributes: nil)
        for name in names {
            let src = legacyDir.appendingPathComponent(name)
            let dst = targetDir.appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath: dst.path) {
                try? FileManager.default.moveItem(at: src, to: dst)
            }
        }
        let remaining = (try? FileManager.default.contentsOfDirectory(atPath: legacyDir.path)) ?? []
        if remaining.isEmpty {
            try? FileManager.default.removeItem(at: legacyDir)
        } else {
            DiagFile.mark("draft-migrate legacy images retained: \(remaining.count) files")
        }
    }

    /// 旧数据迁移（不写盘、不删旧源，写盘与删源由 loadAll 根据 saveAll 成败决定）：
    /// v2 单槽文件优先；无 v2 但有 v1 时迁 v1（key 项转无本地文件的 key 项，
    /// clientReq 新生成，照常走远程图显示）。有实质内容才成篇，空白旧槽不成篇。
    /// 返回 foundLegacy = 是否找到任一旧源（v2 文件或 v1 键）。
    static func migrateLegacyDrafts() -> (drafts: [BearyDraft], foundLegacy: Bool) {
        if let url = legacyV2FileURL(), let data = try? Data(contentsOf: url),
           let legacy = try? JSONDecoder().decode(BearyDraftV2Data.self, from: data) {
            let draft = BearyDraft(
                draftId: newDraftId(),
                content: legacy.content,
                images: legacy.images,
                clientReq: legacy.clientReq,
                updatedAt: legacy.updatedAt,
                weather: nil,
                recipientId: nil,
                recipientName: nil,
                recipientAvatar: nil,
                quoteId: nil,
                quoteAuthorName: nil,
                quoteAuthorAvatar: nil,
                quoteCreatedAt: nil,
                quoteContent: nil,
                quoteImages: [],
                quoteIsPublic: nil,
                quoteDeleted: false)
            if draft.hasContent {
                return (drafts: [draft], foundLegacy: true)
            }
            return (drafts: [], foundLegacy: true)
        }
        if let data = UserDefaults.standard.data(forKey: v1Key),
           let v1 = try? JSONDecoder().decode(BearyDraftV1Data.self, from: data) {
            let draft = BearyDraft(
                draftId: newDraftId(),
                content: v1.content,
                images: v1.imageKeys.map { BearyDraftImageItem(localFile: nil, serverKey: $0, state: .uploaded) },
                clientReq: newClientReq(),
                updatedAt: v1.updatedAt,
                weather: nil,
                recipientId: nil,
                recipientName: nil,
                recipientAvatar: nil,
                quoteId: nil,
                quoteAuthorName: nil,
                quoteAuthorAvatar: nil,
                quoteCreatedAt: nil,
                quoteContent: nil,
                quoteImages: [],
                quoteIsPublic: nil,
                quoteDeleted: false)
            if draft.hasContent {
                return (drafts: [draft], foundLegacy: true)
            }
            return (drafts: [], foundLegacy: true)
        }
        return (drafts: [], foundLegacy: false)
    }

    /// 删旧源：v2 文件 + v1 键（只在 v3 写盘成功后，或旧槽空白无物可迁时调用）。
    static func removeLegacySources() {
        if let url = legacyV2FileURL() {
            try? FileManager.default.removeItem(at: url)
        }
        UserDefaults.standard.removeObject(forKey: v1Key)
    }

}
