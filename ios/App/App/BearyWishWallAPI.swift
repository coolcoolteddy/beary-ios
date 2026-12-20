import Foundation

/// 许愿墙服务端模型（GET /beary/api/wishes 回包，字段与网页版一致；服务端定序，客户端不排序）。
struct BearyWish: Decodable {
    var id: Int
    var title: String
    var detail: String?
    var status: String
    var createdAt: Int
    var authorName: String?
    var upCount: Int
    var downCount: Int
    var myVote: Int?

    var isDone: Bool { status == "done" }
    var netVotes: Int { (upCount) - (downCount) }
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
    case network(Error)
    case server(Int)
    case decoding
    /// 远程开关关停（disabled_features 含 wishwall）：perform 收口
    /// 停发，不发请求；调用方显维护文案，不走普通失败重试口径。
    case disabled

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
}

/// 投票回包（公开给调用方：调用方以权威计数覆盖本地乐观值）。
struct BearyWishVoteResponse: Decodable {
    var ok: Bool?
    var up: Int?
    var down: Int?
    var myVote: Int?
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
    private static let baseURL = URL(string: "https://teddyhn.com")!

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

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    /// 拉列表：GET /beary/api/wishes（含 my_vote）。device_id 走请求头
    /// X-Beary-Device-Id，不进查询串（查询串会进服务端与代理访问日志、
    /// 缓存键）；服务端同步认此头，旧 query 方式保留兼容网页版。
    static func fetchWishes(completion: @escaping (Result<[BearyWish], BearyWishWallError>) -> Void) {
        guard let url = URL(string: "/beary/api/wishes", relativeTo: baseURL)?.absoluteURL else {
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
        guard let url = URL(string: "/beary/api/wishes", relativeTo: baseURL)?.absoluteURL else {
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
                  response.id != nil || response.ok == true else {
                completion(.failure(.decoding))
                return
            }
            completion(.success(response.id ?? 0))
        }
    }

    /// 投票／改投／取消：POST /beary/api/wishes/:id/vote {vote: 1|-1|0, device_id}。
    /// 回权威计数 {ok, up, down, my_vote}，调用方以它覆盖本地乐观值。
    static func vote(wishId: Int, vote: Int, completion: @escaping (Result<BearyWishVoteResponse, BearyWishWallError>) -> Void) {
        guard let url = URL(string: "/beary/api/wishes/\(wishId)/vote", relativeTo: baseURL)?.absoluteURL else {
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

    private static func perform(_ request: URLRequest, completion: @escaping (Data?, Int, Error?) -> Void) {
        // 远程关停收口：开关关时停发（入口已拦，这里兜未来新入口
        // 漏查与表单打开后才关停）；已发出的在途请求不追回。
        if BearyForceUpdateCenter.shared.isFeatureDisabled(.wishwall) {
            completion(nil, 0, BearyWishWallError.disabled)
            return
        }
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
            default:
                break
            }
        }
        return .server(status)
    }
}
