import UIKit

// O-2 拆分：个人主页资料模型 BearyUserProfile（自 BearyProfileViewController.swift 纯搬移，零行为变化）

// MARK: - 个人主页资料模型（CodingKeys 显式映射，避免裸 `id` 属性名）

struct BearyUserProfile: Decodable {
    var profileIdValue: Int?
    var displayName: String?
    var handle: String?
    var avatarUrl: String?
    var coverUrl: String?
    var createdAt: Int?
    var diaryCount: Int?
    var likesReceived: Int?
    var emotesReceived: [EmoteCount]?
    var emotesTotal: Int?
    var plus: Bool?
    var plusFree: Bool?
    var movedFrom: String?
    var movedTo: String?
    /// 批 D 个人签名：users 表 signature 列，beary Worker 公开资料读口下发
    /// （惰性建列，未设为 null）；本页只做展示（2026-10-30 起编辑统一走
    /// 编辑资料页签名行，见 BearyEditProfileViewController；写口为 accounts
    /// Worker PUT /api/account/profile 的 signature 字段，分支待补，见 PR 说明）。
    var signature: String?
    /// 城市（只显市）：日记 Worker 公开资料读口下发（服务端加城市字段的
    /// diff 待部署，未下发时为 nil）；本页只做展示，无值时整行不出现。
    var city: String?
    /// 周岁年龄（2026-11-20 17:31 Li 定、17:38 纠正：个人主页上本人与他人
    /// 一律只看年龄，如“21岁”；具体出生日期只在编辑资料页那一行显示）：
    /// 服务端按 birthday_year/month/day 以北京时间今天算好下发；
    /// 三项缺一即 null，该行不显示。出生年月日本身不下发。
    var age: Int?
    /// 32 注销口径：已注销判定（App 侧唯一信号，后端 profile 不下发 deleted 字段）。
    /// 注销 sweep 把 display_name 精确写成“已注销用户”，profilePayload 对
    /// deleted 用户恒置 handle/avatar 为 null；活号 handle 永不为空，故
    /// “名 == 已注销用户 且 handle 为空”即已注销。活号即使把昵称改成
    /// 同款文字，handle 非空也不会误判。冷静期内（delete_at 未到、
    /// deleted 仍为 0）不判已注销，个人页一切照常，期满后才变已注销态。
    var isDeletedAccount: Bool {
        displayName == "已注销用户" && (handle ?? "").isEmpty
    }

    // R3 根因修复：BearyAPI 的 decoder 用 convertFromSnakeCase（BearyAPI.swift
    // 约 267 行），会先把服务端 display_name/avatar_url 等转成 camelCase 再匹配；
    // 此前这里写了 snake_case rawValue，与策略叠加后全部多词字段恒为 nil
    // （名退化为 TA、handle 隐藏、头像变首字母、统计全为 —）。
    // 修法与 TrashItem 既有规矩一致：只写 camelCase 名，唯一保留的显式映射
    // 是 profileIdValue = "id"（属性名避裸 id，服务端键本身就是 id，不受策略影响）。
    enum CodingKeys: String, CodingKey {
        case profileIdValue = "id"
        case displayName
        case handle
        case avatarUrl
        case coverUrl
        case createdAt
        case diaryCount
        case likesReceived
        case emotesReceived
        case emotesTotal
        case plus
        case plusFree
        case movedFrom
        case movedTo
        case signature
        case city
        case age
    }
}
