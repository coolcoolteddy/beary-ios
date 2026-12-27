#!/usr/bin/env python3
"""Static integration contract + synthetic small bytes and failure cases; no user records/media."""
from pathlib import Path
from tempfile import TemporaryDirectory
import hashlib
import os
import unittest

ROOT = Path(__file__).resolve().parents[1] / "ios/App/App"
src = (ROOT / "BearyDiaryImport.swift").read_text()
execute = src.split("static func runImport(",1)[1].split("private static func verifiedExistingVideoImport(",1)[0]
preview = src.split("static func previewForecast(",1)[1].split("private static func indexExistingEntries(",1)[0]
identity = src.split("private struct AttachmentIdentity",1)[1].split("private static func dedupeKey(",1)[0]
legacy = src.split("private static func legacyDuplicate(",1)[1].split("private static func sameWallClock(",1)[0]
file_hash = src.split("private static func verifiedVideoFileHash(",1)[1].split("/// 录音落库",1)[0]
store = src.split("private static func storeVideo(",1)[1].split("/// 照片原图直存",1)[0]
writer = src.split("private static func verifiedExistingVideoImport(",1)[1].split("/// 照片逐张读入",1)[0]

class ImportVideoIdentity(unittest.TestCase):
    def test_shared_paths(self):
        for body in (execute, preview):
            self.assertIn("guard let identity = attachmentIdentity(parsed)", body)
            self.assertIn("importDuplicate(existingById: existingById, existingByKey: existingByKey", body)
            self.assertIn("unresolvedVideoCount(parsed)", body)
            self.assertIn("verifiedExistingVideoImport(accountId: accountId, expected: existing)", body)
            self.assertIn("missingVideoReferenceCount", body)
        self.assertIn('canonicalKey = sourceHash ?? explicitKey.map', identity)
        self.assertIn('canonicalKey.map { "v:" + $0 }', identity)
        self.assertIn('explicitKey.map { "v:" + $0 }', identity)
        self.assertIn("sourceHash == nil, explicitKey == nil", identity)
        self.assertIn("parsed.skippedVideo > 0 || parsed.videoKey != nil", identity)
        self.assertIn("identity.matchesFallbackVideo(existing) else { continue }", legacy)
        self.assertIn("ordered.append(contentsOf: candidates)", legacy)
        self.assertIn("for original in ordered", legacy)
        self.assertIn("let needsVideo = needsImportedVideo(parsed, existing: existing)", execute)
        self.assertIn("let needsVideo = needsImportedVideo(parsed, existing: existing)", preview)
        self.assertIn('(existing?.videoKey ?? "").isEmpty, hasVerifiedVideoReference(videoKey)', src)
        self.assertIn('if (entry.videoKey ?? "").isEmpty, let videoKey = parsed.videoKey,', src)
        self.assertLess(legacy.index("identity.matchesFallbackVideo(existing)"), legacy.index("existingImages.isEmpty"))
        self.assertIn("key == explicitVideoKey || key == sourceHash", identity)
        self.assertIn("if let exact = existingById[id] { return exact }", identity)
        self.assertIn('parts.insert("l:" + still + ">" + video)', identity)
        self.assertIn("parsed.photos.map", identity)
        self.assertIn("simulatedIds.contains(existing.id", preview)
        self.assertIn('verifiedVideoFileHash(tempURL) == expectedSourceHash', store)
        self.assertEqual(store.count("verifiedVideoFileHash(tempURL) == expectedSourceHash"), 2)
    def test_stream_authority_and_write_guards(self):
        for token in ("isRegularFile == true", "isSymbolicLink != true", "size > 0",
                      "measured.bytes == Int64(size)", "after.fileSize == size",
                      "after.contentModificationDate == modified", "fileID.isEqual(afterID)"):
            self.assertIn(token, file_hash)
        self.assertIn("BearyBackupPackage.sha256(fileURL: url)", file_hash)
        self.assertIn("beforeURL.removeAllCachedResourceValues()", file_hash)
        self.assertIn("afterURL.removeAllCachedResourceValues()", file_hash)
        self.assertIn("actual.videoKey.map({ $0.isEmpty || hasVerifiedVideoReference($0) })", writer)
        self.assertIn("entry.videoKey.map({ $0.isEmpty || hasVerifiedVideoReference($0) })", writer)
        self.assertIn("verifiedVideoFileHash(url) == key.lowercased()", src)
        self.assertIn("!hasVerifiedVideoReference(key) else { return 0 }", src)
        for token in ("strictReceiptEntries", "rows.count == 1", "expectedBytes == actualBytes",
                      "runDiaryDiskWriteSync", "localPublicationIdIsUnused",
                      "strictPeopleTrashIds", "publicationTombstonesAreClear",
                      "BearyPeoplePublicationFence.shared.current() == baseline", "shouldContinue()"):
            self.assertIn(token,writer)
    def test_small_synthetic_files(self):
        def digest(path, inject=None):
            if path.is_symlink() or not path.is_file() or path.stat().st_size<=0: return None
            before=path.stat(); n=0; h=hashlib.sha256()
            try:
                with path.open("rb") as f:
                    while True:
                        chunk=f.read(3)
                        if not chunk: break
                        h.update(chunk); n+=len(chunk)
                        if inject: inject(path); inject=None
                after=path.stat()
            except OSError: return None
            if n!=before.st_size or before.st_size!=after.st_size or before.st_mtime_ns!=after.st_mtime_ns or before.st_ino!=after.st_ino: return None
            return h.hexdigest()
        with TemporaryDirectory() as d:
            a=Path(d)/"a.mp4";b=Path(d)/"b.mp4";empty=Path(d)/"empty.mp4"
            a.write_bytes(b"fake-video-alpha");b.write_bytes(b"fake-video-bravo");empty.touch()
            ha,hb=digest(a),digest(b)
            assert ha and hb and ha!=hb and digest(a)==ha
            assert digest(empty) is None and digest(Path(d)/"missing.mp4") is None
            symlink=Path(d)/"link.mp4";symlink.symlink_to(a);assert digest(symlink) is None
            assert digest(a, lambda p: p.write_bytes(b"x")) is None
            def entry_id(video_hash):
                return hashlib.sha256(("same time|same title|same body|v:"+video_hash).encode()).hexdigest()[:24]
            byid={}
            for h in (ha,hb,ha,hb):
                byid.setdefault(entry_id(h),h)
            assert len(byid)==2
            assert entry_id(ha)!=entry_id(hb)
            def compatible(stored,source): return stored==source
            assert not compatible(None,ha) and not compatible("remux-other",ha)
            assert compatible(ha,ha) and not compatible(hb,ha)

    def test_cross_format_and_legacy_candidates(self):
        ha, hb = hashlib.sha256(b"fake A").hexdigest(), hashlib.sha256(b"fake B").hexdigest()
        def canonical(raw=None, explicit=None, skipped=0):
            if raw and explicit and raw != explicit.lower(): return None
            if not raw and not explicit and (skipped or explicit is not None): return None
            return "v:"+(raw or explicit.lower())
        assert canonical(raw=ha)==canonical(explicit=ha)==canonical(ha,ha.upper())
        assert canonical(ha,hb) is None and canonical(explicit="", skipped=1) is None
        assert canonical(raw=ha)!=canonical(raw=hb)
        legacy=[("first",hb),("second",ha),("old-remux","different-output")]
        assert next((i for i,k in legacy if k==ha),None)=="second"
        assert next((i for i,k in legacy if k=="unproved"),None) is None

    def test_recovery_and_receipt(self):
        for old in (None,""):
            for candidate, verified in (("key",True),("key",False),(None,False)):
                needs = not old and bool(candidate and verified)
                actual = candidate if needs else old
                missing = not old and bool(candidate and not verified)
                assert needs==bool(actual) and not (needs and missing)
        assert "guard BearyEntrySyncStore.upsertEntry(accountId: accountId, entry: entry) else" in writer
        assert "verifiedExistingVideoImport(accountId: accountId, expected: BearyClockClamp.entry(entry))" in writer
        # Return success alone does not prove the durable receipt.
        assert writer.index("guard BearyEntrySyncStore.upsertEntry") < writer.index("expected: BearyClockClamp.entry(entry)")
if __name__=="__main__":
    unittest.main()
