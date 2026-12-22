import UIKit

// ===== 评论本地化：旧服务端评论迁移（切片 3）=====
//
// 评论本体与评论图不再过服务器：记录走 profile-assets 通用同步腿
// 的评论集合（BearyProfileAssetsStore，iCloud／LAN／WebDAV 全集
// 交换、新增并集、删除墓碑恒胜），图字节存 Application Support
// 持久目录并镜像 SHA-256 媒体缓存，显示经哈希伪 URL 由图片加载器
// 拦截只读本机（未同步模糊占位、不走服务器）。游客可用（-1 桶，
// 登录后按 uuid 并集并入账号桶）；只留本机篇评论本地可写、
// 外发时滤掉（BearyProfileAssetsStore.syncSet）。
//
// 旧服务端评论迁移（只下回不清，服务端清理留切片 4）：
// - 登录 kick 扫本地已有篇目（可读快照里本人、非 localOrigin、
//   非示例、未整篇迁完的篇，每轮上限 30 篇、本进程试过不重试），
//   逐篇拉 GET /entries/:id/notes，逐条下图字节转哈希、建本地
//   记录（确定性 uuid，多设备同迁不重复）、记服务端 id -> uuid
//   映射防重复；整篇全成功才标迁完，失败保留下轮重试。
// - 本地没有的篇不在扫的范围：服务端没有批量 notes 口，为迁
//   评论枚举全部服务端篇目代价过大；这类篇日后同步到本地或在
//   详情页打开时，由详情页单篇拉取迁移补上（见
//   fetchAndMigrateEntry），不丢。
// - localOrigin 篇（游客并入／导入、只存在本机）服务端无此篇，
//   不拉；只留本机篇若曾在服务端（标记前已同步）照拉——下回是
//   入站救援，迁入后外发过滤保证其评论不再出本机。
// - 未迁完的旧评论在详情页以旧数据 fallback 显示（签名 URL），
//   迁一条少一条；失败保留 fallback、下次重试。
// 本文件只进 App target（碰 SessionManager／图片加载器）。

enum BearyCommentLocal {

    /// 当前账号桶（游客 -1，与头像／表情／日记本地桶同口径）。
    static var accountId: Int {
        SessionManager.shared.currentUser?.id ?? -1
    }

    /// 评论图显示 URL：哈希伪 URL，图片加载器拦截只读本机
    /// （未同步模糊占位，不拿哈希去服务器要图）。
    static func imageURL(hash: String) -> URL? {
        URL(string: "https://teddyhn.com/beary/api/images/\(hash)")
    }
}

// MARK: - 旧服务端评论迁移

enum BearyCommentMigration {

    private static let lock = NSLock()
    private static var sweepInFlight = Set<Int>()
    private static var attemptedEntries = Set<String>()
    private static let maxEntriesPerRound = 30

    /// 登录 kick 时调（AppDelegate 接 onKickForLoggedInUser，主线程）。
    /// 后台扫本地篇目、串行逐篇迁移；迁到任何一条后踢 profile-assets
    /// 腿把记录与图字节带给对端。
    static func run(accountId: Int) {
        guard accountId > 0, SessionManager.shared.currentUser?.id == accountId else { return }
        lock.lock()
        guard !sweepInFlight.contains(accountId) else {
            lock.unlock()
            return
        }
        sweepInFlight.insert(accountId)
        lock.unlock()
        DispatchQueue.global(qos: .utility).async {
            // 用可读快照不用全量完整性口径（与历史媒体迁移同款：
            // 待同步篇使总数与标记对不上时 loadAllEntries 恒 nil，
            // 迁移会永远扫不到篇）。
            guard let entries = BearyEntrySyncStore.loadReadableEntries(accountId: accountId) else {
                finishSweep(accountId: accountId, migratedAny: false)
                return
            }
            let migrated = BearyProfileAssetsStore.commentMigratedEntryIds(accountId: accountId)
            var batch: [String] = []
            for entry in entries {
                guard let entryId = entry.id, !entryId.isEmpty,
                      !entry.isLocalOrigin,
                      !Entry.sampleEntryIds.contains(entryId),
                      !migrated.contains(entryId) else { continue }
                let attemptKey = "\(accountId)|\(entryId)"
                lock.lock()
                let seen = attemptedEntries.contains(attemptKey)
                if !seen { attemptedEntries.insert(attemptKey) }
                lock.unlock()
                if seen { continue }
                batch.append(entryId)
                if batch.count >= maxEntriesPerRound { break }
            }
            migrateEntries(batch, index: 0, accountId: accountId, migratedAny: false)
        }
    }

    private static func finishSweep(accountId: Int, migratedAny: Bool) {
        lock.lock()
        sweepInFlight.remove(accountId)
        lock.unlock()
        guard migratedAny else { return }
        DispatchQueue.main.async {
            guard SessionManager.shared.currentUser?.id == accountId else { return }
            BearyEntrySync.shared.kickProfileAssetsForCurrentUser()
        }
    }

    private static func migrateEntries(
        _ entryIds: [String], index: Int, accountId: Int, migratedAny: Bool
    ) {
        guard index < entryIds.count else {
            finishSweep(accountId: accountId, migratedAny: migratedAny)
            return
        }
        fetchAndMigrateEntry(
            entryId: entryIds[index], accountId: accountId,
            onLegacy: { _ in }, onProgress: {}
        ) { success in
            migrateEntries(
                entryIds, index: index + 1, accountId: accountId,
                migratedAny: migratedAny || success)
        }
    }

    /// 单篇拉取迁移（扫与详情页共用）：先拉旧列表经 onLegacy 交
    /// 调用方 fallback 显示，再逐条串行迁（已映射的跳过），每迁完
    /// 一条经 onProgress 通知刷新；整篇全成功标迁完、completion
    /// 回 true，拉取失败或任一条失败回 false（已迁的靠映射不
    /// 重复，未迁的留 fallback 下次重试）。回调均在主线程。
    static func fetchAndMigrateEntry(
        entryId: String, accountId: Int,
        onLegacy: @escaping ([BearyAPI.DiaryNote]) -> Void,
        onProgress: @escaping () -> Void,
        completion: @escaping (Bool) -> Void
    ) {
        guard accountId > 0 else {
            DispatchQueue.main.async { completion(false) }
            return
        }
        BearyAPI.shared.fetchDiaryNotes(entryId: entryId) { result in
            DispatchQueue.main.async {
                switch result {
                case .failure(let error):
                    // 本地优先新篇从未上服务端（localOrigin 非 true 也
                    // 触发迁移）：服务端无此篇回 404，等于无旧评论，
                    // 标迁完收口，不亮加载失败。401/403/网络照旧失败重试。
                    if case .notFound = error {
                        BearyProfileAssetsStore.markCommentEntryMigrated(
                            entryId: entryId, accountId: accountId)
                        onLegacy([])
                        completion(true)
                    } else {
                        completion(false)
                    }
                case .success(let resp):
                    let notes = resp.notes ?? []
                    onLegacy(notes)
                    let mapping = BearyProfileAssetsStore.commentMigrationMapping(accountId: accountId)
                    let planIds = Set(BearyProfileAssetsStore.commentMigrationPlan(
                        serverNoteIds: notes.map { $0.id }, mapping: mapping))
                    let plan = notes.filter { planIds.contains($0.id) }
                    migrateNotes(
                        plan, index: 0, entryId: entryId, accountId: accountId,
                        anyFailure: false, onProgress: onProgress
                    ) { success in
                        if success {
                            BearyProfileAssetsStore.markCommentEntryMigrated(
                                entryId: entryId, accountId: accountId)
                        }
                        completion(success)
                    }
                }
            }
        }
    }

    private static func migrateNotes(
        _ notes: [BearyAPI.DiaryNote], index: Int, entryId: String, accountId: Int,
        anyFailure: Bool, onProgress: @escaping () -> Void,
        completion: @escaping (Bool) -> Void
    ) {
        guard index < notes.count else {
            completion(!anyFailure)
            return
        }
        migrateNote(notes[index], entryId: entryId, accountId: accountId) { success in
            if success { onProgress() }
            migrateNotes(
                notes, index: index + 1, entryId: entryId, accountId: accountId,
                anyFailure: anyFailure || !success,
                onProgress: onProgress, completion: completion)
        }
    }

    /// 单条迁移：图先下字节落盘验哈希、后建记录、再记映射；
    /// 任一步失败回 false 且不记映射（fallback 保留、下次重试）。
    /// 已映射直接回 true。本地已有同 uuid 墓碑时建记录回墓碑、
    /// 仍记映射收口（删过的旧评论不复活）。纯空旧行（无文无图，
    /// 服务端本不应有）记映射抑制、不建记录。
    static func migrateNote(
        _ note: BearyAPI.DiaryNote, entryId: String, accountId: Int,
        completion: @escaping (Bool) -> Void
    ) {
        let uuid = BearyProfileAssetsStore.legacyCommentUUID(
            accountId: accountId, serverNoteId: note.id)
        if BearyProfileAssetsStore.commentMigrationMapping(accountId: accountId)[String(note.id)] != nil {
            DispatchQueue.main.async { completion(true) }
            return
        }
        let finish: (String?) -> Void = { imageHash in
            DispatchQueue.global(qos: .utility).async {
                let record = BearyProfileAssetsStore.addComment(
                    entryId: entryId, content: note.content, imageHash: imageHash,
                    accountId: accountId, uuid: uuid, createdAtMs: Int64(note.createdAt))
                DispatchQueue.main.async {
                    guard record != nil else {
                        completion(false)
                        return
                    }
                    BearyProfileAssetsStore.recordCommentMigration(
                        serverNoteId: note.id, uuid: uuid, accountId: accountId)
                    completion(true)
                }
            }
        }
        let hasImage = !(note.imageKey?.isEmpty ?? true)
            || !(note.imageUrl?.isEmpty ?? true)
        guard hasImage else {
            if note.content.isEmpty {
                BearyProfileAssetsStore.recordCommentMigration(
                    serverNoteId: note.id, uuid: uuid, accountId: accountId)
                DispatchQueue.main.async { completion(true) }
                return
            }
            finish(nil)
            return
        }
        // 原图优先：签名链接在手用它，否则按 key 现算（同旧显示口径）。
        let url = note.imageUrl.flatMap { URL(string: $0) }
            ?? note.imageKey.flatMap { BearyImageURLs.imageURL(key: $0, thumb: false) }
        guard let url else {
            DispatchQueue.main.async { completion(false) }
            return
        }
        BearyImageLoader.shared.fetchRawData(url: url) { data in
            guard let data, !data.isEmpty, data.count <= 8 * 1024 * 1024,
                  UIImage(data: data) != nil else {
                DispatchQueue.main.async { completion(false) }
                return
            }
            DispatchQueue.global(qos: .utility).async {
                guard let hash = BearyProfileAssetsStore.storeAssetData(data) else {
                    DispatchQueue.main.async { completion(false) }
                    return
                }
                finish(hash)
            }
        }
    }
}
