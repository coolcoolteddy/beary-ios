#!/usr/bin/env python3
"""Generic JSON admission and receipt source contracts with synthetic data only.

No app diary, media cache, native importer or sync service is opened. The
fixture projection is a model; native UIKit/AVFoundation is still required.
"""
from pathlib import Path
from tempfile import TemporaryDirectory
import hashlib
import json
import re
import unittest

APP = Path(__file__).resolve().parents[1] / "ios/App/App"
SRC = (APP / "BearyDiaryImport.swift").read_text()
PARSE = SRC.split("private static func parseGenericJSON(", 1)[1].split("// MARK: - 日期", 1)[0]
EXECUTE = SRC.split("static func runImport(", 1)[1].split("private static func verifiedExistingVideoImport(", 1)[0]
PREVIEW = SRC.split("static func previewForecast(", 1)[1].split("private static func indexExistingEntries(", 1)[0]
RECOVER = SRC.split("static func applyRecoveredMedia(", 1)[1].split("// MARK: - 通用猜：JSON", 1)[0]
WRITER = SRC.split("private static func verifiedNewMediaReferences(", 1)[1].split("/// 照片逐张读入", 1)[0]

class GenericMediaOnly(unittest.TestCase):
    def test_parser_admission_after_privacy_and_medias(self):
        self.assertLess(PARSE.index("BearyImportProtection.json(item)"), PARSE.index("let bodyValues"))
        self.assertIn("bodyValues.allSatisfy({ $0 is NSNull })", PARSE)
        self.assertIn('let content = (body ?? "").trimmed', PARSE)
        self.assertLess(PARSE.index("entry.voiceKey ="), PARSE.index("if content.isEmpty && titleText.isEmpty"))
        self.assertIn("!entry.imageKeys.isEmpty || entry.voiceKey != nil || entry.videoKey != nil", PARSE)
        self.assertIn("entry.requiresVerifiedMediaReferenceContent = true", PARSE)
        self.assertIn("rejectedMedia += entry.skippedMedia", PARSE)
        self.assertIn("rejectedVoice += entry.skippedVoice", PARSE)
        self.assertIn("rejectedVideo += entry.skippedVideo", PARSE)
        self.assertIn("skippedMedia: rejectedMedia, skippedVoice: rejectedVoice", PARSE)
        self.assertIn("wrapperAllowsRows(dict)", PARSE)
        self.assertIn("mediaKey(fromReference: stillReference)", PARSE)
        self.assertIn("mediaKey(fromReference: videoReference)", PARSE)

    def test_forecast_execution_share_verified_candidate_and_real_nonempty_gate(self):
        for body in (EXECUTE, PREVIEW):
            self.assertIn("parsed.voiceKey == nil && parsed.videoKey == nil", body)
            self.assertIn("parsed.voiceKey.map { hasRecoverableReference($0, for: parsed) }", body)
            self.assertIn("missingVoiceReferenceCount(parsed)", body)
            self.assertIn("identity.hasVideo || parsed.requiresVerifiedMediaReferenceContent", body)
            self.assertIn("BearyImportProtection(faceLocked: parsed.faceLocked", body)
        self.assertIn("if parsed.requiresVerifiedMediaReferenceContent", SRC)
        self.assertIn("return hasVerifiedVideoReference(key)", SRC)
        self.assertIn("hasRecoverableReference(key, for: parsed)", RECOVER)
        self.assertIn("hasRecoverableReference(voiceKey, for: parsed)", RECOVER)
        self.assertIn('(entry.voiceKey ?? "").isEmpty', RECOVER)
        self.assertLess(EXECUTE.index('&& (entry.voiceKey ?? "").isEmpty && (entry.videoKey ?? "").isEmpty'),
                        EXECUTE.index("entry: clampedEntry,"))
        self.assertIn('(placeholder.voiceKey ?? "").isEmpty && (placeholder.videoKey ?? "").isEmpty', PREVIEW)
        self.assertIn("forecast.voiceNotImported += parsed.skippedVoice + missingVoiceReferenceCount(parsed)", PREVIEW)

    def test_writer_cannot_report_empty_or_unproved_reference(self):
        self.assertIn("videoIdentity || verifiedMediaReferenceContent", WRITER)
        self.assertIn("localPublicationIdIsUnused", WRITER)
        self.assertIn("publicationTombstonesAreClear", WRITER)
        self.assertIn("verifiedNewMediaReferences(entry, previous: expectedExisting)", WRITER)
        self.assertGreaterEqual(WRITER.count("verifiedNewMediaReferences(entry, previous: expectedExisting)"), 2)
        self.assertIn("keys(entry).subtracting(keys(previous)).allSatisfy", WRITER)
        self.assertIn("verifiedExistingVideoImport(accountId: accountId, expected: BearyClockClamp.entry(entry))", WRITER)

    def test_synthetic_body_and_media_candidate_matrix(self):
        # Model only the admission predicate: no new generic media format.
        def candidate(raw):
            return isinstance(raw, str) and re.fullmatch(r"[a-zA-Z0-9._/-]{4,}", raw) and not raw.startswith("/") and ".." not in raw and "//" not in raw
        def admitted(row):
            if not row.get("date") or row.get("protection_invalid"):
                return None
            body_values = [row[k] for k in ("text", "body", "content") if k in row]
            body = next((v for v in body_values if isinstance(v, str)), None)
            if body is None and any(v is not None for v in body_values):
                return None
            text = (body or "").strip()
            title = row.get("title", "")
            title = title.strip() if isinstance(title, str) else ""
            refs = [v for v in row.get("images", []) if candidate(v)]
            refs += [v for v in (row.get("voice_key"), row.get("video_key")) if candidate(v)]
            return (text, title, refs) if text or title or refs else None
        date = {"date": "2025-05-01"}
        cases = [
            ({**date, "title": "Title"}, True),
            ({**date, "title": "Title", "content": None}, True),
            ({**date, "title": "Title", "body": 7}, False),
            ({**date, "title": " ", "content": " "}, False),
            ({**date, "images": ["a"*64]}, True),
            ({**date, "voice_key": "b"*64}, True),
            ({**date, "video_key": "c"*64}, True),
            ({**date, "images": ["../../etc/passwd"]}, False),
            ({**date, "attachments": ["only-metadata"]}, False),
            ({"title": "No date"}, False),
            ({**date, "title": "Rejected", "protection_invalid": True}, False),
        ]
        for row, expected in cases:
            self.assertEqual(admitted(json.loads(json.dumps(row))) is not None, expected, row)

    def test_media_identity_shared_before_loose_fallback(self):
        duplicate = SRC.split("private static func importDuplicate(", 1)[1].split("private static func attachmentIdentity(", 1)[0]
        strict = SRC.split("private static func mediaOnlyDuplicate(", 1)[1].split("private static func legacyDuplicate(", 1)[0]
        self.assertLess(duplicate.index("existingById[id]"), duplicate.index("if parsed.requiresVerifiedMediaReferenceContent"))
        self.assertLess(duplicate.index("return mediaOnlyDuplicate("), duplicate.index("existingByKey[key]"))
        for token in ('Set(existing.images ?? []) == Set(parsed.imageKeys)',
                      '(existing.voiceKey ?? "") == (parsed.voiceKey ?? "")',
                      '(existing.liveVideos ?? [:]) == parsed.liveVideoPairs',
                      'identity.matchesFallbackVideo(existing)', 'matches.count == 1'):
            self.assertIn(token, strict)
        for body in (EXECUTE, PREVIEW):
            self.assertIn("importDuplicate(existingById:", body)
            self.assertIn("voiceDiffers = voiceKey != existingVoiceKey", body)

    def test_same_millisecond_distinct_media_and_retry(self):
        # Synthetic role-specific identity, same source ID retry and ambiguity.
        def row(images=(), voice="", video="", live=()):
            return (tuple(sorted(images)), voice, video, tuple(sorted(live)))
        A, B = "a"*64, "b"*64
        voice_a, voice_b = row(voice=A), row(voice=B)
        image_a, video_a = row(images=(A,)), row(video=A)
        self.assertEqual(len({voice_a, voice_b, image_a, video_a}), 4)
        def duplicate(identifier, target, stored):
            if identifier in stored:
                return identifier
            matches = [key for key, media in stored.items() if media == target]
            return matches[0] if len(matches) == 1 else None
        store = {"oldA": voice_a}
        for candidate in (voice_b, image_a, video_a):
            self.assertIsNone(duplicate("new", candidate, store))
        self.assertEqual(duplicate("new", voice_a, store), "oldA")
        self.assertIsNone(duplicate("new", voice_a, {**store, "other": voice_a}))
        # A partial import with a stable source ID can be supplemented after
        # missing bytes become available; different source identity cannot.
        partial = row(images=(A,))
        complete = row(images=(A, B))
        self.assertEqual(duplicate("stable", complete, {"stable": partial}), "stable")
        self.assertIsNone(duplicate("different", complete, {"stable": partial}))
        for existing, expected in ((image_a, voice_a), (voice_a, image_a), (voice_a, voice_b)):
            self.assertIsNone(duplicate("fresh", expected, {"old": existing}))

    def test_synthetic_actual_bytes_and_no_empty_identity(self):
        def hash_bytes(data):
            return hashlib.sha256(data).hexdigest()
        def prove(file, expected):
            return file.is_file() and not file.is_symlink() and file.stat().st_size > 0 and hash_bytes(file.read_bytes()) == expected
        with TemporaryDirectory() as root:
            root = Path(root)
            payload = b"isolated fixture reference"
            key = hash_bytes(payload)
            good = root / key
            good.write_bytes(payload)
            empty = root / "empty"
            empty.touch()
            wrong = root / "wrong"
            wrong.write_bytes(b"wrong fixture")
            link = root / "link"
            link.symlink_to(good)
            self.assertTrue(prove(good, key))
            for bad in (empty, wrong, link, root / "missing", root):
                self.assertFalse(prove(bad, key))
            for kind in ("image", "voice", "video"):
                self.assertTrue([kind] if prove(good, key) else [])
                self.assertFalse([kind] if prove(wrong, key) else [])
            self.assertTrue(prove(good, key))
            good.write_bytes(b"changed after preview")
            self.assertFalse(prove(good, key))

if __name__ == "__main__":
    unittest.main()
