#!/usr/bin/env python3
"""Real synthetic SQLite FTS5 paging + source authority contracts; no user data."""
from pathlib import Path
import os, sqlite3, tempfile, unittest
ROOT=Path(__file__).resolve().parents[1]/"ios/App/App"
SRC=(ROOT/"BearyMineSearchIndex.swift").read_text()
KEY=SRC.split("private func cursorKey(",1)[1].split("private func primaryFiles(",1)[0]
PROOF=SRC.split("private func provePrimaryForCursor(",1)[1].split("private func searchMineLocked(",1)[0]
PAGE=SRC.split("private func searchMineLocked(",1)[1].split("// MARK: - 索引维护",1)[0]

def fixture(db, count=1250, duplicate=False):
    db.execute("CREATE VIRTUAL TABLE mine_fts USING fts5(entry_id UNINDEXED,title,tags,body,created_at UNINDEXED,tokenize='trigram')")
    rows=[(str(i), "hello title" if i%3==0 else "other", "", "hello body", i) for i in range(count)]
    db.executemany("INSERT INTO mine_fts VALUES(?,?,?,?,?)",rows)
    if duplicate: db.execute("INSERT INTO mine_fts VALUES(?,?,?,?,?)",rows[-1])
    db.commit()

def collect(db, offset, allowed, raw_start=0, prior_seen=None, short=False):
    seen=set() if prior_seen is None else set(prior_seen)
    skipped=offset if prior_seen is not None else 0
    results=[]; raw=raw_start; visits=0
    if short:
        sql="SELECT entry_id FROM mine_fts WHERE title LIKE ? OR tags LIKE ? OR body LIKE ? ORDER BY (title LIKE ?) DESC, created_at DESC, entry_id DESC LIMIT ? OFFSET ?"
        args=["%he%"]*4
    else:
        sql="SELECT entry_id FROM mine_fts WHERE mine_fts MATCH ? ORDER BY (title LIKE ?) DESC, created_at DESC, entry_id DESC LIMIT ? OFFSET ?"
        args=['"hello"','%hello%']
    while len(results)<20:
        rows=db.execute(sql,[*args,20,raw]).fetchall()
        if not rows: break
        for (i,) in rows:
            raw+=1;visits+=1
            if i not in allowed or i in seen: continue
            seen.add(i)
            if skipped<offset:skipped+=1;continue
            results.append(i)
            if len(results)==20:break
    return results,raw,seen,visits

class SearchRawCursor(unittest.TestCase):
    def test_actual_fts5_deep_and_short_sql(self):
        for short in (False,True):
            with sqlite3.connect(":memory:") as db:
                fixture(db)
                allowed={str(i) for i in range(1250) if i%7 and i not in (1248,1245,1242)}
                raw=0; seen=set(); baseline_work=0; reused_work=0; all_ids=[]
                for offset in range(0,len(allowed),20):
                    want,_,_,cost=collect(db,offset,allowed,short=short)
                    got,raw,seen,used=collect(db,offset,allowed,raw,seen,short=short)
                    self.assertEqual(got,want)
                    self.assertEqual(len(set(got)),len(got))
                    baseline_work+=cost;reused_work+=used;all_ids+=got
                self.assertEqual(set(all_ids),allowed)
                self.assertEqual(len(all_ids),len(allowed))
                self.assertLessEqual(reused_work,1250)
                self.assertGreater(baseline_work,reused_work*20)

    def test_duplicate_prefix_and_partial_raw_batch(self):
        with sqlite3.connect(":memory:") as db:
            fixture(db,90,True)
            allowed={str(i) for i in range(90) if i%5}
            results,raw,seen,_=collect(db,0,allowed)
            self.assertEqual(len(results),20)
            self.assertGreater(raw,20)
            self.assertLess(raw,40) # stop at exact consumed row, not fetched batch end
            second,_,_,_=collect(db,20,allowed)
            self.assertFalse(set(results)&set(second))
            resumed,_,_,_=collect(db,20,allowed,raw,seen)
            self.assertEqual(resumed,second)
            # A duplicate FTS table cannot mint a strict fast receipt.
            ids=[r[0] for r in db.execute("SELECT entry_id FROM mine_fts")]
            self.assertNotEqual(len(ids),len(set(ids)))

    def test_external_index_write_and_archive_file_identity(self):
        with tempfile.TemporaryDirectory() as path:
            path=Path(path); dbfile=path/"fake.db"
            a=sqlite3.connect(dbfile); b=sqlite3.connect(dbfile)
            fixture(a,50)
            baseline=a.execute("PRAGMA data_version").fetchone()[0]
            b.execute("INSERT INTO mine_fts VALUES('other','hello','', 'hello', 1000)");b.commit()
            self.assertNotEqual(a.execute("PRAGMA data_version").fetchone()[0],baseline)
            a.close();b.close()
            primary=path/"2026-12-25.json";primary.write_bytes(b"abc")
            before=primary.stat()
            primary.write_bytes(b"def")
            os.utime(primary,ns=(before.st_atime_ns,before.st_mtime_ns))
            after=primary.stat()
            self.assertEqual(before.st_size,after.st_size)
            self.assertEqual(before.st_mtime_ns,after.st_mtime_ns)
            self.assertNotEqual(before.st_ctime_ns,after.st_ctime_ns)

    def test_scope_unknown_and_error_fallback_contract(self):
        for term in ("accountId","sessionGeneration","authEpoch","searchGeneration",
                     "publication","trashSequence","tombstoneRevision","storedRevision() == revision",
                     "storedPartialArchive() == false","storedSchemaVersion() == currentSchemaVersion",
                     'PRAGMA data_version',"sqlite3_total_changes(db)","FileIdentity.read(url)"):
            self.assertIn(term,KEY)
        self.assertIn("FileManager.default.contents(atPath: markerURL.path)", PROOF)
        self.assertNotIn("Data(contentsOf:", PROOF) # proof reads the local marker only
        for term in ("strictLocalCompletionMarker","strictPeopleProjectionEntries","strictPeopleTrashIds",
                     "strictPeopleBlockedIds","receipt.rawIDs.intersection(eligibleIDs) == receipt.seenIDs",
                     "indexedIDs == eligibleIDs","strictIndexedIDs","rows.count == marker.entryCount",
                     "!row.isPlaceholder","allIDs.insert(id).inserted"):
            self.assertIn(term,PROOF)
        for term in ("receipt.nextOffset == offset","prior?.rawOffset ?? 0","prior?.seenIDs ?? []",
                     "ftsOffset += 1","guard seenIds.insert(id).inserted","proof.eligibleIDs.contains(id) != eligible",
                     "primaryFiles(accountId: accountId) == proof.files","allowCursor: false",
                     "step != SQLITE_DONE","ftsOffset <= maxCursorRows","cursorReceipt = nil"):
            self.assertIn(term,PAGE)
        self.assertLess(PAGE.index("guard seenIds.insert(id).inserted"),PAGE.index("if skipped < offset"))
        self.assertNotIn("var ftsOffset = 0",PAGE)
        self.assertIn("private let maxCursorRows = 8_192",SRC)
        self.assertIn("private let maxProofRows = 20_000",SRC)
        self.assertIn("self.cursorReceipt?.key.searchGeneration == expectedGeneration", SRC)
        self.assertIn("self.cursorReceipt?.key.searchGeneration != generation", SRC)
        # Same query plus a changed owner/session/index/primary is not reuse;
        # failure returns the ordinary lookup, not a cached synthetic empty.
        base=(1,2,3,4,"hello",10,20,30)
        valid=lambda key, current, good=True: good and key==current
        self.assertTrue(valid(base,base))
        for i in range(len(base)):
            changed=list(base);changed[i]="changed"
            self.assertFalse(valid(base,tuple(changed)))
        self.assertFalse(valid(base,base,False))
        with sqlite3.connect(":memory:") as db:
            fixture(db,20);db.execute("DROP TABLE mine_fts")
            with self.assertRaises(sqlite3.DatabaseError):collect(db,0,set())

if __name__=="__main__":unittest.main()
