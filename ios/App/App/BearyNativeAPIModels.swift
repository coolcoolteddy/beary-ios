import UIKit

// O-2 拆分：写接口响应模型与 BearyAPI 扩展（自 BearyNativeCommon.swift 纯搬移，零行为变化）


// MARK: - 写接口响应模型（BearyAPI 用 convertFromSnakeCase 解码）


/// 乐观计数共享协议（第十五遍第 7 条）：确认态快照＋代次校验＋失败回滚。
/// 详情／卡片／个人页／许愿墙此前各写一套，现共用同一小 helper；
/// 各页的合并时机（详情整 Entry 合并 vs 卡片逐字段同步）各留自己的。
/// 投票的确认态用 `BearyVoteState`（vote＋up＋down）。
struct BearyVoteState: Equatable {
    /// 当前票：1 赞成／-1 反对／nil 无票。
    var vote: Int?
    var up: Int
    var down: Int
}


/// 单条目的确认态：确认值＋代次。点按时 `beginRequest()` 取代次并立即
/// 乐观渲染；回包先过 `isCurrent(_:)`（过期直接丢弃），成功
/// `confirm(_:value:)` 写新确认态，失败读 `confirmed` 滚回；
/// 取数合并时 `hasUnconfirmedRequest(changedDuringFetch:)` 为真则护乐观值，
/// 否则回包即新确认态（`adopt(_:)` 接纳）。
struct BearyConfirmedState<Value> {
    var confirmed: Value
    private(set) var seq = 0
    private(set) var confirmedSeq = 0

    init(confirmed: Value) {
        self.confirmed = confirmed
    }

    mutating func reset(to value: Value) {
        confirmed = value
        seq = 0
        confirmedSeq = 0
    }

    mutating func beginRequest() -> Int {
        seq += 1
        return seq
    }

    func isCurrent(_ reqSeq: Int) -> Bool {
        reqSeq == seq
    }

    func hasUnconfirmedRequest(changedDuringFetch: Bool = false) -> Bool {
        seq != confirmedSeq || changedDuringFetch
    }

    mutating func confirm(_ reqSeq: Int, value: Value) {
        guard reqSeq == seq else { return }
        confirmedSeq = reqSeq
        confirmed = value
    }

    /// 回包已是最新一代：先记代次已确认，再按成功／失败分流
    ///（旧代码在守卫后即记 confirmedSeq，失败也不例外——否则取数合并
    /// 会一直把已回滚的旧值当在途乐观值护着）。
    mutating func markConfirmed(_ reqSeq: Int) {
        guard reqSeq == seq else { return }
        confirmedSeq = reqSeq
    }

    mutating func adopt(_ value: Value) {
        confirmedSeq = seq
        confirmed = value
    }
}


/// 按 id 键的确认态表（个人页收藏按 entryId、许愿墙投票按 wishId）：
/// 代次与确认值各记一本，与单条目 `BearyConfirmedState` 同口径；
/// 字典里有 key 即已播种（许愿墙 nil 票与“未播种”以此区分）。
struct BearyConfirmedStatesById<Key: Hashable, Value> {
    private var confirmed: [Key: Value] = [:]
    private var seq: [Key: Int] = [:]
    private var confirmedSeq: [Key: Int] = [:]

    func confirmedValue(for id: Key) -> Value? {
        confirmed[id]
    }

    func isSettled(for id: Key) -> Bool {
        (seq[id] ?? 0) == (confirmedSeq[id] ?? 0)
    }

    func isCurrent(_ reqSeq: Int, for id: Key) -> Bool {
        reqSeq == (seq[id] ?? 0)
    }

    mutating func seedIfAbsent(for id: Key, value: Value) {
        if confirmed[id] == nil {
            confirmed[id] = value
        }
    }

    mutating func setConfirmed(for id: Key, value: Value) {
        confirmed[id] = value
    }

    mutating func adopt(for id: Key, value: Value) {
        confirmed[id] = value
        confirmedSeq[id] = seq[id] ?? 0
    }

    mutating func beginRequest(for id: Key) -> Int {
        let next = (seq[id] ?? 0) + 1
        seq[id] = next
        return next
    }

    mutating func confirm(_ reqSeq: Int, for id: Key, value: Value) {
        guard reqSeq == (seq[id] ?? 0) else { return }
        confirmedSeq[id] = reqSeq
        confirmed[id] = value
    }

    /// 回包已是最新一代：先记代次已确认，再按成功／失败分流（同上）。
    mutating func markConfirmed(_ reqSeq: Int, for id: Key) {
        guard reqSeq == (seq[id] ?? 0) else { return }
        confirmedSeq[id] = reqSeq
    }
}


struct EmoteResponse: Decodable {
    var ok: Bool?
    var emotes: [EmoteCount]?
}


/// 回应顺序（互动批）：服务端聚合无 ORDER BY，平手时回包顺序≠已显示顺序；
/// 直接覆盖会把刚贴的（count=1）按回包顺序顶到前面。合并口径与网页
/// applyEmoteToggle + 稳定 count 降序等价：旧顺序先行（只改计数/mine、
/// 掉出聚合的摘掉），服务端新增 key 按回包顺序追加在末尾；渲染层再做
/// 稳定 count 降序时，新贴的 count=1 在平手组里自然留在末尾，不抢前面。
/// 幂等：对同一回包重复合并结果不变，跨页回传可复用同一合并。
enum BearyEmoteOrder {
    static func merged(previous: [EmoteCount]?, server: [EmoteCount]) -> [EmoteCount] {
        var serverByKey: [String: EmoteCount] = [:]
        var serverOrder: [String] = []
        for item in server {
            guard let key = item.emote, !key.isEmpty, serverByKey[key] == nil else { continue }
            serverByKey[key] = item
            serverOrder.append(key)
        }
        var out: [EmoteCount] = []
        var seen = Set<String>()
        for item in previous ?? [] {
            guard let key = item.emote, !key.isEmpty, seen.contains(key) == false else { continue }
            seen.insert(key)
            if let fresh = serverByKey[key] { out.append(fresh) }
        }
        for key in serverOrder where seen.contains(key) == false {
            seen.insert(key)
            if let fresh = serverByKey[key] { out.append(fresh) }
        }
        return out
    }

    /// 顺序敏感签名（key:count:mine 逗号串），供就地同步判等：相等即跳过重绘。
    static func signature(_ list: [EmoteCount]?) -> String {
        (list ?? []).map { "\($0.emote ?? ""):\($0.count ?? 0):\($0.mine ?? false)" }.joined(separator: ",")
    }

    /// 先行增量（详情／卡片／个人页三处共用，逐字等价）：贴上时该 key 计数 +1
    /// （无此 key 则 mine 新建 1）；摘下时计数 −1（到 0 即整项消失，mine 恒 false 化）。
    static func delta(_ list: [EmoteCount], key: String, added: Bool) -> [EmoteCount] {
        var out: [EmoteCount] = []
        var found = false
        for var item in list {
            guard let itemKey = item.emote, !itemKey.isEmpty else { continue }
            if itemKey == key {
                found = true
                if added {
                    item.count = (item.count ?? 0) + 1
                    item.mine = true
                    out.append(item)
                } else {
                    let next = (item.count ?? 0) - 1
                    if next > 0 {
                        item.count = next
                        item.mine = false
                        out.append(item)
                    }
                }
            } else {
                out.append(item)
            }
        }
        if added && found == false {
            out.append(EmoteCount(emote: key, count: 1, mine: true))
        }
        return out
    }
}


/// 回应串行提交器（四处共用：卡片／详情／个人页／盲盒）。
///
/// postEmote 是“同只 POST 即切换”，不能并行发：2026-11-21 定口径要求
/// “回应快连点：每次点按都落地、带代次、过期回包丢弃”。
/// 提交器只负责“发哪只、什么时候发、回包后下一步”——调用方仍做自己的
/// 先行渲染／动效／回滚：
/// - 点按：按显示态取反记下意图（期望的 mine 集）；空闲且意图与确认态
///   有差时立即发，否则只排队（不吞点按、不并行发请求）。
/// - 回包：代次对不上在途请求即过期回包，直接丢弃；成功时按回包 emotes
///   更新确认态，再按期望与确认态的差逐只补发；失败时只丢弃本次请求的
///   意图（后来的点按意图仍保留），调用方按确认态回滚、先行态按期望重放
///   并提示（失败的切换是否已在服务端生效无法判定，沿用现有单次点按的
///   回滚口径，不静默重试本次请求）。
/// - 对齐只在收敛（settled）时做：BearyEmoteOrder.merged 会丢掉不在服务
///   端列表里的 key，未发送的先行意图绝不能在中途被一次对齐抹掉。
final class BearyEmoteSerialSubmitter {
    /// 回包／点按后的下一步。
    enum Decision {
        /// 应发这只切换（代次 seq，调用方发请求时原样带回）。
        case send(seq: Int, key: String, added: Bool)
        /// 已收敛：无在途、无与确认态有差的意图——调用方可按确认态对齐。
        case settled
        /// 已记下意图（或在途未完），现在无请求可发，等回包后再补发。
        case pending
        /// 在途请求失败——本次请求的意图已丢弃（调用方按确认态回滚并提示）；
        /// 其他 key 上后来点按的意图仍保留，调用方重放先行态后补发。
        case failed(unauthorized: Bool)
        /// 过期回包（代次对不上在途请求）——直接丢弃。
        case stale
    }

    /// 服务端确认的完整回应列表（每次成功回包更新；失败回滚的基准）。
    private(set) var baseline: [EmoteCount]
    /// 用户最新意图的 mine 集（只含点过的 key）。
    private var desiredMine: [String: Bool] = [:]
    /// 待处理意图的 key（点按顺序，去重）。
    private var pendingKeys: [String] = []
    /// 在途请求的 key。
    private var inFlightKey: String?
    /// 发请求代次（每次发 +1；reset 后旧代次失效）。
    private var seq = 0

    var isBusy: Bool { inFlightKey != nil }

    init(baseline: [EmoteCount] = []) {
        self.baseline = baseline
    }

    /// 外部数据刷新时对齐确认态（只在空闲时生效；在途时不碰确认态，
    /// 防外部刷新冲掉在途意图；复用／换篇时走 reset）。
    func sync(baseline: [EmoteCount]) {
        guard inFlightKey == nil else { return }
        self.baseline = baseline
        desiredMine.removeAll()
        pendingKeys.removeAll()
    }

    /// 复用／换篇／换交换时硬复位（在途请求的后续回包凭代次丢弃）。
    func reset(baseline: [EmoteCount]) {
        seq += 1
        self.baseline = baseline
        desiredMine.removeAll()
        pendingKeys.removeAll()
        inFlightKey = nil
    }

    /// 确认态里该 key 的 mine（不在列表里即未贴）。
    func confirmedMine(for key: String) -> Bool {
        baseline.first(where: { $0.emote == key })?.mine ?? false
    }

    /// 只记意图，不发请求（发送需暂缓时用，如摘下动画未播完；稍后调
    /// startNextSend 补发）。
    func recordTap(key: String, displayedMine: Bool) {
        desiredMine[key] = !displayedMine
        if !pendingKeys.contains(key) { pendingKeys.append(key) }
    }

    /// 点按：记下意图；空闲且有差时返回应发的那只，否则 pending／settled。
    func tap(key: String, displayedMine: Bool) -> Decision {
        recordTap(key: key, displayedMine: displayedMine)
        return startNextSend()
    }

    /// 空闲且有与确认态有差的意图时开始下一发；否则 pending（在途）或
    /// settled（已收敛）。
    func startNextSend() -> Decision {
        guard inFlightKey == nil else { return .pending }
        prunePending()
        guard let key = pendingKeys.first else { return .settled }
        seq += 1
        inFlightKey = key
        return .send(seq: seq, key: key, added: desiredMine[key] ?? false)
    }

    /// 回包：seq／key 对不上在途请求即过期回包，直接丢弃。
    func response(seq: Int, key: String, result: Result<[EmoteCount]?, APIError>) -> Decision {
        guard seq == self.seq, key == inFlightKey else { return .stale }
        inFlightKey = nil
        switch result {
        case .success(let emotes):
            if let emotes {
                baseline = emotes
            } else {
                // 成功但未带聚合（服务端正常必带，此处只防畸形回包）：
                // 按 ok 推断本次切换已生效，把确认态里该 key 的 mine 置为
                // 期望值——否则下一发会误判意图未达成、把同一只再切回去。
                baseline = Self.withMine(baseline, key: key, mine: desiredMine[key] ?? !confirmedMine(for: key))
            }
            return startNextSend()
        case .failure(let err):
            // 只丢弃本次请求的意图：其他 key 上后来点按的意图一律保留。
            // 同一 key 后来的点按若与本次请求同向，
            // 与本次意图无法区分——不静默重试（失败的切换是否已在服务端生效
            // 无法判定，重发可能把已生效的切换再切回去）；失败 toast 已提示用户重试。
            desiredMine.removeValue(forKey: key)
            pendingKeys.removeAll { $0 == key }
            if case .unauthorized = err { return .failed(unauthorized: true) }
            return .failed(unauthorized: false)
        }
    }

    /// 期望的完整回应列表（确认态＋未落地的意图，供失败后重放先行态）。
    /// 只含与确认态有差的意图；两次点按互相抵消的 key 不在其中。
    func desiredList() -> [EmoteCount] {
        var list = baseline
        for key in pendingKeys {
            guard let desired = desiredMine[key], desired != confirmedMine(for: key) else { continue }
            list = Self.withMine(list, key: key, mine: desired)
        }
        return list
    }

    /// 按确认态回滚的显示列表（保持当前显示顺序，只取确认值）。
    func rollbackList(displayed: [EmoteCount]) -> [EmoteCount] {
        BearyEmoteOrder.merged(previous: displayed, server: baseline)
    }

    /// 删掉已与确认态一致的意图（两次点按互相抵消时不再补发）。
    private func prunePending() {
        pendingKeys.removeAll { desiredMine[$0] == confirmedMine(for: $0) }
    }

    /// 单只切换增量（与各处 emoteDelta 同款口径）：贴上 +1／mine，摘下 −1（到 0 消失）。
    private static func withMine(_ list: [EmoteCount], key: String, mine: Bool) -> [EmoteCount] {
        var out: [EmoteCount] = []
        var found = false
        for var item in list {
            guard let itemKey = item.emote, !itemKey.isEmpty else { continue }
            if itemKey == key {
                found = true
                if mine {
                    item.count = (item.count ?? 0) + 1
                    item.mine = true
                    out.append(item)
                } else {
                    let next = (item.count ?? 0) - 1
                    if next > 0 {
                        item.count = next
                        item.mine = false
                        out.append(item)
                    }
                }
            } else {
                out.append(item)
            }
        }
        if mine && !found {
            out.append(EmoteCount(emote: key, count: 1, mine: true))
        }
        return out
    }
}


struct UploadResponse: Decodable {
    var key: String?
    /// 实况视频 key（服务端 live_key；仅附带 videoDataUrl 的实况上传才有）。
    var liveKey: String?    /// GIF 上传时库已满 100（服务端 library_full；图本身已上传，只是不进库）。
    var libraryFull: Bool?
    /// 自定义表情上传去重命中（服务端 duplicate：true；指纹已在库里，
    /// 直接回了原来那个 key，没再存一份；客户端据此 toast“已经添加过了”）。
    var duplicate: Bool?
}


/// 视频日记上传回包（POST /beary/api/videos/upload；key 解码走
/// convertFromSnakeCase：poster_key/poster_url 直解）：url/poster_url
/// 为约 24 小时有效的签名链接。
struct VideoUploadResponse: Decodable {
    var key: String?
    var url: String?
    var posterKey: String?
    var posterUrl: String?
}


/// 视频原图分片上传 init 回包（POST /beary/api/videos/upload-init，
/// 已上线 2026-12-01）：upload_id 为本次上传会话 id（约 250 字符，
/// 作 query 参数时须经 URLComponents 编码）；key/poster_key 为合成后
/// 的 R2 key；url/poster_url 为签名链接。服务端不回 part_size，单片
/// 大小由客户端按 BearyVideoDiary.originalPartBytes（5MB）定。
struct VideoUploadInitResponse: Decodable {
    var uploadId: String?
    var key: String?
    var url: String?
    var posterKey: String?
    var posterUrl: String?
}


/// 视频原图分片上传 part 回包（POST /beary/api/videos/upload-part，
/// 已上线 2026-12-01）：body 为一片原始字节，服务端回
/// {part_number, etag, size}；etag 须随草稿持久化，complete 时原样交回。
struct VideoUploadPartResponse: Decodable {
    var partNumber: Int?
    var etag: String?
    var size: Int?
}


/// 视频原图分片上传 abort 回包（POST /beary/api/videos/upload-abort，
/// 已上线 2026-12-01）：{ok, aborted}；会话已不存在时回
/// {ok: true, aborted: false}（幂等）。
struct VideoUploadAbortResponse: Decodable {
    var ok: Bool?
    var aborted: Bool?
}


/// DNG 原图分片上传 init 回包（POST /beary/api/images/upload-init，
/// 2026-12-11 ProRAW/DNG 支持）：upload_id 为本次上传会话 id；
/// key/thumb_key 为合成后的 R2 key；url/thumb_url 为签名链接。
/// 服务端不回 part_size，单片大小由客户端按
/// BearyVideoDiary.originalPartBytes（5MB）定。
struct ImageUploadInitResponse: Decodable {
    var uploadId: String?
    var key: String?
    var url: String?
    var thumbKey: String?
    var thumbUrl: String?
}


/// DNG 原图分片上传 part 回包（POST /beary/api/images/upload-part）：
/// body 为一片原始字节，服务端回 {part_number, etag, size}；
/// 片上传按 (upload_id, part) 幂等，重发同片号覆盖；part 从 1 开始编号。
struct ImageUploadPartResponse: Decodable {
    var partNumber: Int?
    var etag: String?
    var size: Int?
}


/// DNG 原图分片上传 abort 回包（POST /beary/api/images/upload-abort）：
/// {ok, aborted}；会话已不存在时回 {ok: true, aborted: false}（幂等）。
struct ImageUploadAbortResponse: Decodable {
    var ok: Bool?
    var aborted: Bool?
}

/// 单图一次上传尝试（编辑器 `uploadPrepared` 与发布中心 `uploadOne` 共用）：
/// 备三件套 dataURL → 调 `uploadImage` → 校验回包。
/// 校验口径（两处原先逐字一致）：key 缺失按失败；附带实况视频时 liveKey 缺失／
/// 空串也按失败，绝不把实况静默降级为静态。网络失败原样透传。
/// 不含：令牌代次／账号门控、实况超限提示、进度估算、并发泵、成功后写回草稿
/// 与编辑器 UI 态——各调用方留自己的。
enum BearyImageUploadAttempt {
    /// 网络失败原样透传；key 缺失与实况 liveKey 缺失各是一类失败，
    /// 调用方按原有文案分别处理。
    enum Failure: Error {
        case network(APIError)
        case missingKey
        case missingLiveKey
    }

    struct Success {
        let key: String
        let liveKey: String?
    }

    /// 返回上传任务句柄（编辑器用它做取消）；completion 不保证在主线程，
    /// 调用方自行回主线程更新 UI。
    @discardableResult
    static func upload(full: (data: Data, w: Int, h: Int), thumbData: Data, liveVideoData: Data? = nil, mimeType: String = "image/jpeg", uploadProgress: ((Int64, Int64) -> Void)? = nil, completion: @escaping (Result<Success, Failure>) -> Void) -> URLSessionDataTask? {
        let dataUrl = BearyImagePrep.dataURL(full.data, mimeType: mimeType)
        let thumbDataUrl = BearyImagePrep.dataURL(thumbData)
        let videoDataUrl = liveVideoData.map { BearyLivePhoto.videoDataURL($0) }
        return BearyAPI.shared.uploadImage(dataUrl: dataUrl, width: full.w, height: full.h, thumbDataUrl: thumbDataUrl, videoDataUrl: videoDataUrl, uploadProgress: uploadProgress) { result in
            switch result {
            case .success(let resp):
                guard let key = resp.key else {
                    completion(.failure(.missingKey))
                    return
                }
                if liveVideoData != nil, resp.liveKey == nil || resp.liveKey?.isEmpty == true {
                    completion(.failure(.missingLiveKey))
                    return
                }
                completion(.success(Success(key: key, liveKey: resp.liveKey)))
            case .failure(let error):
                completion(.failure(.network(error)))
            }
        }
    }
}


/// 个人 GIF 库列表回包（GET /beary/api/gif-library）。
struct GIFLibraryListResponse: Decodable {
    var keys: [String]?
}


/// 个人 GIF 库添加回包（POST /beary/api/gif-library/add；已在库里时 added=false）。
struct GIFLibraryAddResponse: Decodable {
    var ok: Bool?
    var added: Bool?
}


struct CreateResponse: Decodable {
    var id: String?
    var publishAt: Int?
    var editDeadline: Int?
    var deduped: Bool?
}


// MARK: - BearyAPI 写接口扩展（端点均已在 teddy_beary/worker.js 后端核实）

extension BearyAPI {
    /// 回应：POST 同一 emote 即撤下；响应带聚合后的 emotes，前端一律以它覆盖。
    /// 产品规则（2026-10-26 多选定版）：每人每篇可贴多种回应；点新回应只直接
    /// POST 新增，点已贴过的只撤那只，不摘另一只。
    func postEmote(id: String, emote: String, completion: @escaping (Result<EmoteResponse, APIError>) -> Void) {
        let safe = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        request("/beary/api/entries/\(safe)/emote", method: "POST", jsonBody: ["emote": emote], completion: completion)
    }


    /// 图片上传：dataUrl 与 thumb 均为 base64 JPEG data URL；单图 ≤5MB、缩略图 ≤2MB。
    /// 成功返回 R2 key（原图与缩略图共用该 key，缩略图另存 key+'_t'）。
    /// 实况：videoDataUrl 非空时才附带（data:video/quicktime;base64,... 的 mov，
    /// App 端已限 ≤10MB），后端把视频存 key+'_live' 并回 live_key；videoDataUrl
    /// 为 nil 时 body 与旧版一字相同，非实况上传路径不动。
    /// 审计-编辑器详情：返回在途任务，供编辑器取消上传用（调用方不
    /// 用时可忽略返回值）。
    /// 自动重试一次（2026-11-22）：首发失败且是瞬时失败（网络错误／5xx／
    /// 408／429）时，用同一 body 静默重传一次——不 toast、不改加载态
    /// （上传走行内进度，重试那次用户基本看不到）；重试也失败、或首发
    /// 失败不是瞬时失败时，原失败原样回给调用方，调用方照常亮红底
    /// 「上传失败，点按重试」块（点按重试仍走新的 uploadImage 调用）。
    /// 同一调用最多重传一次；401／取消／4xx 不重试。重试前重比 epoch
    /// 与账号，任一已变即停（与 request 的重试口径同款，不把旧账号的
    /// 图重发进新账号）。返回值仍是首发任务，重试任务不经返回值返回
    /// （与 request 的重试口径同款）。首发已落图、回包丢失时重试会留
    /// 一个孤儿对象（只占存储，调用方只认重试回的 key）。
    @discardableResult
    func uploadImage(dataUrl: String, width: Int, height: Int, thumbDataUrl: String?, videoDataUrl: String? = nil, fingerprint: String? = nil, uploadProgress: ((Int64, Int64) -> Void)? = nil, completion: @escaping (Result<UploadResponse, APIError>) -> Void) -> URLSessionDataTask? {
        var body: [String: Any] = ["dataUrl": dataUrl, "w": width, "h": height]
        if let t = thumbDataUrl { body["thumb"] = t }
        if let v = videoDataUrl { body["videoDataUrl"] = v }
        // 自定义表情去重指纹（压完文件的 SHA-256 hex）：只表情上传路传，
        // 普通照片上传不传、服务端不查；命中时服务端直接回旧 key + duplicate。
        if let fp = fingerprint, !fp.isEmpty { body["fingerprint"] = fp }
        let epoch = authEpoch
        let accountId = authAccountId
        var retried = false
        // 局部函数：发一次上传；首发瞬时失败时静默再发一次。completion
        // 只在最终结果（成功／重试后失败／不可重试失败）时调一次。
        func send(_ completion: @escaping (Result<UploadResponse, APIError>) -> Void) -> URLSessionDataTask? {
            request("/beary/api/images/upload", method: "POST", jsonBody: body, uploadProgress: uploadProgress) { [weak self] (result: Result<UploadResponse, APIError>) in
                switch result {
                case .success:
                    completion(result)
                case .failure(let error):
                    let retryable: Bool
                    switch error {
                    case .network:
                        retryable = true
                    case .http(let status, _):
                        retryable = status >= 500 || status == 408 || status == 429
                    default:
                        retryable = false
                    }
                    guard !retried, retryable else {
                        completion(result)
                        return
                    }
                    guard let self = self, epoch == self.authEpoch, accountId == self.authAccountId else {
                        completion(result)
                        return
                    }
                    retried = true
                    _ = send(completion)
                }
            }
        }
        return send(completion)
    }

    /// 只留本机删服务器副本：POST /beary/api/images/delete，body
    /// {keys, entry_id}；只删调用者自己的、且不被其他日记引用的 key。
    /// 失败只剩孤 key（fail-closed），调用方不重试（见编辑器开关／隐私页）。
    struct ImageDeleteResponse: Decodable {
        var deleted: [String]?
        var skipped: [String: String]?
    }

    @discardableResult
    func deleteImages(keys: [String], entryId: String?, completion: @escaping (Result<ImageDeleteResponse, APIError>) -> Void) -> URLSessionDataTask? {
        var body: [String: Any] = ["keys": keys]
        if let entryId { body["entry_id"] = entryId }
        return request("/beary/api/images/delete", method: "POST", jsonBody: body, completion: completion)
    }

    /// 视频日记上传：POST /beary/api/videos/upload，body 与图片上传同款
    /// JSON dataUrl 思路——dataUrl 为 data:video/mp4;base64,...（或
    /// data:video/quicktime;base64,...），poster 为首帧 JPEG dataUrl
    /// （≤2MB），duration 秒数（≤60），w/h 为视频宽高。
    /// 成功返回 {key, url, poster_key, poster_url}（url/poster_url 为
    /// 约 24 小时有效的签名链接）；失败：400 校验错、403 not_plus、
    /// 409 不可用、503 服务端错。返回在途任务，供编辑器取消上传用
    /// （调用方不用时可忽略返回值；上传本身仍不重试，见 request 注释）。
    @discardableResult
    func uploadVideo(dataUrl: String, poster: String, duration: Int, width: Int, height: Int, uploadProgress: ((Int64, Int64) -> Void)? = nil, completion: @escaping (Result<VideoUploadResponse, APIError>) -> Void) -> URLSessionDataTask? {
        let body: [String: Any] = ["dataUrl": dataUrl, "poster": poster, "duration": duration, "w": width, "h": height]
        return request("/beary/api/videos/upload", method: "POST", jsonBody: body, uploadProgress: uploadProgress, completion: completion)
    }

    /// 视频原图分片上传 init：POST /beary/api/videos/upload-init，body
    /// {ext, size, duration, w, h, poster}（poster 为首帧 JPEG dataUrl，
    /// ≤2MB；ext 为 "mp4"/"mov"；size 1..100MB；duration ≤60）。
    /// 回 {upload_id, key, url, poster_key, poster_url}；服务端不回
    /// part_size，单片大小由客户端按 originalPartBytes 定。
    /// 403 not_plus／400 校验错／413 封面超限；404 即接口未部署
    /// （见 BearyVideoChunkedUpload）。
    @discardableResult
    func uploadVideoInit(duration: Int, width: Int, height: Int, size: Int, ext: String, poster: String, completion: @escaping (Result<VideoUploadInitResponse, APIError>) -> Void) -> URLSessionDataTask? {
        let body: [String: Any] = ["ext": ext, "size": size, "duration": duration, "w": width, "h": height, "poster": poster]
        return request("/beary/api/videos/upload-init", method: "POST", jsonBody: body, timeout: BearyVideoDiary.partTimeout, completion: completion)
    }

    /// 视频原图分片上传 part：POST /beary/api/videos/upload-part
    /// ?upload_id=..&part=N，body 为一片原始字节（不是 base64 JSON；
    /// App 用 5MB 一片，服务端单片封顶 10MB、除最后一片外不得小于
    /// 5MiB）。回 {part_number, etag, size}；片上传按 (upload_id, part)
    /// 幂等，重发同片号覆盖；part 从 1 开始编号。
    @discardableResult
    func uploadVideoPart(uploadId: String, part: Int, data: Data, uploadProgress: ((Int64, Int64) -> Void)? = nil, completion: @escaping (Result<VideoUploadPartResponse, APIError>) -> Void) -> URLSessionDataTask? {
        return request("/beary/api/videos/upload-part", query: ["upload_id": uploadId, "part": "\(part)"], method: "POST", rawBody: data, contentType: "application/octet-stream", timeout: BearyVideoDiary.partTimeout, uploadProgress: uploadProgress, completion: completion)
    }

    /// 视频原图分片上传 complete：POST /beary/api/videos/upload-complete，
    /// body {upload_id, parts: [{part_number, etag}]}——etag 须与服务端
    /// 已存记录逐片一致（否则 400 part mismatch）、总字节须等于申报
    /// size（否则 400 incomplete upload）、除最后一片外每片 ≥5MiB
    /// （否则 400 part too small）。回 {key, url, poster_key,
    /// poster_url, size}（与 VideoUploadResponse 同形）。
    @discardableResult
    func uploadVideoComplete(uploadId: String, parts: [(partNumber: Int, etag: String)], completion: @escaping (Result<VideoUploadResponse, APIError>) -> Void) -> URLSessionDataTask? {
        let body: [String: Any] = ["upload_id": uploadId, "parts": parts.map { ["part_number": $0.partNumber, "etag": $0.etag] }]
        return request("/beary/api/videos/upload-complete", method: "POST", jsonBody: body, timeout: BearyVideoDiary.partTimeout, completion: completion)
    }

    /// 视频原图分片上传 abort：POST /beary/api/videos/upload-abort，
    /// body {upload_id}。回 {ok, aborted}；会话已不存在时
    /// {ok: true, aborted: false}（幂等）。调用方 fire-and-forget
    /// （删视频／换片时清服务端残留会话，失败不重试）。
    @discardableResult
    func uploadVideoAbort(uploadId: String, completion: @escaping (Result<VideoUploadAbortResponse, APIError>) -> Void) -> URLSessionDataTask? {
        return request("/beary/api/videos/upload-abort", method: "POST", jsonBody: ["upload_id": uploadId], completion: completion)
    }

    /// DNG 原图分片上传 init：POST /beary/api/images/upload-init，body
    /// {ext: "dng", size, w, h, thumb}（thumb 为 480px JPEG dataUrl，
    /// ≤2MB；size 1..500MB，产品口径上不限制大小）。回 {upload_id,
    /// key, url, thumb_key, thumb_url}；服务端不回 part_size，单片
    /// 大小由客户端按 originalPartBytes 定。404 即接口未部署
    /// （见 BearyImageChunkedUpload）。
    @discardableResult
    func uploadImageInit(size: Int, width: Int, height: Int, thumb: String, completion: @escaping (Result<ImageUploadInitResponse, APIError>) -> Void) -> URLSessionDataTask? {
        let body: [String: Any] = ["ext": "dng", "size": size, "w": width, "h": height, "thumb": thumb]
        return request("/beary/api/images/upload-init", method: "POST", jsonBody: body, timeout: BearyVideoDiary.partTimeout, completion: completion)
    }

    /// DNG 原图分片上传 part：POST /beary/api/images/upload-part
    /// ?upload_id=..&part=N，body 为一片原始字节（不是 base64 JSON；
    /// App 用 5MB 一片，服务端单片封顶 10MB、除最后一片外不得小于
    /// 5MiB；第 1 片须验出 DNG）。回 {part_number, etag, size}；
    /// 片上传按 (upload_id, part) 幂等，重发同片号覆盖；part 从 1 开始编号。
    @discardableResult
    func uploadImagePart(uploadId: String, part: Int, data: Data, uploadProgress: ((Int64, Int64) -> Void)? = nil, completion: @escaping (Result<ImageUploadPartResponse, APIError>) -> Void) -> URLSessionDataTask? {
        return request("/beary/api/images/upload-part", query: ["upload_id": uploadId, "part": "\(part)"], method: "POST", rawBody: data, contentType: "application/octet-stream", timeout: BearyVideoDiary.partTimeout, uploadProgress: uploadProgress, completion: completion)
    }

    /// DNG 原图分片上传 complete：POST /beary/api/images/upload-complete，
    /// body {upload_id, parts: [{part_number, etag}], videoDataUrl?}——etag 须与
    /// 服务端已存记录逐片一致（否则 400 part mismatch）、总字节须等于申报
    /// size（否则 400 incomplete upload）、除最后一片外每片 ≥5MiB
    /// （否则 400 part too small）。videoDataUrl 仅编辑器路实况照片传
    /// （mov base64，≤20MB；补传路不传，实况已随压缩版上过）。
    /// 回 {key, url, thumb_key, thumb_url, live_key?, live_url?, size}
    ///（key/live_key 按 UploadResponse 解）。
    @discardableResult
    func uploadImageComplete(uploadId: String, parts: [(partNumber: Int, etag: String)], liveVideoData: Data? = nil, completion: @escaping (Result<UploadResponse, APIError>) -> Void) -> URLSessionDataTask? {
        var body: [String: Any] = ["upload_id": uploadId, "parts": parts.map { ["part_number": $0.partNumber, "etag": $0.etag] }]
        if let liveVideoData = liveVideoData {
            body["videoDataUrl"] = BearyLivePhoto.videoDataURL(liveVideoData)
        }
        return request("/beary/api/images/upload-complete", method: "POST", jsonBody: body, timeout: BearyVideoDiary.partTimeout, completion: completion)
    }

    /// DNG 原图分片上传 abort：POST /beary/api/images/upload-abort，
    /// body {upload_id}。回 {ok, aborted}；会话已不存在时
    /// {ok: true, aborted: false}（幂等）。调用方 fire-and-forget。
    @discardableResult
    func uploadImageAbort(uploadId: String, completion: @escaping (Result<ImageUploadAbortResponse, APIError>) -> Void) -> URLSessionDataTask? {
        return request("/beary/api/images/upload-abort", method: "POST", jsonBody: ["upload_id": uploadId], completion: completion)
    }

    /// 个人 GIF 库：GET /beary/api/gif-library，返回本人库 key 列表（最新在前，上限 100）。
    func gifLibraryList(completion: @escaping (Result<GIFLibraryListResponse, APIError>) -> Void) {
        request("/beary/api/gif-library", completion: completion)
    }

    /// 个人 GIF 库：POST /beary/api/gif-library/add {key}；满 100 时 409 'library full'，
    /// 已在库里时 200 {ok:true, added:false}；key 不可见时 403 'not viewable'。
    /// fingerprint（可选）：压完文件的 SHA-256 hex，只自定义表情上传路传，
    /// 服务端存进库行、供上传去重查；长按他人图添加时客户端没文件字节、不传。
    func gifLibraryAdd(key: String, fingerprint: String? = nil, completion: @escaping (Result<GIFLibraryAddResponse, APIError>) -> Void) {
        var body: [String: Any] = ["key": key]
        if let fp = fingerprint, !fp.isEmpty { body["fingerprint"] = fp }
        request("/beary/api/gif-library/add", method: "POST", jsonBody: body, completion: completion)
    }

    /// 个人 GIF 库：POST /beary/api/gif-library/remove {key}；只删行，不删文件。
    func gifLibraryRemove(key: String, completion: @escaping (Result<Void, APIError>) -> Void) {
        requestVoid("/beary/api/gif-library/remove", method: "POST", jsonBody: ["key": key], completion: completion)
    }

    /// 发帖：content 必填 ≤2000 字；images 是已上传的 R2 key 数组（须归属本人且存在）；
    /// mood/weather/quote_id 省略即不传（服务端 validMood/validWeather 对缺失值置 null，与网页同口径）；
    /// iCity：published（0 私密 / 1 公开，默认 0）与 mentioned_user_id（@ 一人，可空）随新建 POST 发出；
    /// recipient_id / notify_recipient 已停写（送达旁路全拆，@ 提醒无按篇开关、公开即提醒）。client_req 须匹配
    /// ^[A-Za-z0-9_-]{8,64}$，用于发布幂等。
    /// 成功 201 返回 {id, publish_at, edit_deadline}；失败码：content required / content too long /
    /// invalid image ownership / image unavailable(409) / create_gap / create_day_limit /
    /// create_ip_limit(429) / create_dup。
    func publishEntry(content: String, images: [String], weather: String? = nil, quoteId: String? = nil, published: Int? = nil, mentionedUserId: Int? = nil, title: String? = nil, clientReq: String, locationName: String? = nil, locationDistrict: String? = nil, locationLatitude: Double? = nil, locationLongitude: Double? = nil, locationCountry: String? = nil, locationRegion: String? = nil, locationCity: String? = nil, locationStreet: String? = nil, temperature: Int? = nil, liveVideos: [String: String]? = nil, tags: [String]? = nil, date: String? = nil, timeZoneName: String? = nil, video: EntryVideo? = nil, uploadProgress: ((Int64, Int64) -> Void)? = nil, completion: @escaping (Result<CreateResponse, APIError>) -> Void) {
        var body: [String: Any] = ["content": content, "images": images, "client_req": clientReq]
        // 日记时区（2026-11-21 v21 §二，17:02 Li 改）：创建草稿时的设备时区 IANA 标识；
        // nil=省略不传（无记录的旧草稿），服务端回落 Asia/Shanghai。编辑不改时区，故 updateEntry 不发本键。
        if let tz = timeZoneName { body["tz_name"] = tz }
        // 实况：非空才发 live_videos（无实况的新建与旧版 body 一字相同）；
        // 空映射不发（新建无旧态可清，编辑清实况走 updateEntry 的显式空映射）。
        if let live = liveVideos, !live.isEmpty { body["live_videos"] = live }
        // 视频日记：非 nil 才发 video 键（无视频的新建与旧版 body 一字相同）；
        // nil=省略不传，服务端按无视频创建。
        if let video = video {
            body["video"] = ["key": video.key, "poster_key": video.posterKey, "duration": video.duration]
        }
        // 标题透传，nil=省略不传；非 nil 原样传。新建调用方传 preservedTitle
        //（全新日记为 nil、按无标题创建；续写旧草稿时为旧标题原样带回）；
        // 编辑 PUT 不再发显式空串清标题（标题行已去掉、标题不可改），见 updateEntry。
        if let t = title { body["title"] = t }
        if let w = weather { body["weather"] = w }
        // 天气气温：后端 temperature_c 字段未上线前服务端忽略本键，App 端先行透传（与位置字段同款先行口径）；
        // 字段上线后即持久化，卡片/编辑回填凭 Entry.temperatureC 读回。气温只在有天气类型时发。
        if weather != nil, let temp = temperature { body["temperature_c"] = temp }
        // 批 E：位置传两段文本＋经纬度（2026-11-14 Li 定改存经纬度）；nil=省略不传（服务端保留缺省 NULL）。
        // 注意：后端字段批尚未落地前服务端可能忽略这几个键，App 端先行透传，
        // 位置持久化以后端批上线为准（见 ios/Docs/diary-location-fields.md）。
        if let loc = locationName { body["location_name"] = loc }
        if let district = locationDistrict { body["location_district"] = district }
        if let lat = locationLatitude { body["location_lat"] = lat }
        if let lng = locationLongitude { body["location_lng"] = lng }
        // 2026-11-19 七组版：定位地址精度分级字段（随地点一起发；服务端列未上线
        // 前忽略本键，App 端先行透传，与位置字段同款口径）。
        if let v = locationCountry { body["location_country"] = v }
        if let v = locationRegion { body["location_region"] = v }
        if let v = locationCity { body["location_city"] = v }
        if let v = locationStreet { body["location_street"] = v }
        if let q = quoteId { body["quote_id"] = q }
        if let p = published { body["published"] = p }
        // 可见性已删：新篇一律私密。
        body["visibility"] = "private"
        body["published"] = 0
        if let mentioned = mentionedUserId { body["mentioned_user_id"] = mentioned }
        // 标签完整版（2026-11-18）：非空才发 tags（新建无旧态可清，空组不发、服务端不建关联行）。
        if let tags = tags, !tags.isEmpty { body["tags"] = tags }
        // 写一笔写选中日期：date 为 YYYY-MM-DD（今天或过去；未来日服务端 400）。
        // nil = 不发（= 今天，服务端按发布时间盖戳，与旧请求一字相同）；
        // 非 nil 时服务端把 created_at 落在该日（当日此时刻），published_at 同取该值。
        if let d = date { body["date"] = d }
        request("/beary/api/entries", method: "POST", jsonBody: body, uploadProgress: uploadProgress, completion: completion)
    }

    /// 编辑已发日记：PUT /beary/api/entries/:id，字段与网页编辑同款（content/images/mood/weather/quote_id；
    /// iCity：@ 可改，mentioned_user_id 随 PUT 发出；clearMentioned 时显式发 null 清掉 @）。
    /// 服务端不再设编辑期限（冲突清单第 4 条取消 15 分钟锁，编辑永久可改）；
    /// 可见性已删，编辑不改可见性。
    /// 成功只返回 {ok: true}，调用方成功后自行重拉单篇。
    /// 图片须归属本人且存在，否则 400 'invalid image ownership' / 409 'image unavailable'。
    /// silentImageSwap：只给发布后后台自动换原图那一次（finishOriginalSwap）——
    /// 服务端收到后只换图片 key、不改 updated_at，刚发布的日记不凭空多出「编辑于」；
    /// 旧服务端不认识该字段会直接忽略、按老行为 bump 时间。编辑器保存是真编辑，
    /// 绝不传本标记，修改时间照常更新。
    func updateEntry(id: String, content: String, images: [String], weather: String?, quoteId: String?, title: String? = nil, mentionedUserId: Int? = nil, clearMentioned: Bool = false, locationName: String? = nil, locationDistrict: String? = nil, clearLocationName: Bool = false, clearLocationDistrict: Bool = false, locationLatitude: Double? = nil, locationLongitude: Double? = nil, clearLocationCoords: Bool = false, locationCountry: String? = nil, locationRegion: String? = nil, locationCity: String? = nil, locationStreet: String? = nil, clearLocationDetail: Bool = false, temperature: Int? = nil, liveVideos: [String: String]? = nil, tags: [String]? = nil, baselineUpdatedAt: Int? = nil, force: Bool = false, silentImageSwap: Bool = false, video: EntryVideo? = nil, clearVideo: Bool = false, completion: @escaping (Result<Void, APIError>) -> Void) {
        let safe = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        var body: [String: Any] = ["content": content, "images": images]
        // 实况：调用方算清后才传——非空发映射；显式空映射 = 清掉原实况（删图/
        // 裁剪丢实况后用）；nil = 省略（纯静态编辑与旧版 body 一字相同）。
        if let live = liveVideos { body["live_videos"] = live }
        // 视频日记三态（与 liveVideos 同款口径）：非 nil 发对象（设置/替换）；
        // clearVideo 发显式 null（清除）；都无则省略、服务端保留原值。
        if let video = video {
            body["video"] = ["key": video.key, "poster_key": video.posterKey, "duration": video.duration]
        } else if clearVideo {
            body["video"] = NSNull()
        }
        // 批 E：编辑位置——未动时各值皆空、服务端保留原值；改选时调用方把各键都算清楚
        // （有值发值、无值发显式 null），不出现“只改名不改区、旧区残留”的半更新。
        // 清除整行时各 clear 皆真。经纬度随文本一起发／一起清，不单独改。
        if let loc = locationName { body["location_name"] = loc } else if clearLocationName { body["location_name"] = NSNull() }
        if let district = locationDistrict { body["location_district"] = district } else if clearLocationDistrict { body["location_district"] = NSNull() }
        if let lat = locationLatitude { body["location_lat"] = lat } else if clearLocationCoords { body["location_lat"] = NSNull() }
        if let lng = locationLongitude { body["location_lng"] = lng } else if clearLocationCoords { body["location_lng"] = NSNull() }
        // 2026-11-19 七组版：精度分级字段随地点一起发／一起清（改选地点时
        // 新地点缺哪档就清哪档，不留旧地点残留；未动地点时一概不发）。
        if let v = locationCountry { body["location_country"] = v } else if clearLocationDetail { body["location_country"] = NSNull() }
        if let v = locationRegion { body["location_region"] = v } else if clearLocationDetail { body["location_region"] = NSNull() }
        if let v = locationCity { body["location_city"] = v } else if clearLocationDetail { body["location_city"] = NSNull() }
        if let v = locationStreet { body["location_street"] = v } else if clearLocationDetail { body["location_street"] = NSNull() }
        // 标题透传，nil=省略不传（不改服务端标题）；非 nil 原样传。标题行已去掉后
        // 编辑调用方只传 preservedTitle（旧标题原样、无标题为 nil 即省略），不再发
        // 显式空串清标题；旧 R1“清空发空串清为 NULL”口径随标题行作废。新建不走本函数。
        if let t = title { body["title"] = t }
        if let w = weather { body["weather"] = w }
        // 气温清除须显式发 null：只「有值才发」时，用户在编辑器里清掉气温
        // （步进器「清除」/输入框留空）后 PUT 省略本键，服务端保留旧值，
        // 重进编辑器旧气温复活。天气类型在时气温恒发（值或 null），与位置
        // 清除同款三态；唯一调用方（编辑器编辑）恒传 selectedTemperature，
        // 不存在「没管气温却被误清」的调用点。
        if weather != nil { body["temperature_c"] = temperature ?? NSNull() }
        if let q = quoteId { body["quote_id"] = q }
        if clearMentioned {
            body["mentioned_user_id"] = NSNull()
        } else if let mentioned = mentionedUserId {
            body["mentioned_user_id"] = mentioned
        }
        // 标签完整版（2026-11-18）：非 nil 即整组替换（空数组 = 清掉全部标签）；
        // nil = 省略不传、服务端保留原值。编辑调用方只在标签改动时传值。
        if let tags = tags { body["tags"] = tags }
        // 编辑冲突（另一台设备先改过）：调用方传打开时记下的基线 updated_at
        // （毫秒）；服务端比对不上回 409 edit_conflict。缺基线（旧数据无值）
        // 即不发、服务端不比对；force 只由冲突提示里的“用这台的覆盖”带，绕过比对。
        if let baseline = baselineUpdatedAt { body["expected_updated_at"] = baseline }
        if force { body["force"] = true }
        // 静默换图：只换图片 key、不改 updated_at（见本函数文档）；默认 false 时
        // 本键省略，请求体与旧版一字相同。
        if silentImageSwap { body["silent_image_swap"] = true }
        requestVoid("/beary/api/entries/\(safe)", method: "PUT", jsonBody: body, completion: completion)
    }

    /// 当地天气：GET https://api.teddyhn.com/api/weather（cat-likes Worker 现成接口，open-meteo 取数，
    /// 前端不直连第三方）。不传经纬度时服务端按请求方 Cloudflare 边缘信息定位（IP 回落链路）；
    /// 传合法经纬度时服务端优先用之（GPS 链路）。经纬度只用于本次请求，不写入日记、不落库。
    /// 回包 {temp, code, city}：temp 为摄氏度整数，code 为 WMO 天气代码。code 映射见
    /// weatherKey(forWMOCode:)；未覆盖的代码只回气温、不改天气类型，绝不编一个类型填上。
    /// 取不到（网络错、非 200、字段缺失）即走 failure，调用方如实提示、不填假数据。
    /// 失败只重试一次（与全站 GET 网络错重试 1 次同口径，见 BearyAPI.request；
    /// 天气走 URLSession.shared 直连、无 request 的重试，之前失败即静默留空）。
    func fetchLocalWeather(latitude: Double? = nil, longitude: Double? = nil, completion: @escaping (Result<(weatherKey: String?, temperature: Int, city: String?), Error>) -> Void) {
        fetchLocalWeather(latitude: latitude, longitude: longitude, retried: false, completion: completion)
    }

    private func fetchLocalWeather(latitude: Double?, longitude: Double?, retried: Bool, completion: @escaping (Result<(weatherKey: String?, temperature: Int, city: String?), Error>) -> Void) {
        var urlString = "https://api.teddyhn.com/api/weather"
        if let lat = latitude, let lon = longitude, lat.isFinite, lon.isFinite {
            urlString += "?lat=\(lat)&lon=\(lon)"
        }
        guard let url = URL(string: urlString) else {
            completion(.failure(NSError(domain: "BearyWeather", code: -1, userInfo: nil)))
            return
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 20
        URLSession.shared.dataTask(with: req) { data, response, error in
            func fail(_ err: Error) {
                if !retried {
                    self.fetchLocalWeather(latitude: latitude, longitude: longitude, retried: true, completion: completion)
                } else {
                    completion(.failure(err))
                }
            }
            if let error = error {
                fail(error)
                return
            }
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let data = data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                fail(NSError(domain: "BearyWeather", code: -2, userInfo: nil))
                return
            }
            let temp: Int?
            if let t = json["temp"] as? Int {
                temp = t
            } else if let t = json["temp"] as? Double {
                temp = Int(t.rounded())
            } else {
                temp = nil
            }
            guard let temp = temp else {
                fail(NSError(domain: "BearyWeather", code: -3, userInfo: nil))
                return
            }
            let code = json["code"] as? Int
            let key = code.flatMap { Self.weatherKey(forWMOCode: $0) }
            completion(.success((weatherKey: key, temperature: temp, city: json["city"] as? String)))
        }.resume()
    }

    /// WMO 天气代码 → beary 天气 key（网页 WX_DEFS 同集 9 种；wind 无对应代码、night
    /// 需昼夜信息而现成接口不回 is_day，故两者只走手动选，不由自动填产生）。
    static func weatherKey(forWMOCode code: Int) -> String? {
        switch code {
        case 0: return "sun"
        case 1, 2: return "cloud"
        case 3: return "cloudy"
        case 45, 48: return "fog"
        case 51, 53, 55, 56, 57, 61, 63, 65, 66, 67, 80, 81, 82: return "rain"
        case 71, 73, 75, 77, 85, 86: return "snow"
        case 95, 96, 97, 99: return "thunder"
        default: return nil
        }
    }

}
