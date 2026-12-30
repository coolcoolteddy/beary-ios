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
text = source("ComposerText")
assert "drop.canRemove" in text and "pending.referenceScope == nil" in text
assert "element.reorderBinding == binding" in text and "drop.scope == currentPickerPreviewScope()" in text
print("camera wiring OK")
