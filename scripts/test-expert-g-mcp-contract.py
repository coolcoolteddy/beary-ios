#!/usr/bin/env python3
"""专家 G 组 28 MCP 三条契约：发送/写边界复核、队列毒丸隔离、密钥剪贴板过期。

只读源码断言关键守卫存在且顺序正确，无网络、无日记文件。
"""
from pathlib import Path
import unittest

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
        self.assertIn('resultEntriesStillVisible(result, accountId: userId)', post)
        self.assertLess(post.index('resultEntriesStillVisible'),
                        post.index('mcpCommandResult'))
        self.assertIn('!BearyMCPCommandExecutor.isFavoriteUpdate(type: command.type', post)
        self.assertIn('!BearyMCPCommandExecutor.isSnapshotCommand(type: command.type)', post)
        guard = section(post, 'resultEntriesStillVisible', 'mcpCommandResult')
        self.assertIn('"error": "not_found"', guard)

    def test_result_ids_cover_entry_entries_and_comments(self):
        check = section(MCP, 'static func resultEntriesStillVisible',
                        'private static func favoriteEntry')
        for token in ('result["entry"]', 'result["entries"]',
                      'result["comment"]', 'result["comments"]',
                      'visibleEntries(accountId: accountId)',
                      'ids.allSatisfy'):
            self.assertIn(token, check)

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

    def test_inbox_dead_letter_and_ack_skip(self):
        land = section(MCP, 'private func land(_ items:',
                       '// MARK: - 存量扫入与退役')
        self.assertIn('recordDeadLetter(accountId: origin.accountId', land)
        self.assertIn('inboxFingerprint(entry)', land)
        self.assertIn('noteLandFailure(accountId: origin.accountId, entryId: entryId) >= 3', land)
        self.assertIn('deadSkipped += 1', land)
        drain = section(MCP, 'private func drainInbox(',
                        'private func land(_ items:')
        self.assertIn('landed.deadSkipped == entries.count', drain)
        self.assertIn('sweepLegacyIfNeeded(origin: origin, landedAny: landedAny)', drain)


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


if __name__ == '__main__':
    unittest.main()
