from pathlib import Path
root = Path(__file__).resolve().parents[1] / "ios/App/App"
def source(name):
    return (root / ("Beary" + name + ".swift")).read_text(encoding="utf8")
crop = source("ComposerCrop").split("func presentCamera()")[1].split("func currentPickerPreviewScope")[0]
assert "BearyLightCamera()" in crop and "UIImagePickerController()" not in crop
assert "Self.admittedPickerMediaWrite(scope)" in crop and "pickerScope: scope" in crop
assert "consumeCameraScope(picker)" in crop and "Self.discardPickerPair" in crop
camera = source("LightCamera")
assert all(x in camera for x in ("availablePhotoCodecTypes", "fileDataRepresentation", "BearyMantisCrop.makeFreeCropViewController", "willResignActiveNotification"))
assert not any(x in camera for x in ("PHPhotoLibrary","URLSession","CLLocationManager","UIImageWriteToSavedPhotosAlbum"))
# Trace the real composer picker callbacks, not just the payload state.
assert "picker.valid =" in crop and "self.currentPickerPreviewScope() == scope" in crop
assert "picker.onFinish =" in crop and "if let value { self.ingestCameraPhoto" in crop
assert "#selector(suspendReview), name: UIApplication.willResignActiveNotification" in camera
assert "scene === self.scene { suspendReview() }" in camera
assert "#selector(sceneInactive(_:)), name: UIScene.didEnterBackgroundNotification" in camera
assert "#selector(sceneEnded(_:)), name: UIScene.didDisconnectNotification" in camera
assert "BearyAppLockManager.didInstallLock" in camera
lock = source("AppLockScene")
assert "lockOverlay = overlay\n        if existing == nil { BearyBroadcast.post(name: Self.didInstallLock" in lock
assert "editor.viewIfLoaded?.isHidden = true" in camera
assert camera.count("self.cropGeneration == generation") == 4
assert "scene === self.scene { cancel() }" in camera
resume = camera.split("func resumeReview()")[1].split("func sceneEnded")[0]
assert "scene?.activationState == .foregroundActive" in resume
assert "self.valid() && !BearyAppLockManager.shared.isLocked" in resume
assert "pending.resume(authorized: authorized)" in resume and "finish(" not in resume
assert camera.count("finish(photo)") == 1 and "let photo = pending.visible" in camera
text = source("ComposerText")
assert "drop.canRemove" in text and "pending.referenceScope == nil" in text
assert "element.reorderBinding == binding" in text and "drop.scope == currentPickerPreviewScope()" in text
print("camera wiring OK")
