from pathlib import Path

app = Path(__file__).resolve().parents[1] / "ios/App/App"
source = (app / "BearyImportOnboardingSheet.swift").read_text(encoding="utf8")
for path in app.glob("*.swift"):
    text = path.read_text(encoding="utf8")
    for trigger in ("BearyPlantOnboardingViewController(", "BearyImportOnboarding.presentIfNeeded", "BearyImportOnboarding.devReplay", "case plantonboarding",
                    "BearyAnnouncementCenter", "BearyAnnouncementSheet", "BearyForceUpdate",
                    "BearySoftUpdateSheetViewController", "/beary/api/app-announcements", "func requestPublic<"):
        assert trigger not in text, (path, trigger)

launch = source.split("static func captureLaunchEligibility()", 1)[1].split("static func markSeen()", 1)[0]
assert "markSeen()" not in launch and "set(true, forKey: seenKey)" not in launch
assert "set(true, forKey: pendingKey)" not in source
assert launch.index("set(true, forKey: initializedKey)") < launch.rindex("removeObject(forKey: pendingKey)")
delegate = (app / "AppDelegate.swift").read_text(encoding="utf8")
assert delegate.index("restoreAdmission.blocked") < delegate.index("captureStoreBeforeLaunchWrites()") < delegate.index("resumeClearLocalDataIfNeeded()")
assert "loadReadableEntries" not in source
assert "guard let empty = initialStoreEmpty else { return }" in launch
assert launch.index("guard let empty") < launch.index("set(true, forKey: initializedKey)")
for guard in ("seenKey", "pendingKey", "hasExplicitSyncPreference", "seededKey", "beary.importOnboarding.seen",
              "hasPriorSession", "hasCachedSession", "if empty"):
    assert source.index(guard) < source.index("BearyCloudKitSync.isEnabled = false")
cloud = (app / "BearyCloudKitSync.swift").read_text(encoding="utf8")
assert "guard hasExplicitSyncPreference else" in cloud
assert "return !installDefaultSuspended" in cloud
store = (app / "BearyEntrySyncStore.swift").read_text(encoding="utf8")
probe = store.split("static func emptyInstallStore", 1)[1].split("static func accountDir", 1)[0]
for token in ("Darwin.lstat", "ENOENT", "contentsOfDirectory", "localBucketAccountId"):
    assert token in probe
for token in ("createDirectory", "loadDay", "fileExists", "Data(contentsOf"):
    assert token not in probe
assert launch.count("isEnabled =") == 1
scene = (app / "SceneDelegate.swift").read_text(encoding="utf8")
assert scene.count("BearyImportOnboarding.captureLaunchEligibility()") == 1
appear = scene.split("override func viewDidAppear(_ animated: Bool)", 1)[1].split("// 搜索打开卡修：首屏后空闲预热搜索页", 1)[0]
assert appear.index("BearyColdStartSync.noteFirstScreenShown(") < appear.index("runLaunchVeilIfNeeded()") < appear.index("considerAgePresentation()")
assert appear.count("considerAgePresentation()") == 1
assert "BearyPlusDowngradeNotice.hasPendingNotice" in scene
print("Launch routes and sync initialization guards passed")

# Synthetic launch matrix. A cleared disk alone never supersedes defaults.
def boot(empty, *, initialized=False, history=False, choice=None, session=False):
    if initialized or history or choice is not None:
        return True, choice, 0
    if empty is None:
        return False, None, 0
    if empty and not session:
        return True, False, 1
    return True, None, 0

assert boot(True) == (True, False, 1)
assert boot(None) == (False, None, 0)
assert boot(False) == boot(True, history=True) == boot(True, session=True) == (True, None, 0)
for choice in (True, False):
    assert boot(True, choice=choice) == (True, choice, 0)
    assert boot(None, choice=choice) == (True, choice, 0)
for choice in (None, True, False):
    assert boot(True, initialized=True, choice=choice) == (True, choice, 0)
assert source.count("!defaults.bool(forKey: initializedKey)") == 2
assert source.index("if hasHistory(defaults)") < source.index("emptyInstallStore(root:")
assert launch.index("guard let empty") < launch.index("!hasHistory(defaults)")
assert launch.index("isEnabled = false") < launch.index("set(true, forKey: initializedKey)")
print("Fresh, uncertain, upgrade, explicit choice and post-clear launch matrix passed")
