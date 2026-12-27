#!/usr/bin/env python3
"""Real SQLite FTS5 transaction-failure fixtures + production source contracts.
No user content, filesystem diary access, network, or native claim."""
from pathlib import Path
import sqlite3
import unittest
SOURCE=(Path(__file__).resolve().parents[1]/'ios/App/App/BearyMineSearchIndex.swift').read_text()
REBUILD=SOURCE.split('private func rebuildIfNeeded(',1)[1].split('private func transcriptText(',1)[0]
OPEN=SOURCE.split('private func openIfNeeded(',1)[1].split('private struct IndexedRow',1)[0]
DDL="CREATE VIRTUAL TABLE mine_fts USING fts5(entry_id UNINDEXED, title, tags, body, created_at UNINDEXED, tokenize='trigram')"

def old(db, legacy=False):
    db.execute(DDL if not legacy else "CREATE VIRTUAL TABLE mine_fts USING fts5(entry_id,title,body)")
    db.execute("CREATE TABLE mine_entry_fp(entry_id TEXT PRIMARY KEY, fp TEXT)")
    db.execute("CREATE TABLE mine_meta(key TEXT PRIMARY KEY, value TEXT)")
    db.execute("INSERT INTO mine_fts VALUES(?,?,?)" if legacy else "INSERT INTO mine_fts VALUES(?,?,?,?,?)",
               ('a','old','old body') if legacy else ('a','old','','old body',1))
    db.execute("INSERT INTO mine_entry_fp VALUES('a','oldfp')")
    db.executemany("INSERT INTO mine_meta VALUES(?,?)", [('schema_version','1' if legacy else '5'), ('fingerprint','oldfp'), ('indexed_count','1'), ('revision','11'), ('partial_archive','0')])
    db.commit()

def snap(db):
    return tuple(tuple(db.execute("SELECT * FROM "+t).fetchall()) for t in ('mine_fts','mine_entry_fp','mine_meta'))

def publish(db, rows, fail=None, migration=False):
    try:
        db.execute("BEGIN IMMEDIATE")
        if migration:
            db.execute("DROP TABLE IF EXISTS mine_fts")
            db.execute(DDL)
        db.execute("DELETE FROM mine_fts"); db.execute("DELETE FROM mine_entry_fp")
        db.executemany("INSERT INTO mine_fts VALUES(?,?,?,?,?)", [r[:5] for r in rows])
        db.executemany("INSERT INTO mine_entry_fp VALUES(?,?)", [(r[0],r[5]) for r in rows])
        if fail=='after_rows': raise sqlite3.OperationalError('injected after rows')
        for key,value in [('schema_version','6'),('fingerprint','newfp'),('indexed_count',str(len(rows))),('revision','12'),('partial_archive','0')]:
            db.execute("INSERT OR REPLACE INTO mine_meta VALUES (?,?)",(key,value))
            if fail==key: raise sqlite3.OperationalError('injected metadata failure')
        if fail=='cancel': raise sqlite3.OperationalError('cancelled before commit')
        expected = dict(schema_version='6',fingerprint='newfp',indexed_count=str(len(rows)),revision='12',partial_archive='0')
        if dict(db.execute("SELECT * FROM mine_meta")) != expected:
            raise sqlite3.OperationalError('metadata receipt mismatch')
        db.commit()
        return True
    except sqlite3.Error:
        db.rollback()
        return False

class IndexPublication(unittest.TestCase):
    def test_transaction_preserves_old_index_on_every_failure(self):
        for failure in ('after_rows','schema_version','fingerprint','indexed_count','revision','partial_archive','cancel'):
            with sqlite3.connect(':memory:') as db:
                old(db); prior=snap(db)
                self.assertFalse(publish(db,[('b','new','','new body',2,'fp')],failure))
                self.assertEqual(snap(db),prior)
                self.assertTrue(publish(db,[('b','new','','new body',2,'fp')]))
                self.assertEqual(db.execute("SELECT entry_id FROM mine_fts WHERE mine_fts MATCH 'new'").fetchall(), [('b',)])
                self.assertEqual(dict(db.execute("SELECT * FROM mine_meta"))['revision'],'12')

    def test_real_sqlite_trigger_and_legacy_ddl_rollback(self):
        with sqlite3.connect(':memory:') as db:
            old(db,legacy=True); prior=snap(db)
            db.execute("CREATE TRIGGER block_revision BEFORE INSERT ON mine_meta WHEN NEW.key='revision' BEGIN SELECT RAISE(ABORT,'failure'); END")
            self.assertFalse(publish(db,[('b','new','','body',2,'fp')],migration=True))
            self.assertEqual(snap(db),prior)
            db.execute("DROP TRIGGER block_revision")
            self.assertTrue(publish(db,[('b','new','','body',2,'fp')],migration=True))
            self.assertEqual(len(db.execute("PRAGMA table_info(mine_fts)").fetchall()),5)

    def test_sqlite_done_ignored_metadata_is_not_receipt(self):
        with sqlite3.connect(':memory:') as db:
            old(db); prior=snap(db)
            db.execute("CREATE TRIGGER ignore_revision BEFORE INSERT ON mine_meta WHEN NEW.key='revision' BEGIN SELECT RAISE(IGNORE); END")
            self.assertFalse(publish(db,[('b','new','','body',2,'fp')]))
            self.assertEqual(snap(db),prior)
            db.execute("DROP TRIGGER ignore_revision")
            self.assertTrue(publish(db,[('b','new','','body',2,'fp')]))

    def test_field_delimiter_collision_removed(self):
        import struct
        a=['id','1','x\x1fy','z','body',''],['id','1','x','y\x1fz','body','']
        self.assertEqual('\x1f'.join(a[0]),'\x1f'.join(a[1]))
        frame=lambda f:b''.join(struct.pack('<Q',len(s.encode('utf8')))+s.encode('utf8') for s in f)
        self.assertNotEqual(frame(a[0]),frame(a[1]))
        self.assertIn('UInt64(field.utf8.count).littleEndian',SOURCE)
        self.assertIn('withUnsafeBytes(of: &length)',SOURCE)

    def test_true_empty_snapshot_vs_no_source(self):
        with sqlite3.connect(':memory:') as db:
            old(db); prior=snap(db)
            self.assertFalse(publish(db,[],fail='revision'))
            self.assertEqual(snap(db),prior)
            self.assertTrue(publish(db,[]))
            self.assertEqual(db.execute("SELECT COUNT(*) FROM mine_fts").fetchone()[0],0)
        self.assertIn('无可读源不是已确认的空库',SOURCE)
        self.assertNotIn('rebuildIfNeeded(entries: [])',SOURCE)

    def test_actual_production_publication_paths(self):
        self.assertIn('currentSchemaVersion = "6"',SOURCE)
        self.assertNotIn('DROP TABLE IF EXISTS mine_fts',OPEN)
        begin=REBUILD.index('BEGIN IMMEDIATE'); commit=REBUILD.index('"COMMIT"')
        for field in ('schema_version','fingerprint','indexed_count','revision','partial_archive'):
            self.assertLess(begin,REBUILD.index(f'storeMetadata(key: "{field}"'))
            self.assertLess(REBUILD.index(f'storeMetadata(key: "{field}"'),commit)
        self.assertIn('defer { if !committed { sqlite3_exec(db, "ROLLBACK"',REBUILD)
        self.assertIn('guard storedEntryFingerprints(isCancelled: isCancelled) == newFingerprints',REBUILD)
        self.assertIn('limitProof: false, isCancelled: isCancelled',REBUILD)
        self.assertIn('if ids.count % 16 == 0, isCancelled()',SOURCE)
        self.assertIn('if result.count % 16 == 0, isCancelled()',SOURCE)
        for receipt in ('storedSchemaVersion() == currentSchemaVersion','storedFingerprint() == fingerprint','storedIndexedCount() == newFingerprints.count','storedRevision() == revision','storedPartialArchive() == partialArchive'):
            self.assertLess(REBUILD.index(receipt),commit)
        self.assertIn('let row = indexedRow(for: entry, id: id)',REBUILD)
        self.assertIn('newFingerprints[id] = row.fingerprint',REBUILD)
        self.assertIn('bindText(insertion, 4, row.body)',REBUILD)
        self.assertNotIn('transcriptText(for:',REBUILD)
        self.assertIn('transcript: transcriptText(for: entry)',SOURCE)
        self.assertNotIn('DELETE FROM mine_meta WHERE key = \'fingerprint\'',SOURCE)
        for old_method in ('storeFingerprint(', 'storeIndexedCount(', 'storeRevision(', 'storePartialArchive('):
            self.assertNotIn(old_method,SOURCE)
        self.assertGreaterEqual(REBUILD.count('archiveRevision(accountId: accountId) == revision'),2)

if __name__=="__main__": unittest.main()
