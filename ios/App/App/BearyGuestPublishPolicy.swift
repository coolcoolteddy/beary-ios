import Foundation

/// 游客本地发布策略（纯值判定，无 UI／会话依赖，App 与
/// BearyCoreTests 双 target 同编）：「只留在这台手机」
/// （deviceOnly，用户亲手开的开关）与「游客本地桶」
/// （localBucket，未登录新建发布落 -1 桶）是两个正交概念——
/// 两者任一成立都走本地发布，但条目的 deviceOnly 标记只随
/// 开关写，游客篇不误标、将来登录并入时仍可同步。
enum BearyGuestPublishPolicy {

    /// 本地桶账号 id（与 SessionManager.localAccountId 同值；
    /// 本文件不引 SessionManager，测试 target 编译边界内自带）。
    static let localBucketAccountId = -1

    /// 快照账号归一结果：本地桶标记＋发起账号＋落盘账号。
    struct SnapshotIdentity: Equatable {
        let localBucket: Bool
        let originAccountId: Int?
        let accountId: Int?
    }

    /// 快照归一：游客 origin 为 nil（发布中心不拿它与鉴权账号
    /// 比对）、accountId 显式 -1（不依赖草稿分桶是否已被容器
    /// setAccount，冷启动首个 /me 未回时也不分家）；登录态原样
    /// 带当前账号，失配校验照旧拦。
    static func snapshotIdentity(isLoggedIn: Bool, currentAccountId: Int?) -> SnapshotIdentity {
        if isLoggedIn {
            return SnapshotIdentity(localBucket: false, originAccountId: currentAccountId, accountId: currentAccountId)
        }
        return SnapshotIdentity(localBucket: true, originAccountId: nil, accountId: localBucketAccountId)
    }

    /// 编辑器发布门判定。
    enum EditorGate: Equatable {
        /// 放行（登录态走服务端／只留本机／游客本地篇编辑／
        /// 游客新建本地发布，分流由快照字段决定）。
        case proceed
        /// 未登录编辑非游客本地篇：仍走登录入口，不放行
        /// 服务端 PUT。
        case blockRequireLogin
    }

    static func editorGate(isLoggedIn: Bool, authUnknown: Bool, isEditMode: Bool, deviceOnly: Bool, isGuestLocalEdit: Bool) -> EditorGate {
        if isLoggedIn || deviceOnly || isGuestLocalEdit {
            return .proceed
        }
        // 纯本地定版：身份未确认（authUnknown）也先本地落盘，
        // 单桶不认账号，身份确认后同步对账，不挡写。
        if authUnknown {
            return .proceed
        }
        if isEditMode {
            return .blockRequireLogin
        }
        return .proceed
    }

    /// 本次是否走本地发布（交接、一键重试、start() 防御分流
    /// 同一口径）。
    static func usesLocalPublish(deviceOnly: Bool, localBucket: Bool) -> Bool {
        deviceOnly || localBucket
    }

    /// 待同步本地发布（媒体迁移片3）：登录态、非只留本机、且
    /// 无可用同步路（WebDAV／iCloud／LAN 都没有）时，条目与
    /// 图片视频全落本地、标记待同步，同步路可用后由同步轮次
    /// 带走——绝不回落服务器上传／POST。与只留本机（用户亲手
    /// 开的开关、永不同步）、游客本地桶（未登录、-1 桶）三者
    /// 正交：待同步篇 deviceOnly 不置位、落发起账号自己的桶，
    /// 同步轮次照常推它（localOrigin 标记只防收尾误删，拉回
    /// 同 id 时清除）。
    static func usesPendingSyncPublish(deviceOnly: Bool, localBucket: Bool, hasTransport: Bool) -> Bool {
        !deviceOnly && !localBucket && !hasTransport
    }

    /// 配了同步路但发布撞网络错误时是否回落本地待同步篇
    /// （本地化批2支6）：选路只看配置（WebDAV／iCloud／LAN
    /// 配好即选），断网／对端不可达时旧口径只留草稿，用户以为
    /// 发了、时间线却没有这篇。回落条件：确是网络类失败
    /// （.network，含 iCloud 不可用映射）、非只留本机、非游客
    /// 本地桶、本轮确有 transport（无路时 start 已直接本地
    /// 待同步，不经失败回落）、且有发起账号可落桶。回落走
    /// publishLocalOnly 同一 clientReq 落本地篇：成功即删草稿、
    /// 失败保留草稿，草稿与本地篇二选一、不同时存在两份正文。
    /// 非网络失败（401／服务端拒绝／媒体缺失等）不回落——那类
    /// 失败落本地篇会把真问题藏成「已发布」。
    static func shouldFallbackToLocalPublish(isNetworkError: Bool, deviceOnly: Bool,
                                             localBucket: Bool, hasTransport: Bool,
                                             accountId: Int?) -> Bool {
        isNetworkError && !deviceOnly && !localBucket && hasTransport && accountId != nil
    }

    /// 本地条目的 deviceOnly 标记：只随用户开关写；游客篇回
    /// nil（不写假值，saveDay「nil 沿用旧值」口径不洗已有
    /// 标记）。
    static func entryDeviceOnly(deviceOnly: Bool) -> Bool? {
        deviceOnly ? true : nil
    }

    /// 本地条目作者 id：游客显式 -1（与示例篇／详情页
    /// isAuthor 口径一致），不留空。
    static func entryAuthorId(accountId: Int?) -> Int {
        accountId ?? localBucketAccountId
    }

    /// 本地化后旧 server key 是否可删（本地化批3 E）：仅本机／
    /// 本地发布不触服务器——本地发布成功后不再调 deleteImages
    /// 删旧 key（旧 key 留在服务端成孤儿，由服务端清理口径处理；
    /// 本机条目已引用内容哈希，不依赖它）。参数保留供调用点
    /// 口径不变，判定恒为不删。
    static func shouldDeleteServerKeys(localBucket: Bool, hasSession: Bool) -> Bool {
        _ = localBucket
        _ = hasSession
        return false
    }

    /// key-only 媒体（无本地文件、只有 server key）是否从
    /// CDN 取字节本地化：游客不取（无会话且不发服务端请求），
    /// server key 原样保留进条目，不静默丢图。
    static func shouldFetchKeyOnlyMedia(localBucket: Bool) -> Bool {
        !localBucket
    }

    /// 媒体预上传门（媒体迁移片4）：新建／编辑、图片／视频
    /// 一律不预上传服务端——本地字节在，保存／发布时由本地
    /// 组装＋transport 统一处理（见编辑保存与发布中心）。
    /// 参数保留供调用点口径不变，判定恒为不起传。
    static func shouldPreuploadMedia(isLoggedIn: Bool, deviceOnly: Bool) -> Bool {
        _ = isLoggedIn
        _ = deviceOnly
        return false
    }

    /// 编辑保存是否先经 transport 上传新媒体（媒体迁移片4）：
    /// 只留本机／游客本地篇永不上传；其余有可用同步路
    /// （WebDAV／iCloud／LAN）时先传新图片／视频字节，再
    /// 本地落盘并 kick 同步轮次推条目；无路时直接本地落盘
    /// 待同步。pending（localOrigin）篇同此口径，绝不走
    /// 服务端 PUT。
    static func shouldUploadEditMedia(deviceOnly: Bool, guestLocalEdit: Bool, hasTransport: Bool) -> Bool {
        !deviceOnly && !guestLocalEdit && hasTransport
    }

    /// 编辑落盘后是否标记待同步（localOrigin）：非只留本机、
    /// 非游客本地篇的编辑在同步路拉回同 id 前都是本地独有
    /// 新版，标记防同步收尾（finalize／cleanup）把它当已删
    /// 清掉；同步轮次照常推它，拉回同 id 时清除标记。
    /// 只留本机靠 deviceOnly 保留、游客靠 -1 桶，都不置位。
    static func shouldMarkEditPendingSync(deviceOnly: Bool, guestLocalEdit: Bool) -> Bool {
        !deviceOnly && !guestLocalEdit
    }

    /// 本地落盘结果是否可报成功：写盘失败必须走失败（草稿
    /// 保留、可重试），游客篇是唯一副本，不得假成功。
    static func shouldSucceedLocalPublish(upsertSucceeded: Bool) -> Bool {
        upsertSucceeded
    }
}


/// Acknowledge only the primary write and every required sidecar.
enum BearyCommitCompletion {
    static func run(primary: () -> Bool, sidecars: [() -> Bool]) -> Bool {
        guard primary() else { return false }
        for step in sidecars {
            guard step() else { return false }
        }
        return true
    }
}
