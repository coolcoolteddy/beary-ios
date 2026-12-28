#!/usr/bin/env python3
"""Code and catalog contract only; no AVPlayer, URL request, or actual songs."""
import json
from pathlib import Path

root = Path(__file__).resolve().parents[1] / 'ios/App/App'
source = (root / 'BearySong.swift').read_text()
models = (root / 'BearyDraftModels.swift').read_text()
card = (root / 'BearyTimelineCell.swift').read_text()
catalog = json.loads((root / 'Localizable.xcstrings').read_text())['strings']
assert 'guard active == request else { return false }' in models
assert 'let request = Request(songID: songID, id: UUID())' in models
assert 'guard state.finish(request) else { return }' in source
assert 'AVPlayerItemDidPlayToEndTime, .AVPlayerItemFailedToPlayToEndTime' in source
# Both real KVO failure paths retain main-queue terminal delivery and
# exact request identity. DEBUG evidence may be emitted inside the closure.
item = source.split('itemStatusObservation = item.observe', 1)[1].split('playerStatusObservation = nextPlayer.observe', 1)[0]
player = source.split('playerStatusObservation = nextPlayer.observe', 1)[1].split('nextPlayer.play()', 1)[0]
for callback, guard in [(item, 'guard item.status == .failed'), (player, 'guard player.status == .failed')]:
    assert guard in callback
    assert callback.count('DispatchQueue.main.async {') == 1
    assert callback.count('self?.finish(request)') == 1
    assert callback.index(guard) < callback.index('DispatchQueue.main.async {') < callback.index('self?.finish(request)')
assert 'guard editorLease != nil, state.active == request else { return }' in source
assert 'itemStatusObservation?.invalidate()' in source and 'playerStatusObservation?.invalidate()' in source
assert 'for observer in terminalObservers { NotificationCenter.default.removeObserver(observer) }' in source
assert 'BearyBroadcast.post(name: Self.changedName)' in source
assert 'if window != nil, boundSong != nil' in source
assert 'playButton.bind(song: nil, showsTransportIcon: true)' in source
assert 'songs[sender.tag] == song' in source
assert 'entryID == sender.boundEntryID' in source and '!isLockFoamActive, let song = sender.boundSong' in source
assert 'if !locked, let song = BearySongStore.song(entryId: entry.id)' in card
assert 'songButton.bind(song: song, entryID: entry.id, showsTransportIcon: false)' in card
assert 'cell.playButton.bind(song: song, showsTransportIcon: true)' in source
assert 'accessibilityLabel = String(format: NSLocalizedString("song.playback_action_format"' in source
for key in ['composer.voice.play', 'composer.voice.pause', 'song.open_apple_music', 'song.playback_unavailable', 'song.playback_action_format']:
    for language in ['zh-Hans', 'en']:
        assert catalog[key]['localizations'][language]['stringUnit']['value']
print('Song action identity, multicast observation, reuse/lock guards and AX catalog contracts pass')
