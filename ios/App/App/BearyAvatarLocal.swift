import UIKit

// Personal avatar bytes and hashes stay local. Never fetch an old server fallback.
enum BearyAvatarLocal {

    /// 当前账号 id（游客 -1，与本地桶同口径）。
    static var accountId: Int {
        SessionManager.shared.currentUser?.id ?? -1
    }

    /// 本人头像显示 URL：本地哈希优先，墓碑 nil，无本地记录则用占位。
    /// 哈希字节未同步到本机时回 nil——首字母占位、无动画、不亮重试，
    /// 同步到达后重配即显图（不走模糊占位，那是日记图的口径）。
    static func ownAvatarURL(serverPath: String?, accountId: Int? = nil) -> URL? {
        let record = BearyProfileAssetsStore.set(accountId: accountId ?? Self.accountId).avatar
        if let hash = record.hash {
            guard BearyProfileAssetsStore.hasAssetData(forHash: hash) else { return nil }
            return URL(string: "https://teddyhn.com/beary/api/images/\(hash)")
        }
        return nil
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
