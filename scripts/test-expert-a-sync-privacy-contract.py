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
    def test_shared_set_covers_live_trash_and_purge_fail_closed(self):
        body = section(BOOKMARK, 'static func syncExcludedEntryIds',
                       'func runAttachmentLeg')
        # 活篇＋回收站＋purge 集三源都在，任一读不出回 nil。
        self.assertIn('BearyTombstoneStore.ids(.purge', body)
        self.assertIn('loadReadableEntries', body)
        self.assertIn('BearyTrashSyncStore', body)
        self.assertIn('loadAll(accountId: accountId) else { return nil }', body)
        self.assertIn('hasUnreadableLocalArchive', body)
        self.assertIn('where !entry.isSyncable', body)
        self.assertIn('where !item.isSyncable', body)

    def test_old_attachment_only_name_gone(self):
        for text in (BOOKMARK, PROFILE, TRANSPORT, BOOK):
            self.assertNotIn('attachmentExcludedEntryIds', text)

    def test_comment_leg_uses_shared_set_fail_closed(self):
        body = section(PROFILE, 'static func syncSet(accountId: Int)',
                       'static func filteringComments')
        self.assertIn('BearyEntrySync.syncExcludedEntryIds(accountId: accountId)', body)
        self.assertIn('result.comments = []', body)
        self.assertNotIn('deviceOnlyIds', body)
        self.assertNotIn('loadEntries(accountId: accountId, byIds:', body)

    def test_bookmark_leg_uses_shared_set_fail_closed(self):
        body = section(TRANSPORT, 'static func syncRecordsIfReadable',
                       'private enum MergeCommit')
        self.assertIn('BearyEntrySync.syncExcludedEntryIds(accountId: accountId) else { return nil }', body)
        self.assertNotIn('deviceOnlyIds', body)
        self.assertNotIn('loadEntries(accountId: accountId, byIds:', body)

    def test_book_snapshot_and_push_use_shared_set_fail_closed(self):
        snapshot = section(BOOK, 'func localSnapshot(accountId: Int)',
                           'func serveExchange')
        self.assertIn('BearyEntrySync.syncExcludedEntryIds(', snapshot)
        self.assertIn('else { return nil }', snapshot)
        push = section(BOOK, 'private func pushAssignments',
                       'private func pushAssignmentList')
        self.assertIn('BearyEntrySync.syncExcludedEntryIds(', push)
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
        self.assertIn('BearyMCPPersistentKeys.inboxLandFailuresPrefix', MCP)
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
