#!/usr/bin/env python3
"""Read-only source contract; no real cookie, account, Keychain or network."""
from pathlib import Path
import unittest
ROOT = Path(__file__).resolve().parents[1] / "ios/App/App"
SESSION = (ROOT / "SessionManager.swift").read_text()
API = (ROOT / "BearyAPIRequest.swift").read_text()
SCOPE = (ROOT / "BearyAPIAccount.swift").read_text()


class MeAuthorityProofContract(unittest.TestCase):
    def test_request_has_isolated_original_token_including_nil(self):
        flight = SESSION.split("private func startMeRequest", 1)[1].split("/// RevenueCat 身份同步", 1)[0]
        self.assertIn('api.fetchMeForAuthority(scope)', flight)
        authority = SCOPE.split("func fetchMeForAuthority", 1)[1].split("/// TF 早期支持认领", 1)[0]
        self.assertIn("if scope.usesScreenshotSeed", authority)
        self.assertIn("BearyDevPreviewState.networkSimulation == .offline", authority)
        self.assertIn("BearyDevPreviewState.screenshotSeedMeJSON", authority)
        self.assertIn("handleMeResponse(data: data, status: 200", authority)
        self.assertIn('fetchMeWithToken(scope.token ?? "", completion: completion)', authority)
        self.assertNotIn("perform(", authority)
        self.assertNotIn("api.fetchMe {", flight)
        self.assertIn("meFlights.take(matching: scope)", flight)
        self.assertLess(flight.index("scope == self.currentMeScope(token: liveToken)"),
                        flight.index("self.applyRefreshMeResult"))
        self.assertIn("deliveredEpoch == self.api.authEpoch", flight)
        self.assertIn("deliveredGeneration == self.sessionGeneration", flight)
        me = API.split("func fetchMeWithToken", 1)[1].split("/// 非当前账号移除专用登出", 1)[0]
        self.assertIn('performIsolated("/api/account/me", method: "GET", token: token', me)
        self.assertIn("handleMeResponse", me)
        isolated = API.split("func performIsolated", 1)[1].split("/// 显式凭据通用请求", 1)[0]
        self.assertIn('req.setValue("teddy_session=\\(token)", forHTTPHeaderField: "Cookie")', isolated)
        self.assertIn("retirementProof ? BearyRetirementProofHTTP.session : Self.isolatedSession", isolated)
        self.assertIn("retirementProof: Bool = false", isolated)
        self.assertIn("session.dataTask(with: req)", isolated)

    def test_scope_observation_revokes_and_waiters_do_not_cross(self):
        observe = SESSION.split("private func observeMeCredential", 1)[1].split("private var usesMeScreenshotSeed", 1)[0]
        for needle in ("meCredentialObservation.update(token)", "confirmedMeCredential = nil",
                       "identityResolved = false", "sessionGeneration &+= 1",
                       "meSeq &+= 1", "api.bumpAuthEpoch()", "api.setAuthAccountId(nil)"):
            self.assertIn(needle, observe)
        refresh = SESSION.split("func refreshMe(completion:", 1)[1].split("private func startMeRequest", 1)[0]
        self.assertLess(refresh.index("observeMeCredential(token)"), refresh.index("meFlights.append(completion"))
        self.assertIn("let retired = meFlights.replace(with: nil)", refresh)
        self.assertIn("for waiter in retired { waiter(.failure(.cancelled)) }", refresh)
        self.assertIn("if token == nil, !usesMeScreenshotSeed, isConfirmedLocalGuest", refresh)
        self.assertIn("guard let flight = active, flight.scope == scope else { return nil }", SCOPE)

    def test_vault_pair_is_only_original_request_credential(self):
        apply = SESSION.split("private func applyRefreshMeResult", 1)[1].split("/// 编辑资料保存成功", 1)[0]
        self.assertIn("scope.confirmedCredential(for: user.id)", apply)
        self.assertIn("self.currentSessionToken() == credential.token", apply)
        self.assertIn("save(user: user, token: credential.token", apply)
        self.assertNotIn("snapshotCurrentAccount(confirmed:", SESSION)
        ordinary = SESSION.split("func snapshotCurrentAccount()", 1)[1].split("/// 当前会话 token", 1)[0]
        self.assertIn("let credential = confirmedMeCredential", ordinary)
        self.assertIn("credential.matches(accountId: user.id, token: cookie.value)", ordinary)
        self.assertIn("save(user: user, token: credential.token", ordinary)
        self.assertIn("guard !usesScreenshotSeed, let token, !token.isEmpty, let accountId", SCOPE)

    def test_error_and_notification_branches_retained_and_bound(self):
        apply = SESSION.split("private func applyRefreshMeResult", 1)[1].split("/// 编辑资料保存成功", 1)[0]
        for needle in ("case .network:", "case .unauthorized:", "case .authFailure:", "case .cancelled:",
                       "case .http(let status, _):", "case .decoding:", "case .server(_, _), .notFound:"):
            self.assertIn(needle, apply)
        self.assertIn("knownOwner ? self.currentUser : nil", apply)
        self.assertIn("expireCloudSession(token: scope.token, authorityAlreadyInvalidated: false", apply)
        self.assertIn("notifyNetworkUnstable(token: scope.token)", apply)
        self.assertIn("scope.token == self.currentSessionToken()", apply)
        self.assertIn("notifiedEpoch == self.api.authEpoch", apply)

    def test_cookie_loss_401_retires_only_original_local_owner_and_no_second_epoch(self):
        self.assertGreaterEqual(SESSION.count("shouldExpireLostSession("), 2)
        self.assertGreaterEqual(SESSION.count("expireCloudSession(token: nil, authorityAlreadyInvalidated: true"), 2)
        self.assertIn("triggerStillCurrent: triggerCurrent, unauthorized: true", SESSION)
        self.assertIn("triggerStillCurrent: wasCurrent, unauthorized: unauthorized", SESSION)
        self.assertIn("previousToken?.isEmpty == false && nextToken == nil", SCOPE)
        self.assertIn("requestAccountId != nil && requestAccountId == localAccountId", SCOPE)
        self.assertIn("!wasExpired && !authorityAlreadyInvalidated", SCOPE)

    def test_historical_vault_is_local_only_and_privilege_uses_live_me_proof(self):
        restore = SESSION.split("func restoreCachedUserFromVault", 1)[1].split("/// 当前会话 cookie", 1)[0]
        self.assertIn("restoredLocalProfileBinding = (accountId: account.userId, token: account.token)", restore)
        self.assertIn("confirmedMeCredential = nil", restore)
        self.assertNotIn("confirmedMeCredential = BearyMeConfirmedCredential", restore)
        scope = SESSION.split("func hasCurrentConfirmedMeCredential", 1)[1].split("private func expireCloudSession", 1)[0]
        for needle in ("identityResolved", "!cloudSessionExpired", "currentUser?.id == accountId",
                       "api.authAccountId == accountId", "api.authEpoch == epoch",
                       "let credential = confirmedMeCredential", "currentSessionToken()"):
            self.assertIn(needle, scope)


if __name__ == "__main__":
    unittest.main()
