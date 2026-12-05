import UIKit

// MARK: - 好友第一期（App 侧共享关注状态机与缓存清理，关注/回关模型版）
//
// 契约（见 ~/workspace/friends-plan-20261101.md，2026-11-01 关注/回关模型版，
// 旧“直接加好友、申请/接受/拒绝”口径全部作废）：关注单向、不用对方同意；
// 对方回关后双方变互关，互关才算好友。仅好友可见与私信只认互关。
// 后端接口并行施工中：接口未上线前非 200 一律走调用方失败态（toast、不改本地态）。
//
// 状态机（状态一律调 GET /friends/state 实时取；任一方向拉黑 /
// 游客 / 本人 → 隐藏，由调用方先判）：
//   none（无关系）→ “关注”；following（我关他、未互关）→ “已关注”（点按进取关确认）；
//   followedBy（他关我、我未关）→ “回关”（点按即关注，成互关）；
//   mutual（互关）→ “互关”（点按进取关确认；取关后退为对方单向关注我）。
// 首帧例外（2026-11-28 延迟修）：进页可先画上次确认态的缓存占位
// （见 BearyFollowStateCache），进页仍并行实时取数重验，回包到达即纠正；
// 缓存永不代替实时取数，只解决“首帧无态可画”的延迟。
// 注意：App 只能查到“我拉黑的人”（BearyBlockedStore）；对方拉黑我时无 per-user
// 接口可查——此时关注按钮按“未拉黑”画出，点关注会被服务端 403，调用方只 toast，
// 不得把“查不到”说成“可关注”之外的任何保证。

extension Notification.Name {
    /// 关注关系变化广播（回关成互关 / 取关成功后发，无 object）：
    /// 广场好友段、关注流、他人主页、搜索行据此清缓存/重拉，防止取关后旧缓存里的
    /// 仅好友篇仍显示。单向关注不发（不产生可见内容变化）；拉黑另有广播。
    static let bearyFriendsChanged = Notification.Name("bearyFriendsChanged")
}

enum BearyFollowState {
    case none
    case following
    case followedBy
    case mutual

    /// state 回包派生：mutual 优先（后端同时给 mutual 时以它为准；只给两方向时
    /// 两真即互关）；缺字段一律按 false 计（fail-closed，不把“未给”画成关系）。
    init(response: BearyAPI.FollowStateResponse) {
        let following = response.following ?? false
        let followedBy = response.followedBy ?? false
        if response.mutual ?? false || (following && followedBy) {
            self = .mutual
        } else if following {
            self = .following
        } else if followedBy {
            self = .followedBy
        } else {
            self = .none
        }
    }
}

enum BearyFriends {

    /// 关注态首绘缓存（2026-11-28 延迟修）：只解决“首帧无态可画”的延迟，
    /// 不代替实时取数——每次进页仍并行调 state 接口重验，回包到达即纠正
    /// （缓存错了也只错一轮网络往返）。按（观看者 id，目标 id）分键，
    /// 切号即失效（键不同直接 miss，不读旧账号的态）。写点：state 回包
    /// 成功确认时与关注／取关点按成功确认时（confirmedFollowState 落点处）。
    enum BearyFollowStateCache {
        private static func key(viewerId: Int, targetId: Int) -> String {
            "beary_follow_state_cache_\(viewerId)_\(targetId)"
        }

        static func load(viewerId: Int, targetId: Int) -> BearyFollowState? {
            guard let raw = UserDefaults.standard.string(forKey: key(viewerId: viewerId, targetId: targetId)) else { return nil }
            switch raw {
            case "following": return .following
            case "followedBy": return .followedBy
            case "mutual": return .mutual
            case "none": return .none
            default: return nil
            }
        }

        static func save(_ state: BearyFollowState, viewerId: Int, targetId: Int) {
            let raw: String
            switch state {
            case .none: raw = "none"
            case .following: raw = "following"
            case .followedBy: raw = "followedBy"
            case .mutual: raw = "mutual"
            }
            UserDefaults.standard.set(raw, forKey: key(viewerId: viewerId, targetId: targetId))
        }
    }

    /// B2：关注变化广播里变动的对方 id 的 userInfo 键——通知页收到后只
    /// 更新那一个人的卡片，不全量重验；无 id 的旧广播仍走全量重验。
    static let friendsChangedUserIdKey = "userId"

    /// 取关在途去重：同一用户的取关请求在途时再次确认直接丢弃（私信删除
    /// deletingConversationPeerIds 同款口径）；请求结束（成功或失败）后移除。
    private static var unfollowingUserIds: Set<Int> = []

    /// 取关二次确认 sheet（仅弹框，不发请求）：确认回调由调用方接乐观更新＋请求。
    /// 文案与 confirmUnfollow 同款（同一 builder，不另起一套 copy）。
    static func confirmUnfollowAlert(from vc: UIViewController, displayName: String, mutual: Bool, onConfirmed: @escaping () -> Void) {
        presentUnfollowSheet(from: vc, displayName: displayName, mutual: mutual, onConfirmed: onConfirmed)
    }

    /// 取关二次确认（共享确认底 sheet，审计 r16 第 16 项；原系统 UIAlertController
    /// .alert，标题/正文/按钮文案一字不动；确认后才发请求，失败只 toast、不改态；
    /// 取关不给震动）。mutual 与单向关注的文案分开：互关取关会断双向可见性，
    /// 单向取关只断自己的关注流。叉叉/遮罩/下滑关闭与点“取消”同义（不发请求）。
    static func confirmUnfollow(from vc: UIViewController, displayName: String, userId: Int, mutual: Bool, onRemoved: @escaping () -> Void) {
        presentUnfollowSheet(from: vc, displayName: displayName, mutual: mutual) {
            guard !unfollowingUserIds.contains(userId) else { return }
            unfollowingUserIds.insert(userId)
            BearyAPI.shared.unfollowFriend(userId: userId) { result in
                DispatchQueue.main.async {
                    unfollowingUserIds.remove(userId)
                    switch result {
                    case .success:
                        clearDiaryCachesAndNotify(userId: userId)
                        onRemoved()
                    case .failure:
                        BearyToast.show(in: vc.view, message: "取消关注失败，请重试")
                    }
                }
            }
        }
    }

    private static func presentUnfollowSheet(from vc: UIViewController, displayName: String, mutual: Bool, onConfirmed: @escaping () -> Void) {
        let message = mutual
            ? "取消后不再是互关：互相看不到对方的「仅好友」日记。"
            : NSLocalizedString("friends.unfollow.non_mutual_note", comment: "")
        // displayName 一直透传却未用：标题改为带昵称；调用方传空串时只用「取消关注」，避免“取消关注 ？”。
        let title = displayName.isEmpty ? "取消关注" : "取消关注 \(displayName)？"
        BearyConfirmSheet.show(
            from: vc,
            title: title,
            message: message,
            actions: [
                BearyConfirmSheet.Action(title: "取消关注", style: .destructive) { onConfirmed() },
            ]
        )
    }

    /// 回关/取关成功后的本地清理：广场磁盘快照（只含公开，本就无仅好友篇，
    /// 但清掉可防旧 viewer 字段残留）按当前身份桶清；引用单篇内存缓存同清
    ///（取关后旧缓存里的仅好友引用全文不得再出）；各列表页收到广播后重拉。
    /// B2：确认时带上变动的对方 id（userId）：通知页只更新那一个人的卡片；
    /// 不传（nil）时广播不带 id，通知页退回全量重验。单向关注仍不发广播
    /// （不产生可见内容变化），见文件头契约。
    static func clearDiaryCachesAndNotify(userId: Int? = nil) {
        let bucket = BearyFeedCache.bucket(userId: SessionManager.shared.currentUser?.id)
        BearyFeedCache.purge(bucket: bucket)
        // B1：取关后正在关注段快照失效（旧快照含已取关作者的公开篇，
        // 不得再秒显进关注流），与广场桶同清。
        BearyFeedCache.purge(bucket: BearyFeedCache.followingBucket(userId: SessionManager.shared.currentUser?.id))
        // 个人页赞过 tab 快照同样含仅好友篇：断友后旧快照不得再秒显。
        BearyProfileCache.purge(bucket: bucket)
        BearyDiaryCardCell.quoteCache.removeAll()
        // 跳动审计第 6 条：关系变化时该作者的仅好友引用互关验证标记同清，
        // 下次按现行关系重验；userId 为 nil 时清当前桶全部。
        BearyDiaryCardCell.invalidateQuoteMutualAccess(forAuthorId: userId)
        // v15：仅好友回应互关验证结论同清，下次按现行关系重验。
        BearyDiaryCardCell.invalidateEmoteMutualAccess(forAuthorId: userId)
        var userInfo: [AnyHashable: Any]?
        if let userId = userId {
            userInfo = [friendsChangedUserIdKey: userId]
        }
        NotificationCenter.default.post(name: .bearyFriendsChanged, object: nil, userInfo: userInfo)
    }
}

// MARK: - 好友列表磁盘快照（与 BearyFeedCache 同口径，不新增文件）
///
/// 好友列表磁盘快照（缓存优先第 6 条，BearyDMConversationsCache 同款口径）：
/// 按账号分桶；进页先画快照、再静默刷新，load() 成功即写盘；失败保留旧内容。
/// 快照只解决“首帧无内容可画”的闪「加载中」，永不代替实时取数。
/// 退出时由 SessionManager.purgeLocalSnapshots 同口径清桶（切号不走那里，
/// 旧号磁盘保留、仅由桶隔离，切回可复用）。
enum BearyFriendsListCache {
    private static let filePrefix = "beary_friends_list_cache_"

    struct Snapshot: Codable {
        var savedAt: TimeInterval
        var friends: [BearyAPI.FriendUser]
    }

    private static func fileURL(bucket: String) -> URL? {
        guard let base = FileManager.appSupportDirectory else { return nil }
        return base.appendingPathComponent("\(filePrefix)\(bucket).json")
    }

    private static let ioQueue = DispatchQueue(label: "beary.friendsListCache.io", qos: .utility)

    private static let generationLock = NSLock()
    private static var generations: [String: UInt64] = [:]

    private static func generation(for bucket: String) -> UInt64 {
        generationLock.lock()
        defer { generationLock.unlock() }
        return generations[bucket] ?? 0
    }

    private static func bumpGeneration(for bucket: String) {
        generationLock.lock()
        generations[bucket, default: 0] += 1
        generationLock.unlock()
    }

    static func load(bucket: String, completion: @escaping (Snapshot?) -> Void) {
        let capturedGeneration = generation(for: bucket)
        ioQueue.async {
            var snap: Snapshot?
            if let url = fileURL(bucket: bucket), let data = try? Data(contentsOf: url) {
                let decoder = JSONDecoder()
                decoder.keyDecodingStrategy = .convertFromSnakeCase
                snap = try? decoder.decode(Snapshot.self, from: data)
            }
            let result = capturedGeneration == generation(for: bucket) ? snap : nil
            DispatchQueue.main.async { completion(result) }
        }
    }

    static func save(bucket: String?, friends: [BearyAPI.FriendUser]) {
        guard let bucket = bucket, !bucket.isEmpty else { return }
        let capturedGeneration = generation(for: bucket)
        ioQueue.async {
            guard capturedGeneration == generation(for: bucket) else { return }
            guard let url = fileURL(bucket: bucket) else { return }
            let snap = Snapshot(savedAt: Date().timeIntervalSince1970, friends: friends)
            let encoder = JSONEncoder()
            encoder.keyEncodingStrategy = .convertToSnakeCase
            guard let data = try? encoder.encode(snap) else { return }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    static func purge(bucket: String) {
        bumpGeneration(for: bucket)
        ioQueue.async {
            guard let url = fileURL(bucket: bucket) else { return }
            try? FileManager.default.removeItem(at: url)
        }
    }
}
