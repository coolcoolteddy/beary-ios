import Foundation
import UIKit

// O-2 拆分：账户与会话（验证码／登录／Apple 登录）（自 BearyAPI.swift 纯搬移，零行为变化）

extension BearyAPI {

    // MARK: - 账户与会话

    /// 401 = 未登录，不是错误：无 reason 的通用 401 返回 nil（旧口径不变）。
    /// 审计 P1-7：带 reason 的 401（封禁/踢下线/过期）透传 .authFailure——revoked
    /// 原因服务端一次性发放（读后即删），此处不经通用 mapStatus（它会丢体），
    /// 直接 perform 解体；且不触发全局 onUnauthorized（登录态变迁走 refreshMe）。
    func fetchMe(completion: @escaping (Result<MeUser?, APIError>) -> Void) {
        perform("/api/account/me", method: "GET") { [weak self] data, status, error in
            guard let self = self else { return }
            self.handleMeResponse(data: data, status: status, error: error, completion: completion)
        }
    }

    /// 发码：body 只带 email，不再带人机验证 token。
    /// 失败时 .server 携带服务端 message 展示文案（不是通用 mapStatus 的 error 码），
    /// 调用方直接展示即可；网络失败为 .network，取消为 .cancelled。
    /// 完成回调不在主线程发（与本文件其他方法同口径），调用方碰 UI 前自行回主线程。
    @discardableResult
    func sendCode(email: String, completion: @escaping (Result<Void, APIError>) -> Void) -> URLSessionDataTask? {
        return perform("/api/account/send-code", method: "POST", jsonBody: ["email": email]) { [weak self] data, status, error in
            guard let self = self else { return }
            if let apiErr = self.accountActionError(status, data: data, error: error, fallback: "发送失败") {
                completion(.failure(apiErr))
                return
            }
            completion(.success(()))
        }
    }

    /// 本机友好型号名（如 iPhone 17 Pro）：hw.machine 标识查表，未知新型号回退 "iPhone"／"iPad"。
    /// 2026-11-14：登录设备曾显示“浏览器”——原生 URLSession 的 UA 不含 iPhone 标记，
    /// 服务端 deviceLabel 的 iPhone 分支走不通；现登录验码与 session-device 补报改传
    /// 显式 model，服务端直接采用，不再依赖 UA 推断。
    static func deviceModelName() -> String {
        var size = 0
        sysctlbyname("hw.machine", nil, &size, nil, 0)
        if size > 0 {
            var machine = [CChar](repeating: 0, count: size)
            if sysctlbyname("hw.machine", &machine, &size, nil, 0) == 0 {
                let identifier = machine.withUnsafeBufferPointer { buffer in
                    guard let base = buffer.baseAddress else { return "" }
                    return String(cString: base)
                }
                if let name = modelNameByIdentifier[identifier] { return name }
                if identifier.hasPrefix("iPhone") { return "iPhone" }
                if identifier.hasPrefix("iPad") { return "iPad" }
            }
        }
        return "iPhone"
    }

    /// 验码：返回完整响应体（含 pending_delete 冷静期），不只看状态码。
    /// body 与网页 lgVerify 同口径：恒带 dev（设备信号，能取到的字段才带）；confirmCancel 仅二次确认时带 true。
    /// 本方法不走通用 mapStatus、不触发 onUnauthorized（登录请求不该清用户态）。
    /// 失败时 .server 携带服务端 message 展示文案；完成回调不在主线程发。
    @discardableResult
    func verify(email: String, code: String, dev: [String: Any]?, confirmCancel: Bool, completion: @escaping (Result<VerifyResponse, APIError>) -> Void) -> URLSessionDataTask? {
        var body: [String: Any] = ["email": email, "code": code]
        if let dev = dev, !dev.isEmpty { body["dev"] = dev }
        if confirmCancel { body["confirm_cancel"] = true }
        // 登录与设备信息（2026-11-20）：method 固定 email；app_version 为 ShortVersion(build)；
        // os_version 为系统版本。Apple / Google 登录落地时同口径带这三个字段（method 改 apple / google）。
        body["method"] = "email"
        let appShort = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        let appBuild = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        let appVersion = appShort.isEmpty ? appBuild : (appBuild.isEmpty ? appShort : "\(appShort) (\(appBuild))")
        if !appVersion.isEmpty { body["app_version"] = appVersion }
        let osVersion = UIDevice.current.systemVersion
        if !osVersion.isEmpty { body["os_version"] = osVersion }
        return perform("/api/account/verify", method: "POST", jsonBody: body) { [weak self] data, status, error in
            guard let self = self else { return }
            if let e = error as NSError?, e.code == NSURLErrorCancelled {
                completion(.failure(.cancelled))
                return
            }
            if let e = error {
                completion(.failure(.network(e)))
                return
            }
            if let data = data, let resp = try? self.decoder.decode(VerifyResponse.self, from: data) {
                if resp.pendingDelete == true { completion(.success(resp)); return }
                if resp.ok == true { completion(.success(resp)); return }
                let message = resp.message ?? resp.error ?? "验证失败"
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

    /// 密码登录（demo 账号专用）：POST /api/account/login-password {email, password, dev?, confirm_cancel?}。
    /// 响应沿用 VerifyResponse 解码（含 pending_delete 冷静期）；成功即与验码同一套会话 cookie
    ///（共享 URLSession 存入），不另建会话。服务端只放行 is_demo=1 且 password_hash 非空的账号，
    /// 其余一律泛化失败；客户端只展示服务端回的泛化文案，不自己区分失败原因。
    /// 本方法不走通用 mapStatus、不触发 onUnauthorized（登录请求不该清用户态）。
    /// 失败时 .server 携带服务端 message 展示文案；完成回调不在主线程发。
    @discardableResult
    func loginPassword(email: String, password: String, dev: [String: Any]?, confirmCancel: Bool, completion: @escaping (Result<VerifyResponse, APIError>) -> Void) -> URLSessionDataTask? {
        var body: [String: Any] = ["email": email, "password": password]
        if let dev = dev, !dev.isEmpty { body["dev"] = dev }
        if confirmCancel { body["confirm_cancel"] = true }
        return perform("/api/account/login-password", method: "POST", jsonBody: body) { [weak self] data, status, error in
            guard let self = self else { return }
            if let e = error as NSError?, e.code == NSURLErrorCancelled {
                completion(.failure(.cancelled))
                return
            }
            if let e = error {
                completion(.failure(.network(e)))
                return
            }
            if let data = data, let resp = try? self.decoder.decode(VerifyResponse.self, from: data) {
                if resp.pendingDelete == true { completion(.success(resp)); return }
                if resp.ok == true { completion(.success(resp)); return }
                let message = resp.message ?? resp.error ?? ""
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

    /// Apple 登录：POST /api/account/apple-login {identity_token, nonce, full_name?, email?, dev?, confirm_cancel?}。
    /// 响应沿用 VerifyResponse 解码（含 pending_delete 冷静期），不只看状态码。
    /// identityToken 只发一次、不存；本方法不走通用 mapStatus、不触发 onUnauthorized（登录请求不该清用户态）。
    /// 失败时 .server 携带服务端 message 展示文案；完成回调不在主线程发。
    @discardableResult
    func appleLogin(identityToken: String, nonce: String, fullName: String?, email: String?, dev: [String: Any]?, confirmCancel: Bool, completion: @escaping (Result<VerifyResponse, APIError>) -> Void) -> URLSessionDataTask? {
        var body: [String: Any] = ["identity_token": identityToken, "nonce": nonce]
        if let fullName = fullName, !fullName.isEmpty { body["full_name"] = fullName }
        if let email = email, !email.isEmpty { body["email"] = email }
        if let dev = dev, !dev.isEmpty { body["dev"] = dev }
        if confirmCancel { body["confirm_cancel"] = true }
        return perform("/api/account/apple-login", method: "POST", jsonBody: body) { [weak self] data, status, error in
            guard let self = self else { return }
            if let e = error as NSError?, e.code == NSURLErrorCancelled {
                completion(.failure(.cancelled))
                return
            }
            if let e = error {
                completion(.failure(.network(e)))
                return
            }
            if let data = data, let resp = try? self.decoder.decode(VerifyResponse.self, from: data) {
                if resp.pendingDelete == true { completion(.success(resp)); return }
                if resp.ok == true { completion(.success(resp)); return }
                let message = resp.message ?? resp.error ?? NSLocalizedString("login.welcome.apple_failed", comment: "")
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
}
