import Foundation
import StoreKit
import UIKit

// O-2 拆分：账户与会话（验证码／登录／Apple 登录）（自 BearyAPI.swift 纯搬移，零行为变化）

/// In-memory identity of one authoritative /me flight; never persisted
/// or logged. A raw cookie change matters before the account ID changes.
struct BearyMeRequestScope: Equatable {
    let token: String?
    let epoch: Int
    let generation: Int
    let sequence: Int
    let usesScreenshotSeed: Bool

    func matches(token: String?, epoch: Int, generation: Int, sequence: Int,
                 usesScreenshotSeed: Bool) -> Bool {
        self.token == token && self.epoch == epoch && self.generation == generation
            && self.sequence == sequence && self.usesScreenshotSeed == usesScreenshotSeed
    }

    /// Only an isolated response can prove the request credential's owner.
    /// Screenshot seed may resolve local UI but never a real credential.
    func confirmedCredential(for accountId: Int?) -> BearyMeConfirmedCredential? {
        guard !usesScreenshotSeed, let token, !token.isEmpty, let accountId, accountId > 0 else { return nil }
        return BearyMeConfirmedCredential(accountId: accountId, token: token)
    }

    var canResolveAuthenticatedUser: Bool { token?.isEmpty == false || usesScreenshotSeed }
}

struct BearyMeConfirmedCredential: Equatable {
    let accountId: Int
    let token: String

    func matches(accountId: Int?, token: String?) -> Bool {
        self.accountId == accountId && self.token == token
    }
}

struct BearyMeCredentialObservation {
    private(set) var token: String?

    mutating func update(_ next: String?) -> Bool {
        guard token != next else { return false }
        token = next
        return true
    }

    /// A real 401 can arrive just as the original cookie disappears. It
    /// expires the preserved local owner, never a nonnil replacement token.
    static func shouldExpireLostSession(previousToken: String?, nextToken: String?,
                                        requestAccountId: Int?, localAccountId: Int?,
                                        triggerStillCurrent: Bool, unauthorized: Bool) -> Bool {
        previousToken?.isEmpty == false && nextToken == nil
            && requestAccountId != nil && requestAccountId == localAccountId
            && triggerStillCurrent && unauthorized
    }

    static func shouldAdvanceEpochOnExpiry(wasExpired: Bool, authorityAlreadyInvalidated: Bool) -> Bool {
        !wasExpired && !authorityAlreadyInvalidated
    }
}


/// Main-thread registry. Taking an old scope cannot consume a replacement
/// flight's waiters. The generic payload permits direct synthetic XCTest.
struct BearyMeFlightRegistry<Value> {
    struct Flight {
        let scope: BearyMeRequestScope
        let previousUserId: Int?
        let expiresAtMs: Double?
        var waiters: [Value]
    }

    private(set) var active: Flight?

    mutating func append(_ waiter: Value?, matching scope: BearyMeRequestScope) -> Bool {
        guard var flight = active, flight.scope == scope else { return false }
        if let waiter { flight.waiters.append(waiter) }
        active = flight
        return true
    }

    @discardableResult
    mutating func replace(with next: Flight?) -> [Value] {
        let retired = active?.waiters ?? []
        active = next
        return retired
    }

    mutating func take(matching scope: BearyMeRequestScope) -> Flight? {
        guard let flight = active, flight.scope == scope else { return nil }
        active = nil
        return flight
    }
}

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

    /// Authoritative refresh uses the original isolated credential. Only
    /// the existing offline screenshot seed may resolve a synthetic user,
    /// directly from memory and never through the shared-cookie transport.
    func fetchMeForAuthority(_ scope: BearyMeRequestScope,
                             completion: @escaping (Result<MeUser?, APIError>) -> Void) {
        if scope.usesScreenshotSeed {
            guard BearyDevPreviewState.networkSimulation == .offline,
                  let json = BearyDevPreviewState.screenshotSeedMeJSON,
                  let data = json.data(using: .utf8) else {
                completion(.failure(.cancelled))
                return
            }
            handleMeResponse(data: data, status: 200, error: nil, completion: completion)
            return
        }
        fetchMeWithToken(scope.token ?? "", completion: completion)
    }

    /// TF 早期支持认领：取 AppTransaction 的 JWS 交服务端验签，
    /// 服务端按 environment／originalPurchaseDate 判资格、发永久
    /// Plus 并记来源 testflight。App 不自报渠道（商店包改不出
    /// sandbox 签名）；取不到交易／验不过回 nil，调用方下次再试。
    /// 回包不走 ok 信封：ineligible 等终局以 ok=false 带 status 回，
    /// 须原样透传给调用方落本地终局标记。完成回调不在主线程发。
    func claimTestFlightLifetime(completion: @escaping (TestFlightClaimResponse?) -> Void) {
        Task {
            let jws: String?
            do {
                // jwsRepresentation 在 VerificationResult 上，不在
                // AppTransaction 值上（后者无此成员）；只发已验证的
                // JWS，unverified 不发、下次再试，资格仍服务端验签判。
                let result = try await AppTransaction.shared
                if case .verified = result {
                    jws = result.jwsRepresentation
                } else {
                    jws = nil
                }
            } catch {
                jws = nil
            }
            guard let jws, !jws.isEmpty else {
                completion(nil)
                return
            }
            perform("/api/account/plus-testflight-claim", method: "POST",
                    jsonBody: ["jws": jws]) { [weak self] data, status, error in
                guard let self, error == nil, let data,
                      let resp = try? self.decoder.decode(TestFlightClaimResponse.self, from: data),
                      resp.status != nil else {
                    completion(nil)
                    return
                }
                completion(resp)
            }
        }
    }

    /// 圣诞活动领取：POST /api/account/christmas-2026/claim
    /// {boxes_opened}。进度本机记、服务端只按上送开盒数封顶发
    /// 天数（4 次 7 天、5 次 8 天）并按账号防重复，领取即结算。
    /// 回包不走 ok 信封，status 原样透传；完成回调不在主线程发。
    func claimChristmas2026(boxesOpened: Int,
                            completion: @escaping (ChristmasClaimResponse?) -> Void) {
        perform("/api/account/christmas-2026/claim", method: "POST",
                jsonBody: ["boxes_opened": boxesOpened]) { [weak self] data, status, error in
            guard let self, error == nil, let data,
                  let resp = try? self.decoder.decode(ChristmasClaimResponse.self, from: data),
                  resp.status != nil else {
                completion(nil)
                return
            }
            completion(resp)
        }
    }

    /// 发码：body 只带 email，不再带人机验证 token。
    /// 失败时 .server 携带服务端 message 展示文案（不是通用 mapStatus 的 error 码），
    /// 调用方直接展示即可；网络失败为 .network，取消为 .cancelled。
    /// 完成回调不在主线程发（与本文件其他方法同口径），调用方碰 UI 前自行回主线程。
    @discardableResult
    func sendCode(email: String, purpose: String? = nil, completion: @escaping (Result<Void, APIError>) -> Void) -> URLSessionDataTask? {
        var body: [String: Any] = ["email": email]
        if let purpose = purpose { body["purpose"] = purpose }
        return perform("/api/account/send-code", method: "POST", jsonBody: body) { [weak self] data, status, error in
            guard let self = self else { return }
            if let apiErr = self.accountActionError(status, data: data, error: error, fallback: NSLocalizedString("account.send_failed", comment: "")) {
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

    /// 验码：返回完整响应体，不只看状态码。
    /// body 与网页 lgVerify 同口径：恒带 dev（设备信号，能取到的字段才带）。
    /// 本方法不走通用 mapStatus、不触发 onUnauthorized（登录请求不该清用户态）。
    /// 失败时 .server 携带服务端 message 展示文案；完成回调不在主线程发。
    @discardableResult
    func verify(email: String, code: String, dev: [String: Any]?, completion: @escaping (Result<VerifyResponse, APIError>) -> Void) -> URLSessionDataTask? {
        var body: [String: Any] = ["email": email, "code": code]
        if let dev = dev, !dev.isEmpty { body["dev"] = dev }
        // 登录与设备信息（2026-11-20）：method 固定 email；app_version 为 ShortVersion(build)；
        // os_version 为系统版本。Apple / Google 登录落地时同口径带这三个字段（method 改 apple / google）。
        body["method"] = "email"
        let appShort = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        let appBuild = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        let appVersion = appShort.isEmpty ? appBuild : (appBuild.isEmpty ? appShort : "\(appShort) (\(appBuild))")
        if !appVersion.isEmpty { body["app_version"] = appVersion }
        let osVersion = UIDevice.current.systemVersion
        if !osVersion.isEmpty { body["os_version"] = osVersion }
        return performOKEnvelope("/api/account/verify", method: "POST", jsonBody: body,
                                   fallback: NSLocalizedString("account.verify_failed", comment: ""),
                                   completion: completion)
    }

    /// 密码登录（demo 账号专用）：POST /api/account/login-password {email, password, dev?}。
    /// 响应沿用 VerifyResponse 解码；成功即与验码同一套会话 cookie
    ///（共享 URLSession 存入），不另建会话。服务端只放行 is_demo=1 且 password_hash 非空的账号，
    /// 其余一律泛化失败；客户端只展示服务端回的泛化文案，不自己区分失败原因。
    /// 本方法不走通用 mapStatus、不触发 onUnauthorized（登录请求不该清用户态）。
    /// 失败时 .server 携带服务端 message 展示文案；完成回调不在主线程发。
    @discardableResult
    func loginPassword(email: String, password: String, dev: [String: Any]?, completion: @escaping (Result<VerifyResponse, APIError>) -> Void) -> URLSessionDataTask? {
        var body: [String: Any] = ["email": email, "password": password]
        if let dev = dev, !dev.isEmpty { body["dev"] = dev }
        return performOKEnvelope("/api/account/login-password", method: "POST", jsonBody: body,
                                   fallback: "",
                                   completion: completion)
    }

    /// Apple 登录：POST /api/account/apple-login {identity_token, nonce, full_name?, email?, dev?}。
    /// 响应沿用 VerifyResponse 解码，不只看状态码。
    /// identityToken 只发一次、不存；本方法不走通用 mapStatus、不触发 onUnauthorized（登录请求不该清用户态）。
    /// 失败时 .server 携带服务端 message 展示文案；完成回调不在主线程发。
    @discardableResult
    func appleLogin(identityToken: String, nonce: String, fullName: String?, email: String?, dev: [String: Any]?, completion: @escaping (Result<VerifyResponse, APIError>) -> Void) -> URLSessionDataTask? {
        var body: [String: Any] = ["identity_token": identityToken, "nonce": nonce]
        if let fullName = fullName, !fullName.isEmpty { body["full_name"] = fullName }
        if let email = email, !email.isEmpty { body["email"] = email }
        if let dev = dev, !dev.isEmpty { body["dev"] = dev }
        return performOKEnvelope("/api/account/apple-login", method: "POST", jsonBody: body,
                                   fallback: NSLocalizedString("login.welcome.apple_failed", comment: ""),
                                   completion: completion)
    }
}
