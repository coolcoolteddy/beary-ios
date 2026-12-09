import UIKit

// O-2 拆分：BearyAPI 账户扩展：sessions / plus-detail / delete（自 BearySettingsViewController.swift 纯搬移，零行为变化）


// MARK: - BearyAPI 账户扩展（只用既有 request 通用请求，不自创新网络层）

extension BearyAPI {
    /// GET /api/account/sessions（登录设备列表；未登录 401，走 onUnauthorized）。
    func fetchAccountSessions(completion: @escaping (Result<BearyAccountSessionsResponse, APIError>) -> Void) {
        request("/api/account/sessions", completion: completion)
    }

    /// 导出专用 GET /api/account/sessions：与上法同口径，但走隔离请求、
    /// 凭据固定为导出账号的 token；401 只返回 .unauthorized，永不触发
    /// onUnauthorized（见 BearyAPI.requestWithToken 说明）。
    func fetchAccountSessionsWithToken(_ token: String, completion: @escaping (Result<BearyAccountSessionsResponse, APIError>) -> Void) {
        requestWithToken("/api/account/sessions", token: token, completion: completion)
    }

    /// GET /api/account/plus-detail（Plus 分层 + 发放账本；未登录 401）。
    func fetchPlusDetail(completion: @escaping (Result<BearyPlusDetailResponse, APIError>) -> Void) {
        request("/api/account/plus-detail", completion: completion)
    }

    /// POST /api/account/plus-verify（内购验单，2026-11-25 Li 定现在做）：
    /// body {jws: VerificationResult.jwsRepresentation}，服务端验 JWS 签名后发权益。
    /// 200 回包两种：ok:true（plus／plus_until／permanent／product_id／
    /// already_verified）与 ok:false（error 码：invalid_jws／bad_bundle／
    /// bad_product→400；revoked／expired→200 带 ok:false）。
    /// 服务端实现见 ~/workspace/plus-iap-server-diff/（只备 diff，不部署）。
    func verifyPlusPurchase(jws: String, completion: @escaping (Result<BearyPlusVerifyResponse, APIError>) -> Void) {
        request("/api/account/plus-verify", method: "POST", jsonBody: ["jws": jws], completion: completion)
    }

    /// DELETE /api/account/sessions/others（退出当前设备之外的全部会话；当前会话服务端必保留）。
    func revokeOtherSessions(completion: @escaping (Result<BearyAccountOkResponse, APIError>) -> Void) {
        request("/api/account/sessions/others", method: "DELETE", completion: completion)
    }

    /// POST /api/account/session-device（当前会话设备型号补报；服务端直接采用 dev.model，
    /// 2026-11-14 起与网页同款：老会话登录时未采集，进账户页后补上）。
    /// 调用方只在当前会话 device 为空或“浏览器”时调一次，绝不覆盖已有设备标签。
    func reportSessionDevice(model: String, completion: @escaping (Result<BearyAccountOkResponse, APIError>) -> Void) {
        request("/api/account/session-device", method: "POST", jsonBody: ["dev": ["model": model]], completion: completion)
    }

    /// POST /api/account/delete（注销发起；服务端返回 delete_at = 发起 + 7 天冷静期；
    /// 管理员 403 admin_cannot_delete，调用方须透传该判定，不得在客户端另造禁注销规则）。
    /// keep_public 下发服务端，默认 false（全部日记随注销删除）。
    func requestAccountDelete(keepPublic: Bool = false, completion: @escaping (Result<BearyAccountDeleteResponse, APIError>) -> Void) {
        request("/api/account/delete", method: "POST", jsonBody: ["keep_public": keepPublic], completion: completion)
    }
}
