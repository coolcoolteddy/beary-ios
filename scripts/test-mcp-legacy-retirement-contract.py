#!/usr/bin/env python3
"""Synthetic source and model contracts; no actual MCP calls."""
from pathlib import Path
import unittest
ROOT = Path(__file__).resolve().parents[1]
API = (ROOT/'ios/App/App/BearyAPIMCP.swift').read_text()
REQUEST = (ROOT/'ios/App/App/BearyAPIRequest.swift').read_text()
MCP = (ROOT/'ios/App/App/BearyMCPInboxSync.swift').read_text()
LEGACY = MCP.split('private struct LegacyRetirementScope',1)[1].split('// ===== MCP 指令执行',1)[0]
PROOF = LEGACY.split('private func verifyLegacyRetirement(',1)[1].split('private func sweepLegacyPage(',1)[0]
SWEEP = LEGACY.split('private func sweepLegacyPage(',1)[1]
def next_action(entries, seen, receipts, ack=True, valid_cursor=True):
    if entries is None: return 'hold'
    if not entries: return 'verify'
    if any(entry is None or not entry or entry.strip() != entry for entry in entries) or len(set(entries)) != len(entries) or seen.intersection(entries): return 'hold'
    if not ack or set(receipts) != set(entries): return 'hold'
    if len(entries) < 50: return 'verify'
    return 'next' if valid_cursor else 'hold'
class Contract(unittest.TestCase):
    def test_empty_is_explicit(self):
        self.assertEqual(next_action(None,set(),[]),'hold')
        self.assertEqual(next_action([],set(),[]),'verify')
        self.assertEqual(next_action(['a'],set(),['a']),'verify')
        self.assertNotIn('var entries: [MCPInboxItem]?', API)
        self.assertIn('let entries = list.entries',SWEEP)
        self.assertNotIn('setServerListRetired',SWEEP)
    def test_partial_repetition_and_cursor(self):
        self.assertEqual(next_action(['a','b'],set(),['a']),'hold')
        self.assertEqual(next_action(['a','b'],{'a'},['a','b']),'hold')
        self.assertEqual(next_action(['a','a'],set(),['a']),'hold')
        self.assertEqual(next_action(['a',None],set(),['a']),'hold')
        self.assertEqual(next_action([' a '],set(),[' a ']),'hold')
        self.assertEqual(next_action([' '],set(),[' ']),'hold')
        self.assertLess(SWEEP.index('id.nonBlank == id'),SWEEP.index('self.land('))
        self.assertEqual(next_action(['a'],set(),['a'],ack=False),'hold')
        entries=[str(i) for i in range(50)]
        self.assertEqual(next_action(entries,set(),entries),'next')
        self.assertEqual(next_action(entries,set(),entries,valid_cursor=False),'hold')
        self.assertLess(SWEEP.index('seen.isDisjoint(with: ids)'), SWEEP.index('self.land('))
        self.assertIn('Set(landedIds) == Set(ids)', SWEEP)
        self.assertIn('seen: seen.union(ids)',SWEEP)
    def test_same_owner_double_empty_proof_and_no_writes(self):
        for phrase in ('fetchEntriesWithToken(scope.token','let entries = list.entries, entries.isEmpty','mcpLegacyInboxIsEmpty(token: scope.token)','case .success(true) = result'):
            self.assertIn(phrase,PROOF)
        self.assertGreaterEqual(PROOF.count('scope.isCurrentOnMain()'),3)
        self.assertLess(PROOF.index('case .success(true) = result'),PROOF.index('setServerListRetired'))
        self.assertNotIn('self.land(',PROOF)
        self.assertNotIn('mcpInboxAck(',PROOF)
        self.assertIn('hasCurrentConfirmedMeCredential',LEGACY)
        self.assertIn('currentSessionToken() == token',LEGACY)
        self.assertNotIn('DispatchQueue.main.sync',LEGACY)
        self.assertIn('requestWithToken("/beary/api/mcp-inbox"', API)
    def test_proof_only_http_cache_bypass(self):
        http = REQUEST.split('enum BearyRetirementProofHTTP',1)[1].split('extension BearyAPI',1)[0]
        for phrase in ('config.urlCache = nil', 'config.requestCachePolicy = .reloadIgnoringLocalCacheData',
                       'request.cachePolicy = .reloadIgnoringLocalCacheData', 'no-cache, no-store, max-age=0',
                       'config.httpCookieStorage = nil', 'config.httpShouldSetCookies = false'):
            self.assertIn(phrase, http)
        isolated = REQUEST.split('func performIsolated(',1)[1].split('func requestWithToken',1)[0]
        self.assertIn('retirementProof ? BearyRetirementProofHTTP.session : Self.isolatedSession', isolated)
        self.assertLess(isolated.index('req = BearyRetirementProofHTTP.uncached(req)'),isolated.index('session.dataTask(with: req)'))
        self.assertEqual(REQUEST.count('retirementProof: Bool = false'),3)
        self.assertEqual(REQUEST.count('retirementProof: retirementProof'),2)
        self.assertIn('fetchEntriesWithToken(scope.token, scope: .timeline, limit: 1, retirementProof: true)',PROOF)
        self.assertIn('token: token, retirementProof: true)',API)
        # Key management shares the same proof session; the two retirement GETs remain scoped.
        self.assertEqual((API+MCP).count('retirementProof: true'),3)
        native = (ROOT/'ios/App/BearyCoreTests/BearyCoreTests.swift').read_text()
        self.assertIn('BearyRetirementProofHTTP.uncached(original)',native)
        self.assertIn('XCTAssertNil(configuration.urlCache)',native)
    def test_existing_writer_and_ack_are_not_expanded(self):
        self.assertEqual(SWEEP.count('self.land('),1)
        self.assertEqual(SWEEP.count('mcpInboxAck(ids: landedIds)'),1)
        self.assertNotIn('saveDay(',LEGACY)
        self.assertNotIn('mcpLegacyInboxAck', API)
        self.assertIn('fetchEntries(scope: .timeline, limit: 50, before: before, beforeId: beforeId, forceRefresh: true)',SWEEP)
if __name__=='__main__': unittest.main()
