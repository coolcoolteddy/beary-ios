import Foundation
import UIKit

// O-2 拆分：回收站模型（自 BearyAPI.swift 纯搬移，零行为变化）

/// 回收站页（服务端 GET /beary/api/trash：{items, has_more}）。
/// TrashItem / TrashPage 的唯一定义在本文件；BearyTrashViewController 只调方法，
/// 不再自带同名模型（TR-3 收尾已去重）。
/// 落盘用：Codable（解码沿用自定义 init 容 String/Int 两种 id；编码固定写 String id，
/// 与 convertToSnakeCase 配对往返）；删帖进桶用 memberwise init 本地构造。
struct TrashItem: Codable {
    var id: String
    var content: String?
    var createdAt: Int?
    var publishAt: Int?
    /// iCity：回收站原可见性（服务端 trash 列表返回；旧行缺失时为 nil，恢复按私密处理）。
    var published: Int?
    /// 好友第一期：回收站原可见性三档（服务端透传时恢复文案/时间线 pill 按它走）。
    var visibility: String?
    var deletedAt: Int?
    var daysLeft: Int?
    /// 回收站原篇的日记时区（服务端 trash 列表透传 tz_name；旧行缺失时 nil，
    /// “写于”回落 Asia/Shanghai，与 Entry 同口径）。
    var tzName: String?
    /// “写于”展示用时区。
    var diaryTimeZone: TimeZone { BearyBeijingDay.timeZone(tzName: tzName) }
    /// 回收站原篇标题（服务端透传；旧缓存缺本键时按 nil 解码）。
    var title: String? = nil
    /// 回收站原篇图片 keys（服务端透传；App 只取数量，不下载旧图）。
    var imageKeys: [String]? = nil
    /// 暗格遮罩（2026-12-09 暗格）：纯本地标记，服务端 trash 列表不带；
    /// 删帖进桶时由原 Entry 的 isArchived 透传（见 BearyEntrySyncStore
    /// .prependDeleted），回收站行据此只显示占位、不露标题正文图；
    /// 局域网同步下发时同样透传（见 BearyLANLocalStoreServer.serveFetchTrash）。
    var isVaulted: Bool = false
    /// 上锁遮罩（2026-12-11 日记上锁）：同 isVaulted 纯本地标记，服务端
    /// trash 列表不带；删帖进桶时由原 Entry 的上锁态透传，回收站行据此
    /// 只显示占位、不露标题正文图；局域网同步下发时同样透传并置空内容。
    var isFaceLocked: Bool = false
    /// 只留本机标记（2026-12-09 暗格）：纯本地标记。带此标记的回收站
    /// 条目不进任何同步腿（WebDAV 不推、局域网不下发、服务端无此篇），
    /// 只存本机桶；恢复／彻底删除都走本地。
    var isDeviceOnly: Bool = false
    /// 本地独有标记（游客并入／localOrigin 篇删除进桶）：服务端
    /// 没有这篇，云端回收站收尾不得把它当已恢复清掉，恢复／
    /// 彻底删除走本地（恢复出的篇置 localOrigin 随账号同步路
    /// 走，与只留本机不同）。纯本地标记，服务端 trash 列表
    /// 不带；旧缓存缺键按 false 解码。
    var isLocalOrigin: Bool = false
    /// 原篇的完整 Entry 快照：删帖进桶时一律存下，恢复靠它还原
    /// 标签／地点／天气／视频等 TrashItem 本身没有的字段。随
    /// 同步腿走（iCloud payload／LAN 下发，纯本地标记先剥）；
    /// 只留本机条目整条不进同步腿，快照不出境。
    var entrySnapshot: Entry? = nil
    // Local merge hint only. Never decoded from the peer or persisted.
    var projectedLegacySnapshot = false

    /// 与 Entry 同名谓词（收口 2026-12-20）：暗格判定同 Entry.isArchived
    /// （存储字段仍叫 isVaulted，编码键不变，只补同名读法）。
    var isArchived: Bool { isVaulted }
    /// 示例篇判定：与 Entry.isSample 同一 id 集合。
    var isSample: Bool { Entry.sampleEntryIds.contains(id) }
    /// 本人浏览面可见档：不在暗格、未上锁（与 Entry.isContentVisible 同口径）。
    var isContentVisible: Bool { !isVaulted && !isFaceLocked }
    /// 内容可露档：暗格、上锁、示例全排除（回收站无占位形态）。
    var isContentExposable: Bool { isContentVisible && !isSample }
    /// 可计档：上锁计、暗格与示例不计（与 Entry.isCountable 同口径）。
    var isCountable: Bool { !isVaulted && !isSample }
    /// 本地保留档（与 Entry.isLocalOnly 同口径），不是对端传播权限。
    /// 计算属性不进 CodingKeys，落盘格式不变。
    var isLocalOnly: Bool { isDeviceOnly || isLocalOrigin }
    /// 对端传播档（与 Entry.isSyncable 同口径）：回收站、恢复、
    /// 彻底删除和附件只挡显式只留本机；本地独有条目照常同步。
    var isSyncable: Bool { !isDeviceOnly }

    // CodingKeys 取 camelCase 名：BearyAPI 的 decoder 用 convertFromSnakeCase，
    // 会把服务端 created_at/publish_at/deleted_at/days_left 转成这些名再匹配；
    // 不要给它们写 snake_case rawValue，否则与策略叠加后匹配失败。
    enum CodingKeys: String, CodingKey {
        case id
        case content
        case createdAt
        case publishAt
        case published
        case visibility
        case deletedAt
        case daysLeft
        case tzName
        case title
        case imageKeys = "images"
        case isVaulted
        case isFaceLocked
        case isDeviceOnly
        case isLocalOrigin
        case entrySnapshot
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let textId = try? container.decode(String.self, forKey: .id) {
            id = textId
        } else if let numericId = try? container.decode(Int.self, forKey: .id) {
            id = "\(numericId)"
        } else {
            // R16-14（收窄口径）：既不是字符串也不是整数的 id 不再回退为 ""，
            // 改为抛出 DecodingError，阻止无效记录进入缓存（整页解码失败 →
            // 请求走 failure，旧缓存保留、下次重拉，不写脏盘）。
            // 空 id 发起恢复/删除已有入口守卫（BearyTrashViewController
            // rowIdentifier 851、restoreTapped 1139、purgeTapped 1217），此处不重复加。
            throw DecodingError.dataCorruptedError(forKey: .id, in: container, debugDescription: "TrashItem id 既不是字符串也不是整数，拒绝无效记录进缓存")
        }
        content = try container.decodeIfPresent(String.self, forKey: .content)
        createdAt = try container.decodeIfPresent(Int.self, forKey: .createdAt)
        publishAt = try container.decodeIfPresent(Int.self, forKey: .publishAt)
        published = try container.decodeIfPresent(Int.self, forKey: .published)
        visibility = try container.decodeIfPresent(String.self, forKey: .visibility)
        deletedAt = try container.decodeIfPresent(Int.self, forKey: .deletedAt)
        daysLeft = try container.decodeIfPresent(Int.self, forKey: .daysLeft)
        tzName = try container.decodeIfPresent(String.self, forKey: .tzName)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        imageKeys = try container.decodeIfPresent([String].self, forKey: .imageKeys)
        // 暗格遮罩是纯本地标记：服务端 trash 列表不带本键，旧缓存同样缺键，
        // 缺失即 false（旧行按非暗格处理，由下次删帖进桶／同步合并纠正）。
        isVaulted = try container.decodeIfPresent(Bool.self, forKey: .isVaulted) ?? false
        isFaceLocked = try container.decodeIfPresent(Bool.self, forKey: .isFaceLocked) ?? false
        isDeviceOnly = try container.decodeIfPresent(Bool.self, forKey: .isDeviceOnly) ?? false
        isLocalOrigin = try container.decodeIfPresent(Bool.self, forKey: .isLocalOrigin) ?? false
        entrySnapshot = try container.decodeIfPresent(Entry.self, forKey: .entrySnapshot)
    }

    /// 本地构造（删帖进回收站桶）：id 即 entryIdentifier；deletedAt 为删除时刻毫秒，
    /// daysLeft 为删帖进桶时的门控保留天数快照（免费 30／Plus 90，
    /// 见 BearyPlusGate.trashRetentionDays）；下次静默刷新用服务端值纠正残差。
    /// title / imageKeys / visibility 由调用方从原 Entry 透传（R16-3：此前
    /// memberwise init 不接收这三个字段，本地删帖进桶的条目从一开始就丢了
    /// 标题与图片数，离线重读后 trashSummary 只能回落到正文/“无文字”）。
    /// 质保三轮 T3-C1：published 也随 Entry 原值带上（共四字段），彻底删除后
    /// 图片缓存精确逐出才有效；缺失时按 nil 由服务端纠正。
    init(id: String, content: String?, createdAt: Int?, publishAt: Int?, deletedAt: Int?, daysLeft: Int?, published: Int? = nil, visibility: String? = nil, title: String? = nil, imageKeys: [String]? = nil, tzName: String? = nil, isVaulted: Bool = false, isFaceLocked: Bool = false, isDeviceOnly: Bool = false, isLocalOrigin: Bool = false, entrySnapshot: Entry? = nil) {
        self.id = id
        self.content = content
        self.createdAt = createdAt
        self.publishAt = publishAt
        self.published = published
        self.visibility = visibility
        self.deletedAt = deletedAt
        self.daysLeft = daysLeft
        self.title = title
        self.imageKeys = imageKeys
        self.tzName = tzName
        self.isVaulted = isVaulted
        self.isFaceLocked = isFaceLocked
        self.isDeviceOnly = isDeviceOnly
        self.isLocalOrigin = isLocalOrigin
        self.entrySnapshot = entrySnapshot
    }

    /// 落盘编码：id 固定写 String（解码端 String 分支命中）；其余字段与解码同名，
    /// 编码策略 convertToSnakeCase 与解码端 convertFromSnakeCase 配对。
    /// 第十轮 03：title 与 imageKeys 也写回——旧版 encode 漏了这两字段，
    /// trash.json 往返即丢（回收站标题退化成正文摘要、彻底删除后图片缓存
    /// 精确逐出失效）；解码端已是 decodeIfPresent，旧缓存缺键仍能读。
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encodeIfPresent(content, forKey: .content)
        try container.encodeIfPresent(createdAt, forKey: .createdAt)
        try container.encodeIfPresent(publishAt, forKey: .publishAt)
        try container.encodeIfPresent(published, forKey: .published)
        try container.encodeIfPresent(visibility, forKey: .visibility)
        try container.encodeIfPresent(deletedAt, forKey: .deletedAt)
        try container.encodeIfPresent(daysLeft, forKey: .daysLeft)
        try container.encodeIfPresent(tzName, forKey: .tzName)
        try container.encodeIfPresent(title, forKey: .title)
        try container.encodeIfPresent(imageKeys, forKey: .imageKeys)
        // 暗格遮罩写回 trash.json 与局域网透传：旧版 App 解码时未知键直接忽略，
        // 不影响旧缓存读取；新版读旧缓存缺键时按 false 解码。
        try container.encode(isVaulted, forKey: .isVaulted)
        try container.encode(isFaceLocked, forKey: .isFaceLocked)
        try container.encode(isDeviceOnly, forKey: .isDeviceOnly)
        try container.encode(isLocalOrigin, forKey: .isLocalOrigin)
        try container.encodeIfPresent(entrySnapshot, forKey: .entrySnapshot)
    }
}

struct TrashPage: Decodable {
    var items: [TrashItem]
    var hasMore: Bool

    enum CodingKeys: String, CodingKey {
        case items
        case hasMore
    }

    /// R16-13：必需字段严格解码——items / hasMore 缺失即抛解码失败，
    /// 经 request 走 .failure(.decoding)，同步腿中止、UI 腿走失败态，
    /// 原本地回收站快照保留，绝不默认 [] / false 后整桶覆写 trash.json。
    /// 此前 decodeIfPresent ?? [] / ?? false 会把异常响应当成“回收站为空”。
    /// 服务端 GET /beary/api/trash 恒下发 {items, has_more}（worker.js
    /// 实证），正常响应不受影响。同步腿不读 hasMore（只用 items.count < 50
    /// 作末页判断），UI 腿读它——缺失时两条腿都应失败，而非各取默认值。
    /// 与 R16-4 同一类防护（分页响应缺失必需字段即失败、保旧快照）、
    /// 不同数据桶：entries 字段在其他调用方处合法缺失故只能在同步调用
    /// 点守卫，TrashPage 只被回收站两条腿消费故可直接在解码层收紧。
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        items = try container.decode([TrashItem].self, forKey: .items)
        hasMore = try container.decode(Bool.self, forKey: .hasMore)
    }

    /// 本地构造（WebDAV 回收站内存分页）：自定义 init(from:) 压掉了
    /// memberwise init，本地拼页须走这里，与 TrashItem 本地构造同款。
    init(items: [TrashItem], hasMore: Bool) {
        self.items = items
        self.hasMore = hasMore
    }
}

/// All step replies arrive on main. A failed suffix cannot undo a committed prefix.
enum BearyTrashExpiryBatch {
    static func run(items: [TrashItem], current: @escaping () -> Bool,
                    step: @escaping (TrashItem, @escaping (Bool) -> Void) -> Void,
                    refresh: @escaping () -> Void, completion: @escaping (Bool) -> Void) {
        var changed = false
        func finish(_ success: Bool) {
            guard current() else { completion(false); return }
            if changed { refresh() }
            completion(success)
        }
        func next(_ index: Int) {
            guard current() else { completion(false); return }
            guard index < items.count else { finish(true); return }
            let item = items[index]
            step(item) { ok in
                guard ok else { finish(false); return }
                if item.isContentExposable && !item.id.hasPrefix("dev-fake-trash") {
                    changed = true
                }
                next(index + 1)
            }
        }
        next(0)
    }
}
