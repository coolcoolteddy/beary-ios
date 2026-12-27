import CryptoKit
import Foundation

/// 许愿墙服务端模型（GET /beary/api/wishes 回包，字段与网页版一致；服务端定序，客户端不排序）。
struct BearyWish: Decodable {
    var id: Int
    var title: String
    var detail: String?
    var status: String
    var createdAt: Int
    var authorName: String?
    /// 作者账号 id（服务端一直回包；匿名作者为 0）。拉黑键兜底用，0 不是作者键。
    var authorId: Int?
    /// 不透明作者键（服务端治理改动后回包）：登录作者 "u"+账号 id，
    /// 匿名作者 "d"+设备 id 的 SHA-256 前 16 位十六进制。原始 device_id 不回包。
    var authorKey: String?
    var upCount: Int
    var downCount: Int
    var myVote: Int?

    var isDone: Bool { status == "done" }

    /// 拉黑认的作者键：优先服务端 author_key；服务端未部署时登录作者用
    /// author_id 兜底（与服务端 "u" 式同形，部署后本地旧键仍对得上）；
    /// 匿名作者无键时为 nil（只能隐藏单条，绝不用 0 当键误伤全部匿名作者）。
    var blockKey: String? {
        if let authorKey, !authorKey.isEmpty { return authorKey }
        if let authorId, authorId > 0 { return "u\(authorId)" }
        return nil
    }

    /// 是不是自己发的（匿名键与本机设备 id 同式可算；服务端未回 author_key
    /// 时认不出，按他人处理，举报自己由服务端回 cannot report own 兜底）。
    var isMine: Bool {
        guard let authorKey else { return false }
        return authorKey == BearyWishWallModeration.ownAuthorKey
    }

    var netVotes: Int { max(0, upCount).saturatingSubtract(max(0, downCount)) }
}

/// 许愿墙 API 错误（服务端业务码原样透传，调用方按码分流 toast／行内错误）。
enum BearyWishWallError: Error {
    /// 429 rate_limited：发愿与投票共用（服务端 fail-closed／fail-open 各异，调用方只提示）。
    case rateLimited
    /// 400 bad wish：标题空／超 100 字、说明超 2000 字。
    case badWish
    /// 400 wish closed：已完成的愿望不接受投票。
    case wishClosed
    /// 400 invalid_device：请求缺 device_id（客户端恒带，不应出现）。
    case invalidDevice
    /// 400 content_blocked：发愿命中服务端内容过滤（不合适用语／联系方式引流）。
    case contentBlocked
    /// 403 cannot report own：举报了自己发的愿望。
    case cannotReportOwn
    case network(Error)
    case server(Int)
    case decoding
    /// 远程开关关停（disabled_features 含 wishwall）：perform 收口
    /// 停发，不发请求；调用方显维护文案，不走普通失败重试口径。
    case disabled

    /// 超时、回包缺失或无法解码都不能证明服务器没有收到发布。
    var isUnconfirmed: Bool {
        switch self {
        case .network, .decoding:
            return !isDisabled
        case .server(let status):
            return status == 0 || (200..<300).contains(status) || status == 408 || status >= 500
        default:
            return false
        }
    }

    /// perform 以 .network(.disabled) 透传时也能认出关停，
    /// 调用点不必逐个改映射（避 #4022 请求头 hunk）。
    var isDisabled: Bool {
        switch self {
        case .disabled:
            return true
        case .network(let underlying):
            return (underlying as? BearyWishWallError)?.isDisabled ?? false
        default:
            return false
        }
    }
}

private struct BearyWishListResponse: Decodable {
    var wishes: [BearyWish]?
}

private struct BearyWishCreateResponse: Decodable {
    var id: Int?
    var ok: Bool?
    var error: String?

    // 保留只回 ok 的成功格式。矛盾回包或无效行号不能作为清空输入的依据。
    var confirmsCreation: Bool {
        guard ok != false, (error ?? "").isEmpty else { return false }
        if let id { return id > 0 }
        return ok == true
    }
}

/// 投票回包（公开给调用方：调用方以权威计数覆盖本地乐观值）。
struct BearyWishVoteResponse: Decodable {
    var ok: Bool?
    var up: Int?
    var down: Int?
    var myVote: Int?
}

private struct BearyWishBlockResponse: Decodable {
    var ok: Bool?
    var authorKey: String?
}

private struct BearyWishErrorBody: Decodable {
    var error: String?
    var message: String?
}

/// 许愿墙原生客户端（2026-12-08）：调已上线的三个端点，服务端零改动。
/// 大坑——必须走匿名隔离会话：登录态发愿服务端回 403 not_plus，只有匿名分支能发愿；
/// BearyAPI 共享请求会自动带 teddy_session cookie，登录用户一发愿就 403、列表的
/// my_vote 也会按登录票表算（与网页版匿名票对不上）。本文件用 ephemeral 会话＋
/// httpCookieStorage = nil＋httpShouldSetCookies = false，与 BearyAPI.swift
/// isolatedSession（:1075-1083）同款配置，不读不写任何 cookie。
/// 联网例外登记见 tools/check-local-first.py 登记表（为何联网／发什么／
/// 断网降级／远程关停同源对齐）：只发匿名设备 UUID＋用户自填愿望＋
/// 投票值，不带账号 cookie、不发日记；远程开关关停时 perform 停发。
/// 回调在 URLSession 回调队列上调起（与 BearyAPI.request 同口径），调用方自行切主线程。
enum BearyWishWallAPI {

    /// 隔离会话：ephemeral＋不接共享 cookie 存储＋不自动存取 cookie。
    private static let anonymousSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        // 断网降级：小 JSON 端点 15 秒超时、不断网死等网络恢复
        // （waitsForConnectivity 显式关），失败走空态／重试／回滚。
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    private static let decoder = BearyJSON.decoder

    /// 拉列表：GET /beary/api/wishes（含 my_vote）。device_id 走请求头
    /// X-Beary-Device-Id，不进查询串（查询串会进服务端与代理访问日志、
    /// 缓存键）；服务端同步认此头，旧 query 方式保留兼容网页版。
    static func fetchWishes(completion: @escaping (Result<[BearyWish], BearyWishWallError>) -> Void) {
        guard let url = URL(string: "/beary/api/wishes", relativeTo: BearyAPI.baseURL)?.absoluteURL else {
            completion(.failure(.decoding))
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("https://teddyhn.com", forHTTPHeaderField: "Origin")
        request.setValue(BearyWishWallDeviceID.shared, forHTTPHeaderField: "X-Beary-Device-Id")
        perform(request) { data, status, error in
            if let error {
                completion(.failure(.network(error)))
                return
            }
            guard let data else {
                completion(.failure(.server(status)))
                return
            }
            if status == 429 {
                completion(.failure(.rateLimited))
                return
            }
            guard status >= 200, status < 300 else {
                completion(.failure(mapErrorBody(data, status: status)))
                return
            }
            guard let response = try? decoder.decode(BearyWishListResponse.self, from: data),
                  let wishes = response.wishes else {
                completion(.failure(.decoding))
                return
            }
            completion(.success(wishes))
        }
    }

    /// 发愿：POST /beary/api/wishes {title, detail, device_id}（匿名分支，作者匿名，不走 Plus 门）。
    /// 成功时服务端回新建行 id（60 秒内同设备同标题去重命中时直接回既有行）。
    static func createWish(title: String, detail: String, completion: @escaping (Result<Int, BearyWishWallError>) -> Void) {
        guard let url = URL(string: "/beary/api/wishes", relativeTo: BearyAPI.baseURL)?.absoluteURL else {
            completion(.failure(.decoding))
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("https://teddyhn.com", forHTTPHeaderField: "Origin")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "title": title,
            "detail": detail,
            "device_id": BearyWishWallDeviceID.shared,
        ])
        perform(request) { data, status, error in
            if let error {
                completion(.failure(.network(error)))
                return
            }
            guard let data else {
                completion(.failure(.server(status)))
                return
            }
            if status == 429 {
                completion(.failure(.rateLimited))
                return
            }
            guard status >= 200, status < 300 else {
                completion(.failure(mapErrorBody(data, status: status)))
                return
            }
            guard let response = try? decoder.decode(BearyWishCreateResponse.self, from: data),
                  response.confirmsCreation else {
                completion(.failure(.decoding))
                return
            }
            completion(.success(response.id ?? 0))
        }
    }

    /// 投票／改投／取消：POST /beary/api/wishes/:id/vote {vote: 1|-1|0, device_id}。
    /// 回权威计数 {ok, up, down, my_vote}，调用方以它覆盖本地乐观值。
    static func vote(wishId: Int, vote: Int, completion: @escaping (Result<BearyWishVoteResponse, BearyWishWallError>) -> Void) {
        guard let url = URL(string: "/beary/api/wishes/\(wishId)/vote", relativeTo: BearyAPI.baseURL)?.absoluteURL else {
            completion(.failure(.decoding))
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("https://teddyhn.com", forHTTPHeaderField: "Origin")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "vote": vote,
            "device_id": BearyWishWallDeviceID.shared,
        ])
        perform(request) { data, status, error in
            if let error {
                completion(.failure(.network(error)))
                return
            }
            guard let data else {
                completion(.failure(.server(status)))
                return
            }
            if status == 429 {
                completion(.failure(.rateLimited))
                return
            }
            guard status >= 200, status < 300 else {
                completion(.failure(mapErrorBody(data, status: status)))
                return
            }
            guard let response = try? decoder.decode(BearyWishVoteResponse.self, from: data),
                  response.ok == true else {
                completion(.failure(.decoding))
                return
            }
            completion(.success(response))
        }
    }

    /// 举报：POST /beary/api/wishes/:id/report {reason, device_id}。
    /// reason 是英文枚举码（violation／spam／harassment／other），界面文案走 catalog，
    /// 不把中文理由写进代码。重复举报服务端幂等回 ok。
    static func reportWish(wishId: Int, reason: String, completion: @escaping (Result<Void, BearyWishWallError>) -> Void) {
        postGovernance(path: "/beary/api/wishes/\(wishId)/report", body: ["reason": reason], completion: completion)
    }

    /// 拉黑作者：POST /beary/api/wishes/:id/block {device_id}，服务端按愿望的
    /// 作者派生被拉黑键记账（客户端不自报 blocked_key），回 author_key。
    /// 本地过滤先行生效，本请求失败不回滚本地拉黑。
    static func blockAuthor(wishId: Int, completion: @escaping (Result<String?, BearyWishWallError>) -> Void) {
        guard let url = URL(string: "/beary/api/wishes/\(wishId)/block", relativeTo: BearyAPI.baseURL)?.absoluteURL else {
            completion(.failure(.decoding))
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("https://teddyhn.com", forHTTPHeaderField: "Origin")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "device_id": BearyWishWallDeviceID.shared,
        ])
        perform(request) { data, status, error in
            if let error {
                completion(.failure(.network(error)))
                return
            }
            guard let data else {
                completion(.failure(.server(status)))
                return
            }
            if status == 429 {
                completion(.failure(.rateLimited))
                return
            }
            guard status >= 200, status < 300 else {
                completion(.failure(mapErrorBody(data, status: status)))
                return
            }
            let response = try? decoder.decode(BearyWishBlockResponse.self, from: data)
            completion(.success(response?.authorKey))
        }
    }

    private static func postGovernance(path: String, body: [String: String], completion: @escaping (Result<Void, BearyWishWallError>) -> Void) {
        guard let url = URL(string: path, relativeTo: BearyAPI.baseURL)?.absoluteURL else {
            completion(.failure(.decoding))
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("https://teddyhn.com", forHTTPHeaderField: "Origin")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var payload = body
        payload["device_id"] = BearyWishWallDeviceID.shared
        request.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        perform(request) { data, status, error in
            if let error {
                completion(.failure(.network(error)))
                return
            }
            guard let data else {
                completion(.failure(.server(status)))
                return
            }
            if status == 429 {
                completion(.failure(.rateLimited))
                return
            }
            guard status >= 200, status < 300 else {
                completion(.failure(mapErrorBody(data, status: status)))
                return
            }
            completion(.success(()))
        }
    }

    private static func perform(_ request: URLRequest, completion: @escaping (Data?, Int, Error?) -> Void) {
        let task = anonymousSession.dataTask(with: request) { data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            completion(data, status, error)
        }
        task.resume()
    }

    private static func mapErrorBody(_ data: Data, status: Int) -> BearyWishWallError {
        if let body = try? decoder.decode(BearyWishErrorBody.self, from: data) {
            switch body.error {
            case "rate_limited":
                return .rateLimited
            case "bad wish":
                return .badWish
            case "wish closed":
                return .wishClosed
            case "invalid_device":
                return .invalidDevice
            case "content_blocked":
                return .contentBlocked
            case "cannot report own":
                return .cannotReportOwn
            default:
                break
            }
        }
        return .server(status)
    }
}

/// 许愿墙本地治理存储（举报隐藏＋拉黑过滤＋拉黑待同步标记，
/// 2026-12-20 UGC 治理；待同步标记 2026-12-26 B1）。
/// 许愿墙是匿名设备口径（不绑账号），本地存储同为设备口径：换账号不串，
/// 重装／换设备不带走——服务端记账只认同一 device_id，确认文案按此口径写。
/// 三份名单各封顶 500 条先进先出，防只增不减。
enum BearyWishWallModeration {
    private static let hiddenIdsKey = "wishwall.hiddenWishIds"
    private static let blockedKeysKey = "wishwall.blockedAuthorKeys"
    private static let pendingBlockIdsKey = "wishwall.pendingBlockWishIds"
    private static let cap = 500

    /// 本机匿名作者键（与服务端同式：设备 id 的 SHA-256 前 16 位十六进制加 "d" 前缀）。
    static var ownAuthorKey: String {
        let digest = SHA256.hash(data: Data(BearyWishWallDeviceID.shared.utf8))
        return "d" + digest.map { String(format: "%02x", $0) }.joined().prefix(16)
    }

    static func isVisible(_ wish: BearyWish) -> Bool {
        if hiddenWishIds.contains(wish.id) { return false }
        if let key = wish.blockKey, blockedAuthorKeys.contains(key) { return false }
        return true
    }

    static func hideWish(id: Int) {
        var ids = hiddenWishIds
        guard !ids.contains(id) else { return }
        ids.append(id)
        UserDefaults.standard.set(Array(ids.suffix(cap)), forKey: hiddenIdsKey)
    }

    static func blockAuthor(key: String) {
        var keys = blockedAuthorKeys
        guard !keys.contains(key) else { return }
        keys.append(key)
        UserDefaults.standard.set(Array(keys.suffix(cap)), forKey: blockedKeysKey)
    }

    /// 服务端还没记账的拉黑愿望 id（B1）：发请求前先落标记、成功
    /// 才清，App 中途被杀也留得下；下次进许愿墙逐条重试。本地过滤
    /// 不等服务端，标记只管记账不影响已拉黑的可见性。
    static var pendingBlockWishIds: [Int] {
        (UserDefaults.standard.array(forKey: pendingBlockIdsKey) as? [Int]) ?? []
    }

    static func markPendingBlock(wishId: Int) {
        var ids = pendingBlockWishIds
        guard !ids.contains(wishId) else { return }
        ids.append(wishId)
        UserDefaults.standard.set(Array(ids.suffix(cap)), forKey: pendingBlockIdsKey)
    }

    static func clearPendingBlock(wishId: Int) {
        var ids = pendingBlockWishIds
        guard ids.contains(wishId) else { return }
        ids.removeAll { $0 == wishId }
        UserDefaults.standard.set(ids, forKey: pendingBlockIdsKey)
    }

    private static var hiddenWishIds: [Int] {
        (UserDefaults.standard.array(forKey: hiddenIdsKey) as? [Int]) ?? []
    }

    private static var blockedAuthorKeys: [String] {
        UserDefaults.standard.stringArray(forKey: blockedKeysKey) ?? []
    }
}
