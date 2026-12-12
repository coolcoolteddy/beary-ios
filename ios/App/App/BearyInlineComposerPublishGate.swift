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
