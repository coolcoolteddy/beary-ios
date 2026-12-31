#!/usr/bin/env python3
"""Production source wiring + synthetic policy/result model, not native memory measurement."""
from pathlib import Path
from itertools import product
import re

root = Path(__file__).resolve().parents[1]
source = (root / "ios/App/App/BearyComposerPublish.swift").read_text()
policy = (root / "ios/App/App/BearyGuestPublishPolicy.swift").read_text()
route = source.split("func performUpdate(trimmed:", 1)[1].split("private func failEditSave", 1)[0]
assembly = source.split("static func assembleEditMedia(snapshot:", 1)[1].split("private static func fileSize(of url:", 1)[0]
upload = source.split("private func uploadEditMedia(_ uploads:", 1)[1].split("private func commitEditSave", 1)[0]
assert "!deviceOnly && !guestLocalEdit && hasTransport" in policy
assert route.count("BearyGuestPublishPolicy.shouldUploadEditMedia") == 1
assert "deviceOnly: deviceOnly, guestLocalEdit: guestLocal, hasTransport: true" in route
assert "let deviceOnly = copyRequested ||" in route
assert route.index("let collectTransportUploads =") < route.index("let mediaSnapshot = makeEditMediaSnapshot()") < route.index("saveEditCheckpointNow")
assert re.search(r"includePendingMedia: pendingLocal,\s+collectTransportUploads: collectTransportUploads", route)
assert route.index("guard !isEditOriginMismatch()") < route.index("let requestOriginAccountId") < route.index("let collectTransportUploads")
assert route.index("guard saved, attemptIsCurrent() else") < route.index("Self.assembleEditMedia(")
assert route.index("guard attemptIsCurrent(), let assembled = assembled, (copyRequested || attachments != nil),") < route.index("let transport = collectTransportUploads") < route.index("self.uploadEditMedia(")
assert route.index("guard let self = self, self.editSaveGeneration == generation else", route.index("self.uploadEditMedia(")) < route.index("self.commitEditSave(")
assert "if collectTransportUploads { uploads.append(upload()) }" in assembly
assert assembly.count("uploads.append(") == 1
assert assembly.count("collectUpload(.image(") == 2
assert assembly.count("collectUpload(.video(") == 3
assert "strippedGPSData" in assembly and "originalUploadMimeTypes.contains(mime)" in assembly
assert "guard snapshot.videoIntent != .unresolved else { return nil }" in assembly
assert "if item.uploadMode == .original, !assembledOriginal" in assembly
assert "if let liveData = item.liveVideoData, !liveData.isEmpty" in assembly
assert "let liveHash = try? BearyCloudKitSync.cacheMediaFile(" in assembly
assert "liveVideos[imageKey] = liveKey" in assembly
assert "guard ensure(key) else { return nil }" in assembly
assert "editorEnsurePersistentMedia(forKey: key, clearTicket: editorClearTicket)" in assembly
assert assembly.index("guard ensure(key)") < assembly.index("return EditMediaAssembly(")
assert "guard isCurrent(), let transport = transport, let first = uploads.first else" in upload


def model(items, device_only, guest_local, available_transport, *, saved=True, current_scope=True):
    if not saved:
        return None
    collect = not device_only and not guest_local
    reference_keys, uploads, validation = [], [], []
    seen = set()
    for item, main, live, valid in items:
        validation.append((item, main, live))
        if not valid:
            return None
        if main in seen:
            continue
        seen.add(main)
        reference_keys.append((main, live))
        if collect:
            uploads.append((main, live))
    # Scope/generation guard remains necessary even when no upload ran.
    if not current_scope:
        return None
    return reference_keys, uploads, validation, bool(collect and available_transport)


fixtures = [
    ("HDR-image", "synthetic-hdr-hash", None, True),
    ("LivePhoto", "synthetic-still-hash", "synthetic-motion-hash", True),
    ("duplicate", "synthetic-still-hash", "synthetic-motion-hash", True),
    ("video+poster", "synthetic-video-hash", "synthetic-poster-hash", True),
]
synced = model(fixtures, False, False, True)
for device, guest, available in product((False, True), repeat=3):
    result = model(fixtures, device, guest, available)
    assert result[0] == synced[0] and result[2] == synced[2]
    assert result[1] == ([] if device or guest else synced[1])
    assert result[3] == bool(not device and not guest and available)
    # Failure remains blocking in every path, including explicit local-only.
    assert model(fixtures + [("bad-live", "fixture-missing", None, False)], device, guest, available) is None
    assert model(fixtures, device, guest, available, saved=False) is None
    assert model(fixtures, device, guest, available, current_scope=False) is None
print("local edit transport byte collection / source authority contract passed")
