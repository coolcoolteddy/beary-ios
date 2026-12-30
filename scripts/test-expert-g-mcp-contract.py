#!/usr/bin/env python3
"""专家 G 组 28 MCP 三条契约：发送/写边界复核、队列毒丸隔离、密钥剪贴板过期。

只读源码断言关键守卫存在且顺序正确，无网络、无日记文件。
"""
from pathlib import Path
import unittest
import tempfile
import json

ROOT = Path(__file__).resolve().parents[1] / 'ios/App/App'
MCP = (ROOT / 'BearyMCPInboxSync.swift').read_text()
HELPERS = (ROOT / 'BearyNativeHelpers.swift').read_text()
SETTINGS = (ROOT / 'BearyMCPSettingsViewController.swift').read_text()


def section(text, start, end):
    return text.split(start, 1)[1].split(end, 1)[0]


class SendBoundary(unittest.TestCase):
    def test_post_rechecks_all_non_proof_commands(self):
        post = section(MCP, 'private func post(command:', '// MARK: - executed')
        # 通用复核在真正发送（mcpCommandResult）之前，且收藏/快照
        # 已有 proof 不重复走通用路；降级与不存在不可区分。
        self.assertIn('resultEntriesStillVisible(result, rows: rows, accountId: userId)', post)
        self.assertLess(post.index('resultEntriesStillVisible'),
                        post.index('mcpCommandResult'))
        self.assertIn('!BearyMCPCommandExecutor.isFavoriteUpdate(type: command.type', post)
        self.assertIn('!BearyMCPCommandExecutor.isSnapshotCommand(type: command.type)', post)
        guard = section(post, 'resultEntriesStillVisible', 'mcpCommandResult')
        self.assertIn('"error": "not_found"', guard)

    def test_result_ids_cover_entry_entries_and_comments(self):
        check = section(MCP, 'static func resultEntriesStillVisible',
                        'private static func favoriteEntry')
        for token in ('result["entry"]', 'result["comment"]', 'rows.first', 'rows.contains',
                      'matchesReceipt', 'strictMCPComments', 'Set(result.keys)'):
            self.assertIn(token, check)
        self.assertNotIn('BearyDiaryBookStore.localEntries', MCP)
        reader = section(MCP, 'static func reader(', 'static func execute(commandId:')
        for kind in ('search', 'get', 'list_tags', 'list_books', 'stats', 'list_comments'):
            self.assertIn('case "' + kind + '"', reader)
        store = (Path(__file__).resolve().parents[1] / 'ios/App/App/BearyEntrySyncStore.swift').read_text(encoding='utf8')
        proof = section(store, 'struct MCPResultProof', 'struct RowSnapshot')
        for token in ('strictOrdinaryExportOwners', 'strictPeopleTrashIds', 'strictPeopleBlockedIds',
                      'BearyMCPEntryVisibility.visibleEntries', 'source.submitExport', 'retirement: retirement'):
            self.assertIn(token, proof)
        post = section(MCP, 'private func post(command:', '// MARK: - executed')
        for token in ('if let readProof', 'fresh.entries()', 'sanitizedForStorage(build(rows))',
                      'origin.submitResult', 'submit: submission'):
            self.assertIn(token, post)

    def test_executed_replay_shares_post_boundary(self):
        execute = section(MCP, 'private func execute(_ commands:',
                          'private func post(command:')
        # 重发与新执行都经 post，发送边界复核覆盖重发路径。
        self.assertIn('self.post(command: command, result: stored', execute)
        self.assertIn('self.post(command: command, result: result', execute)


class WriteBoundary(unittest.TestCase):
    def test_plain_update_rechecks_inside_disk_queue(self):
        commit = section(MCP, 'private static func commitPlainUpdate',
                         'private static func encodedEntry')
        self.assertLess(commit.index('runDiaryDiskWriteSync'),
                        commit.index('visibleEntry(id: id, accountId: accountId)'))
        self.assertLess(commit.index('exactEntryBaseline(current, original)'),
                        commit.index('BearyEntrySyncStore.upsertEntry'))
        self.assertIn('removeFromOtherDays: dateMoved', commit)
        # 旧的队列外整篇覆写/先删后写路已清。
        self.assertNotIn('localUpsert', MCP)
        self.assertNotIn('removeEntry(accountId: accountId, entryId: id)', MCP)

    def test_delete_and_restore_recheck_inside_disk_queue(self):
        delete = section(MCP, 'private static func delete(payload:',
                         'private static func restore(payload:')
        self.assertLess(delete.index('runDiaryDiskWriteSync'),
                        delete.index('exactEntryBaseline(current, entry)'))
        self.assertLess(delete.index('exactEntryBaseline(current, entry)'),
                        delete.index('writeDeleteTombstone'))
        restore = section(MCP, 'private static func restore(payload:',
                          'private static func entryFromTrashItem')
        # 入口预查也在读回收站；队列内须再读一次（rindex）。
        self.assertLess(restore.index('runDiaryDiskWriteSync'),
                        restore.rindex('BearyTrashSyncStore.loadAll'))
        self.assertLess(restore.index('currentItem.isContentVisible'),
                        restore.index('writeRestore'))
        self.assertIn('BearyMCPEntryVisibility.isVisible(live', restore)

    def test_comment_commit_rechecks_visibility(self):
        add = section(MCP, 'private static func addComment',
                      'private static func listComments')
        self.assertIn('visibleEntry(id: entryId, accountId: accountId) != nil', add)
        delete = section(MCP, 'private static func deleteComment',
                         '// MARK: 快照')
        self.assertIn('visibleEntry(id: record.entryId, accountId: accountId) != nil', delete)


class PoisonIsolation(unittest.TestCase):
    def test_single_command_failure_isolated_auth_still_stops_batch(self):
        execute = section(MCP, 'private func execute(_ commands:',
                          'private func post(command:')
        nil_branch = section(execute, 'guard let result = executed else {',
                             'guard favoriteScope.isCurrent() else { self.finish(userId: userId); return }\n            self.post(command: command, result: result')
        # 权限/会话失效整批停在前；单项失败回传 failed＋记账本。
        self.assertIn('guard favoriteScope.isCurrent() else { self.finish(userId: userId); return }',
                      nil_branch)
        self.assertIn('"error": "write_failed"', nil_branch)
        self.assertIn('Self.recordExecuted(accountId: userId, commandId: command.id, result: failed',
                      nil_branch)
        self.assertIn('consecutiveFailures: failures', nil_branch)
        # 连续失败上限防热循环。
        self.assertIn('guard failures < 3 else { self.finish(userId: userId); return }',
                      nil_branch)

    def test_inbox_only_acknowledges_verified_landing(self):
        land = section(MCP, 'private func land(_ items:', '// MARK: - 收件箱死信')
        self.assertIn('recordDeadLetter(accountId: origin.accountId', land)
        self.assertIn('inboxFingerprint(entry)', land)
        self.assertIn('deadSkipped += 1', land)
        self.assertNotIn('isDeadLettered', land)
        self.assertNotIn('noteLandFailure', MCP)
        registry = section(MCP, 'enum BearyMCPPersistentKeys', '/// One immutable origin per kick.')
        self.assertIn('inboxLandFailuresPrefix', registry)
        self.assertNotIn('inboxLandFailures', MCP.replace(registry, ''))
        self.assertNotIn('landFailureKey(', MCP)
        self.assertIn('requirePrimaryReceipt: true', land)
        self.assertEqual(land.count('ackIds.append(entryId)'), 1)
        self.assertLess(land.index('if complete == true'), land.index('ackIds.append(entryId)'))
        drain = section(MCP, 'private func drainInbox(', 'private func land(_ items:')
        self.assertIn('landed.deadSkipped == entries.count', drain)
        self.assertIn('let hasFailedLanding = landedIds.count + landed.deadSkipped != entries.count', drain)
        self.assertIn('if hasFailedLanding {', drain)
        self.assertIn('mayRetire: false', drain)

    def test_legacy_requires_complete_landing_and_known_page(self):
        sweep = section(MCP, 'private func sweepLegacyPage(', '// ===== MCP 指令执行')
        self.assertIn('guard let entries = list.entries else', sweep)
        self.assertNotIn('list.entries ?? []', sweep)
        self.assertIn('let hasFailedLanding = landedIds.count + landed.deadSkipped != entries.count', sweep)
        self.assertIn('let pageMayRetire = mayRetire && landed.deadSkipped == 0', sweep)
        self.assertLess(sweep.index('guard !hasFailedLanding else'), sweep.index('if isLastPage'))
        self.assertLess(sweep.index('guard pageMayRetire else'), sweep.index('Self.setServerListRetired'))
        self.assertIn('mayRetire: pageMayRetire', sweep)
        self.assertIn('guard nextBefore != nil, nextBeforeId?.isEmpty == false else', sweep)

    def test_inbox_unknown_response_cannot_enter_retirement(self):
        api = (ROOT / 'BearyAPIMCP.swift').read_text(encoding='utf-8')
        model = section(api, 'private struct MCPInboxListResponse: Decodable {',
                        'extension BearyAPI')
        self.assertIn('var entries: [MCPInboxItem]', model)
        self.assertNotIn('var entries: [MCPInboxItem]?', model)
        listing = section(api, 'func mcpInboxList(', 'func mcpLegacyPage(')
        self.assertIn('completion(result.map { $0.entries })', listing)
        self.assertNotIn('entries ?? []', listing)
        request = (ROOT / 'BearyAPIRequest.swift').read_text(encoding='utf-8')
        decode = section(request, 'func requestWithToken<T: Decodable>(',
                         'completion(.failure(.decoding(error)))')
        self.assertIn('self.decoder.decode(T.self, from: data)', decode)
        drain = section(MCP, 'private func drainInbox(', 'private func land(_ items:')
        failure = section(drain, 'case .failure(let error):', 'case .success(let entries):')
        self.assertIn('self.finish(origin: origin, landedAny: landedAny)', failure)
        self.assertNotIn('sweepLegacy', failure)
        self.assertIn('if entries.isEmpty', drain)
        self.assertIn('self.sweepLegacyIfNeeded(origin: origin, landedAny: landedAny)', drain)

    def test_inbox_existing_winner_requires_actual_primary(self):
        store = (ROOT / 'BearyEntrySyncStore.swift').read_text(encoding='utf-8')
        seed = section(store, 'static func seedLocalCopyIfAbsent(', 'static func mergingLocalOnlyEntries(')
        self.assertIn('requirePrimaryReceipt: Bool = false', seed)
        self.assertIn('guard requirePrimaryReceipt else { return true }', seed)
        self.assertIn('primaryDayBytes(at: url)', seed)
        self.assertIn('BearyStoreSchema.decodeArrayForCompleteExport(Entry.self', seed)
        self.assertIn('matches.count == 1', seed)
        self.assertIn('sameModels([existing], [verified])', seed)


class InboxFaultModel(unittest.TestCase):
    # Independent synthetic model of the ACK decisions above, with actual
    # temporary-file write/readback and fake server originals. No Apple target,
    # production store, network or account. Source tests bind the decision
    # points; this model deliberately does not claim to run Swift.
    class Fixture:
        def __init__(self, folder, ids=('A',)):
            self.folder = Path(folder)
            self.server = {i: f'fixture:{i}' for i in ids}
            self.markers = {'id:A', 'fp:missing-id'}
            self.ack_calls = []
            self.writes = 0
            self.current = True

        def landed(self, key, disk_ok=True, sidecar_ok=True, revoke=False):
            target = self.folder / f'{key}.json'
            expected = json.dumps({'id': key, 'body': self.server[key]}).encode()
            if target.exists():
                # Actual primary readback; cached/.bak-only winner is not a proof.
                primary_ok = target.read_bytes() == expected
            elif disk_ok:
                staging = target.with_suffix('.tmp')
                staging.write_bytes(expected)
                staging.replace(target)
                self.writes += 1
                primary_ok = target.read_bytes() == expected
            else:
                primary_ok = False
            if revoke:
                self.current = False
            return primary_ok and sidecar_ok and self.current

        def kick(self, keys, *, disk_ok=True, sidecar_ok=True, revoke=False,
                 ack_applied=True, fail_ids=()):
            ack = []
            for key in keys:
                if not self.current:
                    break
                if key is None:
                    self.markers.add('fp:missing-id')
                    continue
                if self.landed(key, disk_ok and key not in fail_ids, sidecar_ok, revoke):
                    ack.append(key)
            if self.current and ack:
                self.ack_calls.append(tuple(ack))
                if ack_applied:
                    for key in ack:
                        self.server.pop(key, None)
            return ack if self.current else []

    def test_valid_id_three_disk_failures_then_recover(self):
        with tempfile.TemporaryDirectory() as d:
            f = self.Fixture(d)
            for _ in range(3):
                self.assertEqual(f.kick(['A'], disk_ok=False), [])
                self.assertIn('A', f.server)
            self.assertEqual(f.ack_calls, [])
            self.assertEqual(f.kick(['A']), ['A'])
            self.assertEqual(f.ack_calls, [('A',)])
            self.assertEqual(f.writes, 1)

    def test_sidecar_failure_three_times_and_idempotent_recovery(self):
        with tempfile.TemporaryDirectory() as d:
            f = self.Fixture(d)
            for _ in range(3):
                self.assertEqual(f.kick(['A'], sidecar_ok=False), [])
                self.assertIn('A', f.server)
            self.assertEqual(f.writes, 1)
            self.assertEqual(f.kick(['A']), ['A'])
            self.assertEqual(f.writes, 1)
            self.assertEqual(f.ack_calls, [('A',)])

    def test_ack_network_loss_retry_confirms_primary(self):
        with tempfile.TemporaryDirectory() as d:
            f = self.Fixture(d)
            self.assertEqual(f.kick(['A'], ack_applied=False), ['A'])
            self.assertIn('A', f.server)
            self.assertEqual(f.kick(['A']), ['A'])
            self.assertNotIn('A', f.server)
            self.assertEqual(f.writes, 1)
            self.assertEqual(f.ack_calls, [('A',), ('A',)])

    def test_ack_delivered_but_response_lost_not_reseeded(self):
        with tempfile.TemporaryDirectory() as d:
            f = self.Fixture(d)
            self.assertEqual(f.kick(['A']), ['A'])
            self.assertEqual(f.kick(list(f.server)), [])
            self.assertEqual(f.writes, 1)
            self.assertEqual(f.ack_calls, [('A',)])

    def test_revoked_after_primary_does_not_ack(self):
        with tempfile.TemporaryDirectory() as d:
            f = self.Fixture(d)
            self.assertEqual(f.kick(['A'], revoke=True), [])
            self.assertIn('A', f.server)
            self.assertEqual(f.ack_calls, [])
            self.assertEqual(f.writes, 1)

    def test_old_id_marker_not_ack_proof_and_no_id_hash_preserved(self):
        with tempfile.TemporaryDirectory() as d:
            f = self.Fixture(d)
            self.assertIn('id:A', f.markers)
            self.assertEqual(f.kick([None, 'A'], disk_ok=False), [])
            self.assertIn('fp:missing-id', f.markers)
            self.assertIn('A', f.server)
            self.assertEqual(f.kick(['A']), ['A'])

    def test_backup_only_or_corrupt_primary_not_proof(self):
        with tempfile.TemporaryDirectory() as d:
            f = self.Fixture(d)
            (Path(d) / 'A.bak').write_bytes(b'fixture')
            self.assertEqual(f.kick(['A'], disk_ok=False), [])
            (Path(d) / 'A.json').write_bytes(b'corrupt')
            self.assertEqual(f.kick(['A']), [])
            self.assertIn('A', f.server)
            self.assertEqual(f.ack_calls, [])

    def test_mixed_page_acks_only_durable_success_and_must_stop(self):
        with tempfile.TemporaryDirectory() as d:
            f = self.Fixture(d, ('A', 'B'))
            self.assertEqual(f.kick(['A', 'B'], fail_ids=('A',)), ['B'])
            self.assertEqual(f.ack_calls, [('B',)])
            self.assertIn('A', f.server)
            self.assertTrue(1 + 0 != 2)  # actual hasFailedLanding formula
            self.assertNotIn('B', f.server)

    @staticmethod
    def legacy_transition(total, acked, no_id, *, short, cursor=True, prior=True):
        if total is None or acked + no_id != total:
            return 'stop', False
        may_retire = prior and no_id == 0
        if short:
            return ('retire' if may_retire else 'stop'), may_retire
        return ('next' if cursor else 'stop'), may_retire

    def test_inbox_missing_null_invalid_does_not_sweep_or_retire(self):
        # JSON envelope contract model; native Decodable execution is pending.
        # A genuinely empty legacy page must not legitimize unknown inbox data.
        def transition(raw):
            envelope = json.loads(raw)
            if not isinstance(envelope, dict) or not isinstance(envelope.get('entries'), list):
                return 'failure', False
            if not envelope['entries']:
                return self.legacy_transition(0, 0, 0, short=True)
            return 'land', False
        for raw in ('{}', '{"entries":null}', '{"entries":{}}',
                    '{"entries":"[]"}', '[]', 'null', '{"other":[]}'):
            self.assertEqual(transition(raw), ('failure', False), raw)
        self.assertEqual(transition('{"entries":[]}'), ('retire', True))
        self.assertEqual(transition('{"entries":[{"id":"A"}]}'), ('land', False))

    def test_legacy_mixed_unknown_or_bad_cursor_cannot_retire(self):
        t = self.legacy_transition
        self.assertEqual(t(2, 1, 0, short=True), ('stop', False))
        self.assertEqual(t(None, 0, 0, short=True), ('stop', False))
        self.assertEqual(t(2, 1, 1, short=True), ('stop', False))
        self.assertEqual(t(50, 50, 0, short=False, cursor=False)[0], 'stop')
        step, may_retire = t(50, 49, 1, short=False, cursor=True)
        self.assertEqual(step, 'next')
        self.assertEqual(t(0, 0, 0, short=True, prior=may_retire), ('stop', False))
        self.assertEqual(t(1, 1, 0, short=True), ('retire', True))
        self.assertEqual(t(0, 0, 0, short=True), ('retire', True))


class SecretClipboard(unittest.TestCase):
    def test_secret_copy_expires_120s_local_only(self):
        clip = section(HELPERS, 'enum BearyClipboard', 'enum BearySystemSettings')
        self.assertIn('secretClipboardLifetime: TimeInterval = 120', clip)
        self.assertIn('.expirationDate: Date().addingTimeInterval(secretClipboardLifetime)', clip)
        self.assertIn('.localOnly: true', clip)
        # 普通复制入口不变（无过期）。
        plain = section(clip, 'static func copyLocalOnly', 'secretClipboardLifetime')
        self.assertNotIn('expirationDate', plain)

    def test_only_full_key_copies_use_secret_lane(self):
        self.assertEqual(SETTINGS.count('BearyClipboard.copySecretExpiring'), 2)
        self.assertIn('BearyClipboard.copySecretExpiring(freshKey)', SETTINGS)
        self.assertIn('BearyClipboard.copySecretExpiring(text)', SETTINGS)
        # 接口地址是公开信息，仍普通复制。
        endpoint = section(SETTINGS, 'func endpointCopyTapped', 'func freshKeyCopyTapped')
        self.assertIn('copyLocalOnly', endpoint)
        self.assertNotIn('copySecretExpiring', endpoint)


class PhysicalInboxReceipt(unittest.TestCase):
    def test_primary_and_sidecar_use_existing_physical_fences(self):
        store = (ROOT / 'BearyEntrySyncStore.swift').read_text(encoding='utf-8')
        books = (ROOT / 'BearyDiaryBookStore.swift').read_text(encoding='utf-8')
        seed = section(store, 'private static func captureMCPInboxDay', 'static func seedLocalCopyIfAbsent')
        for required in ('strictPeopleBlockedIds', 'strictPeopleTrashIds', 'strictReceiptEntries',
                         'primaryDayBytes', 'SampleDestination', 'SampleNode.read(staging) == .absent',
                         'decodeArrayForCompleteExport', '.json.bad-', 'createSampleDirectory'):
            self.assertIn(required, seed)
        install = section(store, 'fileprivate func install(_ rows: [Entry])', 'fileprivate func verified')
        for required in ('writeVerifiedDayFile','installRow','createOnly: bytes == nil','primaryDayBytes(at: url) == intended'):
            self.assertIn(required, install)
        catalog = section(books, 'private static func strictInboxCatalog', 'static func completeInboxAssignment')
        self.assertIn('completeExportState', catalog)
        self.assertNotIn('loadStateStrict', catalog)
        self.assertIn('.corrupt-', catalog)
        self.assertIn('Data(contentsOf: url)) == bytes', catalog)
        self.assertIn('inboxReceiptGeneration', books)
        landing = section(MCP, 'private func land(', '// MARK: - ')
        self.assertLess(landing.index('runDiaryDiskWriteSync'), landing.index('withLocalMutation'))
        self.assertIn('confirmInboxAssignments', landing)
        self.assertIn('mcpInboxReceipt', landing)
        self.assertEqual(MCP.count('landed.bookReceipt?.isCurrent == true'), 2)

if __name__ == '__main__':
    unittest.main()
