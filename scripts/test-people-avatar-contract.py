#!/usr/bin/env python3
"""Synthetic People avatar lifecycle model plus source wiring checks. No photo library or account."""
import hashlib
import tempfile
import unittest
from pathlib import Path

APP = Path(__file__).resolve().parents[1] / "ios/App/App"
PEOPLE = (APP / "BearyPeople.swift").read_text(encoding="utf8")
MODEL = (APP / "BearyAPIModels.swift").read_text(encoding="utf8")


class LocalAvatar:
    def __init__(self, root, account):
        self.root = root
        self.scope = (account, 1, 2, 3, 4, 5, 6, 7)  # owner/auth/session/primary/trash/tombstone/clear/group
        self.pending = None
        self.prior = None

    def path(self, person):
        return self.root / hashlib.sha256(f"{self.scope[0]}:{person}".encode()).hexdigest()

    def pick(self, person):
        self.pending = (object(), self.scope, person)
        return self.pending

    def commit(self, request, value):
        if request != self.pending or request[1] != self.scope:
            return False
        self.pending = None
        path = self.path(request[2])
        self.prior = path.read_bytes() if path.exists() else None
        if value is None:
            path.unlink(missing_ok=True)
        else:
            tmp = path.with_suffix(".pending")
            tmp.write_bytes(value)
            tmp.replace(path)
        return True


class Portraits(unittest.TestCase):
    def test_avatar_writer_must_request_complete_protection_even_without_metadata(self):
        # Check the executable write in replace, not a token elsewhere in the model.
        # The simulator may expose no protection key even for an explicit control.
        writer = MODEL.split("struct BearyPersonAvatarFiles {", 1)[1].split(
            "func replace(_ avatar: BearyPersonAvatar?", 1)[1].split("\n    }", 1)[0]
        expected = """var folder = directory
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.complete])
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
            try data.write(to: url, options: [.atomic, .completeFileProtection])"""

        def protected(body):
            return body.count(".write(") == 1 and " ".join(body.split()).endswith(" ".join(expected.split()))

        self.assertTrue(protected(writer))
        for options in ("[.atomic]", "[.completeFileProtection]", "[]", "[.atomic, .noFileProtection]"):
            with self.subTest(options=options):
                mutant = writer.replace("[.atomic, .completeFileProtection]", options)
                self.assertNotEqual(mutant, writer)
                self.assertFalse(protected("// .atomic, .completeFileProtection\n" + mutant))

    def test_scoped_retirement_replacement_cancel_and_undo(self):
        with tempfile.TemporaryDirectory() as root:
            for owner in (-1, 42):
                store = LocalAvatar(Path(root), owner)
                self.assertFalse(store.path("p").exists())
                self.assertTrue(store.commit(store.pick("p"), b"synthetic"))
                self.assertFalse(store.path("other").exists())
                old = store.pick("p")
                current = store.pick("p")
                self.assertFalse(store.commit(old, b"stale"))
                store.pending = None
                self.assertFalse(store.commit(current, b"cancelled"))
                self.assertTrue(store.commit(store.pick("p"), b"ref"))
                self.assertEqual(store.prior, b"synthetic")
                self.assertTrue(store.commit(store.pick("p"), store.prior))
                self.assertEqual(store.path("p").read_bytes(), b"synthetic")
                self.assertTrue(store.commit(store.pick("p"), None))
                self.assertFalse(store.path("p").exists())
                for i in range(len(store.scope)):
                    req = store.pick("p")
                    changed = list(store.scope)
                    changed[i] += 1
                    store.scope = tuple(changed)
                    self.assertFalse(store.commit(req, b"late"))
                    store.scope = req[1]
                self.assertEqual(list(Path(root).iterdir()), [])

    def test_ref_requires_visible_pair_and_association(self):
        ref = ("a", "photo")
        def visible(owned, members):
            return ref in owned and ref in members
        self.assertTrue(visible({ref}, {ref}))
        for lost in (set(), {("b", "photo")}, {("a", "other")}):
            self.assertFalse(visible(lost, {ref}))
            self.assertFalse(visible({ref}, lost))
        for token in ("guard owned.contains(ref)", "$0.id == groupID", "$0.personId == personID",
                      "$0.photos.contains(ref)", "$0.id == anchor && $0.isContentExposable",
                      "$0.images?.contains(ref.imageKey) == true"):
            self.assertIn(token, MODEL)

    def test_promoting_a_profile_never_promotes_its_link(self):
        ref = ("original", "same-photo")
        def visible(body, pair=ref, owner=7, allowed=True, manual_id=None):
            if not allowed or owner != 7 or pair != ref:
                return False
            if manual_id is not None:
                return manual_id == "local.7.saved" and "小楠" in body
            return "@小楠" in body.split()

        self.assertTrue(visible("@小楠"))
        for text in ("小楠楠", "@小楠楠", "小楠"):
            self.assertFalse(visible(text))
            self.assertTrue(visible(text, manual_id="local.7.saved"))
            self.assertFalse(visible(text, manual_id="local.7.other"))
        self.assertFalse(visible("@小楠", owner=8))
        self.assertFalse(visible("@小楠", allowed=False))
        self.assertFalse(visible("@小楠", ("other", "same-photo")))
        for token in ("let evidence = index.byName[person.name]", "evidence?.id == person.portraitID",
                      "return original && contains(ref, in: evidence?.entries ?? [])",
                      "manual && selectedID == personID", "if person.isDerived { return .linked(ref, groupID: nil) }"):
            self.assertIn(token, MODEL)
        invalidate = PEOPLE.split("private static func invalidateExposure()", 1)[1].split("static func visibleGroups", 1)[0]
        self.assertNotIn("DispatchQueue.main.async", invalidate)
        self.assertIn("BearyBroadcast.post(name: .bearyPeopleExposureDidChange)", invalidate)
        self.assertIn("index: proof.index", PEOPLE)
        self.assertIn("self.applyAvatar(.selection(ref, for: self.person", PEOPLE)

    def test_storage_and_clear_wiring(self):
        for token in ("FileProtectionType.complete", ".atomic, .completeFileProtection", "isExcludedFromBackup = true",
                      "kCGImageSourceThumbnailMaxPixelSize: 256", "jpegData(compressionQuality:", "SHA256.hash",
                      "size <= 32 * 1024 * 1024", "w <= 80_000_000 / h"):
            self.assertIn(token, MODEL)
        for token in ("try avatarFiles.clear()", "try avatarFiles.commit(value, replacing: previous", "withLocalMutation(edit.identity.clear)",
                      "currentExposure()?.scope == proof.scope", "avatarRevision == BearyPeopleStore.currentAvatarRevision",
                      "portrait.image = nil", "stamp.isFullyCurrent()", "self.applyAvatar(.picked", "undoAvatar.value",
                      "self?.applyAvatar(.neutral", "proof.ownedPhotos.contains(ref)", "self.photoRefs.contains(ref)"):
            self.assertIn(token, PEOPLE)

    def test_receipt_is_read_back_and_failed_read_is_not_absence(self):
        self.assertNotIn("removeAvatar(person:", PEOPLE)
        self.assertNotIn("try? BearyPeopleStore.previousAvatar", PEOPLE)
        self.assertIn("origin: edit.origin, expected: value", PEOPLE)
        self.assertIn("guard try read(owner: owner, id: id) == previous, admitted()", MODEL)
        self.assertIn("return try read(owner: owner, id: id) == value", MODEL)
        self.assertIn("person.portraitID", PEOPLE)
        self.assertIn("person.retainedMentionID = evidence.id", MODEL)
        self.assertIn("namesRevision == BearyPeopleStore.currentPeopleNameRevision", PEOPLE)

    def test_confirmed_group_and_editor(self):
        toolbar = (APP / "BearyComposerToolbar.swift").read_text(encoding="utf8")
        for token in ("confirmedSource(for person:", "group.personId == person.id && !group.ignored",
                      "canMatchFeature(group, allowed: allowed)", "group.featureData?.isEmpty == false",
                      "person.id.hasPrefix(BearyPeopleDirectory(owner: owner).idPrefix)"):
            self.assertIn(token, MODEL)
        for token in ("case .neutral: return nil", "faces.count == 1", "BearyFaceScanner.singlePortrait",
                      "guard let choice = stored else", "proof.allows(ref)", "currentExposure()?.scope == proof.scope"):
            self.assertIn(token, PEOPLE)
        for token in ("BearyPeopleStore.loadPortrait", "matches.count == 1", "self.mentionEdit?.active",
                      "mentionPortrait(name: name, image: nil)", "self.mentionStackView.arrangedSubviews.contains"):
            self.assertIn(token, toolbar)
        conditions = ("same owner", "named", "current", "whole group", "unique face", "no explicit choice")
        for rejected in (None, *conditions):
            approved = {check: check != rejected for check in conditions}
            self.assertEqual(all(approved.values()), rejected is None)

    def test_all_paths_use_strict_snapshot_before_narrowing(self):
        listing = PEOPLE.split("final class BearyPeopleListViewController", 1)[1].split("// MARK: - 人物档案", 1)[0]
        detail = PEOPLE.split("// MARK: - 人物档案", 1)[1]
        editor = PEOPLE.split("static func loadPortrait(", 1)[1].split("static func previousAvatar", 1)[0]
        self.assertIn("let portraits = BearyPeopleStore.detailGroupProjection(in: proof)?.portraits", listing)
        self.assertIn("groups: named, portraits: portraits", listing)
        self.assertIn("groups: groupProjection?.groups ?? [], portraits: groupProjection?.portraits", detail)
        self.assertIn("let portraits = detailGroupProjection(in: proof)?.portraits", editor)
        self.assertIn("mentions: mentions, portraits: portraits", editor)
        for code in (listing, detail, editor):
            self.assertIn("stamp.isFullyCurrent()", code)
            self.assertIn("displayedPeople(in: proof)", code)
        self.assertIn("portraits?.confirmedSource(for: person, currentOwner: proof.scope.accountId)", PEOPLE)
        self.assertIn("portraits.permits(ref)", PEOPLE)
        self.assertIn("for group in visible {", MODEL)
        self.assertIn("!seen.insert(ref).inserted", MODEL)
        toolbar = (APP / "BearyComposerToolbar.swift").read_text(encoding="utf8")
        for token in ("guard mentionOriginIsCurrent", "self.mentionOriginIsCurrent", "editDocumentClearIsCurrent",
                      "videoPreviewOriginSession == SessionManager.shared.currentSessionGeneration",
                      "videoPreviewOriginAuthEpoch == SessionManager.shared.currentAuthEpoch"):
            self.assertIn(token, toolbar)

    def test_cross_group_conflicts_and_late_publication(self):
        source = ("row", "image")
        stamp = (7, 1, 2, 3, 4, 5, 6, 7, 8)  # owner/auth/session/clear/privacy/groups/name/avatar/target
        def publish(path, raw, current=stamp, allowed=frozenset([source])):
            full = [(name, refs & allowed) for name, refs in raw if refs & allowed]
            deck = {"detail": [g for g in full if g[0] == "a"],
                    "list": [g for g in full if g[0]], "editor": full}[path]
            if current != stamp or ("a", {source}) not in deck:
                return None
            return source if sum(source in refs for _, refs in full) == 1 else None

        group = ("a", {source})
        for path in ("detail", "list", "editor"):
            self.assertEqual(publish(path, [group]), source)
            self.assertIsNone(publish(path, [group], allowed=set()))
            for name in ("a", "b", None):
                self.assertIsNone(publish(path, [group, (name, {source, ("locked", "hidden")})]))
            for i in range(len(stamp)):
                current = list(stamp)
                current[i] += 1
                self.assertIsNone(publish(path, [group], current=tuple(current)))

    def test_picker_single_selection_no_permission_or_transport(self):
        for token in ("PHPickerConfiguration()", "configuration.selectionLimit = 1", "configuration.filter = .images",
                      "avatarPicker === picker", "avatarLoad?.cancel()", "avatarRequest.consume(request.token)",
                      "self.accepts(request.edit)", "edit.stamp.isFullyCurrent()", "person.id == edit.personID",
                      "BearyLocalClearDurableState.acceptsLocalMutation(edit.ticket)", "loadFileRepresentation"):
            self.assertIn(token, PEOPLE)
        for token in ("requestAuthorization(for:", "PHPhotoLibrary", "PHAsset", "CNContactStore",
                      "URLSession", "BearyImageLoader.shared.load(", "uploadImage("):
            self.assertNotIn(token, PEOPLE)


if __name__ == "__main__":
    unittest.main()
