#!/usr/bin/env python3
"""Synthetic owner/cache/presentation contracts; no real users, tokens or requests."""
from pathlib import Path
import unittest
ROOT=Path(__file__).resolve().parents[1]
API=(ROOT/'ios/App/App/BearyAPIMCP.swift').read_text()
REQUEST=(ROOT/'ios/App/App/BearyAPIRequest.swift').read_text()
SESSION=(ROOT/'ios/App/App/SessionManager.swift').read_text()
MCP=(ROOT/'ios/App/App/BearyMCPInboxSync.swift').read_text()
UI=(ROOT/'ios/App/App/BearyMCPSettingsViewController.swift').read_text()
CACHE=API.split('enum BearyMCPKeyMetadataCache',1)[1].split('extension BearyAPI',1)[0]
class Model:
    def __init__(self): self.ad={}; self.data={}; self.denied=set(); self.seq=0
    def begin(self,owner,kind):
        if self.ad.get(owner, ('',None))[0]=='mutation': return None
        self.seq+=1; ticket=(owner,self.seq)
        self.ad[owner]=(kind,ticket); return ticket
    def publish(self,ticket,kind,rows):
        owner=ticket[0]
        if self.ad.get(owner)!=(kind,ticket): return False
        self.ad.pop(owner)
        if rows is None: self.denied.add(owner); return False
        self.data[owner]=rows; self.denied.discard(owner); return True
    def invalidate(self,owner): self.ad.pop(owner,None);self.denied.add(owner)
    def load(self,owner): return None if owner in self.denied else self.data.get(owner)
class Contract(unittest.TestCase):
    def test_isolated_requests_never_pick_current_owner_or_cache(self):
        helpers=API.split('private func mcpManagementEnvelope(',1)[-1] if 'private func mcpManagementEnvelope(' in API else API.split('private func mcpManagementEnvelope<',1)[1]
        self.assertIn('performIsolated(path, method: method, jsonBody: jsonBody, token: token, retirementProof: true)',helpers)
        self.assertNotIn('accountId: api.authAccountId',API)
        for name in ['mcpKeyList','mcpKeyCreate','mcpKeyRevoke','mcpCallList']:
            self.assertIn('token: String', API.split('func '+name+'(',1)[1].split('-> URLSessionDataTask?',1)[0])
        isolated=REQUEST.split('func performIsolated(',1)[1].split('func requestWithToken',1)[0]
        self.assertIn('retirementProof: Bool = false', isolated)
        self.assertIn('BearyRetirementProofHTTP.uncached(req)',isolated)
        self.assertIn('resp.message.nonBlank ?? resp.error.nonBlank ?? fallback, status',helpers)
    def test_same_id_reauth_and_new_cookie_are_not_same_request(self):
        owner=(17,1,1); same_id_new=(17,2,3); other=(18,1,4)
        stamp=(owner,'synthetic-a')
        for current in [(same_id_new,'synthetic-a'),(other,'synthetic-b'),(owner,'synthetic-b')]: self.assertNotEqual(stamp,current)
        self.assertIn('session: manager.currentSessionGeneration',UI)
        self.assertIn('epoch: manager.currentAuthEpoch',UI)
        self.assertIn('currentSessionToken() == token',UI)
        self.assertIn('hasCurrentConfirmedMeCredential',UI)
        self.assertIn('pageID == page && pageOwner == scope.owner && scope.isCurrent()',UI)
        self.assertIn('case .success(let verified) = result, verified?.id == scope.owner.accountId',UI)
        self.assertIn('!SessionManager.shared.authUnknown',UI)
        self.assertIn('Self.isHTTP403(error)',UI)
    def test_list_mutation_logout_receipt_sequences(self):
        m=Model(); a=m.begin(17,'list'); b=m.begin(18,'list'); mut=m.begin(17,'mutation')
        self.assertFalse(m.publish(a,'list',[1])); self.assertTrue(m.publish(b,'list',[2])); self.assertIsNone(m.begin(17,'list'))
        self.assertTrue(m.publish(mut,'mutation',[3])); self.assertEqual(m.load(17),[3]); self.assertEqual(m.load(18),[2])
        old=m.begin(17,'list'); m.invalidate(17); new=m.begin(17,'list')
        self.assertFalse(m.publish(old,'list',[4])); self.assertTrue(m.publish(new,'list',[5])); self.assertEqual(m.load(17),[5])
        fail=m.begin(17,'mutation'); self.assertFalse(m.publish(fail,'mutation',None)); self.assertIsNone(m.load(17)); self.assertEqual(m.load(18),[2])
        for phrase in ('lock.withLock','admissions[ticket.accountId]?.list == ticket','admissions[ticket.accountId]?.mutation == ticket','admissions[accountId] = nil','denied.insert(accountId)','FileManager.default.contents(atPath: url.path) == data'):
            self.assertIn(phrase,CACHE)
        self.assertNotIn('freshKey',CACHE)
        self.assertIn('ids.count == rows.count, ids.allSatisfy({ $0 > 0 }), Set(ids).count == ids.count',CACHE)
        self.assertIn('guard mayCommit(), let rows = validatedKeys(items)',CACHE)
    def test_old_create_revoke_confirmation_retry_and_copy(self):
        self.assertIn('self.permitsPresentation(scope, page: page)',UI)
        self.assertIn('mcpKeyCreate(name: name, scope: permission, token: scope.token)',UI)
        self.assertIn('mcpKeyRevoke(id: id, token: scope.token)',UI)
        self.assertIn('BearyMCPKeyMetadataCache.mutationIsCurrent(ticket)',UI)
        self.assertIn('self.freshScope = scope',UI)
        self.assertIn('freshScope?.isCurrent() == true',UI)
        self.assertIn('UIApplication.willResignActiveNotification',UI)
        self.assertIn('BearyAPI.authEpochDidChange',UI)
        self.assertIn('pageID = UUID()',UI)
        self.assertNotIn('BearyMCPKeyMetadataCache.save(',UI)
        self.assertNotIn('BearyMCPKeyMetadataCache.load(accountId: BearyAPI.shared.authAccountId)',UI)
        self.assertNotIn('BearyMCPInboxSync.shared.kick(userId: uid)',UI)
    def test_persisted_rows_are_hints_not_authority(self):
        # A persisted positive row, including one whose revocation/deletion
        # failed on disk, must not authorize a new process/session.
        persisted={17:[9]}; confirmed={}
        owner=(17,5,8); relogin=(17,6,9)
        self.assertIsNone(confirmed.get(owner))
        self.assertTrue(bool(persisted[17]))
        confirmed[owner]=True
        self.assertIsNone(confirmed.get(relogin))
        confirmed.pop(owner)
        self.assertIsNone(confirmed.get(owner))
        gate=MCP.split('private enum BearyMCPExecutionGate',1)[1].split('final class BearyMCPInboxSync',1)[0]
        self.assertIn('confirmedHasActive(owner: owner, credentialDigest: digest) == true',gate)
        self.assertNotIn('BearyMCPKeyMetadataCache.load',gate)
        boot=MCP.split('private func confirmKeyListIfNeeded(',1)[1].split('func kickForCurrentUser',1)[0]
        self.assertIn('shouldConfirm(owner: owner, credentialDigest: scope.credentialDigest)',boot)
        self.assertIn('beginList(owner: owner, credentialDigest: scope.credentialDigest, replace: false)',boot)
        self.assertIn('scope.isCurrent()',boot)
        self.assertIn('publishList(rows, ticket: ticket, mayCommit: { scope.isCurrent() })',boot)
        self.assertIn('Self.hasActiveKey(userId: userId)',boot)
        self.assertNotIn('Timer',boot)
        self.assertEqual(boot.count('self.kick(userId: userId)'),1)
        self.assertIn('confirmed[accountId] = nil',CACHE)
        self.assertIn('Confirmed(owner: ticket.owner, credentialDigest: ticket.credentialDigest, hasActive: !rows.isEmpty)',CACHE)
    def test_same_account_mutation_survives_generation_and_invalidation_until_terminal(self):
        account=17
        owner_a=(17,1,1); owner_b=(17,2,2)
        pending={account: (owner_a,'synthetic-revoke')}
        confirmed={}
        def begin(owner): return owner[0] not in pending
        self.assertFalse(begin(owner_b))
        self.assertTrue(begin((18,1,1)))
        # Logout invalidates authority without releasing the actual request.
        invalidated={account}
        self.assertFalse(begin(owner_b))
        self.assertNotIn(account,confirmed)
        rows={account:[2]}; pending.pop(account)
        self.assertTrue(begin(owner_b))
        self.assertEqual(rows[account],[2])
        self.assertNotIn(account,confirmed)
        self.assertIn(account,invalidated)
        begin_list=CACHE.split('static func beginList(',1)[1].split('static func publishList(',1)[0]
        mutation=CACHE.split('static func beginMutation(',1)[1].split('static func mutationIsCurrent(',1)[0]
        self.assertIn('guard admissions[accountId]?.mutation == nil',begin_list)
        self.assertIn('guard admissions[accountId]?.mutation == nil',mutation)
        self.assertNotIn('mutation?.owner == owner',begin_list)
        self.assertIn('mutationInvalidated: true',CACHE)
        self.assertIn('mutationInvalidated == false',CACHE)
        retire=CACHE.split('static func retireMutation(',1)[1].split('static func abort(',1)[0]
        self.assertIn('confirmed[ticket.accountId] = nil',retire)
        self.assertIn('confirmationHints.insert(ticket.accountId)',retire)
        self.assertNotIn('saveLocked',retire)
        self.assertNotIn('denyLocked',retire)
        self.assertIn('BearyMCPKeyMetadataCache.retireMutation(ticket)',UI)
        self.assertIn('mayCommit: { scope.isCurrent() }',UI)
    def test_background_cookie_fact_change_rejects_current_epoch_receipt(self):
        from hashlib import sha256
        owner=(17,5,7)
        digest=lambda value: sha256(value.encode()).digest()
        confirmed=(owner,digest('synthetic-old'))
        self.assertNotEqual(confirmed,(owner,digest('synthetic-replacement')))
        self.assertEqual(confirmed,(owner,digest('synthetic-old')))
        helper=SESSION.split('func currentMCPCredentialDigest()',1)[1].split('func clearLocalCookies()',1)[0]
        self.assertIn('HTTPCookieStorage.shared.cookies ?? []',helper)
        self.assertIn('cookie.name == "teddy_session" && isBearyCookie(cookie)',helper)
        self.assertIn('uniqueCredentialDigest(candidates.map',helper)
        unique=CACHE.split('static func uniqueCredentialDigest(',1)[1].split('static func confirmedHasActive(',1)[0]
        self.assertIn('candidates.count == 1',unique)
        self.assertIn('candidate.expiresAt.map({ $0 > now })',unique)
        self.assertIn('candidate.value.nonBlank == candidate.value',unique)
        self.assertNotIn('DispatchQueue.main',helper)
        self.assertIn('value.credentialDigest == credentialDigest',CACHE)
        self.assertIn('SHA256.hash(data: Data(credential.utf8))',CACHE)
        self.assertIn('credentialDigest: ticket.credentialDigest',CACHE)
        gate=MCP.split('private enum BearyMCPExecutionGate',1)[1].split('final class BearyMCPInboxSync',1)[0]
        self.assertIn('guard let digest = session.currentMCPCredentialDigest() else { return false }',gate)
        self.assertIn('confirmedHasActive(owner: owner, credentialDigest: digest)',gate)
        self.assertIn('currentMCPCredentialDigest() == credentialDigest',UI)
        persist=CACHE.split('private static func saveLocked(',1)[1].split('static func beginList(',1)[0]
        self.assertNotIn('credentialDigest',persist)
    def test_ambiguous_candidate_cookie_is_not_authority(self):
        from hashlib import sha256
        def unique(candidates, now):
            if len(candidates)!=1: return None
            value,expires=candidates[0]
            if not value or value.strip()!=value or (expires is not None and expires<=now): return None
            return sha256(value.encode()).digest()
        real=[('synthetic-current',None)]
        self.assertIsNotNone(unique(real,100))
        self.assertIsNotNone(unique([('synthetic-current',101)],100))
        self.assertIsNone(unique([],100))
        self.assertIsNone(unique(real+real,100))
        self.assertIsNone(unique(real+[('synthetic-expired',99)],100))
        self.assertIsNone(unique([('synthetic-expired',100)],100))
        self.assertIsNone(unique([('',None)],100))
        self.assertIsNone(unique([('  ',None)],100))
if __name__=='__main__': unittest.main()
