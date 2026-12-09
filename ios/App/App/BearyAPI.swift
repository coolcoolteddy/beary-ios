import Foundation
import UIKit

// ===== beary 原生接口层（第一阶段）=====
// 后端：Cloudflare Workers（teddy-beary + teddy-accounts-v2），无需重写数据库。
// 约定：
// - 所有请求带 Origin: https://teddyhn.com（写接口 CSRF 校验要求；读接口无害）。
// - 会话 cookie teddy_session 走共享 HTTPCookieStorage，由 SessionManager 原生侧独占（批一删网页同步）。
// - 分页一律游标式（before + before_id），与网页端同口径；广场服务端排序 published_at DESC, id DESC
//   （iCity：客户端不自排，游标同步用 published_at）；其他 scope 排序口径不变。
// - 模型字段全部 optional：服务端增减字段不断解码；调用方用 ?? 兜底。

// MARK: - 客户端
final class BearyAPI {
    static let shared = BearyAPI()

    /// 401 时调用（SessionManager 接管：清本地用户态；界面层可再接登录页）。
    var onUnauthorized: (() -> Void)?

    /// 账号隔离 3 号：鉴权代际。SessionManager 在权威登录态变迁时
    /// bumpAuthEpoch()；request/requestVoid 在发起时捕获当前值，回包 401
    /// 时 epoch 已变说明请求属于旧登录态，只返回 .unauthorized，不触发
    /// onUnauthorized（旧 401 不得把新账号界面切成未登录）。
    /// 账号隔离改造：epoch 与 authAccountId 同属鉴权态，统一走一条串行
    /// 队列读写（发起线程、回包后台线程、主线程三方都不再直接碰存储值）；
    /// authAccountId 由 SessionManager 在每次权威提交/清态时同步设置，
    /// 发布重试前同时比对两者，任一变化即停重试（见 requestAttempt）。
    var _authEpoch = 0
    var _authAccountId: Int?
    let authStateQueue = DispatchQueue(label: "com.teddyhn.beary.authState")

    var authEpoch: Int {
        authStateQueue.sync { _authEpoch }
    }

    var authAccountId: Int? {
        authStateQueue.sync { _authAccountId }
    }

    /// 固定站点域名字面量恒可解析，故此处一次 force unwrap 安全，调用处一律用本常量。
    static let baseURL = URL(string: "https://teddyhn.com")!
    let session: URLSession
    let decoder: JSONDecoder


    // MARK: - A-P0-2 全局 GET 去重 + 短 TTL 缓存（新建薄层）
    //
    // 核对（2026-11-23，对当前 main 573fc7cc）：
    // - 唯一共享出口是本文件的 request<T>（共享 cookie 路径，带重试）；
    //   requestVoid 只看状态码、requestWithToken 是隔离路径（切换预检／
    //   移除／导出，凭据固定为目标账号 token，绝不共享本层状态）。
    // - 既有零散去重只有一处：搜索首屏 60s 内存缓存（只首屏、无游标，
    //   账号一致才命中）；没有通用 GET 层。本层沿用该处的口径
    //   （NSLock 守表、账号＋代次隔离、失败不缓存、缓存命中异步回包）。
    // - 适用：method == "GET" 且走 request 的只读请求。
    //   不适用：写请求（POST／PUT／DELETE，幂等性各异，发布另有 clientReq）、
    //   隔离 requestWithToken、直调 perform 的登录／发码／验码／fetchMe
    //   （各有专属 401 语义，不进本层）。
    // - 在途去重对全部 GET 生效（并发同 key 只发 1 个请求，回包分发给
    //   所有等在途者，失败同样分发、各调用方按自己的失败态处理）；
    //   TTL 缓存是 opt-in：调用方传 cacheTTL 才缓存（只接首屏列表读，
    //   见 fetchEntries／fetchEntry）。
    // - TTL 45s（文档 30~60s 区间中值；搜索首屏既有 60s 为先例）。
    //   切 tab 重进命中缓存直接回（Li 定“切 tab 不重拉”）；下拉刷新
    //   传 forceRefresh 强制穿透（跳缓存读、不并入在途、自己发请求，
    //   成功仍写缓存）；写请求成功即清全部 GET 缓存。
    // - 键含账号 id＋鉴权代次＋响应类型名＋path＋排序后 query：切号／
    //   退出／重登后旧缓存命中不了（代次已变），同 path 不同类型／
    //   不同 query 也不串。同一 path＋query＋T 若解码器不同（现只有
    //   PastSelf 端点用专属解码器，且 path 与通用解码调用无重叠），
    //   本键不区分解码器——新增同 path 异解码器调用方时须先补键。
    // - 取消语义（与既有搜索缓存命中回 nil 同款）：并入在途的调用方
    //   拿不到 task（返回 nil，无可取消的任务）；首发方取消任务时，
    //   在途全体收到 .cancelled（不静默吞掉，失败必须可见）。
    // - 开关：本项 feature flag，进程内静态开关，默认开；置 false
    //   即恢复旧行为（每次 GET 都走网络，仅保留搜索首屏 60s 缓存）。仓库内无远程 flag 基建，
    //   故本开关为本地可回退开关，不冒充远程灰度。
    // - 时间口径：TTL 只量“发出后经过的秒数”，不涉日界／日期，
    //   不用 BearyBeijingDay（本项无日界计算）。
    /// A-P0-2 总开关（默认开；置 false 即回退到旧行为）。
    static var getDedupCacheEnabled = true
    /// A-P0-2 短 TTL（秒）：只读首屏列表读的缓存有效期。
    static let getCacheTTL: TimeInterval = 45
    static let getCacheMaxEntries = 50
    var getCache: [String: (at: Date, ttl: TimeInterval, value: Any)] = [:]
    var getInFlight: [String: [(Result<Any, APIError>) -> Void]] = [:]
    let getDedupLock = NSLock()

    /// 秒开-网络层：API 专用会话（不再用 URLSession.shared）。
    /// 同一会话对象全 App 复用，同一 host（teddyhn.com）上的请求共享
    /// keep-alive 连接池与 HTTP/2 多路复用，不再每类请求各建连接；
    /// 每 host 6 并发与图片加载器同口径（见 BearyImageLoader），避免
    /// 连接抖动。cookie 仍走共享 HTTPCookieStorage，登录 cookie 流程不变。
    /// urlCache = nil：JSON 回包服务端一律 private, no-store，URLCache
    /// 本就存不下；显式关掉可防止账号无关的共享缓存层误持私密体。
    /// 注意：这里绝不手动设 Accept-Encoding——系统不设时自动协商
    /// gzip/deflate/br 并透明解压；手动设会关掉透明解压，回包 gzip
    /// 字节将直接进 JSON 解码而失败。压缩收益来自服务端（见后端
    /// 秒开-网络层 patch 的 json() gzip 分支），App 侧零改动即享。
    /// 上传进度 delegate：只实现 didSendBodyData（上传字节回调）与
    /// didCompleteWithError（清掉已完成任务的登记）。
    /// 其余 delegate 方法一律不实现——回包、鉴权、重定向等行为与无
    /// delegate 时完全一致；尤其不实现 didReceive data/response，
    /// 否则 completion-handler 任务收不到回包体。
    /// 回调在会话自建的 delegate 队列（串行）上触发，登记表用锁保护；
    /// 进度闭包由调用方自己 hop 到主线程。
    final class BearyUploadProgressDelegate: NSObject, URLSessionTaskDelegate {
        private var handlers: [Int: (Int64, Int64) -> Void] = [:]
        private let lock = NSLock()

        func observe(task: URLSessionTask, handler: @escaping (Int64, Int64) -> Void) {
            lock.lock()
            handlers[task.taskIdentifier] = handler
            lock.unlock()
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
            lock.lock()
            let handler = handlers[task.taskIdentifier]
            lock.unlock()
            handler?(totalBytesSent, totalBytesExpectedToSend)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            lock.lock()
            handlers.removeValue(forKey: task.taskIdentifier)
            lock.unlock()
        }
    }

    /// 上传进度登记表（单例会话共用；注入会话无 delegate 时 observe 只是登记、
    /// 永远不回调，调用方进度停在估计值、完成时跳终值）。
    static let uploadProgressDelegate = BearyUploadProgressDelegate()

    init(session: URLSession? = nil) {
        self.session = session ?? Self.makeDedicatedSession()
        self.decoder = BearyJSON.decoder
    }

    /// PastSelf 专用的 plain 解码器（不带 convertFromSnakeCase）。
    /// PastSelfMessage 用显式 snake_case CodingKeys，与全局 convert 解码器
    /// 叠加会 keyNotFound；PastSelf 三个端点的成功体只走本解码器，
    /// 错误体仍走全局 decoder，全局 decoder 本身不动（其余类型依赖它）。
    static let pastSelfDecoder = JSONDecoder()

    enum Scope {
        case timeline
        case mine
        case author(Int)
        /// 标签聚合 scope（带该标签的日记，created_at DESC；tag 经 query 传）。
        case tag(String)
        /// 本人数据 scope（非社交，本地版保留）：mailbox 私密日记、liked 赞过、
        /// saved 收藏，供设置页数据导出与局域网同步用；服务端仍支持。
        case mailbox
        case liked
        case saved
        var rawValue: String {
            switch self {
            case .timeline: return "timeline"
            case .mine: return "mine"
            case .author: return "author"
            case .tag: return "tag"
            case .mailbox: return "mailbox"
            case .liked: return "liked"
            case .saved: return "saved"
            }
        }
        var authorId: Int? {
            switch self {
            case .author(let id): return id
            default: return nil
            }
        }
        var tagValue: String? {
            switch self {
            case .tag(let t): return t
            default: return nil
            }
        }
    }

    /// 5-28 端点超时（上传与发布两个长耗时端点放宽、搜索 GET 收紧，
    /// 其余走 URLSession 默认 60s）：
    /// 上传为 base64 dataURL 大体（原图 ≤5MB + 缩略图 ≤2MB，编码后更大），
    /// 慢网下默认 60s 不够；发布体小但服务端落库 + 幂等校验，同样放宽。
    /// 显式 timeout 参数优先于本表；上传/发布方法本体在 BearyNativeCommon
    /// 的 BearyAPI 扩展里，调用方不传 timeout 即自动命中本表，无需改调用方。
    static let uploadTimeout: TimeInterval = 180
    static let publishTimeout: TimeInterval = 120
    // 审计 #20：搜索 GET 显式短超时——同类轻量 GET（天气，BearyNativeCommon
    // fetchLocalWeather）取 20s；默认 60s 下弱网挂起时失败兜底也要等满
    // 60s 才亮本地组。GET 网络错会重试 1 次（见 request），故最坏约 40s
    // 才进失败分支，仍远短于默认 60s。
    static let searchTimeout: TimeInterval = 10
    /// 数据同步审阅 #11：乐观写与等待类端点 15s 上限——弱网下最多等
    /// 15 秒即转失败 toast、恢复可点；60 秒默认只留给读请求与上传／
    /// 发布／搜索等已显式定值的端点。全局 60s 默认不动，不影响其他请求。
    static let optimisticWriteTimeout: TimeInterval = 15

    // MARK: - 显式凭据请求（账号隔离改造）

    /// 隔离会话：ephemeral + 不接共享 cookie 存储 + 不自动存取 cookie。
    /// 显式凭据请求只走这里：既不读共享桶里的当前账号 cookie，也不在
    /// 回包时把服务端 Set-Cookie 写进共享桶——切换预检与非当前账号移除
    /// 在途时，后台的正常请求仍按原账号 cookie 发，不会串号。
    /// 注意：init 注入的 session 只影响共享路径；隔离路径恒用本会话，
    /// 即使测试注入了共享 session 也不会污染。
    static let isolatedSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        return URLSession(configuration: config)
    }()

    /// 服务端错误体里 .server 第一值的取用口径（两路调用方正好相反，收口前已定案，
    /// 见本文件 APIError.server 的注释；绝不盲目统一）：
    /// - `.codeFirst`（通用路 mapStatus）：调用方按业务码分流（rate_limited／
    ///   pool_empty／dm_not_allowed 等，见 BlindBox／Composer／Detail 等处的
    ///   `case .server(let code, _)` 匹配），第一值必须是 `error` 码。
    /// - `.messageFirst`（账户动作路 accountActionError，唯一调用方 sendCode）：
    ///   调用方（BearyLoginViewController.sendCodeTapped）把第一值原样当 toast
    ///   展示，第一值必须是 `message` 展示文案；无 message 时才回落到 `error` 码。
    enum APIServerValue {
        case codeFirst
        case messageFirst
    }

    // MARK: - 法律文本

    /// 法律文本响应：GET /beary/api/legal?doc=privacy|terms。
    /// 全局 decoder 带 convertFromSnakeCase，故 updated_at 在此写作 updatedAt。
    struct LegalTextResponse: Decodable {
        let ok: Bool
        let doc: String
        let title: String?
        let updatedAt: String?
        let text: String?
    }

    /// since 增量取数结果。hasGap=true 表示补拉未接上旧表头（补拉页失败，
    /// 或 4 页耗尽仍未撞见已知 id）：entries 只是已收集的新篇、中间有缺口；
    /// 调用方不得把游标推进到缺口之外（下次 since 仍从旧表头起拉）。
    struct EntriesSinceResult {
        let entries: [Entry]
        let firstList: EntryList
        let hasGap: Bool
    }

    // MARK: - 搜索




    /// B2：同会话首屏搜索复用——完全相同的首屏 /search 请求在短时内只发一次，
    /// 全站搜索与编辑器选人共用同一份缓存（选人只取其中的用户组）。
    /// 仅首屏（无游标）进缓存；翻页请求走另一重载、每次都走网络。
    /// 内存缓存，随会话丢弃；命中须账号一致（authAccountId），不跨号复用
    /// “我的”组等鉴权敏感内容。
    static let searchFirstPageTTL: TimeInterval = 60
    /// 搜索首页缓存容量上限：写时清过期＋超量淘最旧（按 at 最旧先淘），
    /// 避免长会话多词搜索把旧结果体一直留在内存（见 storeSearchFirstPage）。
    static let searchFirstPageCacheMaxEntries = 50
    var searchFirstPageCache: [String: (at: Date, accountId: Int?, result: SearchResult)] = [:]
    let searchFirstPageCacheLock = NSLock()

    /// hw.machine 标识 → 营销型号名（近年代 iPhone 全系；新机型未入库时走上方回退）。
    static let modelNameByIdentifier: [String: String] = [
        "iPhone18,1": "iPhone 17 Pro",
        "iPhone18,2": "iPhone 17 Pro Max",
        "iPhone18,3": "iPhone 17",
        "iPhone18,4": "iPhone Air",
        "iPhone17,1": "iPhone 16 Pro",
        "iPhone17,2": "iPhone 16 Pro Max",
        "iPhone17,3": "iPhone 16",
        "iPhone17,4": "iPhone 16 Plus",
        "iPhone17,5": "iPhone 16e",
        "iPhone16,1": "iPhone 15 Pro",
        "iPhone16,2": "iPhone 15 Pro Max",
        "iPhone15,4": "iPhone 15",
        "iPhone15,5": "iPhone 15 Plus",
        "iPhone15,2": "iPhone 14 Pro",
        "iPhone15,3": "iPhone 14 Pro Max",
        "iPhone14,7": "iPhone 14",
        "iPhone14,8": "iPhone 14 Plus",
        "iPhone14,2": "iPhone 13 Pro",
        "iPhone14,3": "iPhone 13 Pro Max",
        "iPhone14,4": "iPhone 13 mini",
        "iPhone14,5": "iPhone 13",
        "iPhone13,1": "iPhone 12 mini",
        "iPhone13,2": "iPhone 12",
        "iPhone13,3": "iPhone 12 Pro",
        "iPhone13,4": "iPhone 12 Pro Max",
        "iPhone12,1": "iPhone 11",
        "iPhone12,3": "iPhone 11 Pro",
        "iPhone12,5": "iPhone 11 Pro Max",
        "iPhone12,8": "iPhone SE (2nd generation)",
        "iPhone14,6": "iPhone SE (3rd generation)",
        "iPhone11,2": "iPhone XS",
        "iPhone11,4": "iPhone XS Max",
        "iPhone11,6": "iPhone XS Max",
        "iPhone11,8": "iPhone XR",
        "iPhone10,3": "iPhone X",
        "iPhone10,6": "iPhone X",
    ]

    // MARK: - iCity 可见性切换 / 行为事件

    // MARK: - 日记置顶（路由已在线；非 200 一律走调用方失败态）

    /// 置顶／取消置顶响应：POST /pin → {ok, pinned: true, pinned_at}；
    /// POST /unpin → {ok, pinned: false}。错误：未登录 401、不存在 404、非作者 403、列不可用 503。
    struct PinResponse: Decodable {
        var ok: Bool?
        var pinned: Bool?
        var pinnedAt: Int?
    }

    // MARK: - 日记归档（2026-12-07：只藏时间线，不删除；服务端已部署）

    /// 归档／取消归档响应：POST /archive → {ok, archived: true, archived_at}；
    /// POST /unarchive → {ok, archived: false, archived_at: null}。幂等。
    /// 错误：未登录 401、不存在 404、非作者 403。
    struct ArchiveResponse: Decodable {
        var ok: Bool?
        var archived: Bool?
        var archivedAt: Int?
    }


    /// 定位地址精度（2026-12-01 六档）：GET/POST /beary/api/account/location-precision
    /// → {precision}；precision 为六档字符串（region/country/city/district/street/detail）。
    /// 服务端 diff 在 ~/workspace/settings-reorg-server-diff/，只备不部署——后端未部署前
    /// GET 404，调用方按默认区县（district）处理；POST 失败时本地档位照常生效，下次进页再同步。
    struct LocationPrecisionResponse: Decodable {
        var ok: Bool?
        var precision: String?
    }

    // MARK: - 设置同步（2026-12-07）：GET/POST /api/account/settings（账号 Worker）
    // 与定位精度不同：定位精度走日记 Worker 的 /beary/api/account/*，设置同步走账号
    // Worker 的 /api/account/settings（per-user key-value，per-key LWW）。

    struct UserSettingsEntry: Decodable {
        var key: String?
        var value: String?
        var updatedAt: Int64?
    }

    struct UserSettingsResponse: Decodable {
        var ok: Bool?
        var settings: [UserSettingsEntry]?
        var applied: [String]?
        var rejected: [String?]?
    }



    // MARK: - 详情页评论（2026-12-06 Li 定：只给自己写，不做社交评论）

    struct DiaryNote: Codable, Equatable {
        let id: Int
        let content: String
        /// 评论配图：单张，R2 key（与日记 images 同款 key，走现行日记图片上传口径拿 key；
        /// 服务端 notes 回包字段 `image_key`，建评论 body 同名字段，无图时字段缺省或为空）。
        /// 全局解码器 convertFromSnakeCase，故 image_key 直解为 imageKey。
        let imageKey: String?
        /// 列表回包的签名原图链接（`image_url`，23–24 小时有效），有图时服务端必给。
        let imageUrl: String?
        /// 列表回包的签名缩略图链接（`thumb_url`，与 image_url 同口径）。
        let thumbUrl: String?
        let createdAt: Int
    }

    struct DiaryNotesResponse: Codable {
        let notes: [DiaryNote]?
    }

    struct DiaryNoteCreateResponse: Codable {
        let note: DiaryNote?
    }
}
