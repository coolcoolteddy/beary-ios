"""Static wiring. No native execution or user data."""
from pathlib import Path
import unittest

APP = Path(__file__).resolve().parents[1] / "ios/App/App"


def source(name):
    return (APP / ("Beary" + name + ".swift")).read_text(encoding="utf-8")


class OrdinaryPrivacy(unittest.TestCase):
    def test_hashed_drafts_use_same_revocable_stream(self):
        method = source("Backup").split("private func collectDraftFiles(", 1)[1].split("private func collectTranscriptSidecars", 1)[0]
        self.assertNotIn("verifiedCopy(", method)
        self.assertEqual(method.count("BearyEditorPreparedFile.prepare("), 1)
        self.assertIn("BearyOrdinaryExportScope.canonical(expected)", method)
        self.assertIn("allowReplacement: false, isCurrent: draftReadCurrent", method)
        self.assertIn("proof.hash == expected", method)
        self.assertIn("draftProofs[path] = proof", method)
        self.assertIn("cancelled.draftProofs.isEmpty", source("Backup"))

    def test_shared_stem_target_membership(self):
        project = (APP.parent / "App.xcodeproj/project.pbxproj").read_text(encoding="utf8")
        phases = project.split("isa = PBXSourcesBuildPhase;")[1:]
        sources = [phase.split(");", 1)[0] for phase in phases]
        shared = [phase for phase in sources if "BearyDraftStoreCRUD.swift in Sources" in phase]
        self.assertEqual(len(shared), 2)
        self.assertTrue(all("BearyColors.swift in Sources" in phase for phase in shared))
        self.assertEqual(sum("BearySettingsViewControllerExport.swift in Sources" in phase for phase in shared), 1)
        store = source("DraftStoreCRUD")
        self.assertNotIn("BearyOrdinaryExportScope", store)
        self.assertIn("BearyVoiceFileNaming.sanitizedId(id).precomposedStringWithCanonicalMapping.lowercased()", store)
        self.assertIn("BearyDraftStore.PhysicalExportInventory.stem(id)", source("SettingsViewControllerExport"))

    def test_draft_read_entitlement(self):
        b = source("Backup")
        self.assertIn("scope.current() && physicalInventory?.isCurrent() == true", b)
        self.assertIn("guard local, draftReadCurrent(), let url = resolveLocal", b)
        self.assertIn("allowReplacement: false, isCurrent: draftReadCurrent", b)
        self.assertIn("beforeOpen.draftProofs.isEmpty", b)
        self.assertIn("duringRead.draftProofs.isEmpty", b)
        helper = source("DiaryAttachments")
        self.assertIn("guard isCurrent(), let handle = try? FileHandle(forReadingFrom: url)", helper)
        self.assertIn("while isCurrent()", helper)

    def test_shared_physical_draft_inventory(self):
        b, store = source("Backup"), source("DraftStoreCRUD")
        for proof in ("strictPhysicalReferences(in: base, drafts: []", "editing?(checkpoint)",
                      "historical?(draft)", "image.originalFile, image.liveVideoFile",
                      "checkpoint.voice", "PhysicalExportInventory.revisions(in: base) == before"):
            self.assertIn(proof, store)
        for proof in ("published.union(inventory.reserved)", "!inventory.excludedFiles.contains",
                      "physicalInventory?.isCurrent() == true", "matching: publishedVoiceIDs",
                      "revisionProbe.finish()", "precondition(!historical.isCurrent())",
                      "precondition(scan() == nil", "precondition(denied.payload.drafts.isEmpty)"):
            self.assertIn(proof, b)
        self.assertLess(b.index("physicalExportInventory(in:"), b.index("collectDraftFiles()"))

    def test_local_draft_snapshot(self):
        b = source("Backup")
        for proof in ("mediaLeases.acquire", "proof.sourceStamp == stamp", "proof.isUnchanged()",
                      "allowReplacement: false, isCurrent: draftReadCurrent", "draftProofs[staged.name]",
                      "swapped.finish()", "probe.finish()", "conflict.payload.drafts.isEmpty",
                      "samples.allSatisfy", "stale.missingMedia == names.count"):
            self.assertIn(proof, b)
        self.assertLess(b.index("guard projectDrafts(drafts"), b.index("collectDraftFiles()"))
        self.assertLess(b.index("BearyBackupPackage.writeZip"), b.rindex("guard draftSnapshotCurrent()"))

    def test_inputs_and_handoffs(self):
        ui = source("SettingsViewControllerExport")
        for proof in ("currentSessionGeneration", "currentAuthEpoch", "currentClearEpoch",
                      "purgeGeneration", "acceptsLocalMutation", "currentWriteSequence",
                      "strictPeopleProjectionEntries", "strictVoiceTrashItems", "strictBackupVoiceTombstones",
                      "strictBackupVoiceOwners", "BearyEditorPreparedFile.stamp", "result.quote = nil",
                      "ordinaryExportServerAllows", "marks[id] != .delete", "marks[item.id] != .purge",
                      "result.imageKeys = row.images", "verifiedLocalTrash: deleted", "unique(item.id)"):
            self.assertIn(proof, ui)
        self.assertEqual(ui.count("guard let self = self, scope.current() else"), 2)
        self.assertIn("if !pin.scope.current()", ui)
        self.assertNotIn("lockedVerified", ui + source("MarkdownExport"))
        self.assertLess(ui.index("projection(server: mineEntries)"), ui.index("self.exportEntryDict("))
        self.assertIn("pin.scope.accountId == (pin.userId ?? SessionManager.localAccountId)", ui)

    def test_backup_derivatives(self):
        b = source("Backup").split("private func collectRecords()", 1)[1].split("private func mediaKeys", 1)[0]
        for proof in ("requireOwnedFile: true", "!draft.deviceOnly", "!draft.sourcePublished",
                      "draft.committedReceipt == nil", "draft.quoteReferenceOnly", "clean.quoteId = nil",
                      "owners[$0]?.count == 1", "paths[$0]?.count == 1", "projection.reserved",
                      "includedIds.contains($0.entryId)", "draftIDs: Set(payload.drafts"):
            self.assertIn(proof, b)
        self.assertLess(b.index("scope.projection("), b.index("collectExport("))
        self.assertIn("payload.drafts = drafts.compactMap", b)
        self.assertLess(b.index("guard projectDrafts(drafts"), b.index("collectMediaKeys("))

    def test_local_bucket_and_server_provenance_are_separate(self):
        ui = source("SettingsViewControllerExport")
        store = source("DiaryBookStore")
        projection = ui.split("func projection(server:", 1)[1].split("private static func project", 1)[0]
        for proof in ("strictPeopleProjectionEntries", "strictVoiceTrashItems",
                      "strictBackupVoiceTombstones", "strictOrdinaryExportOwners",
                      "ordinaryExportLocalProofAllows", "isCurrent: current", "current() else { return nil }"):
            self.assertIn(proof, projection)
        self.assertIn("private static func project(verifiedLocalRows rows:", ui)
        self.assertIn("let live = (rows + confirmed).filter", ui)
        self.assertIn("row.authorId == accountId && row.isMine != false", store)
        self.assertIn("row.faceLocked == 0 && row.archived == 0", store)
        self.assertIn("ownership.trash.map", ui)
        self.assertIn("localEntries.first?.authorId == nil", ui)

    def test_local_completion_proof_is_physical_and_stable(self):
        store = source("EntrySyncStore")
        body = store.split("static func strictOrdinaryExportOwners(in dir:", 1)[1].split("private static func strictReceiptEntries", 1)[0]
        for proof in ("strictLocalCompletionMarker(from: bytes)", "after == bytes",
                      "BearyEditorPreparedFile.stamp(markerURL) == stamp",
                      "rows.count == marker.entryCount", "rows.isEmpty, genuinelyEmpty()",
                      "BearyEditorPreparedFile.stamp(markerURL) == .absent"):
            self.assertIn(proof, body)
        self.assertIn("marker.accountId == localBucketAccountId", store)

    def test_strict_receipts(self):
        ui = source("SettingsViewControllerExport")
        backup = source("Backup").split("private func finish()")[0]
        self.assertIn("guard let owner = session.handoffLocalOwner()", ui)
        self.assertNotIn("entry.authorId == nil", ui)
        self.assertIn("unresolvedOverlap", ui)
        self.assertIn("verifiedCopy", backup)
        self.assertIn("BearyTranscriptStore.snapshot", backup)
        self.assertNotIn("existingSidecarURL", backup)
        self.assertIn("receiptIsCurrent", backup)


    def test_bound_derivatives(self):
        backup = source("Backup").split("private func collectAttachments", 1)[1].split("private func collectTranscriptSidecars", 1)[0]
        self.assertIn("let hash = item.contentHash", backup)
        self.assertIn("hash: item.contentHash", backup)
        self.assertNotIn("source: source))", backup)
        md = source("MarkdownExport").split("let attachmentsDir =", 1)[1]
        self.assertLess(md.index("verifiedCopy("), md.index("strippedGPSData(raw)"))
        assets = source("ProfileAssetsSync").split("enum BearyExportCollections", 1)[1]
        self.assertIn("createDirectories: false", assets)
        self.assertIn("firstVerifiedMediaData", assets)
        self.assertNotIn("BearyProfileAssetsStore.assetData(forHash: hash)", assets)
        self.assertIn("builder.finish()", source("Backup"))

    # Legacy Python model only. Never evidence of native export behavior.
    def test_synthetic_files(self):
        import io, json, zipfile
        rows = [dict(id="ordinary", text="VISIBLE", quote="SECRET", localOrigin=True)]
        for key in ("locked", "vault", "device", "sample", "deleted", "wrongOwner", "badVersion"):
            rows.append(dict(id="SECRET_" + key, text="SECRET", **{key: True}))
        eligible = [dict(id=x["id"], text=x["text"]) for x in rows if not any(
            x.get(k) for k in ("locked", "vault", "device", "sample", "deleted", "wrongOwner", "badVersion"))]
        ids = {x["id"] for x in eligible}
        sidecars = {x["id"]: x["text"] for x in rows if x["id"] in ids}
        raw = json.dumps([eligible, sidecars]).encode()
        buf = io.BytesIO()
        with zipfile.ZipFile(buf, "w") as z:
            z.writestr("payload.json", raw)
            for name, text in sidecars.items():
                for ext in (".md", ".jpg", ".m4a", ".comment", ".snapshot"):
                    z.writestr(name + ext, text)
        with zipfile.ZipFile(buf) as z:
            self.assertEqual(len(z.namelist()), 6)
            for name in z.namelist():
                self.assertNotIn("SECRET", name)
                self.assertNotIn(b"SECRET", z.read(name))
                self.assertIn(b"VISIBLE", z.read(name))


if __name__ == "__main__":
    unittest.main()
