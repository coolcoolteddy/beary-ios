import UIKit

// ===== 头像本地化：显示读本地哈希＋旧服务端头像迁移（切片 1）=====
//
// 头像不再过服务器：选图方裁压缩后存本地持久目录＋哈希记录
// （BearyProfileAssetsStore），随 iCloud／LAN／WebDAV 通用腿同步。
// 显示侧统一走本文件：本地记录有哈希且字节在本机时回哈希伪 URL
// （图片加载器拦截只读本机，未同步不走服务器）；记录是墓碑时回 nil
// （首字母占位，不回落旧服务端图）；记录仍是远古空（尚未迁移／同步
// 到）时回落旧服务端路径，迁移完成或同步到达后自然切本地。
// 本文件只进 App target（碰 SessionManager／图片加载器）。

enum BearyAvatarLocal {

    /// 当前账号 id（游客 -1，与本地桶同口径）。
    static var accountId: Int {
        SessionManager.shared.currentUser?.id ?? -1
    }

    /// 本人头像显示 URL：本地哈希优先，墓碑 nil，未迁移回落服务端路径。
    /// 哈希字节未同步到本机时回 nil——首字母占位、无动画、不亮重试，
    /// 同步到达后重配即显图（不走模糊占位，那是日记图的口径）。
    static func ownAvatarURL(serverPath: String?, accountId: Int? = nil) -> URL? {
        let record = BearyProfileAssetsStore.set(accountId: accountId ?? Self.accountId).avatar
        if let hash = record.hash {
            guard BearyProfileAssetsStore.hasAssetData(forHash: hash) else { return nil }
            return URL(string: "https://teddyhn.com/beary/api/images/\(hash)")
        }
        if !record.isEmpty {
            // 主动移除的墓碑：不回落旧服务端头像。
            return nil
        }
        return BearyImageURLs.avatarURL(serverPath)
    }

    /// slug 识别缓存：账号 -> (头像哈希, slug)。卡片/头像 configure
    /// 每行都会问一次，命中缓存不再同步读盘＋哈希（性能口径批 18）；
    /// 换头像哈希变了自然失效。字节未同步到本机时不写缓存——同步
    /// 到达后同哈希还要能识别出黄脸，不能把 nil 钉死。
    private static var slugCache: [Int: (hash: String, slug: String?)] = [:]
    private static let slugCacheLock = NSLock()

    /// 本人已选黄脸 slug（动态显示层识别）：本地头像字节命中
    /// Doodles 才回 slug；照片/存量其他包/无头像回 nil。
    static func ownDoodlesSlug(accountId: Int? = nil) -> String? {
        let id = accountId ?? Self.accountId
        guard let hash = BearyProfileAssetsStore.set(accountId: id).avatar.hash else {
            slugCacheLock.lock()
            slugCache[id] = nil
            slugCacheLock.unlock()
            return nil
        }
        slugCacheLock.lock()
        if let cached = slugCache[id], cached.hash == hash {
            slugCacheLock.unlock()
            return cached.slug
        }
        slugCacheLock.unlock()
        guard let data = BearyProfileAssetsStore.avatarData(accountId: id) else {
            return nil
        }
        let slug = BearyWinkfoldAvatars.doodlesSlug(forData: data)
        slugCacheLock.lock()
        slugCache[id] = (hash: hash, slug: slug)
        slugCacheLock.unlock()
        return slug
    }

    /// 这篇是不是本人的（与 entryAvatarURL 同口径）。
    static func isOwnEntry(_ entry: Entry) -> Bool {
        let currentId = SessionManager.shared.currentUser?.id
        return entry.isMine == true
            || entry.authorId == SessionManager.localAccountId
            || (currentId != nil && entry.authorId == currentId)
            || (currentId == nil && entry.authorId == nil)
    }

    /// 日记卡作者头像：本人的篇读本地头像，他人的篇（存量数据）走
    /// 篇上带的 authorAvatar 服务端路径。
    static func entryAvatarURL(entry: Entry) -> URL? {
        if isOwnEntry(entry) {
            return ownAvatarURL(serverPath: entry.authorAvatar)
        }
        return BearyImageURLs.avatarURL(entry.authorAvatar)
    }
}

// MARK: - 旧头像迁移

/// 登录用户首次跑新版：本地无头像记录且 /me 有 avatar 时，把旧图
/// 下回本地（下载字节 -> 哈希 -> 落持久目录 -> 建记录），之后显示与
/// 同步全走本地。确认落盘后本应调服务端清理——清理端点现不存在，
/// 本片只下回不清，服务端副本留切片 4 统一清（写端点关闭＋宽限期
/// 亦在切片 4）。失败保留旧 URL 显示 fallback、下次 kick 重试，不丢图；
/// 映射（账号 -> 已迁移的服务端头像串）防重复迁移。
enum BearyAvatarMigration {

    private static let mappingKeyPrefix = "beary.v2.profileAssets.migratedAvatar."
    private static var inFlightAccountIds = Set<Int>()
    private static let lock = NSLock()

    /// 登录态 kick 时调（AppDelegate 接 onKickForLoggedInUser）。
    /// 主线程调（currentUser 读取口径）；下载与落盘在后台完成。
    static func run(accountId: Int) {
        guard accountId > 0,
              SessionManager.shared.currentUser?.id == accountId,
              let serverAvatar = SessionManager.shared.currentUser?.avatar,
              !serverAvatar.isEmpty else { return }
        let record = BearyProfileAssetsStore.set(accountId: accountId).avatar
        // 已有真记录或墓碑：已迁移／已本地设置／已移除，不再下回旧图。
        guard record.isEmpty else { return }
        // 游客头像先并入：并入成功即有记录，不再迁移服务端旧图
        // （游客在本机明确设的头像优先于服务端存量）。
        if BearyProfileAssetsStore.adoptGuestAvatarIfNeeded(accountId: accountId) { return }

        // 映射只记「这份服务端头像已下回过」（切片 4 清理时凭它认
        // 已迁移账号）；防重复迁移靠上面的记录守卫——记录在就不重下，
        // 记录不在（如被清）时重下同一份是恢复、不是重复。
        let mappingKey = mappingKeyPrefix + String(accountId)

        lock.lock()
        guard !inFlightAccountIds.contains(accountId) else {
            lock.unlock()
            return
        }
        inFlightAccountIds.insert(accountId)
        lock.unlock()

        let finish: (Data?) -> Void = { data in
            lock.lock()
            inFlightAccountIds.remove(accountId)
            lock.unlock()
            guard let data, !data.isEmpty, data.count <= 5 * 1024 * 1024,
                  UIImage(data: data) != nil else {
                // 失败：不写映射、不建记录，旧 URL fallback 继续显示，
                // 下次 kick 重试。
                return
            }
            DispatchQueue.global(qos: .utility).async {
                // 落盘前再核账号与记录：迁移期间用户可能已本地换了
                // 头像或切号，本地新记录恒优先，不被旧图盖掉。
                guard BearyProfileAssetsStore.set(accountId: accountId).avatar.isEmpty,
                      let hash = BearyProfileAssetsStore.storeAssetData(data) else { return }
                BearyProfileAssetsStore.setAvatar(hash: hash, accountId: accountId)
                UserDefaults.standard.set(serverAvatar, forKey: mappingKey)
                DispatchQueue.main.async {
                    guard SessionManager.shared.currentUser?.id == accountId else { return }
                    BearyEntrySync.shared.kickProfileAssetsForCurrentUser()
                }
            }
        }

        if serverAvatar.hasPrefix("data:"),
           let comma = serverAvatar.firstIndex(of: ","),
           let data = Data(base64Encoded: String(serverAvatar[serverAvatar.index(after: comma)...])) {
            finish(data)
            return
        }
        guard let url = BearyImageURLs.avatarURL(serverAvatar) else {
            finish(nil)
            return
        }
        // 走图片加载器取字节：白名单＋重定向守门＋账号桶缓存同口径。
        BearyImageLoader.shared.fetchRawData(url: url) { data in
            finish(data)
        }
    }
}
