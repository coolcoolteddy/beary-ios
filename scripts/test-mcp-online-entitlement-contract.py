#!/usr/bin/env python3
"""Synthetic source/model contracts; no actual MCP or store requests."""
from pathlib import Path
import unittest
ROOT=Path(__file__).resolve().parents[1]
APP=ROOT/'ios/App/App'
MCP=(APP/'BearyMCPInboxSync.swift').read_text(encoding='utf-8')
PLUS=(APP/'BearyPlusGateLogic.swift').read_text(encoding='utf-8')
RC=(APP/'BearyRevenueCat.swift').read_text(encoding='utf-8')
PROFILE=(APP/'BearyProfileAssetsSync.swift').read_text(encoding='utf-8')
ENTRY=(APP/'BearyEntrySyncStore.swift').read_text(encoding='utf-8')
BOOKS=(APP/'BearyDiaryBookStore.swift').read_text(encoding='utf-8')
ROUTING=(APP/'BearySyncRouting.swift').read_text(encoding='utf-8')

LANE=(APP/'BearyRevenueCatLane.swift').read_text(encoding='utf-8')
SESSION=(APP/'SessionManager.swift').read_text(encoding='utf-8')
API=(APP/'BearyAPIMCP.swift').read_text(encoding='utf-8')
REQUEST=(APP/'BearyAPIRequest.swift').read_text(encoding='utf-8')
TRANSPORT=(APP/'BearyAPI.swift').read_text(encoding='utf-8')
SCOPE=MCP.split('struct FavoriteCommandScope',1)[1].split('static func isFavoriteUpdate',1)[0]

def allows(plus,free,until,now,store):
    return store or ((until >= 4102444800000 or until > now) if until is not None else plus is True or free is True)
class Contract(unittest.TestCase):
    def test_auxiliary_generations_at_resume(self):
        proof=ENTRY.split('struct MCPResultProof',1)[1].split('struct RowSnapshot',1)[0]
        for word in ('captureMCPBooks()', 'cardRevision()', 'receipt.submitIfCurrent(start)',
                     'submitIfCardCurrent(revision, start)', 'source.submitExport({ started = auxiliary.submit(start)'):
            self.assertIn(word, proof)
        self.assertIn('command: type), let rows = proof.entries()',MCP)
        self.assertIn('command: unsupported ? nil : command.type',MCP)
        self.assertIn('generation: inboxReceiptGeneration, clear: editorClearGeneration',BOOKS)
        for word in ('defaultsEvidenceLock.try()', 'current.isIdle, current.generation == generation',
                     'expected.write == cardWriteGeneration', 'liveForMCP: true', 'result.isComplete'):
            self.assertIn(word,PROFILE)
        self.assertEqual(MCP.count('BearyProfileAssetsStore.strictMCPComments('),2)

    def test_generic_result_start(self):
        gate=MCP.split('func submitResult(',1)[1].split('func submitInboxAck',1)[0]
        self.assertLess(gate.index('validatedToken()'),gate.index('proof.submit'))
        self.assertIn('proof.submit { self.submitAuthorized(resume) }',gate)
        self.assertIn('origin.submitResult(preparedToken: token, proof: proof, resume: resume)',MCP)
        self.assertIn('submit: submit',API.split('func mcpCommandResult(',1)[1].split('\n    }',1)[0])
        self.assertIn('submission(token, resume)',API)
        self.assertNotIn('BearyDiaryBookStore.localEntries(',MCP)
        self.assertIn('source.submitExport(',ENTRY.split('struct MCPResultProof',1)[1].split('struct RowSnapshot',1)[0])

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
        gate=MCP.split('private final class BearyMCPExecutionGate',1)[1].split('final class BearyMCPInboxSync',1)[0]
        for token in ['!session.authUnknown','!session.cloudSessionExpired','session.identityResolved',
                      'user.id == accountId','authAccountId == accountId','owner == .current',
                      'session.confirmsMCPCredential(token, accountId: accountId, epoch: owner.epoch)',
                      'matches.count == 1','cookie.path == "/"','cookie.expiresDate.map({ $0 > Date() })',
                      'sessionRevision = session.mcpSessionRevision',
                      'BearyCrypto.sha256Hex(token) == credentialDigest','credentialDigest = BearyCrypto.sha256Hex(token)',
                      'BearyMCPCommandSync.hasActiveKey(userId: accountId)','source.allows(current: .current',
                      'guard server || ticket != nil','guard canRun() else { return nil }']:
            self.assertIn(token,gate)
        for token in ['canUsePlusFeature','withinOfflineGrace','effectivePlus','UserDefaults','BearyLog']:
            self.assertNotIn(token,gate)
        self.assertIn('credential.matches(accountId: accountId, token: currentSessionToken())',SESSION)
        self.assertIn('revokedAt == nil',MCP)
        self.assertIn('BearyMCPCommandSync.shared.kick(origin: origin)',MCP)
        self.assertIn('self.drainInbox(origin: origin, landedAny: false)',MCP)
        self.assertIn('admitted() && origin.canRun()',SCOPE)
        proof=SESSION.split('func confirmsMCPCredential(',1)[1].split('/// Handoff',1)[0]
        self.assertIn('hasCurrentConfirmedMeCredential(accountId: accountId, epoch: epoch)',proof)
        self.assertIn('confirmedMeCredential?.matches(accountId: accountId, token: token) == true',proof)
        self.assertIn('!cancellationLock.withLock({ cancelled }) else { return false }',gate)
        self.assertIn('sessionRevision == SessionManager.shared.mcpSessionRevision',gate)
        self.assertIn('owner == .current, stillAdmitted else { cancel(); return nil }',gate)
        self.assertIn('deletion == BearyMCPCommandSync.deletionRevision(accountId: accountId)',gate)
        self.assertIn('origin.owner == .current',SCOPE)

    def test_rc_only_generation_proven_grants(self):
        # #4560 replaces the old parallel lock and proof. Follow the real
        # publication back to the accepted SDK login and live SDK identity.
        proof=RC.split('func currentMCPTicket(',1)[1].split('@MainActor private lazy var lane',1)[0]
        for token in ['let current = currentPublication','current.ticket.owner == owner',
                      'let grant = current.mcpGrant','grant.expirationDate.map({ $0 > now })',
                      'return grant']:
            self.assertIn(token,proof)
        publication=RC.split('private var currentPublication:',1)[1].split('var entitlementSnapshot:',1)[0]
        for token in ['publicationLock.lock()', 'value.ticket.owner == .current',
                      '!SessionManager.shared.cloudSessionExpired','value.sdk == sdkIdentity',
                      'value.sdk.matches(value.ticket.owner)']:
            self.assertIn(token,publication)
        self.assertIn('Purchases.shared.appUserID, anonymous: Purchases.shared.isAnonymous',RC)
        prepare=RC.split('private func prepareIdentity()',1)[1].split('func beginCommerce()',1)[0]
        self.assertLess(prepare.index('Purchases.shared.logIn(String(id))'),prepare.index('guard lane.finish(ticket'))
        self.assertLess(prepare.index('success: sdkIdentity'),prepare.index('applyCustomerInfo(info, for: ticket)'))
        self.assertIn('lane.finish(ticket, current: nil, success: nil)',prepare)
        self.assertIn('publish(nil)',prepare)
        grant=RC.split('private func applyCustomerInfo(',1)[1].split('private func activeSale(',1)[0]
        for token in ['guard accepts(ticket)','entitlement?.isActive == true',
                      'publish(Publication(ticket: ticket, sdk: sdkIdentity, snapshot: snapshot']:
            self.assertIn(token,grant)
        for token in ['requested == ticket, bound == nil','success.matches(ticket.owner)',
                      'requested == ticket && ticket.owner == current && bound == sdk && sdk.matches(ticket.owner)']:
            self.assertIn(token,LANE)
        for token in ['mcpEntitlementLock','mcpSDKIdentity','MCPSDKIdentity','publishMCPEntitlement']:
            self.assertNotIn(token,RC)
        self.assertEqual(MCP.count('BearyRevenueCat.shared.currentMCPTicket(for: owner, now: now)'),2)
        self.assertIn('guard let store, store.ticket.owner == owner, live == store else { return false }',PLUS)
        self.assertIn('guard current == owner, let id = owner.accountId, id > 0',PLUS)
        self.assertIn('storeConfirmed: store != nil',PLUS)

    def test_poll_and_pending_kicks_cannot_adopt_another_generation(self):
        self.assertEqual(MCP.count('private var pendingKick: BearyMCPExecutionGate?'),2)
        self.assertEqual(MCP.count('guard let next = self.pendingKick'),2)
        self.assertIn('self.drainInbox(origin: next, landedAny: false)',MCP)
        self.assertIn('guard self.pollingOrigin === next, next.canRun()',MCP)
        poll=MCP.split('private func schedulePollLocked(',1)[1].split('private func finish(',1)[0]
        self.assertEqual(poll.count('self.pollingOrigin === origin'),2)
        self.assertLess(poll.index('guard origin.canRun()'),poll.index('self.schedulePollLocked(origin: origin'))
        self.assertLess(poll.index('guard isActive, !self.inFlight'),poll.index('self.claimAndExecute(origin: origin)'))
        self.assertIn('self.stopPollingLocked()',poll)
        self.assertIn('self.claimAndExecute(origin: favoriteScope.origin)',MCP)
        self.assertNotIn('pollingUserId',MCP)

    def test_inbox_ack_and_legacy_hold_original_owner(self):
        inbox=MCP.split('private func drainInbox(',1)[1].split('final class BearyMCPCommandSync',1)[0]
        for api in ['mcpInboxList','mcpLegacyPage','mcpInboxAck']:
            for prefix in inbox.split('BearyAPI.shared.'+api)[:-1]:
                self.assertIn('guard origin.canRun()',prefix[-260:])
        self.assertEqual(inbox.count('BearyAPI.shared.mcpInboxAck'),2)
        self.assertIn('guard origin.canRun() else { break }',inbox)
        self.assertIn('origin.canRun() && BearyDiaryBookStore.completeInboxAssignment',inbox)
        for branch,code in [('case .success(let entries):','self.land(entries, origin: origin)'),
                            ('case .success(let list):','self.land(entries.map')]:
            self.assertIn('guard origin.canRun()',inbox.split(branch,1)[1].split(code,1)[0])
        self.assertIn('self.drainInbox(origin: origin, landedAny: true)',inbox)
        self.assertEqual(inbox.count('authorization: origin.authorization()'),2)
        self.assertEqual(inbox.count('authorization: origin.authorization(while:'),2)
        self.assertEqual(inbox.count('return origin.submitInboxAck(preparedToken: token, receipt: row, bookReceipt: book, resume: resume)'),2)
        self.assertEqual(inbox.count('landed.receipt?.current() == true && landed.bookReceipt?.isCurrent == true'),2)
        proceed=inbox.split('let proceed:',1)[1].split('guard !landedIds.isEmpty',1)[0]
        self.assertLess(proceed.index('guard origin.canRun()'),proceed.index('Self.setServerListRetired'))
        self.assertNotIn('SessionManager.shared.currentUser',inbox)
    def test_command_claim_dispatch_post_and_durable_history_boundary(self):
        claim=MCP.split('private func claimAndExecute(',1)[1].split('private struct Command',1)[0]
        self.assertGreaterEqual(claim.count('favoriteScope.isCurrent()'),2)
        execute=MCP.split('private func execute(_ commands:',1)[1].split('private func post(command:',1)[0]
        self.assertNotIn('!isProtected',execute)
        for left,right in [('guard index < commands.count','self.claimAndExecute(origin: favoriteScope.origin)'),
                           ('let command = commands[index]','if let stored = Self.executedResult'),
                           ('if let stored = Self.executedResult','self.post(command: command, result: stored'),
                           ('guard let self = self else { return }','BearyMCPCommandExecutor.execute(commandId:'),
                           ('Self.recordExecuted','self.post(command: command, result: result')]:
            self.assertIn('guard favoriteScope.isCurrent()',execute.split(left,1)[1].split(right,1)[0])
        self.assertIn('guard favoriteScope.isCurrent()',claim.split('case .success(let object):',1)[1].split('Self.parseCommands',1)[0])
        self.assertLess(execute.index('receiptScopeIsCurrent()'),execute.index('Self.recordExecuted'))
        self.assertLess(execute.index('Self.recordExecuted'),execute.rindex('favoriteScope.isCurrent()'))
        post=MCP.split('private func post(command:',1)[1].split('// MARK: - executed',1)[0]
        self.assertIn('guard favoriteScope.isCurrent() else { finish(userId: userId); return }\n        BearyAPI.shared.mcpCommandResult',post)
        self.assertIn('guard pollingOrigin === origin, origin.canRun()',claim)
        self.assertIn('FavoriteCommandScope(origin: origin)',claim)
        self.assertLess(claim.index('guard favoriteScope.isCurrent()'),claim.index('BearyAPI.shared.mcpCommandsClaim'))
        self.assertIn('guard favoriteScope.accountId == accountId, favoriteScope.isCurrent() else { return nil }',MCP)
        self.assertIn('guard let result = BearyMCPCommandExecutor.execute(commandId:',execute)
        self.assertIn('guard let result = executed else {',execute)
        self.assertIn('guard favoriteScope.isCurrent()',post.split('BearyAPI.shared.mcpCommandResult',1)[1])
        self.assertEqual(MCP.count('authorization: favoriteScope.authorization'),2)
        self.assertIn('origin.authorization(while: admitted)',SCOPE)
        receipt=SCOPE.split('func receiptScopeIsCurrent()',1)[1].split('private func admitted()',1)[0]
        for token in ['owner.accountId == accountId','deletionRevision(accountId: accountId) == deletion',
                      'origin.storageIsCurrent']:
            self.assertIn(token,receipt)
        storage=MCP.split('var storageIsCurrent: Bool {',1)[1].split('func canRun()',1)[0]
        for token in ['currentClearEpoch == clearEpoch','purgeGeneration(forAccountId: accountId) == purgeGeneration',
                      'BearyBookmarkSyncStore.remoteAdmissionIsCurrent(admission)',
                      '!BearyLocalClearDurableState.hasUnresolved','acceptsLocalMutation(localTicket)']:
            self.assertIn(token,storage)
        for token in ['identityIsCurrent()', 'canRun()', 'SessionManager', 'owner == .current']:
            self.assertNotIn(token,receipt+storage)
        self.assertNotIn('Self.recordExecuted',post)
        self.assertIn('deletion: favoriteScope.deletion',execute)
        self.assertIn('BearyMCPCommandSync.clearExecutedForDeletedAccount(accountId: accountId)',SESSION)
        ledger=MCP.split('private static func recordExecuted(',1)[1].split('static func stringValue',1)[0]
        self.assertLess(ledger.index('receiptLock.lock()'),ledger.index('guard deletions[accountId] == deletion'))
        self.assertLess(ledger.index('guard deletions[accountId] == deletion'),ledger.index('UserDefaults.standard.set'))
        self.assertIn('sanitizedForStorage(result)',ledger)
        self.assertIn('deletions[accountId] = UUID()',MCP)

    def test_actual_transport_never_substitutes_a_shared_cookie_or_retries_unchecked(self):
        read=API.split('func mcpRead<',1)[1].split('private func mcpUnauthorized',1)[0]
        self.assertLess(read.index('guard let token = authorization.token()'),read.index('send(token)'))
        self.assertLess(read.index('authorization.token() != nil'),read.index('self.mcpRead(authorization: authorization'))
        self.assertIn('retries: retries - 1',read)
        self.assertIn('BearyRetryPolicy.readMaxRetries',read)
        self.assertIn('self.requestWithToken("/beary/api/mcp-inbox"',API)
        self.assertIn('self.fetchEntriesWithToken(token, scope: .timeline',API)
        self.assertIn('Self.localLockOverlay?($0) ?? $0',API)
        self.assertIn('mcpPost("/beary/api/mcp-inbox/ack"',API)
        self.assertIn('mcpPost("/beary/api/mcp-commands/result"',API)
        for name,path in [('func mcpCommandsClaim(', '"/beary/api/mcp-commands", method: "GET", token: token'),
                          ('private func mcpPost(', 'path, method: "POST", jsonBody: body, token: token, admitStart: admitStart')]:
            fn=API.split(name,1)[1].split('\n    }',1)[0]
            call='performIsolated('+path+')'
            self.assertLess(fn.index('guard let token = authorization.token()'),fn.index(call))
            self.assertIn('authorization.token() != nil',fn.split(call,1)[1])
            self.assertIn('self.mcpUnauthorized(authorization, completion: completion)',fn)
        invalidate=API.split('private func mcpUnauthorized<',1)[1].split('private func mcpPost',1)[0]
        self.assertLess(invalidate.index('authorization.epoch == self.authEpoch, authorization.token() != nil'),
                        invalidate.index('self.onUnauthorized?()'))
        isolated=REQUEST.split('func performIsolated(',1)[1].split('func requestWithToken',1)[0]
        for token in ['forHTTPHeaderField: "Cookie"', 'Self.isolatedSession.dataTask(with: req)', 'task.resume()']:
            self.assertIn(token,isolated)
        self.assertIn('return performIsolated(path, query: query',REQUEST)
        self.assertIn('requestWithToken("/beary/api/entries", query: q, token: token',REQUEST)
        transport=TRANSPORT.split('static let isolatedSession:',1)[1].split('}()',1)[0]
        self.assertIn('config.httpCookieStorage = nil',transport)
        self.assertIn('config.httpShouldSetCookies = false',transport)

    def test_inbox_ack_resume_is_inside_existing_fences(self):
        gate=MCP.split('func submitInboxAck(',1)[1].split('private func validatedToken()',1)[0]
        self.ordered(gate,'validatedToken() == preparedToken','receipt.submitIfCurrent',
                     'bookReceipt.submitIfCurrent','submitIfCurrentMCPRevision',
                     'cancellationLock.try()','submitIfDeletionCurrent',
                     'source.permits(at: Date())','resume()',
                     'submitIfCurrentMCPGrant(source)','resume()')
        locked=gate.split('return receipt.submitIfCurrent',1)[1]
        for forbidden in ['validatedToken()', 'storageIsCurrent', 'UserDefaults', 'main.sync', 'Data(contentsOf:']:
            self.assertNotIn(forbidden,locked)
        proof=ENTRY.split('struct MCPInboxReceipt',1)[1].split('static func mcpInboxReceipt',1)[0]
        self.ordered(proof,'guard current()','performIfPeopleExposureCurrent(source.tombstones)',
                     'performIfCurrent(source.publication,','retirement: retirement, start)')
        row=ENTRY.split('func performIfCurrent(_ expected: Int, retirement',1)[1].split('func begin()',1)[0]
        self.ordered(row,'lock.try()','writers == 0, generation == expected, retirement == expectedRetirement','return submission()')
        book=BOOKS.split('struct InboxAssignmentProof',1)[1].split('static func confirmInboxAssignments',1)[0]
        self.ordered(book,'editorCommitLock.try()','editorClearGeneration == clear','inboxReceiptGeneration == generation','return start()')
        isolated=REQUEST.split('func performIsolated(',1)[1].split('func requestWithToken',1)[0]
        self.ordered(isolated,'req.setValue("teddy_session=', 'Self.isolatedSession.dataTask(with: req)',
                     'guard startState?.didStart ?? true','_ = admitStart {',
                     'if startState.markStarted() { task.resume() }','guard startState.didStart else {',
                     'task.cancel()','completion(nil, 0, URLError(.cancelled))')
        ack=API.split('func mcpInboxAck(',1)[1].split('\n    }',1)[0]
        self.assertIn('guard let submit else { completion(.failure(.cancelled)); return }',ack)
        self.assertIn('submit: submit',ack)

    def test_transient_loss_cannot_revive_original_work(self):
        credential=SESSION.split('private var confirmedMeCredential:',1)[1].split('private var restoredLocalProfileBinding:',1)[0]
        self.ordered(credential,'get { currentUserLock.withLock { storedMeCredential } }',
            'set {','currentUserLock.withLock {',
            'if storedMeCredential != newValue { mcpRevision = UUID() }',
            'storedMeCredential = newValue')
        self.ordered(SESSION,'case .network:', 'currentUserLock.withLock {',
            '_authUnknown = true','mcpRevision = UUID()', 'offlineCleanupRevision = eligible ? mcpRevision : nil')
        for flag,denied in [('authUnknown','newValue'),('identityResolved','!newValue'),('cloudSessionExpired','newValue')]:
            prop=SESSION.split('private(set) var '+flag+': Bool {',1)[1].split('\n    }',1)[0]
            self.assertEqual(prop.count('currentUserLock.withLock'),2)
            self.assertIn('if '+denied+' { mcpRevision = UUID() }',prop)
        setter=SESSION.split('private(set) var currentUser:',1)[1].split('_currentUser = newValue',1)[0]
        for field in ('plus','plusFree','plusUntil'):
            self.assertIn('_currentUser?.'+field+' != newValue?.'+field,setter)
        self.assertIn('mcpRevision = UUID()',setter)
        self.assertIn('if self.activeOrigin?.canRun() == false { self.stop(userId: accountId) }',MCP)
        self.assertIn('self.activeOrigin',MCP)
        self.assertIn('pollingOrigin?.cancel()',MCP)
        self.assertIn('activeOrigin?.cancel()',MCP)
        self.assertIn('activeOrigin ?? BearyMCPExecutionGate(accountId: userId)',MCP)
        self.assertIn('identityIsCurrent() && !SessionManager.shared.authUnknown',SCOPE)
        self.assertIn('SessionManager.shared.identityResolved\n                && origin.stillAdmitted',SCOPE)
        self.assertIn('if case .failure(.unauthorized) = postResult { self.finish(userId: userId); return }',MCP)

    def test_original_deadline_reaches_both_locked_writers(self):
        gate=MCP.split('private final class BearyMCPExecutionGate',1)[1].split('final class BearyMCPInboxSync',1)[0]
        for token in ['server ? nil : BearyRevenueCat.shared.currentMCPTicket',
                      'MCPOrigin(owner: owner, store: ticket)','source.store == nil ? nil : BearyRevenueCat.shared.currentMCPTicket',
                      'serverUntil: user.plusUntil','source.allows(current: .current, live: live']:
            self.assertIn(token,gate)
        for token in ['private let expirationDate: Date?', 'serverUntil < BearyPlusGateLogic.permanentPlusUntilMs',
                      'Date(timeIntervalSince1970: Double(serverUntil) / 1000)',
                      'expirationDate = store.expirationDate','expirationDate.map { now < $0 } ?? true',
                      'let now = Date(timeIntervalSince1970: Double(nowMs) / 1000)',
                      'guard store == nil ? permits(at: now) : matchesStore(live, at: now) else { return false }']:
            self.assertIn(token,PLUS)
        fast=gate.split('var stillAdmitted: Bool {',1)[1].split('\n    }',1)[0]
        self.assertIn('guard source.store == nil ? source.permits(at: Date()) : BearyRevenueCat.shared.isCurrentMCPGrant(source)\n        else { cancel(); return false }',fast)
        self.assertIn('BearyLocalClearDurableState.acceptsLocalMutation(localTicket)',fast)
        locked=SCOPE.split('func identityIsCurrent()',1)[1].split('func receiptScopeIsCurrent()',1)[0]
        self.assertIn('&& origin.stillAdmitted',locked)
        allowed='BearyRevenueCat.shared.isCurrentMCPGrant(source)'
        self.assertEqual(fast.count(allowed),1)
        for token in ['remoteAdmission', 'storageIsCurrent', 'hasUnresolved', 'canRun()', 'UserDefaults',
                      'BearyRevenueCat.shared','liveToken()', 'main.sync']:
            self.assertNotIn(token,locked+fast.replace(allowed,''))
        for writer in ['BearyBookmarkSyncStore.setBookmarked(', 'saveVerifiedConflictSnapshot(']:
            check=MCP.split(writer,1)[1].split('mayCommit: {',1)[1].split('})',1)[0].strip()
            self.assertTrue(check.endswith('&& scope.ownerIsCurrent()'))
        store=(APP/'BearySyncTransport.swift').read_text(encoding='utf-8')
        mutate=store.split('private static func mutateLocked(',1)[1].split('\n    }',1)[0]
        self.assertEqual(mutate.count('guard mayCommit?() ?? true,'),2)
        self.assertLess(mutate.index('mayCommit?()'),mutate.index('strictTable('))
        self.assertLess(mutate.index('table[entryId] = now'),mutate.rindex('mayCommit?()'))
        self.assertLess(mutate.rindex('mayCommit?()'),mutate.index('saveTables('))

    def test_clear_admission_captured_only_at_kick(self):
        gate=MCP.split('init?(accountId: Int)',1)[1].split('func cancel()',1)[0]
        for token in ['!BearyLocalClearDurableState.hasUnresolved','self.localTicket = localTicket']:
            self.assertIn(token,gate)
        for token in ['BearyLocalClearDurableState.captureLocalMutation()', 'BearyBookmarkSyncStore.remoteAdmission()']:
            self.assertEqual(MCP.count(token),1)
            self.assertIn(token,gate)
        init=SCOPE.split('fileprivate init(',1)[1].split('\n        }',1)[0]
        for field,getter in [('admission','BearyBookmarkSyncStore.remoteAdmission()'),
                             ('clearEpoch','BearyCloudKitCheckpointStore.currentClearEpoch'),
                             ('purgeGeneration','BearyEntrySync.shared.purgeGeneration(forAccountId: accountId)'),
                             ('bookmarkOwner','BearyBookmarkStore.currentOwner()')]:
            self.assertIn(field+' = '+getter,gate)
            self.assertIn(('owner' if field=='bookmarkOwner' else field)+' = origin.'+field,init)
        proof=MCP.split('private func validatedToken()',1)[1].split('final class BearyMCPInboxSync',1)[0]
        self.assertIn('guard stillAdmitted, storageIsCurrent, owner == .current',proof)
        self.assertIn('storageIsCurrent, owner == .current, stillAdmitted else { cancel(); return nil }',proof)
        self.assertIn('guard origin.owner == .current, origin.storageIsCurrent',MCP)
        clear=(APP/'BearySettingsViewControllerDelete.swift').read_text(encoding='utf-8')
        self.assertLess(clear.index('BearyLocalClearDurableState.markUnresolved()'),
                        clear.index('BearyLocalClearDurableState.drainAdmittedLocalMutations()'))
        self.assertIn('drainAdmittedLocalMutations()\n            let failures = clearSingleBucketLocalData()',clear)
        for token in ['BearyBookmarkSyncStore.clearLocalBookmarkTables()', 'BearyMCPPersistentKeys.allPrefixes.contains(where: { key.hasPrefix($0) })']:
            self.assertIn(token,clear)

    def test_finite_original_leases_end_before_network(self):
        self.assertEqual(MCP.count('BearyLocalClearDurableState.withLocalMutation('),4)
        # Inbox now takes the existing diary writer queue before claiming
        # the same original clear ticket; no network inside either scope.
        land=MCP.split('private func land(',1)[1].split('// MARK: - ',1)[0]
        self.assertIn('let complete = BearyEntrySync.shared.runDiaryDiskWriteSync(accountId: origin.accountId)',land)
        marker='BearyLocalClearDurableState.withLocalMutation(origin.localTicket) {'
        lease,outside=land.split(marker,1)[1].split('\n                } ?? false',1)
        steps=['guard origin.canRun()', 'BearyCommitCompletion.run(primary:',
               'seedLocalCopyIfAbsent(', 'origin.canRun() && BearyDiaryBookStore.completeInboxAssignment(']
        self.assertEqual([lease.index(t) for t in steps],sorted(lease.index(t) for t in steps))
        for token in ['.post(', 'BearyAPI.shared.', 'await ', '.async', 'main.sync', '.wait(']:
            self.assertNotIn(token,lease)
        self.assertTrue(outside.lstrip().startswith('}\n            guard origin.canRun() else { break }\n            if complete == true {'))
        for prefix,src,steps,after in [
            ('let retired = ','origin',['guard origin.canRun()','Self.setServerListRetired('],
             'guard retired == true, origin.canRun() else {'),
            ('_ = ','favoriteScope.origin',['guard let result = BearyMCPCommandExecutor.execute(',
             'guard favoriteScope.receiptScopeIsCurrent()', 'Self.recordExecuted(', 'executed = result'],
             'guard let result = executed else {')]:
            marker=prefix+'BearyLocalClearDurableState.withLocalMutation('+src+'.localTicket) {'
            start=MCP.index(marker)
            indent=' '*(start-MCP.rindex('\n',0,start)-1)
            lease,outside=MCP.split(marker,1)[1].split('\n'+indent+'}',1)
            for step in steps:
                self.assertIn(step,lease)
            self.assertEqual([lease.index(t) for t in steps],sorted(lease.index(t) for t in steps))
            self.assertTrue(outside.lstrip().startswith(after))
            for token in ['.post(', 'BearyAPI.shared.', 'await ', '.async', 'main.sync', '.wait(']:
                self.assertNotIn(token,lease)
        body=MCP.split('static func reader(type:',1)[1].split('// MARK: 通用',1)[0]
        self.assertIn('favoriteScope: FavoriteCommandScope) -> ResultDict?',body)
        self.assertEqual(body.count('\n        case '),13)
        for token in ['@escaping','completion(','.main.sync','await ','.wait(','BearyAPI.shared.']:
            self.assertNotIn(token,MCP.split('enum BearyMCPCommandExecutor {',1)[1])

    def test_publication_stamp_retained_only_for_same_semantics(self):
        self.assertIn('var mcpStamp = UUID()',RC)
        self.assertEqual(RC.count('publish(Publication('),1)
        self.assertEqual(RC.count('publication = next'),1)
        self.assertEqual(RC.count('publication?.mcpStamp ='),1)
        self.assertIn('guard let snapshot else { return nil }\n'
                      '            return .init(ticket: ticket, expirationDate: snapshot.expirationDate, stamp: mcpStamp)',RC)
        writer=RC.split('private func publish(_ next: Publication?)',1)[1].split('\n    }',1)[0]
        block=writer.split('publicationLock.lock()',1)[1].split('publicationLock.unlock()',1)[0]
        self.assertEqual(' '.join(s.strip() for s in block.splitlines() if s.strip() and not s.strip().startswith('//')),
            'let previous = publication publication = next '
            'if let previous, let next, previous.ticket == next.ticket, previous.sdk == next.sdk, '
            '(previous.snapshot != nil) == (next.snapshot != nil), '
            'previous.snapshot?.expirationDate == next.snapshot?.expirationDate { '
            'publication?.mcpStamp = previous.mcpStamp }')
        self.assertLess(writer.index('publicationLock.unlock()'),writer.index('BearyBroadcast.post('))
        self.assertEqual(RC.count('private let publicationLock = NSLock()'),1)

    def test_locked_check_matches_full_publication_after_wait(self):
        self.assertIn('struct MCPStoreGrant: Equatable {',PLUS)
        value=PLUS.split('struct MCPStoreGrant: Equatable {',1)[1].split('\n    }',1)[0]
        self.assertEqual(' '.join(value.split()),
                         'let ticket: BearyRevenueCatLane.Ticket let expirationDate: Date? let stamp: UUID')
        self.assertIn('let store: MCPStoreGrant?',PLUS)
        self.assertIn('self.store = store\n            expirationDate = store.expirationDate',PLUS)
        self.assertIn('guard let store, store.ticket.owner == owner, live == store else { return false }\n'
                      '            return permits(at: now)',PLUS)
        self.assertIn('func isCurrentMCPGrant(',RC)
        check=RC.split('func isCurrentMCPGrant(',1)[1].split('-> Bool {',1)[1].split('\n    }',1)[0]
        self.assertEqual(' '.join(check.split()),
            'publicationLock.withLock { origin.matchesStore(publication?.mcpGrant, at: Date()) }')
        self.assertIn('let value = publication\n        publicationLock.unlock()\n        guard let value,',RC)
        self.assertIn('source = BearyPlusGateLogic.MCPOrigin(owner: owner, store: ticket)',MCP)
        self.assertIn('let live = source.store == nil ? nil : BearyRevenueCat.shared.currentMCPTicket(',MCP)
        self.assertIn('source.allows(current: .current, live: live, plus:',MCP)
        self.assertIn('storageIsCurrent, owner == .current, stillAdmitted else { cancel(); return nil }',MCP)

    def test_denied_bookmark_or_stale_read_is_not_an_executed_write(self):
        self.assertIn('commandScope.didWrite = { didWrite = true }',MCP)
        self.assertIn('accountId: userId, favoriteScope: commandScope) else { return }',MCP)
        self.assertIn('deletion: favoriteScope.deletion, mayRecord: { didWrite || favoriteScope.origin.stillAdmitted }',MCP)
        self.assertIn('if case .changed = mutation { scope.didWrite?() }\n'
                      '            guard actual == desired, privacy.isCurrent(), scope.isCurrent()',MCP)
        mutation=MCP.split('switch mutation {',1)[1].split('return verifiedFavoriteReply',1)[0]
        self.assertEqual(mutation.count('didWrite'),1)
        self.assertNotIn('if !committedFields.isEmpty || !uncertainFields.isEmpty {\n            scope.didWrite?()',MCP)
        self.assertIn('didWrite: {\n                        backedUp = true\n                        scope.didWrite?()',MCP)
        self.assertEqual(MCP.count('primaryVerifiedRows: { _ in scope.didWrite?() }'),3)
        ledger=MCP.split('private static func recordExecuted(',1)[1].split('\n    }',1)[0]
        self.assertIn('guard mayRecord() else { return }\n        UserDefaults.standard.set(store,',ledger)
        self.assertLess(ledger.index('receiptLock.lock()'),ledger.index('guard mayRecord()'))
        self.assertLess(ledger.index('guard deletions[accountId] == deletion'),ledger.index('guard mayRecord()'))

    def test_mutation_boundaries_revalidate_without_refreshing_origin(self):
        for token in ['origin.stillAdmitted && BearyEntrySyncStore.seedLocalCopyIfAbsent(',
                      'guard scope.origin.stillAdmitted else { result = notFound; return false }',
                      'exactEntryBaseline(current, original)',
                      'removeFromOtherDays: dateMoved, primaryVerifiedRows: { _ in scope.didWrite?() }',
                      'guard scope.origin.stillAdmitted else { outcome = notFound; return false }',
                      'exactEntryBaseline(current, entry)',
                      'BearyTombstonePropagation.writeDeleteTombstone(',
                      'BearyTombstonePropagation.writeRestore(',
                      'guard scope.origin.stillAdmitted, let receipt = BearyProfileAssetsStore.commitMCPComment(\n            .add,',
                      'guard scope.origin.stillAdmitted, let receipt = BearyProfileAssetsStore.commitMCPComment(\n            .delete,',
                      'target == nil || books.books.contains(where: { $0.id == target }),\n                      scope.origin.stillAdmitted',
                      'guard scope.origin.stillAdmitted else { return false }\n                primaryAttempted = true']:
            self.assertIn(token,MCP)
        self.assertEqual(MCP.count('scope.didWrite?()'),10)
        self.assertEqual(MCP.count('favoriteScope.didWrite?()'),0)

    def ordered(self, source, *tokens):
        for token in tokens:
            _,match,source=source.partition(token)
            self.assertTrue(match,token)

    def test_comment_execution_requires_actual_changed_or_exact_noop(self):
        self.assertNotIn('BearyProfileAssetsStore.removeComment(',MCP)
        self.assertNotIn('BearyProfileAssetsStore.addComment(',MCP)
        for method,proposal,reply in [('add','proposed','"comment": commentDict(record)'),
                                      ('delete','record','"deleted": true')]:
            fn=MCP.partition('private static func '+method+'Comment(')[2].partition('\n    }')[0]
            self.ordered(fn,'-> ResultDict?', 'guard visibleEntry(',
                'guard scope.origin.stillAdmitted, let receipt = BearyProfileAssetsStore.commitMCPComment(',
                '.'+method+', expected: '+proposal+', accountId: accountId, clearTicket: scope.origin.localTicket,',
                'isAuthorized: { scope.origin.stillAdmitted\n                && visibleEntry(id: ',
                'switch receipt {','case .conflict:', 'return ', 'case .changed', '.unchanged',
                'if case .changed = receipt {\n                scope.didWrite?()',
                'kickProfileAssets(accountId: accountId)','return ["ok": true,',reply)
            self.assertEqual(fn.count('scope.didWrite?()'),1)
            self.assertEqual(fn.count('"ok": true'),1)
        self.ordered(fn,'commentId.hasPrefix("mcp-")','BearyProfileAssetsStore.completeExportSet(',
            'current.comments.filter { $0.uuid == commentId }','matches.count == 1, let record = matches.first',
            '["entry_id", "entryId"].allSatisfy({ payload[$0] == nil || string(payload, [$0]) == record.entryId })',
            'else { return notFound }','guard visibleEntry(id: record.entryId')
        self.ordered(MCP,'favoriteScope: commandScope) else { return }','favoriteScope.receiptScopeIsCurrent()',
                     'mayRecord: { didWrite || favoriteScope.origin.stillAdmitted }','executed = result',
                     'guard let result = executed else {')

    def test_comment_original_ticket_and_commit_admission(self):
        commit=PROFILE.partition('static func commitMCPComment(')[2].partition('static func applyMCPComment(')[0]
        self.ordered(commit,'withLocalMutation(clearTicket)', 'mutationLock.lock()', 'defer { mutationLock.unlock() }',
            'guard isAuthorized(), let current = completeExportSet(accountId: accountId) else { return nil }',
            'return applyMCPComment(action, expected: expected, current: current,','isAuthorized: isAuthorized, write:',
            'guard save(proposed, accountId: accountId, readTicket: clearTicket,',
            'mayCommit: isAuthorized) else { return false }','postChanged()',
            'confirms: { confirmsCommentMutationSave($0, accountId: accountId) }')
        for token in ('captureLocalMutation','activeCommentDeletions','ConfirmedCommentDeletion','await ','DispatchQueue'):
            self.assertNotIn(token,commit)
        save=PROFILE.partition('private static func save(_ set: BearyProfileAssetsSet')[2].partition('\n    }')[0]
        self.ordered(save,'withLocalMutation(readTicket)','guard BearyStoreSchema.mayWrite(',
                     'let data = BearyStoreSchema.encodeObject(set, encoder: JSONEncoder()) else { return false }',
                     'guard mayCommit(), BearyLocalClearDurableState.acceptsLocalMutation(readTicket)',
                     'guard mayCommit() else { return false }\n            cardWriteGeneration &+= 1\n            defaults.set(data, forKey: storeKey)',
                     'BearyAuxStoreGuard.saveDefaultsLastGood(data, forKey: storeKey)')

    def test_comment_readback_exact_rows_and_retry(self):
        apply=PROFILE.partition('static func applyMCPComment(')[2].partition('\n    }')[0]
        self.ordered(apply,'guard expected.uuid.hasPrefix("mcp-"), !expected.entryId.isEmpty',
            'current.comments.indices.filter { current.comments[$0].uuid == expected.uuid }',
            'guard matches.count <= 1 else { return .conflict }','case .add:',
            'guard !expected.deleted, expected.imageHash == nil, expected.anchor == nil',
            'retry.createdAt = existing.createdAt','guard existing == retry else { return .conflict }',
            'guard confirms(current), isAuthorized() else { return nil }','return .unchanged(existing)',
            'case .delete:', 'guard let index = matches.first else { return .conflict }',
            'let original = current.comments[index]','record = confirmedCommentTombstone(expected)',
            'if original.deleted {','guard original == record else { return .conflict }',
            'guard confirms(current), isAuthorized() else { return nil }','return .unchanged(original)',
            'guard original == expected else { return .conflict }','proposed.comments[index] = record',
            'guard isAuthorized(), write(proposed), confirms(proposed) else { return nil }','return .changed(record)')
        self.assertEqual(apply.count('return .changed('),1)
        self.ordered(PROFILE,'private static func confirmsCommentMutationSave(',
            'primary: defaults.data(forKey: storeKey)','lastGood: defaults.data(forKey: BearyAuxStoreGuard.lastGoodKey(forKey: storeKey))',
            'static func matchesCommentSave(', 'guard let bytes = primary, bytes == lastGood,',
            '!BearyStoreSchema.isNewerThanSupported(bytes)','JSONDecoder().decode(BearyProfileAssetsSet.self, from: bytes)',
            'return decoded == expected','private static func confirmedCommentTombstone(',
            'tombstone.deleted = true','tombstone.content = ""','tombstone.imageHash = nil','tombstone.anchor = nil')

    def test_mixed_and_snapshot_receipts_require_verified_writes(self):
        self.ordered(MCP,'return commitPlainUpdate(original: entry, updated: updated,',
            'guard exactEntryBaseline(current, original) else',
            'removeFromOtherDays: dateMoved, primaryVerifiedRows: { _ in scope.didWrite?() }',
            'guard BearyDiaryBookStore.assign(accountId: accountId, entryId: id, bookId: target,',
            'didWrite: { scope.didWrite?() }','if !committedFields.isEmpty || !uncertainFields.isEmpty {',
            'kickSync(accountId: accountId)','if case .changed = mutation { scope.didWrite?() }',
            'saveVerifiedConflictSnapshot(', 'didWrite: {','backedUp = true','scope.didWrite?()','mayCommit: {',
            'entry: updated,\n                    primaryVerifiedRows: { _ in scope.didWrite?() }')
        self.ordered(ENTRY,'guard saveDayToDirectory(dayKey: dayKey, entries: resolved,',
            'willWrite: primaryWriteAttempt) != nil else { return false }\n        }\n        primaryVerifiedRows?(resolved)',
            'static func writeVerifiedDayFile(', 'try write(intended, url)',
            'guard let actual = primaryDayBytes(at: url), actual == intended,',
            'BearyStoreSchema.decodeArrayForCompleteExport(Entry.self, from: actual,','return DayWriteReceipt(',
            'private static func saveDayToDirectory(', 'return writeVerifiedDayFile(entries: entries,',
            'static func upsertEntry(', 'guard saveDay(', 'primaryVerifiedRows: primaryVerifiedRows,',
            'static func saveVerifiedConflictSnapshot(', 'let before = strictConflictSnapshots(',
            'verifiedExisting: before, mayCommit: mayCommit)','let after = strictConflictSnapshots(',
            'let verified = after.contains { $0.entryId == entryId && $0.content == content && $0.title == title }',
            'guard verified else { return false }',
            'if !before.contains(where: { $0.content == content && $0.title == title }) { didWrite() }',
            'guard mayCommit() else { return false }')
        self.ordered(BOOKS,'static func saveState(', 'decoded == state else { return false }','static func assign(',
            'if state.assignments[entryId] == bookId, state.assignmentUpdatedAt[entryId] != nil { return true }',
            'guard saveState(accountId: accountId, state: state) else { return false }\n        didWrite()')

    def test_trash_receipts_distinguish_verified_cleanup_and_noop(self):
        self.ordered(MCP,'BearyTombstonePropagation.writeDeleteTombstone(',
            'guard ok else { return outcome }\n        scope.didWrite?()',
            'BearyTombstonePropagation.writeRestore(',
            'accountId: accountId, entry: entry, didWrite: { scope.didWrite?() })')
        self.ordered(ROUTING,'static func writeDeleteTombstone(', 'createBucketIfMissing: true, forceLocalSnapshot: true)',
            'guard trashed else { return false }', 'guard BearyEntrySyncStore.removeEntry(', 'static func writeRestore(',
            'if existing.contains(', 'return BearyTrashSyncStore.removeItem(accountId: accountId, entryId: entryId, didWrite: didWrite)',
            'guard BearyEntrySyncStore.upsertEntry(', 'guard BearyTrashSyncStore.removeItem(', 'return false','didWrite()')
        self.ordered(ENTRY,'private static func publishTrashFileAtomically(',
            'guard let published = loadAllFile(url: url),',
            'published.map({ $0.id }) == items.map({ $0.id }) else { return false }',
            'static func removeItem(accountId: Int, entryId: String, purgePeer: Bool? = nil, authorized: () -> Bool = { false }, didWrite:',
            'guard var items = rawPurgeItems(accountId: accountId)', 'guard authorized(), items.allSatisfy(',
            'guard items.count != beforeCount else { return true }',
            'guard publishTrashFileAtomically(accountId: accountId, items: items, authorized: { purgePeer == nil || authorized() }) else { return false }\n        didWrite()',
            'static func prependDeleted(', 'items.insert(item, at: 0)',
            'return publishTrashFileAtomically(accountId: accountId, items: items)')

    def test_renewal_notification_no_new_timer_or_key_deletion(self):
        observe=MCP.split('private var plusObservers:',1)[1].split('// MARK: - 退役标记',1)[0]
        self.assertIn('self.stop(userId: accountId)',observe)
        self.assertIn('BearyMCPCommandSync.shared.stopPolling(userId: userId)',MCP)
        self.assertIn('.bearyPlusStatusChanged, BearyRevenueCat.entitlementSnapshotDidUpdateNotification',observe)
        self.assertIn('applicationState == .active',observe)
        self.assertIn('self.kick(userId: accountId)',observe)
        self.assertNotIn('Timer',observe)
        self.assertNotIn('invalidate(accountId:',observe)
if __name__=='__main__': unittest.main()
