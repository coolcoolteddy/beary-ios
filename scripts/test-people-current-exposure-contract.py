#!/usr/bin/env python3
"""Source-only privacy wiring; no photos or biometric data."""
from pathlib import Path
import unittest
ROOT = Path(__file__).resolve().parents[1] / "ios/App/App"
PEOPLE = (ROOT / "BearyPeople.swift").read_text()
STORE = (ROOT / "BearyEntrySyncStore.swift").read_text()
MODEL = (ROOT / "BearyAPIModels.swift").read_text()
PROFILE = (ROOT / "BearyProfileViewControllerLayout.swift").read_text()
TOMBSTONE = (ROOT / "BearySyncTransport.swift").read_text()


class PeopleExposureContract(unittest.TestCase):
    def test_strict_current_source_and_revocation(self):
        self.assertIn("strictPeopleProjectionEntries(accountId: accountId, expectedPublication: scope.publicationGeneration)", PEOPLE)
        self.assertIn("exposureQueue.async", PEOPLE)
        self.assertIn("SessionManager.shared.currentAuthEpoch == authEpoch", PEOPLE)
        self.assertIn("archiveRevision(accountId: accountId) == archiveRevision", PEOPLE)
        self.assertIn(".bearyLocalEntriesDidChange, .bearyLocalDataDidClear, .bearyUserDidChange", PEOPLE)
        self.assertIn("cachedExposure = nil", PEOPLE)
        strict = STORE.split("static func strictPeopleProjectionEntries(", 1)[1].split("/// The deterministic id", 1)[0]
        self.assertIn("strictReceiptEntries(in: dir, matching: nil", strict)
        self.assertNotIn("backupDir", strict)
        self.assertIn("latest.isContentExposable", MODEL)
        self.assertIn("current.photos = group.photos.filter { allowed.contains($0) }", MODEL)
        self.assertIn("current.featureData = nil", MODEL)

    def test_all_display_paths_and_late_photo_callbacks_share_proof(self):
        self.assertNotIn("visibleGroups(in: peopleExposure)", PROFILE)
        self.assertIn("BearyPeopleStore.PresentationStamp(exposure: $0)", PROFILE)
        self.assertIn("scan.accepts(projection.generation, projection.revision)", PEOPLE)
        self.assertIn("proof: peopleExposure, stamp: peopleStamp", PROFILE)
        self.assertIn("let portraits = BearyPeopleStore.detailGroupProjection(in: proof)?.portraits", PEOPLE)
        self.assertIn("let unnamed = visibleGroups.filter", PEOPLE)
        self.assertIn("let named = portraits?.named ?? []", PEOPLE)
        self.assertIn("visible.filter { $0.personId != nil && !$0.ignored }", MODEL)
        self.assertIn("visible.filter { $0.personId == personID && !$0.ignored }", MODEL)
        self.assertIn("let groupProjection = BearyPeopleStore.detailGroupProjection(in: proof, personId: target.id)", PEOPLE)
        self.assertIn("BearyPortraitGroups(raw: raw, owner: exposure.scope.accountId", PEOPLE)
        self.assertIn("allowed: exposure.ownedPhotos", PEOPLE)
        self.assertIn("visible = BearyPeopleExposurePolicy.visibleGroups(raw, allowed: allowed)", MODEL)
        self.assertIn("proof.allows(ref), BearyPeopleStore.photoRecognitionOn", PEOPLE)
        self.assertIn("self.cachedPresentation?.photoRefs[position] == ref", PEOPLE)
        self.assertIn("exposure?.scope.isCurrent() == true", PEOPLE)

    def test_merge_action_uses_same_current_whole_group_proof(self):
        self.assertIn("mergeableCount > 1 && BearyPeopleStore.photoRecognitionOn", PEOPLE)
        self.assertIn("BearyPeopleStore.currentGroupsGeneration == generation", PEOPLE)
        self.assertIn("BearyPeopleStore.currentGroupsRevision == revision", PEOPLE)
        self.assertIn("exposure?.scope.isCurrent() == true && groupProjection?.canMerge == true", PEOPLE)
        projection = PEOPLE.split("static func detailGroupProjection(", 1)[1].split("static var photoRecognitionOn", 1)[0]
        self.assertEqual(projection.count("strictGroups()"), 1)
        self.assertIn("BearyPeopleExposurePolicy.mergeableGroups(raw, personId: personId", projection)
        self.assertIn("cell.accessibilityTraits.insert(.notEnabled)", PEOPLE)
        self.assertIn("indexPath.row == 0, !canMergeGroups { return nil }", PEOPLE)
        merge = PEOPLE.split("private func mergeGroups()", 1)[1].split("private func splitGroups()", 1)[0]
        self.assertIn("guard canMergeGroups, let projection = groupProjection, let proof = exposure", merge)
        self.assertIn("let generation = projection.generation", merge)
        self.assertIn("let revision = projection.revision", merge)
        self.assertIn("BearyPeopleExposurePolicy.mergeableGroups(all, personId: person.id, allowed: proof.allowed)", merge)
        self.assertIn("guard projection.canMerge, proof.scope.isCurrent(), mine.count > 1", merge)
        self.assertIn("exposure: proof.scope", merge)

    def test_scanner_does_not_match_hidden_feature_or_write_stale_scope(self):
        scanner = PEOPLE.split("enum BearyFaceScanner", 1)[1].split("// MARK: - 回顾页人物模块", 1)[0]
        self.assertIn("guard lease.isCurrent, exposure.allows(ref)", scanner)
        self.assertIn("BearyPeopleExposurePolicy.canMatchFeature(group, allowed: exposure.allowed)", scanner)
        self.assertIn("groups[idx].featureSource = ref", scanner)
        self.assertIn("saveGroups(groups, expectedRevision: revision, generation: generation", scanner)
        self.assertIn("exposure: exposure.scope, notifyChange: false", scanner)
        save = PEOPLE.split("static func saveGroups(", 1)[1].split("static func clearGroups()", 1)[0]
        self.assertIn("exposure?.isCurrent() ?? true", save)
        self.assertIn("expectedRevision == currentGroupsRevision", save)
        self.assertIn("committed = (try? Data(contentsOf: url)) == data", save)
        self.assertIn("completion(verified", save)

    def test_primary_trash_and_tombstone_authority(self):
        self.assertIn("strictPeopleTrashIds(accountId: accountId,", PEOPLE)
        self.assertIn("expectedSequence: scope.trashSequence, expectedPublication: scope.publicationGeneration", PEOPLE)
        self.assertIn("strictPeopleBlockedIds(accountId: accountId)", PEOPLE)
        self.assertIn("blockedIds: trash.union(tombstones)", PEOPLE)
        self.assertIn("currentWriteSequence() == trashSequence", PEOPLE)
        self.assertIn("currentPeopleExposureRevision() == tombstoneRevision", PEOPLE)
        trash = STORE.split("static func strictPeopleTrashIds(", 1)[1].split("    }", 1)[0]
        self.assertIn("trashFileLock.lock()", trash)
        self.assertIn("completeExportItems(accountId: accountId)", trash)
        tomb = TOMBSTONE.split("static func strictPeopleBlockedIds(", 1)[1].split("static func records(", 1)[0]
        self.assertIn("backup == primary", tomb)
        self.assertNotIn("loadStrict(", tomb)
        self.assertNotIn("defaults.set(", tomb)
        self.assertIn("!blockedIds.contains(id)", MODEL)

    def test_in_process_fence_covers_all_actual_primary_and_trash_publication(self):
        self.assertIn("BearyPeoplePublicationFence.shared.current() == publicationGeneration", PEOPLE)
        self.assertIn("writers == 0 ? generation : nil", STORE)
        self.assertIn("generation &+= 1", STORE)
        for function, next_function in (
            ("static func saveDay(", "private static func deleteLocalVoiceFile"),
            ("static func commitFullSync(", "static func"),
            ("static func finalizeDay(", "static func cleanupDaysNotIn"),
            ("static func cleanupDaysNotIn(", "static func"),
            ("private static func writeTrashFile(", "private static func publishTrashFileAtomically"),
            ("private static func publishTrashFileAtomically(", "static func saveAll("),
        ):
            body = STORE.split(function, 1)[1].split(next_function, 1)[0]
            self.assertIn("BearyPeoplePublicationFence.shared.begin()", body, function)
            self.assertIn("BearyPeoplePublicationFence.shared.end()", body, function)
        trash = STORE.split("private static func writeTrashFile(", 1)[1].split("private static func publishTrashFileAtomically", 1)[0]
        self.assertLess(trash.index("BearyPeoplePublicationFence.shared.begin()"), trash.index("if noteWrite"))
        self.assertIn("BearyPeoplePublicationFence.shared.withPublication", STORE)
        self.assertIn("if let dir = accountDir(accountId: accountId)", STORE.split("static func purgeAccount(accountId: Int) {\n        BearyPeoplePublicationFence.shared.begin()", 1)[1])
        self.assertIn("BearyPeoplePublicationFence.shared.begin()", STORE.split("static func purgeAccount(accountId: Int) {\n        trashFileLock.lock()", 1)[1])
        clear = (ROOT / "BearySettingsViewControllerDelete.swift").read_text().split("static func clearSingleBucketLocalData()", 1)[1]
        self.assertLess(clear.index("BearyPeoplePublicationFence.shared.begin()"), clear.index("FileManager.default.removeItem("))
        tomb = TOMBSTONE.split("static func strictPeopleBlockedIds(", 1)[1].split("static func records(", 1)[0]
        self.assertLess(tomb.index("!defaults.dictionaryRepresentation().keys.contains"), tomb.index("guard let raw ="))

    def test_feature_provenance_and_verified_mutation_refresh(self):
        self.assertIn("let source = group.featureSource", MODEL)
        self.assertIn("group.photos.contains(source) && allowed.contains(source)", MODEL)
        self.assertIn("let exact = group.featureSource == photo", MODEL)
        self.assertIn("BearyPeopleExposurePolicy.splitGroup(group, photo: photo", PEOPLE)
        self.assertIn("currentGroupsRevision", PEOPLE)
        self.assertIn("bearyPeopleGroupsDidChange", PEOPLE)


if __name__ == "__main__":
    unittest.main()
