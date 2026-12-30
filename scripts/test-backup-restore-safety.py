"""Source guards and portable fault model. Does not run Swift or Darwin swap."""
import errno
import os
from pathlib import Path
import tempfile
import unittest

APP = Path(__file__).resolve().parents[1] / "ios/App/App"
backup = (APP / "BearyBackup.swift").read_text(encoding="utf8")
files = (APP / "BearyDiaryAttachments.swift").read_text(encoding="utf8")


def wins(local, updated, created, now=100):
    raw = updated
    return local is None or (raw is not None and 0 < raw <= now + 86400000 and raw >= local)


def attempt(directory, fault):
    source, target, stage = [directory / n for n in ("package", "media", ".restore")]
    source.write_bytes(b"incoming")
    prior = target.read_bytes() if target.exists() else None
    try:
        with stage.open("xb") as out:
            out.write(b"in")
            if fault in ("copy", "full"):
                raise OSError(errno.ENOSPC if fault == "full" else errno.EIO, fault)
            out.write(b"coming")
        if fault == "corrupt":
            stage.write_bytes(b"changed")
        if stage.read_bytes() != source.read_bytes():
            return False
        if fault == "race":
            target.write_bytes(b"concurrent")
        if fault in ("owner", "clear", "purge", "newer", "bad-index"):
            return False
        if prior != (target.read_bytes() if target.exists() else None):
            return False
        if fault == "replace":
            raise PermissionError("injected")
        os.replace(stage, target)
        return True
    except OSError:
        return False
    finally:
        stage.unlink(missing_ok=True)


class Safety(unittest.TestCase):
    def test_version(self):
        for u,c in [(None,None),(None,0),(0,80),(-1,80),(10**15,80),(30,80),(None,40),(None,51)]:
            self.assertFalse(wins(50,u,c))
        for u,c in [(50,None),(51,10)]:
            self.assertTrue(wins(50,u,c))
        self.assertTrue(wins(None,None,None))

    def test_faults(self):
        with tempfile.TemporaryDirectory(dir=Path.cwd()) as name:
            d = Path(name)
            for fault in ("copy","full","corrupt","race","owner","clear","purge","newer","bad-index","replace"):
                with self.subTest(fault=fault):
                    (d/"media").write_bytes(b"previous")
                    self.assertFalse(attempt(d,fault))
                    self.assertEqual((d/"media").read_bytes(), b"concurrent" if fault=="race" else b"previous")
                    self.assertFalse((d/".restore").exists())
            for _ in range(2):
                self.assertTrue(attempt(d,None))
                self.assertEqual((d/"media").read_bytes(),b"incoming")
            (d/"media").unlink()
            self.assertTrue(attempt(d,None))

    def test_batch_rollback(self):
        with tempfile.TemporaryDirectory(dir=Path.cwd()) as name:
            root = Path(name)
            for fail in ("media", "index", "row", "draft", "retired", None):
                paths = [root / n for n in ("media", "index", "row", "draft")]
                for p in paths:
                    p.write_bytes(b"original")
                journal = []
                try:
                    for path in paths:
                        tmp = path.with_suffix(".next")
                        tmp.write_bytes(b"updated")
                        if fail == path.name:
                            raise OSError(errno.ENOSPC, fail)
                        prev = path.with_suffix(".prior")
                        os.replace(path, prev)
                        journal.append((prev, path))
                        os.replace(tmp, path)
                    if fail == "retired":
                        raise PermissionError("retired")
                except OSError:
                    for prev, path in reversed(journal):
                        os.replace(prev, path)
                for path in paths:
                    self.assertEqual(path.read_bytes(), b"original" if fail else b"updated")

    def test_writer_binding(self):
        store = (APP / "BearyEntrySyncStore.swift").read_text(encoding="utf8")
        for token in ("captureMCPInboxDay(", "restoreDay?.displayedRows", "inboxDay: restoreDay",
                      "source.current(), authorized()", "installRow(staged:"):
            self.assertIn(token, store)
        for token in ("entry.updatedAt == revision", "captureRestoreDay(", "restoreDay: day",
                      "journal.finish(committed)", "file.targetStamp == .absent", "DraftRestoreSource.receipt(rows) == expected"):
            self.assertIn(token, backup)
        self.assertLess(files.index("Darwin.link(tmp.path, url.path)"), files.index("file.installRestore(isCurrent: current)"))
        self.assertIn("media.reversed()", files)
        self.assertLess(store.index("journal.begin(plan, current: authorized)"), store.index("generation = fence.installRow(staged: staged"))
        self.assertLess(backup.index("journal.begin(primary, current: valid)"), backup.index("primary.installRestore(isCurrent: valid)"))

    def test_call_sites(self):
        diary = backup.split("for var entry in payload.diaries {",1)[1].split("existingById[id] = mapped",1)[0]
        self.assertLess(diary.index("guard let revision"), diary.index("entry.createdAt = now"))
        self.assertLess(diary.index("guard owners.isEmpty"), diary.index("prepareBackupVoice("))
        self.assertNotIn("removeItem(at: dest)",backup)
        self.assertEqual(backup.count("BearyEditorPreparedFile.prepareRestore("),4)
        self.assertIn("where winners.contains(id)", backup)
        self.assertNotIn("|| existingById[ref.entryId]",backup)
        self.assertLess(backup.index("BearyDiaryAttachmentStore.restoreAttachment("),backup.index("report.attachments += refs.count"))
        for required in ("hashFile(temporary, isCurrent: isCurrent) == hash","Darwin.lstat",
                         "RENAME_SWAP","Self.stamp(meta) == prior","sameFile(installed, temporaryStamp)",
                         "decodeArrayForCompleteExport","file.installRestore(isCurrent: current)","keepRecoveryFile = true"):
            self.assertIn(required, files)


if __name__ == "__main__":
    unittest.main()
