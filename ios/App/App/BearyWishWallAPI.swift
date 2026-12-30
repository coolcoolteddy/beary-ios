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
    /// 用于核对发布结果与旧名单本机过滤，不能用来拼拉黑目标。
    var authorId: Int?
    /// 可选作者键。旧部署可能缺失，实际线上版本仍需核验。
    var authorKey: String?
    var upCount: Int
    var downCount: Int
    var myVote: Int?

    var isDone: Bool { status == "done" }

    /// 仅按已核对的 worker 源码识别显式键。保留原值，不从 authorId 派生请求目标。
    var blockKey: String? { Self.opaqueKey(authorKey) }

    static func opaqueKey(_ key: String?) -> String? {
        guard let key, key.count > 1 else { return nil }
        let suffix = key.dropFirst()
        switch key.first {
        case "u":
            guard suffix.first != "0", suffix.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        case "d":
            guard suffix.count == 16, suffix.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        default:
            return nil
        }
        return key
    }

    /// 是不是自己发的（匿名键与本机设备 id 同式可算；服务端未回 author_key
    /// 时认不出，按他人处理，举报自己由服务端回 cannot report own 兜底）。
    var isMine: Bool {
        guard let authorKey else { return false }
        return authorKey.lowercased() == BearyWishWallModeration.ownAuthorKey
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
    /// 保留历史错误映射。当前请求链不读取远程开关。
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

    /// 兼容旧的嵌套错误。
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
    var ok: Bool?
    var error: String?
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

private struct BearyWishModerationResponse: Decodable {
    let ok: Bool
    let duplicate: Bool?
    let error: String?
    let authorKey: String?
}

private struct BearyWishErrorBody: Decodable {
    var error: String?
    var message: String?
}

/// 这次点按绑定的目标。只在主队列读写，回包不依赖页面存活。
final class BearyWishBlockTarget {
    let wishId: Int
    let key: String
    private(set) var consistent = true

    init?(_ wish: BearyWish) {
        guard let key = wish.blockKey, !wish.isMine else { return nil }
        self.wishId = wish.id
        self.key = key
    }

    func checkRefresh(_ rows: [BearyWish]) {
        // 列表缺席（含分页）既不能证明成功，也不能推翻原目标。
        if rows.contains(where: { $0.id == wishId && $0.blockKey != key }) {
            consistent = false
        }
    }
}

/// 许愿墙原生客户端。每张墙单独持有匿名会话，退出时只取消本页的请求。
/// 不读写账号 cookie，不发送日记。请求路径与回包检查仅代表客户端预期。
final class BearyWishWallAPI {
    private(set) var isClosed = false
    private let deviceID = BearyWishWallDeviceID.shared
    var isCurrentDevice: Bool { deviceID == BearyWishWallDeviceID.shared }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        anonymousSession.invalidateAndCancel()
    }

    deinit { close() }

    /// 隔离会话：ephemeral＋不接共享 cookie 存储＋不自动存取 cookie。
    private let anonymousSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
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
    func fetchWishes(completion: @escaping (Result<[BearyWish], BearyWishWallError>) -> Void) {
        guard let url = URL(string: "/beary/api/wishes", relativeTo: BearyAPI.baseURL)?.absoluteURL else {
            completion(.failure(.decoding))
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("https://teddyhn.com", forHTTPHeaderField: "Origin")
        request.setValue(deviceID, forHTTPHeaderField: "X-Beary-Device-Id")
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
                completion(.failure(Self.mapErrorBody(data, status: status)))
                return
            }
            guard let response = try? Self.decoder.decode(BearyWishListResponse.self, from: data),
                  response.ok != false, (response.error ?? "").isEmpty,
                  let wishes = response.wishes, wishes.allSatisfy({ $0.id > 0 }),
                  Set(wishes.map(\.id)).count == wishes.count else {
                completion(.failure(.decoding))
                return
            }
            completion(.success(wishes))
        }
    }

    /// 发愿：POST /beary/api/wishes {title, detail, device_id}（匿名分支，作者匿名，不走 Plus 门）。
    /// 成功时服务端回新建行 id（60 秒内同设备同标题去重命中时直接回既有行）。
    func createWish(title: String, detail: String, completion: @escaping (Result<Int, BearyWishWallError>) -> Void) {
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
                completion(.failure(Self.mapErrorBody(data, status: status)))
                return
            }
            guard let response = try? Self.decoder.decode(BearyWishCreateResponse.self, from: data),
                  response.confirmsCreation else {
                completion(.failure(.decoding))
                return
            }
            completion(.success(response.id ?? 0))
        }
    }

    /// 投票／改投／取消：POST /beary/api/wishes/:id/vote {vote: 1|-1|0, device_id}。
    /// 回权威计数 {ok, up, down, my_vote}，调用方以它覆盖本地乐观值。
    func vote(wishId: Int, vote: Int, completion: @escaping (Result<BearyWishVoteResponse, BearyWishWallError>) -> Void) {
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
                completion(.failure(Self.mapErrorBody(data, status: status)))
                return
            }
            guard let response = try? Self.decoder.decode(BearyWishVoteResponse.self, from: data),
                  response.ok == true else {
                completion(.failure(.decoding))
                return
            }
            completion(.success(response))
        }
    }

    /// 举报与拉黑只传愿望 id、匿名设备标识和适用的理由，不自报目标。
    /// 回执进入主队列后先按原请求的设备身份记账，再由页面决定是否更新 UI。
    /// close 取消尚未完成的传输，不抹掉已经收到的明确成功。
    func reportWish(wishId: Int, reason: String, completion: @escaping (Result<Void, BearyWishWallError>) -> Void) {
        postGovernance(path: "/beary/api/wishes/\(wishId)/report", body: ["reason": reason]) { [deviceID] result in
            DispatchQueue.main.async {
                completion(result.flatMap { response in
                    guard deviceID == BearyWishWallDeviceID.shared else { return .failure(.invalidDevice) }
                    guard response.duplicate != nil, response.authorKey == nil else { return .failure(.decoding) }
                    BearyWishWallModeration.hideWish(id: wishId)
                    return .success(())
                })
            }
        }
    }

    func blockAuthor(_ target: BearyWishBlockTarget, completion: @escaping (Result<String, BearyWishWallError>) -> Void) {
        postGovernance(path: "/beary/api/wishes/\(target.wishId)/block", body: [:]) { [deviceID] result in
            DispatchQueue.main.async {
                completion(result.flatMap { response in
                    guard deviceID == BearyWishWallDeviceID.shared else { return .failure(.invalidDevice) }
                    guard response.duplicate == nil, target.consistent,
                          let key = BearyWish.opaqueKey(response.authorKey), key == target.key,
                          key.lowercased() != BearyWishWallModeration.ownAuthorKey else { return .failure(.decoding) }
                    BearyWishWallModeration.blockAuthor(key: key)
                    return .success(key)
                })
            }
        }
    }

    private func postGovernance(path: String, body: [String: String],
                                completion: @escaping (Result<BearyWishModerationResponse, BearyWishWallError>) -> Void) {
        guard isCurrentDevice, !deviceID.isEmpty, deviceID.utf8.count <= 128 else {
            completion(.failure(.invalidDevice))
            return
        }
        guard let url = URL(string: path, relativeTo: BearyAPI.baseURL)?.absoluteURL else {
            completion(.failure(.decoding))
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("https://teddyhn.com", forHTTPHeaderField: "Origin")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var payload = body
        payload["device_id"] = deviceID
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
                completion(.failure(Self.mapErrorBody(data, status: status)))
                return
            }
            // HTTP 成功不能替代业务确认。拒绝空包、错误页及矛盾回包。
            guard let response = try? Self.decoder.decode(BearyWishModerationResponse.self, from: data),
                  response.ok, (response.error ?? "").isEmpty else {
                completion(.failure(Self.mapErrorBody(data, status: status)))
                return
            }
            completion(.success(response))
        }
    }

    private func perform(_ request: URLRequest, completion: @escaping (Data?, Int, Error?) -> Void) {
        guard !isClosed, isCurrentDevice else {
            completion(nil, 0, URLError(.cancelled))
            return
        }
        let task = anonymousSession.dataTask(with: request) { data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            completion(data, status, error)
        }
        task.resume()
    }

    private static func mapErrorBody(_ data: Data, status: Int) -> BearyWishWallError {
        if let body = try? Self.decoder.decode(BearyWishErrorBody.self, from: data) {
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

/// 只提交已确认的本设备隐藏记录。旧待重试记录保留原值，不自动重发。
enum BearyWishWallModeration {
    private static let hiddenIdsKey = "wishwall.hiddenWishIds"
    private static let blockedKeysKey = "wishwall.blockedAuthorKeys"
    private static let cap = 500

    // 只用版本判断内存列表是否过期，过滤仍读原名单。通知不携带身份或内容。
    static let didConfirm = Notification.Name("BearyWishWallModeration.didConfirm")
    private static var revisions: [String: UInt64] = [:]
    static var revision: UInt64 { revisions[ownAuthorKey] ?? 0 }

    private static func didInsertConfirmation() {
        // 两个写入点都在业务回执的主队列处理内，发通知前已落盘。
        precondition(Thread.isMainThread)
        revisions[ownAuthorKey, default: 0] &+= 1
        BearyBroadcast.post(name: didConfirm)
    }

    /// 设备作用域与本地 worker 源码一致。线上版本待核。
    static var ownAuthorKey: String {
        let digest = SHA256.hash(data: Data(BearyWishWallDeviceID.shared.utf8))
        return "d" + digest.map { String(format: "%02x", $0) }.joined().prefix(16)
    }

    // 三份旧名单只读。旧版可能在收到回执前就写入名单，不能由此推定成功。
    static var unconfirmedLegacyBlockIDs: [Int] {
        UserDefaults.standard.array(forKey: "wishwall.pendingBlockWishIds") as? [Int] ?? []
    }

    private static var reportKey: String { hiddenIdsKey + ".confirmed." + ownAuthorKey }
    private static var blockKey: String { blockedKeysKey + ".confirmed." + ownAuthorKey }

    static func visibleWishes(in rows: [BearyWish]) -> [BearyWish] {
        // 每次 GET 只读取一次名单，不依据缺席、分页或空列表改写记录。
        let defaults = UserDefaults.standard
        let hidden = Set(unconfirmedLegacyBlockIDs)
            .union(defaults.array(forKey: hiddenIdsKey) as? [Int] ?? [])
            .union(defaults.array(forKey: reportKey) as? [Int] ?? [])
        let legacy = Set(defaults.stringArray(forKey: blockedKeysKey) ?? [])
        let confirmed = Set(defaults.stringArray(forKey: blockKey) ?? [])
        let legacyIDs = Set(legacy.compactMap { key -> String? in
            guard key.first == "u", BearyWish.opaqueKey(key) != nil else { return nil }
            return String(key.dropFirst())
        })
        return rows.filter { wish in
            if hidden.contains(wish.id) { return false }
            if let key = wish.authorKey, !key.isEmpty {
                // 只延续本地过滤，旧任意字符串不得作为新操作目标。
                return !legacy.contains(key) && !confirmed.contains(key)
            }
            // 缺键时仅与旧名单中合法的 u 键比对，不构造新键，不记账。
            if let id = wish.authorId, id > 0 { return !legacyIDs.contains(String(id)) }
            return true
        }
    }

    static func hideWish(id: Int) {
        let storageKey = reportKey
        var ids = UserDefaults.standard.array(forKey: storageKey) as? [Int] ?? []
        guard !ids.contains(id) else { return }
        ids.append(id)
        UserDefaults.standard.set(Array(ids.suffix(cap)), forKey: storageKey)
        didInsertConfirmation()
    }

    static func blockAuthor(key: String) {
        let storageKey = blockKey
        var keys = UserDefaults.standard.stringArray(forKey: storageKey) ?? []
        guard !keys.contains(key) else { return }
        keys.append(key)
        UserDefaults.standard.set(Array(keys.suffix(cap)), forKey: storageKey)
        didInsertConfirmation()
    }
}
