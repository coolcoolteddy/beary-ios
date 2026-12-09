import Foundation
import UIKit

// O-2 拆分：Passkey 登录／注册／管理＋Google 登录（自 BearyAPI.swift 纯搬移，零行为变化）

extension BearyAPI {

    // MARK: - Passkey（WebAuthn，RP teddyhn.com；服务端 2026-12-01 已上线）

    /// Passkey 登录 options：POST /api/account/passkey/login-options {}。
    /// 免登录；不传 email 走可发现凭证（allowCredentials 为空，系统弹账号选择器）。
    /// 与 Apple 登录同款：不走通用 mapStatus、不触发 onUnauthorized。
    @discardableResult
    func passkeyLoginOptions(email: String?, completion: @escaping (Result<PasskeyLoginOptionsResponse, APIError>) -> Void) -> URLSessionDataTask? {
        var body: [String: Any] = [:]
        if let email = email, !email.isEmpty { body["email"] = email }
        return perform("/api/account/passkey/login-options", method: "POST", jsonBody: body) { [weak self] data, status, error in
            guard let self = self else { return }
            if let e = error as NSError?, e.code == NSURLErrorCancelled {
                completion(.failure(.cancelled))
                return
            }
            if let e = error {
                completion(.failure(.network(e)))
                return
            }
            if let data = data, let resp = try? self.decoder.decode(PasskeyLoginOptionsResponse.self, from: data) {
                if resp.ok == true { completion(.success(resp)); return }
                let message = resp.message ?? resp.error ?? NSLocalizedString("login.welcome.passkey_failed", comment: "")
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

    /// Passkey 登录：POST /api/account/passkey/login {id, rawId, type, response, dev?, confirm_cancel?}。
    /// 成功沿用 VerifyResponse 解码（含 pending_delete 冷静期）；服务端 Set-Cookie
    /// 下发 teddy_session，与验码／Apple 登录同一套会话（共享 URLSession 自动存 cookie）。
    @discardableResult
    func passkeyLogin(assertion: PasskeyLoginAssertion, dev: [String: Any]?, confirmCancel: Bool, completion: @escaping (Result<VerifyResponse, APIError>) -> Void) -> URLSessionDataTask? {
        var response: [String: Any] = [
            "authenticatorData": assertion.authenticatorData,
            "clientDataJSON": assertion.clientDataJSON,
            "signature": assertion.signature,
        ]
        if let userHandle = assertion.userHandle { response["userHandle"] = userHandle }
        var body: [String: Any] = [
            "id": assertion.id,
            "rawId": assertion.rawId,
            "type": "public-key",
            "response": response,
        ]
        if let dev = dev, !dev.isEmpty { body["dev"] = dev }
        if confirmCancel { body["confirm_cancel"] = true }
        return perform("/api/account/passkey/login", method: "POST", jsonBody: body) { [weak self] data, status, error in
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
                let message = resp.message ?? resp.error ?? NSLocalizedString("login.welcome.passkey_failed", comment: "")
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

    /// Passkey 注册 options：POST /api/account/passkey/register-options {}（需登录）。
    @discardableResult
    func passkeyRegisterOptions(completion: @escaping (Result<PasskeyRegisterOptionsResponse, APIError>) -> Void) -> URLSessionDataTask? {
        return perform("/api/account/passkey/register-options", method: "POST", jsonBody: [:]) { [weak self] data, status, error in
            guard let self = self else { return }
            if let e = error as NSError?, e.code == NSURLErrorCancelled {
                completion(.failure(.cancelled))
                return
            }
            if let e = error {
                completion(.failure(.network(e)))
                return
            }
            if let data = data, let resp = try? self.decoder.decode(PasskeyRegisterOptionsResponse.self, from: data) {
                if resp.ok == true { completion(.success(resp)); return }
                let message = resp.message ?? resp.error ?? NSLocalizedString("settings.security.passkey_add_failed", comment: "")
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

    /// Passkey 注册：POST /api/account/passkey/register {id, rawId, type, response, name?, dev?}。
    /// name 不传时服务端用设备型号当名字；attestation 固定 none（平台验证器默认即 none）。
    @discardableResult
    func passkeyRegister(registration: PasskeyRegistration, name: String?, dev: [String: Any]?, completion: @escaping (Result<PasskeyRegisterResponse, APIError>) -> Void) -> URLSessionDataTask? {
        var body: [String: Any] = [
            "id": registration.id,
            "rawId": registration.rawId,
            "type": "public-key",
            "response": [
                "attestationObject": registration.attestationObject,
                "clientDataJSON": registration.clientDataJSON,
                "transports": registration.transports,
            ],
        ]
        if let name = name, !name.isEmpty { body["name"] = name }
        if let dev = dev, !dev.isEmpty { body["dev"] = dev }
        return perform("/api/account/passkey/register", method: "POST", jsonBody: body) { [weak self] data, status, error in
            guard let self = self else { return }
            if let e = error as NSError?, e.code == NSURLErrorCancelled {
                completion(.failure(.cancelled))
                return
            }
            if let e = error {
                completion(.failure(.network(e)))
                return
            }
            if let data = data, let resp = try? self.decoder.decode(PasskeyRegisterResponse.self, from: data) {
                if resp.ok == true { completion(.success(resp)); return }
                let message = resp.message ?? resp.error ?? NSLocalizedString("settings.security.passkey_add_failed", comment: "")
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

    /// Passkey 列表：GET /api/account/passkey/list（需登录）。
    @discardableResult
    func passkeyList(completion: @escaping (Result<PasskeyListResponse, APIError>) -> Void) -> URLSessionDataTask? {
        return perform("/api/account/passkey/list", method: "GET") { [weak self] data, status, error in
            guard let self = self else { return }
            if let e = error as NSError?, e.code == NSURLErrorCancelled {
                completion(.failure(.cancelled))
                return
            }
            if let e = error {
                completion(.failure(.network(e)))
                return
            }
            if let data = data, let resp = try? self.decoder.decode(PasskeyListResponse.self, from: data) {
                if resp.ok == true { completion(.success(resp)); return }
                let message = resp.message ?? resp.error ?? NSLocalizedString("settings.security.passkey_list_failed", comment: "")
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

    /// Passkey 删除：POST /api/account/passkey/delete {credential_id}（需登录；不存在也回 ok）。
    @discardableResult
    func passkeyDelete(credentialId: String, completion: @escaping (Result<PasskeyDeleteResponse, APIError>) -> Void) -> URLSessionDataTask? {
        return perform("/api/account/passkey/delete", method: "POST", jsonBody: ["credential_id": credentialId]) { [weak self] data, status, error in
            guard let self = self else { return }
            if let e = error as NSError?, e.code == NSURLErrorCancelled {
                completion(.failure(.cancelled))
                return
            }
            if let e = error {
                completion(.failure(.network(e)))
                return
            }
            if let data = data, let resp = try? self.decoder.decode(PasskeyDeleteResponse.self, from: data) {
                if resp.ok == true { completion(.success(resp)); return }
                let message = resp.message ?? resp.error ?? NSLocalizedString("settings.security.passkey_delete_failed", comment: "")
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

    /// Google 登录：POST /api/account/google-login {id_token, full_name?, dev?, confirm_cancel?}。
    /// 服务端验 Google ID token（RS256 JWKS，核 iss/aud/exp；email_verified=true 才按邮箱关联已有账号），
    /// 按 google_sub 找账号、找不到建新号；发与验码同一套 session（cookie 由共享 URLSession 存）。
    /// 响应与 verify() 同形（VerifyResponse：ok / pendingDelete）。
    /// 本方法不走通用 mapStatus、不触发 onUnauthorized（登录请求不该清用户态）。
    @discardableResult
    func loginWithGoogle(idToken: String, fullName: String?, dev: [String: Any]?, confirmCancel: Bool, completion: @escaping (Result<VerifyResponse, APIError>) -> Void) -> URLSessionDataTask? {
        var body: [String: Any] = ["id_token": idToken]
        if let fullName = fullName, !fullName.isEmpty { body["full_name"] = fullName }
        if let dev = dev, !dev.isEmpty { body["dev"] = dev }
        if confirmCancel { body["confirm_cancel"] = true }
        return perform("/api/account/google-login", method: "POST", jsonBody: body) { [weak self] data, status, error in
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
                let message = resp.message ?? resp.error ?? NSLocalizedString("login.welcome.google_failed", comment: "")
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

    /// 发码/验码共用的失败映射：不触发 onUnauthorized，只把服务端 message 透传为 .server。
    /// 骨架见 mapAPIError；本路 .server 第一值取 message 展示文案（唯一调用方 sendCode
    /// 的调用方直接展示），无 message 时才回落 error 码。
    /// fallback 沿旧口径未用（旧体亦未引用它，失败文案由 .server／.http snippet 携带），
    /// 保留签名、不动调用方。
    func accountActionError(_ status: Int, data: Data?, error: Error?, fallback: String) -> APIError? {
        mapAPIError(status, data: data, error: error, handleAuthStatus: false, serverValue: .messageFirst)
    }

    /// 登出：网页 pmLogout 走 POST /beary/api/logout（beary Worker，清会话并清 cookie），
    /// 不是 accounts 的 /api/account/logout（两者服务端都会删会话，但以网页口径为准）。
    func logout(completion: @escaping (Result<Void, APIError>) -> Void) {
        requestVoid("/beary/api/logout", method: "POST", suppressUnauthorized: true) { result in
            switch result {
            case .success: completion(.success(()))
            case .failure(.unauthorized): completion(.success(()))
            case .failure(let e): completion(.failure(e))
            }
        }
    }
}
