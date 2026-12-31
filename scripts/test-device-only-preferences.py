"""Offline wiring checks. The loopback and marker tests run in BearyCoreTests."""
from pathlib import Path
import unittest

APP = Path(__file__).resolve().parents[1] / "ios/App/App"


def source(name):
    return (APP / (name + ".swift")).read_text(encoding="utf-8")


class DevicePreferences(unittest.TestCase):
    def test_comment_media_scope_does_not_filter_draft_or_attachment_offers(self):
        lan = source("BearyLANSyncTransport")
        for method in ("pullAttachmentBytes", "pullDraftMediaBytes"):
            self.assertIn("self." + method + "(scope: scope, ticket: ticket, hashes: offer, index: 0", lan)
        self.assertIn("self.pullProfileAssetBytes(scope: scope, ticket: ticket, hashes: offer.filter(Set(remote.liveCommentImageHashes).contains)", lan)

    def test_no_exchange_or_background_leg(self):
        code = "\n".join(p.read_text(encoding="utf-8") for p in APP.glob("*.swift"))
        for token in ("func syncSettings(", "serveSyncSettings(", "settingsAccountId:",
                      "onKickSettingsLeg", "onAbandonStuckSettingsLeg", "/api/account/settings",
                      "BearySettingsSyncExchangeHook", "BearySettingsSync.shared.setAccount",
                      "BearySettingsSync.shared.kick", "NSUbiquitousKeyValueStore"):
            self.assertNotIn(token, code)
        legs = source("BearyEntrySync").split("enum BearySyncLeg:", 1)[1].split("var title:", 1)[0]
        self.assertNotIn("case settings", legs)
        for leg in ("drafts", "books", "bookmark", "profileAssets", "attachments", "templates"):
            self.assertIn("case " + leg, legs)

    def test_preferences_restore_only(self):
        local = source("BearySettingsSync")
        for token in ("applyRemote(", "scheduleChangeSync(", "applyBucket(", "BearySyncRouter",
                      "beary_settings_bucket_", "BearySyncTransport"):
            self.assertNotIn(token, local)
        self.assertEqual(local.count("applyLocal("), 2)
        restore = local.split("static func applyBackupSnapshot(", 1)[1]
        for token in ("applyLocal(entry)", "currentAccountId() == accountId",
                      "currentSessionGeneration == session", "currentAuthEpoch == epoch",
                      "BearySettingsBackupMerge.winners", "shared.stampMeta"):
            self.assertIn(token, restore)
        for token in ("BearySettingsSync.backupSnapshot()", "BearySettingsSync.applyBackupSnapshot("):
            self.assertIn(token, source("BearyBackup"))

    def test_legacy_peer_reply_is_empty(self):
        lan = source("BearyLANSyncIncoming")
        legacy = lan.split("case Self.opSyncSettings:", 1)[1].split("case Self.opSyncDrafts:", 1)[0]
        self.assertIn('["settings": [[String: Any]]()]', legacy)
        self.assertNotIn("payload[", legacy)
        self.assertNotIn("peerServer", legacy)
        self.assertIn("guard op != Self.opSyncSettings", lan)

    def test_personal_profile_stays_local(self):
        for name in ("BearyLANSyncTransport", "BearyLANSyncIncoming"):
            lan = source(name)
            self.assertNotIn("avatarDataBase64", lan)
            self.assertIn(".diaryOnly", lan)
        for name in ("BearyEntrySyncProfileAssets", "BearyLANLocalStoreServer"):
            self.assertIn("commentsOnly: true", source(name))
        self.assertIn("if commentsOnly { merged.avatar = local.avatar }", source("BearyProfileAssetsSync"))
        self.assertIn("name == BearyCloudKitRecord.avatarRecordName", source("BearyCloudKitSync"))
        for name in ("BearyEditProfileViewControllerSave", "BearyNativePending"):
            self.assertNotIn('"display_name"', source(name))
        self.assertNotIn("record.displayName", source("BearyEditProfileViewControllerFetch"))
        self.assertIn("BearyLocalDisplayName.retainingLocalProfile($0, current: self.currentUser)", source("SessionManager"))

    def test_profile_helpers_are_compiled_in_app_and_hostless_tests(self):
        project = (APP.parent / "App.xcodeproj/project.pbxproj").read_text(encoding="utf-8")
        phases = [part.split(");", 1)[0] for part in project.split("isa = PBXSourcesBuildPhase;")[1:]]
        for marker in ("SessionManager.swift", "BearyLANSyncTests.swift"):
            phase, = [part for part in phases if f"/* {marker} in Sources */" in part]
            for shared in ("BearyAPIModels", "BearyProfileAssetsSync", "BearyDraftStore",
                           "BearyCloudKitMapping", "BearyCloudKitSync"):
                self.assertIn(f"/* {shared}.swift in Sources */", phase)
        profile = source("BearyProfileAssetsSync")
        self.assertIn("enum BearyLocalDisplayName {", profile)
        self.assertIn("static func retainingLocalProfile(", profile)
        tests = (APP.parent / "BearyCoreTests/BearyLANSyncTests.swift").read_text(encoding="utf-8")
        self.assertNotIn("SessionManager.retainingLocalProfile", tests)
        self.assertIn("BearyLocalDisplayName.retainingLocalProfile(", tests)

    def test_legacy_nickname_is_a_local_presentation_only(self):
        session = source("SessionManager")
        self.assertIn("presenting(currentUser, owner: handoffLocalOwner())", session)
        self.assertIn("BearyLocalDisplayName.removeAccountName(accountId)", session)
        self.assertIn("BearyLocalDisplayName.clearAccountNames()", source("BearySettingsViewControllerDelete"))
        for ui in ("BearyChromeLoginGate", "BearySettingsViewControllerActions", "BearySettingsViewControllerAccount"):
            self.assertIn(".localPresentationUser", source(ui))
        editor = source("BearyEditProfileViewControllerSave")
        self.assertIn("session.handoffLocalOwner() == owner", editor)
        self.assertIn("saveAccountName(nameValue, owner: owner, ticket: localProfileTicket)", editor)
        pending = editor.split("BearyPendingProfileEdit.record(BearyPendingProfileEdit.Record(", 1)[1].split("))", 1)[0]
        self.assertNotIn("nameValue", pending)
        self.assertNotIn("committedDisplayName", pending)

    def test_cloud_replay_and_sends(self):
        cloud = source("BearyCloudKitSync")
        for token in ("if Self.isDevicePreference(recordName) { continue }",
                      "!Self.isDevicePreference(change.record.recordID.recordName)",
                      "record.recordType != Kind.setting", "filter(Self.isLegacyPurgeRecordName)",
                      "if Self.isDevicePreference(name) { return false }",
                      "created.state.remove(pendingRecordZoneChanges: restoredPending)",
                      "BearyCloudKitRecord.isEncryptionMarker(change.record)"):
            self.assertIn(token, cloud)


if __name__ == "__main__":
    unittest.main()
