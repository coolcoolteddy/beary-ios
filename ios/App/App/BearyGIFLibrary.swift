import UIKit

// ===== 个人自定义心情图库（微信表情包模式）：本地库（切片 2）=====
//
// 表情不再过服务器：库记录走 profile-assets 通用同步腿的表情集合
// {hash, addedAt, deleted}（BearyProfileAssetsStore，iCloud／LAN／
// WebDAV 全集交换，哈希即 ID 并集去重、删除墓碑恒胜、超 100 按
// addedAt 降序＋hash 升序确定性截断）；字节存 Application Support
// 持久目录并镜像 SHA-256 媒体缓存。游客可用（-1 桶，登录后并入空
// 账号桶）。添加不插入正文；点选插入的记号不变——本地表情的
// rand 段就是完整哈希本身（64 位小写十六进制，正好落在现行
// [gif:[a-z0-9]+] 正则内），日记 images 数组里放哈希 key，解析按
// rand 在 images 里找回哈希、显示经哈希伪 URL 由图片加载器拦截
// 只读本机（未同步模糊／首帧占位，不走服务器）；旧日记的旧
// 服务端 key 记号与解析原样保留、不破。
//
// 旧服务端库迁移：登录 kick 时若从未迁完（或旧列表缓存还有未映射
// key），拉 gif-library 列表逐个下字节转哈希入库，服务端 key ->
// 哈希映射防重复；失败保留旧列表 fallback 显示并下次重试；服务端
// 清理端点不存在，只下回不清（切片 4）。未迁完的旧 key 仍出现在
// cachedKeys 尾部（fallback 显示／可插入旧记号），迁完即被哈希
// 条目取代。
// 部署目标 iOS 15.0、Swift 5.0——只用闭包回调，不用 async/await，不用 if-let 简写。

enum BearyGIFLibrary {

    static let maxCount = BearyProfileAssetsSet.emojiMaxCount
    static let libraryDidChangeNotification = Notification.Name("BearyGIFLibraryDidChange")

    /// 当前账号桶（游客 -1，与头像／日记本地桶同口径）。
    static var accountId: Int {
        SessionManager.shared.currentUser?.id ?? -1
    }

    // MARK: 旧服务端列表缓存（迁移 fallback 显示）

    private static func legacyCacheKey(accountId: Int) -> String {
        "beary.gifLibrary.\(accountId)"
    }

    /// 旧版按账号缓存的服务端 key 列表（旧代码游客存 "local" 桶、
    /// 游客本就 401 无库，不读它）。
    private static func legacyCachedKeys(accountId: Int) -> [String] {
        guard accountId > 0,
              let data = UserDefaults.standard.data(forKey: legacyCacheKey(accountId: accountId)),
              let keys = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return keys.filter { BearyGIF.isImageKey($0) && !BearyCloudKitSync.isContentHash($0) }
    }

    private static func saveLegacyCache(_ keys: [String], accountId: Int) {
        guard let data = try? JSONEncoder().encode(keys) else { return }
        UserDefaults.standard.set(data, forKey: legacyCacheKey(accountId: accountId))
    }

    /// 选择器列表：本地活表情哈希（最新在前）＋尚未迁完的旧服务端
    /// key（fallback，映射已有的不再重复出现）。
    static func cachedKeys(accountId: Int? = nil) -> [String] {
        let bucket = accountId ?? Self.accountId
        let local = BearyProfileAssetsStore.liveEmojiHashes(accountId: bucket)
        let mapping = BearyProfileAssetsStore.emojiMigrationMapping(accountId: bucket)
        let legacy = legacyCachedKeys(accountId: bucket).filter { mapping[$0] == nil }
        return local + legacy
    }

    static func contains(_ key: String, accountId: Int? = nil) -> Bool {
        cachedKeys(accountId: accountId).contains(key)
    }

    private static func postChanged() {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: libraryDidChangeNotification, object: nil)
        }
    }

    /// 选择器打开时调：本地库即时可用（游客亦然），回 loaded；
    /// 登录态顺带踢一次旧库迁移（未迁完才真跑），迁到的条目经
    /// libraryDidChangeNotification 跟帧刷新。失败态只留旧签名兼容，
    /// 本地读不会失败。
    enum RefreshResult { case loaded([String]), failed(cached: [String]) }

    static func refresh(completion: ((RefreshResult) -> Void)? = nil) {
        let bucket = accountId
        if bucket > 0 {
            migrateLegacyIfNeeded(accountId: bucket)
        }
        completion?(.loaded(cachedKeys(accountId: bucket)))
    }

    /// deletedBefore：这张以前删过、墓碑恒胜加不回来，与「已在库」
    /// 分开报，调用方提示 emoji.add.deleted_before，不再误报
    /// 「已添加」却在库里找不到（专家 r3 第 8 位）。墓碑恢复口径
    /// 未定，本支只区分文案、不动防复活语义。
    enum AddResult { case added, alreadyAdded, deletedBefore, full, notViewable, failed }

    private static func mapOutcome(_ outcome: BearyProfileAssetsStore.EmojiAddOutcome) -> AddResult {
        switch outcome {
        case .added: return .added
        case .alreadyAdded: return .alreadyAdded
        case .tombstoned: return .deletedBefore
        case .full: return .full
        }
    }

    /// 字节入库（选择器＋选图路）：先落盘校验哈希、后建记录；
    /// 回 (结果, 哈希)。满库／已删墓碑时字节仍已落盘（引用保留，
    /// 不建记录），与删除不删字节同口径。
    static func add(data: Data, completion: @escaping (AddResult, String?) -> Void) {
        let bucket = accountId
        DispatchQueue.global(qos: .userInitiated).async {
            guard let hash = BearyProfileAssetsStore.storeAssetData(data) else {
                DispatchQueue.main.async { completion(.failed, nil) }
                return
            }
            let outcome = BearyProfileAssetsStore.addEmoji(hash: hash, accountId: bucket)
            if outcome == .added {
                postChanged()
                DispatchQueue.main.async {
                    BearyEntrySync.shared.kickProfileAssetsForCurrentUser()
                }
            }
            DispatchQueue.main.async { completion(mapOutcome(outcome), hash) }
        }
    }

    /// 按 key 添加（长按已发日记图）：本地哈希图字节在本机即直接
    /// 入库（字节先提升进持久目录）；旧服务端 key 图先下回字节
    /// 转哈希入库并记映射。游客同样可用（旧 key 下载走图片加载器
    /// 的可见性口径，看不见即失败）。
    static func add(key: String, fingerprint: String? = nil, completion: @escaping (AddResult) -> Void) {
        let bucket = accountId
        if BearyCloudKitSync.isContentHash(key) {
            DispatchQueue.global(qos: .userInitiated).async {
                guard BearyProfileAssetsStore.assetData(forHash: key) != nil else {
                    DispatchQueue.main.async { completion(.failed) }
                    return
                }
                let outcome = BearyProfileAssetsStore.addEmoji(hash: key, accountId: bucket)
                if outcome == .added {
                    postChanged()
                    DispatchQueue.main.async {
                        BearyEntrySync.shared.kickProfileAssetsForCurrentUser()
                    }
                }
                DispatchQueue.main.async { completion(mapOutcome(outcome)) }
            }
            return
        }
        guard BearyGIF.isImageKey(key), let url = BearyImageURLs.imageURL(key: key, thumb: false) else {
            completion(.failed)
            return
        }
        BearyImageLoader.shared.fetchRawData(url: url) { data in
            guard let data = data, !data.isEmpty, data.count <= 5 * 1024 * 1024,
                  BearyGIF.isGIFData(data) || UIImage(data: data) != nil else {
                DispatchQueue.main.async { completion(.failed) }
                return
            }
            DispatchQueue.global(qos: .userInitiated).async {
                guard let hash = BearyProfileAssetsStore.storeAssetData(data) else {
                    DispatchQueue.main.async { completion(.failed) }
                    return
                }
                let outcome = BearyProfileAssetsStore.addEmoji(hash: hash, accountId: bucket)
                if outcome == .added || outcome == .alreadyAdded {
                    BearyProfileAssetsStore.recordEmojiMigration(serverKey: key, hash: hash, accountId: bucket)
                    postChanged()
                    DispatchQueue.main.async {
                        BearyEntrySync.shared.kickProfileAssetsForCurrentUser()
                    }
                }
                DispatchQueue.main.async { completion(mapOutcome(outcome)) }
            }
        }
    }

    /// 从我的库删掉：哈希条目写墓碑本地立即生效、不删字节（已发
    /// 日记引用保留）；未迁的旧 key 记抑制映射并移出 fallback
    /// 列表（服务端行不清，切片 4；本机不再下回）。恒成功。
    static func remove(key: String, completion: ((Bool) -> Void)? = nil) {
        let bucket = accountId
        if BearyCloudKitSync.isContentHash(key) {
            BearyProfileAssetsStore.removeEmoji(hash: key, accountId: bucket)
        } else {
            BearyProfileAssetsStore.recordEmojiMigration(serverKey: key, hash: "", accountId: bucket)
            var legacy = legacyCachedKeys(accountId: bucket)
            legacy.removeAll { $0 == key }
            saveLegacyCache(legacy, accountId: bucket)
        }
        postChanged()
        BearyEntrySync.shared.kickProfileAssetsForCurrentUser()
        completion?(true)
    }

    // MARK: - 旧服务端库迁移

    private static var migrationInFlight = Set<Int>()
    private static let migrationLock = NSLock()
    private static func migrationDoneKey(accountId: Int) -> String {
        "beary.v2.profileAssets.emojiMigrationDone.\(accountId)"
    }

    /// 登录 kick／选择器打开时调（主线程）。已迁完且旧缓存无未映射
    /// key 时直接返回；否则拉服务端列表逐个下回。本地库非空也跑
    /// （游客并入／已同步到本地库时，服务端存量仍须下回，映射＋
    /// 墓碑防重复与复活）；以迁完标记收口、不再拉。
    static func migrateLegacyIfNeeded(accountId: Int) {
        guard accountId > 0, SessionManager.shared.currentUser?.id == accountId else { return }
        let mapping = BearyProfileAssetsStore.emojiMigrationMapping(accountId: accountId)
        let unmappedLegacy = legacyCachedKeys(accountId: accountId).filter { mapping[$0] == nil }
        let done = UserDefaults.standard.bool(forKey: migrationDoneKey(accountId: accountId))
        guard !done || !unmappedLegacy.isEmpty else { return }

        migrationLock.lock()
        guard !migrationInFlight.contains(accountId) else {
            migrationLock.unlock()
            return
        }
        migrationInFlight.insert(accountId)
        migrationLock.unlock()

        BearyAPI.shared.gifLibraryList { result in
            DispatchQueue.main.async {
                switch result {
                case .failure:
                    finishMigration(accountId: accountId, completed: false)
                case .success(let resp):
                    let keys = (resp.keys ?? []).filter {
                        BearyGIF.isImageKey($0) && !BearyCloudKitSync.isContentHash($0)
                    }
                    saveLegacyCache(keys, accountId: accountId)
                    postChanged()
                    let plan = BearyProfileAssetsStore.emojiMigrationPlan(
                        serverKeys: keys,
                        mapping: BearyProfileAssetsStore.emojiMigrationMapping(accountId: accountId))
                    let baseMs = Int64(Date().timeIntervalSince1970 * 1000)
                    migrateNext(plan: plan, index: 0, baseMs: baseMs, accountId: accountId, anyFailure: false)
                }
            }
        }
    }

    private static func finishMigration(accountId: Int, completed: Bool) {
        migrationLock.lock()
        migrationInFlight.remove(accountId)
        migrationLock.unlock()
        if completed {
            UserDefaults.standard.set(true, forKey: migrationDoneKey(accountId: accountId))
        }
        postChanged()
    }

    /// 逐个下回（串行）：字节落盘校验后建记录并记映射；单张失败
    /// 记 anyFailure 继续其余，整轮不标迁完、下次重试失败的那些
    /// （已映射的不重下）。满库即停：剩余 key 留 fallback 显示，
    /// 用户删库后下次 kick 继续迁。
    private static func migrateNext(plan: [String], index: Int, baseMs: Int64, accountId: Int, anyFailure: Bool) {
        guard index < plan.count else {
            finishMigration(accountId: accountId, completed: !anyFailure)
            if SessionManager.shared.currentUser?.id == accountId {
                BearyEntrySync.shared.kickProfileAssetsForCurrentUser()
            }
            return
        }
        let key = plan[index]
        guard let url = BearyImageURLs.imageURL(key: key, thumb: false) else {
            migrateNext(plan: plan, index: index + 1, baseMs: baseMs, accountId: accountId, anyFailure: true)
            return
        }
        BearyImageLoader.shared.fetchRawData(url: url) { data in
            guard let data = data, !data.isEmpty, data.count <= 5 * 1024 * 1024,
                  BearyGIF.isGIFData(data) || UIImage(data: data) != nil else {
                DispatchQueue.main.async {
                    migrateNext(plan: plan, index: index + 1, baseMs: baseMs, accountId: accountId, anyFailure: true)
                }
                return
            }
            DispatchQueue.global(qos: .utility).async {
                guard let hash = BearyProfileAssetsStore.storeAssetData(data) else {
                    DispatchQueue.main.async {
                        migrateNext(plan: plan, index: index + 1, baseMs: baseMs, accountId: accountId, anyFailure: true)
                    }
                    return
                }
                let outcome = BearyProfileAssetsStore.addEmoji(
                    hash: hash, accountId: accountId, nowMs: baseMs - Int64(index))
                switch outcome {
                case .added, .alreadyAdded, .tombstoned:
                    BearyProfileAssetsStore.recordEmojiMigration(serverKey: key, hash: hash, accountId: accountId)
                    postChanged()
                    DispatchQueue.main.async {
                        migrateNext(plan: plan, index: index + 1, baseMs: baseMs, accountId: accountId, anyFailure: anyFailure)
                    }
                case .full:
                    DispatchQueue.main.async {
                        finishMigration(accountId: accountId, completed: false)
                    }
                }
            }
        }
    }
}
