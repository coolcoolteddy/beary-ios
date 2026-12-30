#!/usr/bin/env python3
"""专家 A 组（2026-12-30）08-1/08-2 契约。

08-1：只留本机篇进回收站后，评论/收藏/日记本指派不得外发——
四腿（附件/评论/收藏/指派，含服务端指派推送）共用一处排除集
（活篇＋回收站＋purge 集，读不出 fail-closed），不许逐腿只查活篇。
08-2：清本机/注销必须清 MCP 全部持久账本——键前缀只许登记在
BearyMCPPersistentKeys，两处清除都遍历登记处；新增 beary.mcp.
字面量未登记即红。

只读源码断言接线，无网络、无日记文件。
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1] / 'ios/App/App'


def read(name):
    return (ROOT / name).read_text()


def section(text, start, end):
    return text.split(start, 1)[1].split(end, 1)[0]


BOOKMARK = read('BearyEntrySyncBookmark.swift')
PROFILE = read('BearyProfileAssetsSync.swift')
TRANSPORT = read('BearySyncTransport.swift')
BOOK = read('BearyBookSync.swift')
MCP = read('BearyMCPInboxSync.swift')
DELETE = read('BearySettingsViewControllerDelete.swift')


class SharedExclusionSet(unittest.TestCase):
    def test_final_lan_handoff(self):
        outgoing = read('BearyLANSyncTransport.swift')
        for op, count in [('Bookmarks', 1), ('Books', 1), ('Attachments', 2), ('ProfileAssets', 2)]:
            self.assertEqual(outgoing.count(f'sendRequest(op: Self.opSync{op}, submission: ticket,'), count)
        incoming = read('BearyLANSyncIncoming.swift')
        self.assertIn('response.submission = request.submission', incoming)
        self.assertIn('source?.submitExport(send, retirement: retirement, onBusy: busy)', incoming)
        self.assertIn('peer.isCurrentLANPeer()', incoming)
        self.assertIn('profile: op == Self.opFetchProfileAsset', incoming)
        connection = read('BearyLANConnection.swift')
        self.assertIn('admission: message.submission', connection)
        self.assertLess(connection.index('BearyLANFrameCodec.encode(frame)'), connection.index('admission.attempt(submit, { busy = true })'))
        media = read('BearyLANSyncMedia.swift')
        self.assertIn('bytes: chunk, admission: submission', media)
        self.assertIn('sendPartSync(submission: submission', media)

    def test_cloud_legacy_and_retry(self):
        ck = read('BearyCloudKitSync.swift')
        self.assertNotIn('profile-part-v1', ck)
        self.assertIn('let plan = source.legacyExchange(remote: resolved, proof: proof)', ck)
        self.assertIn('guard let merged = plan.outgoing else {', ck)
        self.assertIn('source.avatarChange(over: resolved)', ck)
        self.assertIn('originalPermit.owner.current(self), originalPermit.proof.current', ck)
        self.assertIn('avatarCurrent(), !dependentSaves', ck)
        self.assertIn('try await recoverAvatarIfNeeded(owner)', ck)
        self.assertIn('self.avatarPermit = nil', ck)
        self.assertIn('avatarMirror = restoredMirrors["profileAssets"]?', ck)
        self.assertIn('Set(record.allKeys()).isSubset(of: fields)', read('BearyCloudKitMapping.swift'))
        self.assertIn('set.legacyExchange(remote: remote, proof: proof).outgoing == set', ck)
        self.assertIn('recordName: profileAssetsRecordName', read('BearyCloudKitMapping.swift'))
        self.assertIn('if !sent { attempt.reject() }', read('BearyLANSyncMedia.swift'))
        self.assertIn('completion(isCurrent() && persist() && isCurrent())', BOOK)
        self.assertIn('withdrawnSaves.insert(id)', ck)
        self.assertIn('syncEngine.state.remove(pendingRecordZoneChanges: blocked)', ck)
        self.assertIn('!withdrawnSaves.contains(id)', ck)
        self.assertIn('guard !ready.isEmpty || !active.isEmpty', ck)
        self.assertIn('if merged != legacy || needsAvatarAsset', ck)
        self.assertIn('hasDeferredProfileComments', read('BearyEntrySyncProfileAssets.swift'))
        self.assertNotIn('diaryAdmission(', BOOK.split('private func pushAssignmentList(', 1)[1])


    def test_shared_set_covers_live_trash_and_purge_fail_closed(self):
        body = section(BOOKMARK, 'static func syncExcludedEntryIds',
                       'func runAttachmentLeg')
        # 活篇＋回收站＋purge 集三源都在，任一读不出回 nil。
        store = section(read('BearyEntrySyncStore.swift'), 'static func strictSyncOwners', 'private static func strictReceiptEntries')
        for token in ('loadStrictLocalCompletionMarker', 'allowMissing: false', 'rows.count == marker.entryCount',
                      'Set(rows.compactMap { $0.id }).count == rows.count'):
            self.assertIn(token, store)
        for evidence in ('strictBackupVoiceTombstones', '$0.value == .purge',
                         'strictSyncOwners',
                         'completeExportItems',
                         '!entry.isSyncable', '!item.isSyncable', 'owners.subtracting(deny)',
                         'case nil: return false', 'RowSnapshot.capture()', 'proof.current'):
            self.assertIn(evidence, body)
        self.assertNotIn('loadReadableEntries', body)

    def test_retry_and_media_boundaries(self):
        ck = read('BearyCloudKitSync.swift')
        batch = section(ck, 'private func admitsQueuedSave', 'enum BearyCloudBatchBoundary')
        for kind in ('bookmark', 'comment', 'assignment', 'attachment'):
            self.assertIn('permits(.' + kind, batch)
        self.assertIn('default: return false', batch)
        self.assertGreaterEqual(batch.count('admission?.current == true'), 2)
        self.assertIn('peer.isCurrentLANPeer(), proof.current else { return nil }', read('BearyLANSyncIncoming.swift'))
        self.assertIn('liveCommentImageHashes.contains(hash)', read('BearyLANSyncIncoming.swift'))
        self.assertIn('permits(.assignment, entryId)', BOOK)
        self.assertIn('permits(.bookmark, $0.entryId)', TRANSPORT)
        self.assertIn('permits(.comment, $0.entryId)', PROFILE)

    def test_old_attachment_only_name_gone(self):
        for text in (BOOKMARK, PROFILE, TRANSPORT, BOOK):
            self.assertNotIn('attachmentExcludedEntryIds', text)

    def test_comment_leg_uses_shared_set_fail_closed(self):
        body = section(PROFILE, 'static func syncSet(accountId: Int)',
                       'static func filteringComments')
        self.assertIn('BearyEntrySync.diaryAdmission(accountId: accountId)', body)
        self.assertIn('result.comments = []', body)
        self.assertNotIn('deviceOnlyIds', body)
        self.assertNotIn('loadEntries(accountId: accountId, byIds:', body)

    def test_bookmark_leg_uses_shared_set_fail_closed(self):
        body = section(TRANSPORT, 'static func syncRecordsIfReadable',
                       'private enum MergeCommit')
        self.assertIn('BearyEntrySync.diaryAdmission(accountId: accountId) else { return nil }', body)
        self.assertNotIn('deviceOnlyIds', body)
        self.assertNotIn('loadEntries(accountId: accountId, byIds:', body)

    def test_book_snapshot_and_push_use_shared_set_fail_closed(self):
        snapshot = section(BOOK, 'func localSnapshot(accountId: Int)',
                           'func serveExchange')
        self.assertIn('BearyEntrySync.diaryAdmission(', snapshot)
        self.assertIn('else { return nil }', snapshot)
        push = section(BOOK, 'private func pushAssignments',
                       'private func pushAssignmentList')
        self.assertIn('BearyEntrySync.diaryAdmission(', push)
        self.assertIn('completion(false)', push)
        self.assertNotIn('deviceOnlyIds', BOOK)
        self.assertNotIn('localEntries(accountId: accountId)', snapshot)
        self.assertNotIn('localEntries(accountId: accountId)', push)


class MCPPersistentKeysCleared(unittest.TestCase):
    def test_every_mcp_key_literal_is_registered(self):
        literals = set(re.findall(r'"(beary\.mcp\.[^"]*)"', MCP))
        registry = section(MCP, 'enum BearyMCPPersistentKeys',
                           '/// One immutable origin per kick.')
        registered = set(re.findall(r'"(beary\.mcp\.[^"]*)"', registry))
        self.assertEqual(literals, registered)
        self.assertEqual(registered, {
            'beary.mcp.executed.',
            'beary.mcp.inboxDeadLetters.',
            'beary.mcp.inboxLandFailures.',
        })

    def test_key_builders_use_registry_prefixes(self):
        self.assertIn('BearyMCPPersistentKeys.inboxDeadLettersPrefix', MCP)
        # #4678 retired the writer. Keep old values in both cleanup paths.
        self.assertIn('inboxDeadLettersPrefix, inboxLandFailuresPrefix', MCP)
        self.assertIn('BearyMCPCommandSync.submitIfDeletionCurrent', MCP)
        self.assertNotIn('func landFailureKey(', MCP)
        self.assertIn('BearyMCPPersistentKeys.executedPrefix', MCP)

    def test_account_deletion_clears_all_registered(self):
        body = section(MCP, 'static func clearExecutedForDeletedAccount',
                       'private static func executedKey')
        self.assertIn('for prefix in BearyMCPPersistentKeys.allPrefixes', body)
        self.assertIn('removeObject(forKey: prefix +', body)

    def test_local_clear_clears_all_registered(self):
        self.assertIn(
            'BearyMCPPersistentKeys.allPrefixes.contains(where: { key.hasPrefix($0) })',
            DELETE)
        self.assertNotIn('"beary.mcp.', DELETE)


if __name__ == '__main__':
    unittest.main()
