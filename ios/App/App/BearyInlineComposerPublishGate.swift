import Foundation

/// 写一笔速写器的发布在途门与清框判定（纯值类型，无 UI 依赖，
/// App 与 BearyCoreTests 双 target 同编）。
///
/// 背景：速写器发布失败后文字保留在框里，用户可改字；发布中心 pill
/// 上的旧任务重试跑的是失败时定格的快照（同一 publishToken／
/// clientReq），成功回调若无条件 reset() 会把改过的新文字一起清掉；
/// 且重试起跑时速写器不在途态，发布钮可再点、生成新 clientReq
/// 重复发布。本门按 publishToken 记在途集合：首次发布与旧任务重试
/// 共用同一标记，任一终态（成功／失败／401／账号失配放弃）只摘
/// 自己那枚 token，其他在途任务不受影响；成功清框只在当前内容
/// 指纹仍与本次发布快照一致时才做，改过的新内容原样保留。
struct BearyInlineComposerPublishGate {

    /// 当前内容指纹：正文（去首尾空白后比对，发布快照本就是
    /// trimmed 文本）＋图片本地文件名序＋标签序＋引用 id＋位置键。
    /// 位置键由调用方把地点各字段拼成一串，本类型不认地点模型。
    struct Fingerprint: Equatable {
        let text: String
        let imageLocalFiles: [String]
        let tags: [String]
        let quoteId: String?
        let locationKey: String?

        init(text: String, imageLocalFiles: [String], tags: [String], quoteId: String?, locationKey: String?) {
            self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            self.imageLocalFiles = imageLocalFiles
            self.tags = tags
            self.quoteId = quoteId
            self.locationKey = locationKey
        }
    }

    private(set) var inFlightTokens: Set<UUID> = []

    /// 写一笔失败保留的幂等键与当时内容指纹：失败后文字留在
    /// 框里原样重发时复用同一 clientReq，本地 upsert 同 id
    /// 替换、不重复两篇；改过内容即换新键（新篇）。成功清框
    /// 时一并清掉（见 clearPendingClientReq）。
    private var pendingClientReq: String?
    private var pendingFingerprint: Fingerprint?

    /// 取本次发布的 clientReq：内容指纹与上次失败一致时复用
    /// 旧键，否则经 make 生成新键并记下。
    mutating func clientReq(for fingerprint: Fingerprint, make: () -> String) -> String {
        if let pendingClientReq, pendingFingerprint == fingerprint {
            return pendingClientReq
        }
        let req = make()
        pendingClientReq = req
        pendingFingerprint = fingerprint
        return req
    }

    /// 发布成功清框后清掉保留键，下次同内容是新一篇。
    mutating func clearPendingClientReq() {
        pendingClientReq = nil
        pendingFingerprint = nil
    }

    /// 有任一发布／重试在途即为发布中（发布钮灰、点按被拦）。
    var isPublishing: Bool { !inFlightTokens.isEmpty }

    /// 任务起跑（首次发布或旧任务重试，同一 token）：记在途。
    /// 重复 begin 同一 token 幂等，不叠计数。
    mutating func begin(_ token: UUID) {
        inFlightTokens.insert(token)
    }

    /// 任务到终态：只摘自己那枚 token；未知 token 无操作，
    /// 不误清其他在途任务的标记（防灰死、也防提前放行）。
    mutating func end(_ token: UUID) {
        inFlightTokens.remove(token)
    }

    /// 成功后是否可清框：当前内容与本次发布快照指纹一致才清；
    /// 失败后改过字（或图／标签／引用／位置）再重试成功时，
    /// 新内容保留。改回原样则指纹一致、照常清框。
    static func shouldClearComposer(current: Fingerprint, published: Fingerprint) -> Bool {
        current == published
    }
}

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
        /// 身份未证实（authUnknown）：toast 网络不稳定，不按
        /// 游客落 -1 桶，防登录用户被误落游客桶。
        case blockAuthUnknown
        /// 未登录编辑非游客本地篇：仍走登录入口，不放行
        /// 服务端 PUT。
        case blockRequireLogin
    }

    static func editorGate(isLoggedIn: Bool, authUnknown: Bool, isEditMode: Bool, deviceOnly: Bool, isGuestLocalEdit: Bool) -> EditorGate {
        if isLoggedIn || deviceOnly || isGuestLocalEdit {
            return .proceed
        }
        if authUnknown {
            return .blockAuthUnknown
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

    /// 本地化后旧 server key 是否可删：游客无会话不调删除
    /// 接口（必 401，key 归属留待登录并入时处理）；登录态
    /// 只留本机篇维持现行删除。
    static func shouldDeleteServerKeys(localBucket: Bool, hasSession: Bool) -> Bool {
        !localBucket && hasSession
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
