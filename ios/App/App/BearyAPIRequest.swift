import Foundation
import UIKit

// O-2 拆分：请求引擎（perform／request／错误映射）（自 BearyAPI.swift 纯搬移，零行为变化）

/// ok 信封回包：{ok, message?, error?, ...}。登录／Passkey／MCP 管理
/// 这路端点先解信封再判成败（见 performOKEnvelope），与通用路
/// mapAPIError 先判状态码取 error 码的口径不同，两路不合并。
protocol BearyOKEnvelope: Decodable {
    var ok: Bool? { get }
    var error: String? { get }
    var message: String? { get }
}

/// Retirement proof must observe the current server, not a prior isolated
/// GET (including another credential's in-memory HTTP cache). Only the two
/// read-only proof calls opt in; ordinary isolated requests keep their policy.
enum BearyRetirementProofHTTP {
    static func configuration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return config
    }

    static let session = URLSession(configuration: configuration())

    static func uncached(_ original: URLRequest) -> URLRequest {
        var request = original
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("no-cache, no-store, max-age=0", forHTTPHeaderField: "Cache-Control")
        request.setValue("no-cache", forHTTPHeaderField: "Pragma")
        return request
    }
}

extension BearyAPI {

    // 原始请求：只负责发请求，不做业务映射。
    // rawBody 非空时按原始字节发（Content-Type 默认 application/octet-stream），
    // 供分片上传等二进制 body 用；与 jsonBody 二选一，rawBody 优先。
    func perform(
        _ path: String,
        query: [String: String] = [:],
        method: String = "GET",
        jsonBody: [String: Any]? = nil,
        rawBody: Data? = nil,
        contentType: String? = nil,
        timeout: TimeInterval? = nil,
        onUploadProgress: ((Int64, Int64) -> Void)? = nil,
        completion: @escaping (Data?, Int, Error?) -> Void
    ) -> URLSessionDataTask? {
        // 开发者模式网络模拟：断网时直调 perform 的请求同样直接失败、不发包——
        // /me 等走 perform 的调用也要能被种子模式离线拦截（见 BearyScreenshotSeed）；
        // serverError／slow 仍只在 request* 生效，验证码直调 perform 不在模拟内。
        if BearyDevPreviewState.networkSimulation == .offline {
            // 截图测试种子：/me 用种子用户直接回 200（不发包），使启动期 /me
            // 走 refreshMe 成功分支立起会话、触发 onUserChanged、确认身份，
            // 各页才读种子缓存；其余请求仍按离线失败。只在种子模式填了
            // screenshotSeedMeJSON 时生效（见 BearyScreenshotSeed.seedAll）。
            if path == "/api/account/me",
               let json = BearyDevPreviewState.screenshotSeedMeJSON,
               let data = json.data(using: .utf8) {
                completion(data, 200, nil)
                return nil
            }
            completion(nil, 0, URLError(.notConnectedToInternet))
            return nil
        }
        guard var url = URL(string: path, relativeTo: Self.baseURL)?.absoluteURL else {
            completion(nil, 0, nil)
            return nil
        }
        if !query.isEmpty {
            var comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            comps?.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
            if let u = comps?.url { url = u }
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        if let t = timeout ?? defaultTimeout(for: path, method: method) {
            req.timeoutInterval = t
        }
        req.setValue("https://teddyhn.com", forHTTPHeaderField: "Origin")
        if let rawBody = rawBody {
            req.setValue(contentType ?? "application/octet-stream", forHTTPHeaderField: "Content-Type")
            req.httpBody = rawBody
        } else if let body = jsonBody {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        let task = session.dataTask(with: req) { data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            // 反馈日志：只记方法 + path + 状态码（path 本身不含 query，见 perform
            // 入参；query / body / header 一律不记，见 BearyAppLog 排除清单）。
            BearyAppLog.api(method: method, path: path, status: status)
            completion(data, status, error)
        }
        // 上传进度：在 resume 之前登记，首个 didSendBodyData 即进回调，不丢拍。
        if let onUploadProgress {
            Self.uploadProgressDelegate.observe(task: task, handler: onUploadProgress)
        }
        task.resume()
        return task
    }

    /// 显式凭据原始请求：与 perform 同构，唯一区别是凭据来源——
    /// 不靠共享 CookieStorage，请求头显式带 Cookie: teddy_session=<token>。
    /// token 来自钥匙串保管库（本机已保存账号），不经任何其他账号的
    /// cookie；服务端 Set-Cookie（若有）因 httpShouldSetCookies=false
    /// 不会落进共享桶。
    func performIsolated(
        _ path: String,
        query: [String: String] = [:],
        method: String = "GET",
        jsonBody: [String: Any]? = nil,
        token: String,
        timeout: TimeInterval? = nil,
        retirementProof: Bool = false,
        completion: @escaping (Data?, Int, Error?) -> Void
    ) -> URLSessionDataTask? {
        // 开发者模式网络模拟：断网时直调 perform 的请求同样直接失败、不发包——
        // /me 等走 perform 的调用也要能被种子模式离线拦截（见 BearyScreenshotSeed）；
        // serverError／slow 仍只在 request* 生效，验证码直调 perform 不在模拟内。
        if BearyDevPreviewState.networkSimulation == .offline {
            completion(nil, 0, URLError(.notConnectedToInternet))
            return nil
        }
        guard var url = URL(string: path, relativeTo: Self.baseURL)?.absoluteURL else {
            completion(nil, 0, nil)
            return nil
        }
        if !query.isEmpty {
            var comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            comps?.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
            if let u = comps?.url { url = u }
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        if let t = timeout ?? defaultTimeout(for: path, method: method) {
            req.timeoutInterval = t
        }
        req.setValue("https://teddyhn.com", forHTTPHeaderField: "Origin")
        req.setValue("teddy_session=\(token)", forHTTPHeaderField: "Cookie")
        if let body = jsonBody {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        let session = retirementProof ? BearyRetirementProofHTTP.session : Self.isolatedSession
        if retirementProof {
            req = BearyRetirementProofHTTP.uncached(req)
        }
        let task = session.dataTask(with: req) { data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            BearyAppLog.api(method: method, path: path, status: status)
            completion(data, status, error)
        }
        task.resume()
        return task
    }

    /// 显式凭据通用请求：只给隔离路径（切换预检、移除、导出）用。
    /// 401 一律只返回 .unauthorized，永不触发 onUnauthorized（隔离请求
    /// 的 401 只说明目标账号会话已死，不得清当前账号的登录态）。
    /// 不做发布重试（隔离路径没有发布调用方；重试只属于共享路径的
    /// request/requestAttempt，见该处账号比对守卫）。
    func requestWithToken<T: Decodable>(
        _ path: String,
        query: [String: String] = [:],
        method: String = "GET",
        jsonBody: [String: Any]? = nil,
        token: String,
        timeout: TimeInterval? = nil,
        retirementProof: Bool = false,
        completion: @escaping (Result<T, APIError>) -> Void
    ) -> URLSessionDataTask? {
        // 开发者模式网络模拟（仅内存）：断网 / 500 直接失败、不发请求（绕开重试）；
        // 弱网把最终回包延迟 2.5 秒再调。登录验证码直调 perform：offline 守卫在
        // perform 内同样生效（种子模式 /me 不发包）；serverError／slow 只在这里生效。
        switch BearyDevPreviewState.networkSimulation {
        case .offline:
            completion(.failure(.network(URLError(.notConnectedToInternet))))
            return nil
        case .serverError:
            completion(.failure(.http(500, "开发者模式模拟：接口报错")))
            return nil
        case .slow, .normal:
            break
        }
        let outerCompletion = completion
        let completion: (Result<T, APIError>) -> Void = BearyDevPreviewState.networkSimulation == .slow
            ? { result in DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { outerCompletion(result) } }
            : outerCompletion
        return performIsolated(path, query: query, method: method, jsonBody: jsonBody, token: token, timeout: timeout,
                               retirementProof: retirementProof) { [weak self] data, status, error in
            guard let self = self else { return }
            if let e = error as NSError?, e.code == NSURLErrorCancelled { completion(.failure(.cancelled)); return }
            if let e = error { completion(.failure(.network(e))); return }
            if status == 401 { completion(.failure(.unauthorized)); return }
            if status == 404 { completion(.failure(.notFound)); return }
            if !(200...299).contains(status) {
                if let data = data, let eb = try? self.decoder.decode(ServerErrorBody.self, from: data), let code = eb.error.nonBlank {
                    completion(.failure(.server(code, status))); return
                }
                completion(.failure(.http(status, self.errorSnippet(from: data)))); return
            }
            guard let data = data else { completion(.failure(.http(status, nil))); return }
            do {
                completion(.success(try self.decoder.decode(T.self, from: data)))
            } catch {
                completion(.failure(.decoding(error)))
            }
        }
    }

    /// 公开只读请求（游客公告）：只发写死路径的 GET，不带 query／body，
    /// 走隔离会话（ephemeral＋无共享 cookie 存储＋不存取 cookie，见
    /// BearyAPI.isolatedSession），请求本身再关 httpShouldHandleCookies
    /// 双保险——不带账号 cookie、不带设备标识、回包 Set-Cookie 也不落盘。
    /// 显式头只有 Origin（与 perform 同口径）；系统默认头（User-Agent 等）
    /// 由 URLSession 自带，不另加任何标识。401 只回 .unauthorized，
    /// 永不触发 onUnauthorized（公开接口与登录态无关）。
    /// 网络错重试 1 次（与 request 的 GET 口径一致，保已登录公告
    /// 可靠性不回退）；HTTP 错不重试，失败由调用方静默兜底。
    func requestPublic<T: Decodable>(
        _ path: String,
        timeout: TimeInterval = 10,
        completion: @escaping (Result<T, APIError>) -> Void
    ) {
        // 开发者模式网络模拟与 request 同口径：断网／500 直接失败不发包，
        // 弱网把最终回包延迟 2.5 秒再调。
        switch BearyDevPreviewState.networkSimulation {
        case .offline:
            completion(.failure(.network(URLError(.notConnectedToInternet))))
            return
        case .serverError:
            completion(.failure(.http(500, nil)))
            return
        case .slow, .normal:
            break
        }
        let outerCompletion = completion
        let completion: (Result<T, APIError>) -> Void = BearyDevPreviewState.networkSimulation == .slow
            ? { result in DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { outerCompletion(result) } }
            : outerCompletion
        guard let url = URL(string: path, relativeTo: Self.baseURL)?.absoluteURL else {
            completion(.failure(.http(0, nil)))
            return
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = timeout
        req.httpShouldHandleCookies = false
        req.setValue("https://teddyhn.com", forHTTPHeaderField: "Origin")
        // 首发＋网络错重试共用同一请求构造（无 cookie 口径不漂移）；
        // 重试不经返回值返回，调用方只等最终回包。
        func attempt(retriesLeft: Int) {
            let task = Self.isolatedSession.dataTask(with: req) { [weak self] data, response, error in
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                // 反馈日志与 perform 同口径：只记方法＋path＋状态码。
                BearyAppLog.api(method: "GET", path: path, status: status)
                guard let self = self else { return }
                if let apiErr = self.mapStatus(status, data: data, error: error, suppressUnauthorized: true) {
                    if retriesLeft > 0, case .network = apiErr {
                        attempt(retriesLeft: retriesLeft - 1)
                        return
                    }
                    completion(.failure(apiErr))
                    return
                }
                guard let data = data else {
                    completion(.failure(.http(status, nil)))
                    return
                }
                do {
                    completion(.success(try self.decoder.decode(T.self, from: data)))
                } catch {
                    completion(.failure(.decoding(error)))
                }
            }
            task.resume()
        }
        attempt(retriesLeft: 1)
    }

    /// /me 回包共享处理：fetchMe 与 fetchMeWithToken 共用。不经通用 mapStatus
    /// （它会丢 401 体、不做 2xx 解码）；401 语义原样保留：带 reason 透传
    /// .authFailure、无 reason 回 .success(nil)，且不触发 onUnauthorized。
    func handleMeResponse(data: Data?, status: Int, error: Error?, completion: @escaping (Result<MeUser?, APIError>) -> Void) {
        if let e = error as NSError?, e.code == NSURLErrorCancelled { completion(.failure(.cancelled)); return }
        if let e = error { completion(.failure(.network(e))); return }
        if status == 401 {
            if let data = data, let eb = try? self.decoder.decode(ServerErrorBody.self, from: data),
               let reason = eb.reason, !reason.isEmpty {
                completion(.failure(.authFailure(reason: reason, message: eb.message.nonBlank)))
            } else {
                completion(.success(nil))
            }
            return
        }
        guard (200...299).contains(status), let data = data else {
            if let data = data, let eb = try? self.decoder.decode(ServerErrorBody.self, from: data), let code = eb.error.nonBlank {
                completion(.failure(.server(code, status)))
            } else {
                completion(.failure(.http(status, self.errorSnippet(from: data))))
            }
            return
        }
        do {
            completion(.success(try self.decoder.decode(MeResponse.self, from: data).user))
        } catch {
            completion(.failure(.decoding(error)))
        }
    }

    /// 切换预检专用 /me：与 fetchMe 同解码口径（带 reason 的 401 透传
    /// .authFailure、无 reason 的 401 回 nil），但走隔离请求、不读不写
    /// 共享 cookie、不触发 onUnauthorized。调用方（SessionManager）只
    /// 在回包 user.id 与目标一致时才统一提交切换，失败时原账号原样不动。
    func fetchMeWithToken(_ token: String, timeout: TimeInterval? = nil, completion: @escaping (Result<MeUser?, APIError>) -> Void) {
        performIsolated("/api/account/me", method: "GET", token: token, timeout: timeout) { [weak self] data, status, error in
            guard let self = self else { return }
            self.handleMeResponse(data: data, status: status, error: error, completion: completion)
        }
    }

    /// 非当前账号移除专用登出：POST /beary/api/logout 走隔离请求，
    /// 只清目标账号的服务端会话；401 同样算成功（会话已死，无需再清）。
    /// 成功/失败都不碰共享 cookie 与 currentUser，调用方只在成功时删保管库项。
    func logoutWithToken(_ token: String, completion: @escaping (Result<Void, APIError>) -> Void) {
        performIsolated("/beary/api/logout", method: "POST", token: token) { [weak self] data, status, error in
            guard let self = self else { return }
            if let e = error as NSError?, e.code == NSURLErrorCancelled { completion(.failure(.cancelled)); return }
            if let e = error { completion(.failure(.network(e))); return }
            if status == 401 { completion(.success(())); return }
            if !(200...299).contains(status) {
                if let data = data, let eb = try? self.decoder.decode(ServerErrorBody.self, from: data), let code = eb.error.nonBlank {
                    completion(.failure(.server(code, status))); return
                }
                completion(.failure(.http(status, self.errorSnippet(from: data)))); return
            }
            completion(.success(()))
        }
    }

    /// 导出专用分页取数：与 fetchEntries 同 query 口径（scope/limit/
    /// before/before_id），但走隔离请求、凭据固定为导出账号的 token。
    /// 导出链在每步边界另做账号变化检查（见设置页）；本方法本身不判
    /// 断当前账号，只保证发出的数据恒属 token 账号。
    /// 审计 18 轮⑲：空 before_id 不发（与 search / fetchTrash 同口径）。
    func fetchEntriesWithToken(
        _ token: String,
        scope: Scope,
        limit: Int = 20,
        before: Int? = nil,
        beforeId: String? = nil,
        timeout: TimeInterval? = nil,
        retirementProof: Bool = false,
        completion: @escaping (Result<EntryList, APIError>) -> Void
    ) {
        var q: [String: String] = ["scope": scope.rawValue, "limit": "\(min(max(limit, 1), 50))"]
        if let b = before { q["before"] = "\(b)" }
        // 审计 18 轮⑲：空 before_id 不再原样传出——与同文件 search /
        // fetchTrash 的 !isEmpty 检查同口径；空串游标发出去服务端
        // 无从锚定，只会重取同一页。
        if let bid = beforeId, !bid.isEmpty { q["before_id"] = bid }
        if let aid = scope.authorId { q["author_id"] = "\(aid)" }
        requestWithToken("/beary/api/entries", query: q, token: token, timeout: timeout,
                         retirementProof: retirementProof, completion: completion)
    }

    /// ok 信封请求共享入口（账户登录／Passkey／MCP key 管理 13 处 +
    /// mcpCallList 变体收口，行为逐字沿旧骨架）：
    /// 取消 → .cancelled；网络错 → .network；先解信封（不看状态码），
    /// 成功条件成立回 transform(信封)（缺省原样回信封）；否则
    /// .server(message ?? error ?? fallback, nil)（第一值是展示文案、
    /// 状态传 nil）；信封解不出且非 2xx → .http(status, errorSnippet)；
    /// 兜底 .decoding(BearyAPI/-1)。全程不走 mapAPIError、不触发
    /// onUnauthorized（登录请求不该清用户态，MCP 管理同口径）。
    /// 差异只走参数：fallback 为各端点失败文案（loginPassword 沿旧
    /// 口径传空串）；isSuccess 缺省 ok == true，mcpCallList 另含
    /// calls/items 非空；transform 供 mcpKeyList 成功前过滤落缓存、
    /// mcpCallList 抽取数组，第一参传 self 供取 authAccountId，
    /// 不让调用方闭包强捕获 self（旧骨架 weak self 守卫不变：
    /// self 已释放时不回 completion）。
    @discardableResult
    func performOKEnvelope<T: BearyOKEnvelope>(
        _ path: String,
        method: String = "GET",
        jsonBody: [String: Any]? = nil,
        fallback: String,
        completion: @escaping (Result<T, APIError>) -> Void
    ) -> URLSessionDataTask? {
        performOKEnvelope(path, method: method, jsonBody: jsonBody, fallback: fallback,
                          transform: { _, resp in resp }, completion: completion)
    }

    @discardableResult
    func performOKEnvelope<T: BearyOKEnvelope, U>(
        _ path: String,
        method: String = "GET",
        jsonBody: [String: Any]? = nil,
        fallback: String,
        isSuccess: ((T) -> Bool)? = nil,
        transform: @escaping (BearyAPI, T) -> U,
        completion: @escaping (Result<U, APIError>) -> Void
    ) -> URLSessionDataTask? {
        perform(path, method: method, jsonBody: jsonBody) { [weak self] data, status, error in
            guard let self = self else { return }
            if let e = error as NSError?, e.code == NSURLErrorCancelled {
                completion(.failure(.cancelled))
                return
            }
            if let e = error {
                completion(.failure(.network(e)))
                return
            }
            if let data = data, let resp = try? self.decoder.decode(T.self, from: data) {
                if isSuccess?(resp) ?? (resp.ok == true) {
                    completion(.success(transform(self, resp)))
                    return
                }
                let message = resp.message.nonBlank ?? resp.error.nonBlank ?? fallback
                completion(.failure(.server(message, nil)))
                return
            }
            if !(200...299).contains(status) {
                completion(.failure(.http(status, self.errorSnippet(from: data))))
                return
            }
            completion(.failure(.decoding(NSError(domain: "BearyAPI", code: -1, userInfo: nil))))
        }
    }

    /// 服务端错误映射共享入口（mapStatus 与 accountActionError 共用骨架）：
    /// 取消 → 网络错 →（401／404 特殊处理，仅通用路）→ 2xx 直回 nil →
    /// 非 2xx 解 ServerErrorBody 按 serverValue 选 .server 第一值 → .http 回落。
    /// 各留的差异全部以参数保留，不抹掉：
    /// - `handleAuthStatus` 为真（通用路）：401 走 suppressUnauthorized／epoch 门＋
    ///   onUnauthorized 回调、404 回 .notFound；为假（账户动作路）：401／404 不特殊
    ///   处理，按普通非 2xx 走体映射，绝不触发统一登出回调。
    /// - `serverValue` 见 APIServerValue：通用路 codeFirst、账户动作路 messageFirst。
    /// - message 升 .server 时状态传 nil（第一值是展示文案不是业务码，不凭文案判权限，
    ///   与 APIError.server 注释一致）；code 升 .server 时带真实 status（调用方凭
    ///   status 判 5xx／403，见 BearyProfileViewController.isServerError5xx 与
    ///   APIError.isPermissionDenied）。
    func mapAPIError(
        _ status: Int,
        data: Data?,
        error: Error?,
        handleAuthStatus: Bool,
        serverValue: APIServerValue,
        suppressUnauthorized: Bool = false,
        epoch: Int? = nil
    ) -> APIError? {
        if let e = error as NSError?, e.code == NSURLErrorCancelled { return .cancelled }
        if let e = error { return .network(e) }
        if handleAuthStatus {
            if status == 401 {
                if !suppressUnauthorized, epoch == nil || epoch == authEpoch { onUnauthorized?() }
                return .unauthorized
            }
            if status == 404 { return .notFound }
        }
        if (200...299).contains(status) { return nil }
        if let data = data, let eb = try? decoder.decode(ServerErrorBody.self, from: data) {
            switch serverValue {
            case .codeFirst:
                if let code = eb.error.nonBlank { return .server(code, status) }
            case .messageFirst:
                if let message = eb.message.nonBlank { return .server(message, nil) }
                if let code = eb.error.nonBlank { return .server(code, status) }
            }
        }
        return .http(status, errorSnippet(from: data))
    }

    // 状态码分流（401/404/业务错误码/HTTP 错误共用；401 默认通知 onUnauthorized，
    // suppressUnauthorized 为真时只返回 .unauthorized，不触发 onUnauthorized；
    // 账号隔离 3 号：epoch 与发起时不一致时同样只返回、不触发）。
    // 骨架见 mapAPIError；本路 .server 第一值取 error 码（调用方按码分流）。
    func mapStatus(_ status: Int, data: Data?, error: Error?, suppressUnauthorized: Bool = false, epoch: Int? = nil) -> APIError? {
        mapAPIError(status, data: data, error: error, handleAuthStatus: true, serverValue: .codeFirst, suppressUnauthorized: suppressUnauthorized, epoch: epoch)
    }

    /// 5-31：非标准错误体的原始信息片段（截断 120 字，供 toast/日志用）。
    /// 优先体里的 message / error 文本（error 码已在上层升 .server 时用过，
    /// 走到这里说明 error 为空，此时 message 仍有价值），否则原始体文本；
    /// 空体 / 非文本体返回 nil。只做信息携带，不改任何分流。
    func errorSnippet(from data: Data?) -> String? {
        guard let data = data, !data.isEmpty else { return nil }
        if let eb = try? decoder.decode(ServerErrorBody.self, from: data) {
            for text in [eb.message, eb.error] {
                if let t = text?.trimmed, !t.isEmpty {
                    return String(t.prefix(120))
                }
            }
        }
        guard let raw = String(data: data, encoding: .utf8)?.trimmed,
              !raw.isEmpty else { return nil }
        return String(raw.prefix(120))
    }

    /// 5-28 发布重试可重试的失败：网络失败（请求未达或回包丢失，服务端
    /// 即使已落库也有 clientReq 幂等兜底）、5xx，以及 408/429（移动网关
    /// 伪超时/限流，稍后重发可成功）。401 / 404 / 业务码
    /// （create_dup 等）/ 解析失败不重试：前者重发无意义且 401 回调不得
    /// 重复触发，后者靠调用方手动重试（草稿 clientReq 全程复用）。
    static func isTransientPublishError(_ error: APIError) -> Bool {
        switch error {
        case .network: return true
        case .http(let status, _): return status >= 500 || status == 408 || status == 429
        default: return false
        }
    }

    @discardableResult
    func request<T: Decodable>(
        _ path: String,
        query: [String: String] = [:],
        method: String = "GET",
        jsonBody: [String: Any]? = nil,
        rawBody: Data? = nil,
        contentType: String? = nil,
        suppressUnauthorized: Bool = false,
        timeout: TimeInterval? = nil,
        maxRetries: Int? = nil,
        retryUnknownResult: Bool = true,
        payloadDecoder: JSONDecoder? = nil,
        uploadProgress: ((Int64, Int64) -> Void)? = nil,
        cacheTTL: TimeInterval? = nil,
        forceRefresh: Bool = false,
        completion: @escaping (Result<T, APIError>) -> Void
    ) -> URLSessionDataTask? {
        let epoch = authEpoch
        let accountId = authAccountId
        // 开发者模式网络模拟（仅内存）：断网 / 500 直接失败、不发请求（绕开重试）；
        // 弱网把最终回包延迟 2.5 秒再调。登录验证码直调 perform：offline 守卫在
        // perform 内同样生效（种子模式 /me 不发包）；serverError／slow 只在这里生效。
        switch BearyDevPreviewState.networkSimulation {
        case .offline:
            completion(.failure(.network(URLError(.notConnectedToInternet))))
            return nil
        case .serverError:
            completion(.failure(.http(500, "开发者模式模拟：接口报错")))
            return nil
        case .slow, .normal:
            break
        }
        let outerCompletion = completion
        let completion: (Result<T, APIError>) -> Void = BearyDevPreviewState.networkSimulation == .slow
            ? { result in DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { outerCompletion(result) } }
            : outerCompletion
        // 审计-性能：重试口径统一收进这里，次数／退避见 BearyRetryPolicy。
        // 发布（POST /beary/api/entries，publishEntry 唯一调用方）指数退避
        // 重试（1s→2s→4s，封顶 4s）；GET 统一重试 1 次、仅网络错误
        // （读请求幂等，5xx 不重试，避免把服务端压力放大一倍）；上传
        // （POST /beary/api/images/upload）本层只加超时、不重试，瞬时失败的
        // 静默重传一次收在 uploadImage 里（见 BearyNativeCommon.swift）。
        // 返回值是首发任务，重试任务不经返回值返回（发布流程不中途取消
        // 在途请求）；epoch 沿用首发值，账户已切换时重试回包的 401 同样
        // 被 epoch 守卫压住，不踢新号。
        // 账号隔离改造：首发同时捕获 authAccountId；重试前重比 epoch 与
        // 账号，任一变化即停重试（原失败原样返回，不再用新账号的共享
        // cookie 重发——首发与重试之间切号是本改造要堵的串号口）。
        // epoch 401 压制逻辑（mapStatus）同样原样保留。
        // payloadDecoder 仅改成功体解码器（默认全局 decoder）；错误体与
        // mapStatus 仍走全局 decoder，不受本参数影响。
        let isPublish = (method == "POST" && path == "/beary/api/entries")
        let retriesLeft = maxRetries ?? (isPublish ? BearyRetryPolicy.publishMaxRetries : (method == "GET" ? BearyRetryPolicy.readMaxRetries : BearyRetryPolicy.uploadMaxRetries))
        // A-P0-2：写请求不进在途去重／缓存（POST／PUT／DELETE 幂等性
        // 各异，发布另有 clientReq）；成功即清 GET 缓存（见 invalidateGetCache）。
        if method != "GET" {
            let writeCompletion: (Result<T, APIError>) -> Void = { [weak self] result in
                if case .success = result { self?.invalidateGetCache() }
                completion(result)
            }
            return requestAttempt(path, query: query, method: method, jsonBody: jsonBody,
                                  suppressUnauthorized: suppressUnauthorized, timeout: timeout,
                                  epoch: epoch, accountId: accountId,
                                  retriesLeft: retriesLeft, retryBackoff: isPublish, retryDelay: 0,
                                  payloadDecoder: payloadDecoder,
                                  uploadProgress: uploadProgress,
                                  completion: writeCompletion)
        }
        // A-P0-2：开关关时恢复旧行为（每次 GET 都走网络）。
        guard Self.getDedupCacheEnabled else {
            return requestAttempt(path, query: query, method: method, jsonBody: jsonBody,
                                  suppressUnauthorized: suppressUnauthorized, timeout: timeout,
                                  epoch: epoch, accountId: accountId,
                                  retriesLeft: retriesLeft, retryBackoff: isPublish, retryDelay: 0,
                                  payloadDecoder: payloadDecoder,
                                  uploadProgress: uploadProgress,
                                  completion: completion)
        }
        let dedupKey = Self.getDedupKey(path: path, query: query, accountId: accountId, epoch: epoch, responseTypeName: String(describing: T.self))
        if forceRefresh == false {
            // 缓存命中：与搜索首屏缓存同一异步口径——调用方在回调里切主线程
            // 并凭序号守卫丢弃旧回包，同步回包会打乱该时序，故仍异步回包；
            // 无在途任务可取消，返回 nil（与搜索缓存命中同款）。
            if let cached: T = cachedGetValue(forKey: dedupKey) {
                DispatchQueue.global(qos: .userInitiated).async { completion(.success(cached)) }
                return nil
            }
            // 在途去重：已在途则并入等在途者（无 task 可取消，返回 nil）；
            // 否则登记为首发，首发方拿真实 task。
            var joined = false
            getDedupLock.lock()
            if getInFlight[dedupKey] != nil {
                getInFlight[dedupKey]?.append(erasedGetWaiter(for: completion))
                joined = true
            } else {
                getInFlight[dedupKey] = [erasedGetWaiter(for: completion)]
            }
            getDedupLock.unlock()
            if joined { return nil }
        }
        // A-P0-2 首发／强制刷新回包：成功才写缓存（cacheTTL 为 nil
        // 时只去重不缓存；失败不写缓存，下次调用重新发网络请求）。
        // 本闭包强持 self 直到回包——在途组须在回包时分发给全体等在途者，
        // weak 丢弃会把等在途者永远挂住；循环随任务完成即解（与
        // URLSession 任务持有 completion 同款临时持有），非永久循环。
        // （Swift 5.0 口径：不用 [self] 捕获写法，默认强捕获即可。）
        // forceRefresh 不碰在途表（自己发请求、不并入在途，成功仍写缓存）。
        let dedupCompletion: (Result<T, APIError>) -> Void = { result in
            if forceRefresh == false {
                var waiters: [(Result<Any, APIError>) -> Void] = []
                self.getDedupLock.lock()
                waiters = self.getInFlight.removeValue(forKey: dedupKey) ?? []
                self.getDedupLock.unlock()
                if case .success(let value) = result, let ttl = cacheTTL {
                    self.storeGetValue(value, forKey: dedupKey, ttl: ttl, accountId: accountId, epoch: epoch)
                }
                let boxed: Result<Any, APIError>
                switch result {
                case .success(let value): boxed = .success(value)
                case .failure(let error): boxed = .failure(error)
                }
                for waiter in waiters { waiter(boxed) }
            } else {
                if case .success(let value) = result, let ttl = cacheTTL {
                    self.storeGetValue(value, forKey: dedupKey, ttl: ttl, accountId: accountId, epoch: epoch)
                }
                completion(result)
            }
        }
        return requestAttempt(path, query: query, method: method, jsonBody: jsonBody,
                              rawBody: rawBody, contentType: contentType,
                              suppressUnauthorized: suppressUnauthorized, timeout: timeout,
                              epoch: epoch, accountId: accountId,
                              retriesLeft: retriesLeft, retryBackoff: isPublish, retryDelay: 0,
                              retryUnknownResult: retryUnknownResult,
                              payloadDecoder: payloadDecoder,
                              uploadProgress: uploadProgress,
                              completion: dedupCompletion)
    }

    func requestAttempt<T: Decodable>(
        _ path: String,
        query: [String: String],
        method: String,
        jsonBody: [String: Any]?,
        rawBody: Data? = nil,
        contentType: String? = nil,
        suppressUnauthorized: Bool,
        timeout: TimeInterval?,
        epoch: Int,
        accountId: Int?,
        retriesLeft: Int,
        retryBackoff: Bool,
        retryDelay: TimeInterval,
        retryUnknownResult: Bool = true,
        payloadDecoder: JSONDecoder?,
        uploadProgress: ((Int64, Int64) -> Void)? = nil,
        completion: @escaping (Result<T, APIError>) -> Void
    ) -> URLSessionDataTask? {
        return perform(path, query: query, method: method, jsonBody: jsonBody, rawBody: rawBody, contentType: contentType, timeout: timeout, onUploadProgress: uploadProgress) { [weak self] data, status, error in
            guard let self = self else { return }
            if let apiErr = self.mapStatus(status, data: data, error: error, suppressUnauthorized: suppressUnauthorized, epoch: epoch) {
                // 审计-性能：重试条件按通道分流——发布走网络错误、5xx
                // 与 408/429，GET 只走网络错误；退避只属于发布（1s→2s→4s，上限 4s），
                // GET 重试立即发（单次、读请求，延迟收益低）。
                let retryable: Bool
                if retryBackoff {
                    retryable = Self.isTransientPublishError(apiErr)
                } else if case .network = apiErr {
                    // 结果未知（超时／断连）默认也重试；调用方传
                    // retryUnknownResult=false 时不重试（可能已落库，重发会重复）。
                    retryable = retryUnknownResult || !apiErr.isTimeoutOrUnknownResult
                } else {
                    retryable = false
                }
                if retriesLeft > 0 && retryable {
                    // 重试前比对：epoch 或账号任一已变（切换/退出/新登录
                    // 都推 epoch 并重设账号），说明共享 cookie 已不属于
                    // 首发账号——停重试，原失败原样返回，不重发、不补 401。
                    if epoch == self.authEpoch && accountId == self.authAccountId {
                        let nextDelay: TimeInterval = retryBackoff ? (retryDelay == 0 ? BearyRetryPolicy.publishBackoffInitialDelay : min(retryDelay * BearyRetryPolicy.publishBackoffMultiplier, BearyRetryPolicy.publishBackoffMaxDelay)) : 0
                        let retryBlock = { [weak self] in
                            guard let self = self else { return }
                            // 退避等待期间切号同样停重试：等待结束时再比一次。
                            guard epoch == self.authEpoch && accountId == self.authAccountId else {
                                completion(.failure(apiErr))
                                return
                            }
                            _ = self.requestAttempt(path, query: query, method: method, jsonBody: jsonBody,
                                                    rawBody: rawBody, contentType: contentType,
                                                    suppressUnauthorized: suppressUnauthorized, timeout: timeout,
                                                    epoch: epoch, accountId: accountId,
                                                    retriesLeft: retriesLeft - 1, retryBackoff: retryBackoff, retryDelay: nextDelay,
                                                    retryUnknownResult: retryUnknownResult,
                                                    payloadDecoder: payloadDecoder, uploadProgress: uploadProgress, completion: completion)
                        }
                        if nextDelay > 0 {
                            DispatchQueue.global().asyncAfter(deadline: .now() + nextDelay, execute: retryBlock)
                        } else {
                            retryBlock()
                        }
                        return
                    }
                }
                completion(.failure(apiErr))
                return
            }
            guard let data = data else {
                completion(.failure(.http(status, nil)))
                return
            }
            do {
                completion(.success(try (payloadDecoder ?? self.decoder).decode(T.self, from: data)))
            } catch {
                completion(.failure(.decoding(error)))
            }
        }
    }

    /// 无 body 响应请求：只看状态码（标已读、退出、删帖、回收站恢复/彻底删除等）。
    /// 发码/验码不用它（它们要透传服务端 message 并返回完整响应体，见下方专法）。
    @discardableResult
    func requestVoid(
        _ path: String,
        query: [String: String] = [:],
        method: String = "GET",
        jsonBody: [String: Any]? = nil,
        suppressUnauthorized: Bool = false,
        completion: @escaping (Result<Void, APIError>) -> Void
    ) -> URLSessionDataTask? {
        let epoch = authEpoch
        // 开发者模式网络模拟（仅内存）：断网 / 500 直接失败、不发请求；
        // 弱网把最终回包延迟 2.5 秒再调。登录验证码直调 perform：offline 守卫在
        // perform 内同样生效（种子模式 /me 不发包）；serverError／slow 只在这里生效。
        switch BearyDevPreviewState.networkSimulation {
        case .offline:
            completion(.failure(.network(URLError(.notConnectedToInternet))))
            return nil
        case .serverError:
            completion(.failure(.http(500, "开发者模式模拟：接口报错")))
            return nil
        case .slow, .normal:
            break
        }
        let outerCompletion = completion
        let completion: (Result<Void, APIError>) -> Void = BearyDevPreviewState.networkSimulation == .slow
            ? { result in DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { outerCompletion(result) } }
            : outerCompletion
        return perform(path, query: query, method: method, jsonBody: jsonBody) { [weak self] data, status, error in
            guard let self = self else { return }
            if let apiErr = self.mapStatus(status, data: data, error: error, suppressUnauthorized: suppressUnauthorized, epoch: epoch) {
                completion(.failure(apiErr))
                return
            }
            // A-P0-2：写请求（本方法现有调用方全为 POST／PUT／DELETE）
            // 成功即清 GET 缓存；GET 若以后走本方法，同样只在非 GET 时清。
            if method != "GET" { self.invalidateGetCache() }
            completion(.success(()))
        }
    }
}
