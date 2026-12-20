import Foundation
import UIKit

// O-2 拆分：Passkey 数据模型（自 BearyAPI.swift 纯搬移，零行为变化）

/// Passkey 登录断言（客户端组装后发给 passkeyLogin；字段一律 base64url）。
struct PasskeyLoginAssertion {
    var id: String
    var rawId: String
    var authenticatorData: String
    var clientDataJSON: String
    var signature: String
    var userHandle: String?
}

/// Passkey 注册凭证（客户端组装后发给 passkeyRegister；字段一律 base64url）。
struct PasskeyRegistration {
    var id: String
    var rawId: String
    var attestationObject: String
    var clientDataJSON: String
    var transports: [String]
}

/// Passkey 登录 options 回包（POST /api/account/passkey/login-options）。
/// challenge 与凭证 id 一律 base64url，调用方先解成 Data 再喂给平台验证器。
struct PasskeyLoginOptionsResponse: BearyOKEnvelope {
    var ok: Bool?
    var options: PasskeyLoginOptions?
    var error: String?
    var message: String?
}

struct PasskeyLoginOptions: Decodable {
    var rpId: String?
    var challenge: String?
    var timeout: Int?
    var allowCredentials: [PasskeyCredentialDescriptor]?
    var userVerification: String?
}

struct PasskeyCredentialDescriptor: Decodable {
    var type: String?
    var id: String?
    var transports: [String]?
}

/// Passkey 注册 options 回包（POST /api/account/passkey/register-options）。
struct PasskeyRegisterOptionsResponse: BearyOKEnvelope {
    var ok: Bool?
    var options: PasskeyRegisterOptions?
    var error: String?
    var message: String?
}

struct PasskeyRegisterOptions: Decodable {
    var rp: PasskeyRP?
    var user: PasskeyUser?
    var challenge: String?
    var pubKeyCredParams: [PasskeyPubKeyCredParam]?
    var timeout: Int?
    var attestation: String?
    var authenticatorSelection: PasskeyAuthenticatorSelection?
    var excludeCredentials: [PasskeyCredentialDescriptor]?
}

struct PasskeyRP: Decodable {
    var id: String?
    var name: String?
}

struct PasskeyUser: Decodable {
    var id: String?
    var name: String?
    var displayName: String?
}

struct PasskeyPubKeyCredParam: Decodable {
    var type: String?
    var alg: Int?
}

struct PasskeyAuthenticatorSelection: Decodable {
    var authenticatorAttachment: String?
    var residentKey: String?
    var requireResidentKey: Bool?
    var userVerification: String?
}

/// Passkey 注册回包（POST /api/account/passkey/register）。
struct PasskeyRegisterResponse: BearyOKEnvelope {
    var ok: Bool?
    var credential: PasskeyCredentialInfo?
    var error: String?
    var message: String?
}

struct PasskeyCredentialInfo: Decodable {
    var id: String?
    var name: String?
    var createdAt: Int?
}

/// Passkey 列表回包（GET /api/account/passkey/list）。
struct PasskeyListResponse: BearyOKEnvelope {
    var ok: Bool?
    var credentials: [PasskeyCredentialItem]?
    var error: String?
    var message: String?
}

struct PasskeyCredentialItem: Decodable {
    var id: String?
    var name: String?
    var createdAt: Int?
    var lastUsedAt: Int?
}

/// Passkey 删除回包（POST /api/account/passkey/delete）。
struct PasskeyDeleteResponse: BearyOKEnvelope {
    var ok: Bool?
    var error: String?
    var message: String?
}
