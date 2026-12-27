#!/usr/bin/env python3
"""Real SQLite C VFS checks plus source contracts; no diary data."""
import ctypes as c
import ctypes.util
import os
from pathlib import Path
import tempfile
import subprocess
import sys
import sqlite3
import unittest

lib = c.CDLL(ctypes.util.find_library('sqlite3'))
lib.sqlite3_open_v2.argtypes = [c.c_char_p, c.POINTER(c.c_void_p), c.c_int, c.c_void_p]
lib.sqlite3_exec.argtypes = [c.c_void_p, c.c_char_p, c.c_void_p, c.c_void_p, c.c_void_p]
lib.sqlite3_file_control.argtypes = [c.c_void_p, c.c_char_p, c.c_int, c.c_void_p]
lib.sqlite3_close.argtypes = [c.c_void_p]
flags = 2 | 4 | 0x01000000
source = (Path(__file__).resolve().parents[1] / 'ios/App/App/BearyMineSearchIndex.swift').read_text()


class InodeContract(unittest.TestCase):
    def open(self, path):
        handle = c.c_void_p()
        rc = lib.sqlite3_open_v2(os.fsencode(path), c.byref(handle), flags, None)
        if handle.value:
            self.addCleanup(lib.sqlite3_close, handle)
        return rc, handle

    def moved(self, handle):
        value = c.c_int(-1)
        self.assertEqual(lib.sqlite3_file_control(handle, b'main', 20, c.byref(value)), 0)
        return value.value

    def test_actual_vfs_unlink_and_replacement(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'fixture.db'
            rc, old = self.open(path)
            self.assertEqual(rc, 0)
            self.assertEqual(lib.sqlite3_exec(old, b'CREATE TABLE fictional(x)', None,None,None), 0)
            inode = path.stat().st_ino
            self.assertEqual(self.moved(old), 0)
            self.assertEqual(lib.sqlite3_exec(old, b'INSERT INTO fictional VALUES(1)', None,None,None), 0)
            self.assertEqual(path.stat().st_ino, inode)
            self.assertEqual(self.moved(old), 0)
            path.unlink()
            self.assertEqual(self.moved(old), 1)
            rc, replacement = self.open(path)
            self.assertEqual(rc, 0)
            self.assertNotEqual(path.stat().st_ino, inode)
            self.assertEqual(self.moved(old), 1)
            self.assertEqual(self.moved(replacement), 0)

    def test_actual_vfs_reject_final_symlink(self):
        with tempfile.TemporaryDirectory() as directory:
            real = Path(directory)/'actual.db'
            rc, _ = self.open(real)
            self.assertEqual(rc, 0)
            link = Path(directory)/'link.db'
            link.symlink_to(real)
            rc, _ = self.open(link)
            self.assertNotEqual(rc, 0)

    def test_legacy_cold_delete_journal_recovers_without_receipt(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory)/'legacy.db'
            connection = sqlite3.connect(path)
            connection.execute('CREATE TABLE fictional(x BLOB)')
            connection.execute('INSERT INTO fictional VALUES (zeroblob(4096))')
            connection.commit()
            connection.close()
            subprocess.run([sys.executable, '-c', """
import os, sqlite3, sys
db = sqlite3.connect(sys.argv[1])
db.execute('PRAGMA journal_mode=DELETE')
db.execute('PRAGMA cache_size=2')
db.execute('BEGIN IMMEDIATE')
db.execute('UPDATE fictional SET x=randomblob(4096)')
for _ in range(128):
    db.execute('INSERT INTO fictional VALUES (randomblob(4096))')
os._exit(0)
""", str(path)], check=True)
            self.assertTrue(Path(str(path)+'-journal').is_file())
            self.assertTrue(path.is_file())
            connection = sqlite3.connect(path)
            self.assertEqual(connection.execute('SELECT count(*), hex(substr(x,1,1)) FROM fictional').fetchone(),(1,'00'))
            connection.close()

    def test_failed_query_and_purge_never_use_quarantined_handle(self):
        failure = source.split('guard result.outcome != .unavailable',1)[1].split('return result',1)[0]
        metadata = failure.index('storedRevision()')
        for gate in ('if physicalCurrent, !query.trimmed.isEmpty', 'ownerIsCurrent(', 'connectionMatchesPath(accountId: accountId)'):
            self.assertLess(failure.index(gate), metadata)
        purge = source.split('func purge(accountId: Int) -> Bool',1)[1].split('/// FTS',1)[0]
        self.assertLess(purge.index('if db != nil'), purge.index('guard closeConnection() else { return false }'))
        self.assertLess(purge.index('guard closeConnection() else { return false }'), purge.index('FileManager.default.removeItem'))
        self.assertIn('case .invalid:', purge)
        self.assertIn('if DatabasePathState.read(fileURL) != .missing { fullyRetired = false }', purge)
        self.assertIn('return fullyRetired', purge)

    def test_source_requires_inode_and_vfs_agreement(self):
        self.assertIn('SQLITE_OPEN_NOFOLLOW', source)
        self.assertIn('SQLITE_FCNTL_HAS_MOVED', source)
        self.assertIn('before == .missing || before == .regular(inode)', source)
        self.assertIn('case .regular where !requireMissing', source)
        self.assertIn('requireMissing: requiresCleanSidecars || before == .missing', source)
        self.assertIn('if requiresCleanSidecars { retryRebuildAccountId = accountId }', source)
        self.assertIn('source.accountId == accountId && source.isCurrentOnIndexQueue()', source)
        self.assertIn('source.isCurrentOnIndexQueue(), physicalCurrent', source)
        self.assertIn('guard sqlite3_close(db) == SQLITE_OK', source)
        closing = source.split('private func closeConnection()',1)[1].split('private func validateOpenConnection',1)[0]
        self.assertLess(closing.index('sidecarsAreSafe(url, requireMissing: true)'), closing.index('sqlite3_close(db)'))
        self.assertLess(closing.index('openAccountId = nil'), closing.index('sidecarsAreSafe(url, requireMissing: true)'))
        self.assertNotIn('receiptURL', source)
        self.assertIn('guard connectionMatchesPath(accountId: accountId) else { return false }', source)


if __name__ == '__main__':
    unittest.main()
