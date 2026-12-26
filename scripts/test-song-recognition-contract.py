#!/usr/bin/env python3
"""Song picker source contracts. No microphone, network, diary or player."""
from pathlib import Path

app = Path(__file__).resolve().parents[1] / "ios/App/App"
source = (app / "BearySong.swift").read_text(encoding="utf-8")
picker, composer = source.split("final class BearySongPickerViewController", 1)[1].split(
    "extension BearyComposerViewController", 1)
toolbar = (app / "BearyComposerToolbar.swift").read_text(encoding="utf-8")
owner = (app / "BearyBookmarkStore.swift").read_text(encoding="utf-8")


def method(signature):
    return picker.split("func " + signature, 1)[1].split("\n    }", 1)[0]


def ordered(body, *parts):
    offset = 0
    for part in parts:
        offset = body.index(part, offset) + len(part)


# The button is a projection of the current attempt, never of result identity.
assert picker.count("listenButton.setTitle(") == 1
assert "didSet { updateListenButton() }" in picker
ordered(method("updateListenButton"), "shazamSession == nil", '"song.listen"',
        '"song.listening"', "listenButton.setTitle(title")
start = method("listen()")
ordered(start, "guard canInteract", "recordPermission != .denied", "stopListening()", "return",
        "cancelRequests()", "let session = SHSession()",
        "shazamSession = session", "try audio.setCategory(.record, mode: .measurement)",
        "try audio.setActive(true)", "format.channelCount > 0", "format.sampleRate > 0",
        "finishListening(session)", "input.installTap", "audioEngine = engine",
        "#selector(engineChanged(_:))", "object: engine", "try engine.start()", "catch", "finishListening(session)")
assert "asyncAfter" not in start and "Timer" not in start
assert picker.count("SHSession()") == picker.count("AVAudioEngine()") == 1
assert "requestRecordPermission" not in picker and "setActive(false" not in picker
assert "if let session = shazamSession { finishListening(session) }" in method("stopListening")
assert picker.count("removeTap(") == picker.count("engine.stop()") == 1
ordered(method("finishListening"), "guard shazamSession === session else { return }",
        "session.delegate = nil", "if let engine = audioEngine", "removeObserver", "object: engine",
        "engine.inputNode.removeTap(onBus: 0)", "engine.stop()", "audioEngine = nil",
        "shazamSession = nil", "guard let song, canInteract", "songs = [song]", "tableView.reloadData()")
ordered(method("engineChanged"), "note.object as? AVAudioEngine", "DispatchQueue.main.async",
        "self?.audioEngine === engine", "!engine.isRunning", "self?.stopListening()")
ordered(method("session(_ session: SHSession, didFind"), "mediaItems.first.flatMap",
        "guard let title = item.title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }",
        "DispatchQueue.main.async", "finishListening(session, song: song)")
ordered(method("session(_ session: SHSession, didNotFind"), "DispatchQueue.main.async",
        "finishListening(session)")
assert "cancelRequests()" in method("viewWillDisappear")
ordered(method("cancelRequests"), "searchTask?.cancel()", "stopListening()")
ordered(method("checkPresentation"), "guard isCurrentPresentation() else { cancelRequests()",
        "didEnterBackgroundNotification", "interruptionNotification", "audioEngine?.isRunning == false",
        "recordPermission == .denied", "stopListening()")
assert "#selector(checkPresentation(_:))" in picker

# Search callbacks check cancellation and presentation at the actual UI write.
search = method("searchTextChanged")
admit = "guard !Task.isCancelled, self?.canInteract == true else { return }"
ordered(search, "cancelRequests()", "showRecent()", "emptyView.isHidden = true",
        "Task.sleep", admit, "try await Self.searchCatalog", "await MainActor.run", admit,
        "self?.songs = found", "catch", "await MainActor.run", admit, "self?.songs = []")
ordered(method("playTapped"), "canInteract", "songs[sender.tag] == song",
        "stopListening()", "BearySongPlayer.shared.toggle")
ordered(method("tableView(_ tableView: UITableView, didSelectRowAt"), "guard canInteract",
        "songs.indices.contains", "cancelRequests()", "recordRecent(", "onPick?(", "dismiss(")
assert picker.count("onPick?(") == 1 and "setSelectedSong" not in picker
ordered(composer, "metadataPickerGeneration == generation && acceptsMetadata(scope)",
        "editingEntry?.id == entryID", "let isCurrent =", "self.acceptsSongAction(",
        "picker.isCurrentPresentation = isCurrent", "guard isCurrent()", "setSelectedSong(song)")
assert "scope == currentMetadataScope()" in toolbar and "owner: BearyBookmarkStore.currentOwner()" in toolbar
assert "sessionGeneration: SessionManager.shared.currentSessionGeneration" in owner
assert "authEpoch: BearyAPI.shared.authEpoch" in owner
print("PASS song recognition, search cancellation, presentation and selection source contracts")
