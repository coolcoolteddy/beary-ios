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
        if let hash = record.hash, BearyCrayonPortraits.name(forHash: hash) != nil {
            guard BearyProfileAssetsStore.hasAssetData(forHash: hash) else { return nil }
            return URL(string: "https://teddyhn.com/beary/api/images/\(hash)")
        }
        return nil
    }

    /// Identity-only recognition for old URL-based callers. Never load the
    /// retired photo to determine which portrait belongs to the current owner.
    static func matchesOwnAvatarURL(_ url: URL) -> Bool {
        guard let hash = BearyProfileAssetsStore.set(accountId: accountId).avatar.hash,
              BearyProfileAssetsStore.hasAssetData(forHash: hash) else { return false }
        return url.absoluteString == "https://teddyhn.com/beary/api/images/\(hash)"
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
