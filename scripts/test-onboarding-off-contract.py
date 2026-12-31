from pathlib import Path

app = Path(__file__).resolve().parents[1] / "ios/App/App"
source = (app / "BearyImportOnboardingSheet.swift").read_text(encoding="utf8")
for path in app.glob("*.swift"):
    text = path.read_text(encoding="utf8")
    for trigger in ("BearyPlantOnboardingViewController(", "BearyImportOnboarding.presentIfNeeded", "BearyImportOnboarding.devReplay", "case plantonboarding"):
        assert trigger not in text, (path, trigger)

launch = source.split("static func captureLaunchEligibility()", 1)[1].split("static func markSeen()", 1)[0]
assert "markSeen()" not in launch and "set(true, forKey: seenKey)" not in launch
assert "set(true, forKey: pendingKey)" not in source
assert launch.index("set(true, forKey: initializedKey)") < launch.rindex("removeObject(forKey: pendingKey)")
assert launch.index("guard !defaults.bool(forKey: initializedKey)") < launch.index("defer {")
for guard in ("seenKey", "pendingKey", "hasExplicitSyncPreference", "seededKey", "beary.importOnboarding.seen",
              "hasPriorSession", "hasCachedSession", "guard let existing", "sampleEntryIds", "allSatisfy"):
    assert launch.index(guard) < launch.index("BearyCloudKitSync.isEnabled = false")
assert launch.count("isEnabled =") == 1
scene = (app / "SceneDelegate.swift").read_text(encoding="utf8")
assert scene.count("BearyImportOnboarding.captureLaunchEligibility()") == 1
assert "if !veilWasPresent, launchVeilView == nil {" in scene
assert "BearyAnnouncementCenter.shared.checkOnLaunch(from: self)" in scene
print("Launch routes and sync initialization guards passed")
