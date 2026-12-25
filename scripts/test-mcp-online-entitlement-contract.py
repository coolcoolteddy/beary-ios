#!/usr/bin/env python3
"""Synthetic source/model contracts; no actual MCP or store requests."""
from pathlib import Path
import unittest
ROOT=Path(__file__).resolve().parents[1]
APP=ROOT/'ios/App/App'
MCP=(APP/'BearyMCPInboxSync.swift').read_text()
PLUS=(APP/'BearyPlusGateLogic.swift').read_text()
RC=(APP/'BearyRevenueCat.swift').read_text()

def allows(plus,free,until,now,store):
    return store or ((until >= 4102444800000 or until > now) if until is not None else plus is True or free is True)
class Contract(unittest.TestCase):
    def test_expired_unknown_and_real_union(self):
        for plus in [None,False,True]:
            for free in [None,False,True]:
                self.assertFalse(allows(plus,free,100,100,False))
                self.assertTrue(allows(plus,free,101,100,False))
                self.assertTrue(allows(plus,free,99,100,True))
        self.assertFalse(allows(None,None,None,100,False))
        self.assertTrue(allows(True,None,None,100,False))
        pure=PLUS.split('static func allowsRemoteMCP(',1)[1].split('///',1)[0]
        self.assertLess(pure.index('if storeConfirmed'),pure.index('if let until'))
        self.assertNotIn('withinOfflineGrace',pure)
    def test_both_lanes_share_actual_entitlement_authority(self):
        gate=MCP.split('private enum BearyMCPExecutionGate',1)[1].split('final class BearyMCPInboxSync',1)[0]
        for x in ['!session.authUnknown','!session.cloudSessionExpired','session.identityResolved','user.id == accountId','authAccountId == accountId','hasCurrentMCPEntitlement','confirmedHasActive(owner: owner, credentialDigest: digest) == true']:
            self.assertIn(x,gate)
        self.assertNotIn('canUsePlusFeature',gate)
        self.assertEqual(MCP.count('BearyMCPExecutionGate.canRun(accountId: userId)'),2)
        self.assertIn('Self.hasActiveKey(userId: userId)',MCP.split('private func drainInbox(',1)[1].split('private func land(',1)[0])
    def test_rc_only_generation_proven_grants(self):
        proof=RC.split('func hasCurrentMCPEntitlement',1)[1].split('private var isConfigured',1)[0]
        self.assertIn('receipt.identity.accountId == accountId',proof)
        self.assertIn('$0 > now',proof)
        self.assertIn('mcpEntitlementLock.lock()',proof)
        self.assertIn('mcpProof: self.mcpSDKIdentity', RC)
        self.assertIn('let mcpProof = mcpSDKIdentity',RC)
        self.assertIn('mcpProof: mcpProof',RC)
        grant=RC.split('private func applyCustomerInfo(',1)[1].split('// MARK: - PurchasesDelegate',1)[0]
        self.assertIn('mcpProof.sdkGeneration == identitySyncGeneration',grant)
        self.assertIn('else if !active',grant)
        self.assertIn('mcpProof == mcpSDKIdentity',grant)
        self.assertIn('Purchases.shared.appUserID == String(mcpProof.accountId)',grant)
        self.assertIn('requestedMCPIdentity.ownerIsCurrent()',RC)
        self.assertIn('self.mcpSDKIdentity = nil',RC)
        self.assertIn('mcpOwnerNeedsProof',RC)
        self.assertIn('receipt.identity.ownerIsCurrent()',proof)
        self.assertIn('publishMCPEntitlement(identity: nil, active: false',RC.split('func syncIdentity(',1)[1].split('// MARK: - 权益',1)[0])
    def test_command_claim_dispatch_post_and_durable_history_boundary(self):
        claim=MCP.split('private func claimAndExecute(',1)[1].split('private struct Command',1)[0]
        self.assertGreaterEqual(claim.count('favoriteScope.isCurrent()'),2)
        execute=MCP.split('private func execute(_ commands:',1)[1].split('private func post(command:',1)[0]
        self.assertNotIn('!isProtected',execute)
        self.assertGreaterEqual(execute.count('guard favoriteScope.isCurrent()'),4)
        self.assertLess(execute.index('receiptScopeIsCurrent()'),execute.index('Self.recordExecuted'))
        self.assertLess(execute.index('Self.recordExecuted'),execute.rindex('favoriteScope.isCurrent()'))
        post=MCP.split('private func post(command:',1)[1].split('// MARK: - executed',1)[0]
        self.assertIn('guard favoriteScope.isCurrent() else { finish(userId: userId); return }\n        BearyAPI.shared.mcpCommandResult',post)
        self.assertIn('guard favoriteScope?.isCurrent() == true',MCP)
    def test_renewal_notification_no_new_timer_or_key_deletion(self):
        observe=MCP.split('private var plusObservers:',1)[1].split('// MARK: - 退役标记',1)[0]
        self.assertIn('stopPolling(userId: accountId)',observe)
        self.assertIn('applicationState == .active',observe)
        self.assertIn('self.kick(userId: accountId)',observe)
        self.assertNotIn('Timer',observe)
        self.assertNotIn('invalidate(accountId:',observe)
if __name__=='__main__': unittest.main()
