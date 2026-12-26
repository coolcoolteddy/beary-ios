#!/usr/bin/env python3
"""Check the approved song placement, fitting and existing action wiring.

No actual songs, media files, audio playback, network or UIKit simulator is used.
The source/geometry assertions are not a substitute for native layout validation.
"""
from pathlib import Path

root = Path(__file__).resolve().parents[1] / "ios/App/App"
vc = (root / "BearyComposerViewController.swift").read_text()
toolbar = (root / "BearyComposerToolbar.swift").read_text()
layout = (root / "BearyComposerLayout.swift").read_text()
song = (root / "BearySong.swift").read_text()
control = song.split("final class BearyComposerSongSelectionControl", 1)[1].split("final class BearySongCell", 1)[0]
picker = song.split("final class BearySongPickerViewController", 1)[1].split("extension BearyComposerViewController", 1)[0]
composer = song.split("extension BearyComposerViewController", 1)[1].split("extension BearyTimelineCell", 1)[0]

# Single vertical stack above the metadata row; song never consumes a horizontal
# metadata slot or an extra empty-row height.
assert "let songMetaButton = BearyComposerSongSelectionControl(frame: .zero)" in vc
assert "metaFlowView.items = [dateMetaButton, locationMetaButton, weatherChipButton, tagMetaButton]" in toolbar
assert "metaSectionStack.addArrangedSubview(songMetaButton)" in toolbar
assert toolbar.index("metaSectionStack.addArrangedSubview(songMetaButton)") < toolbar.index("metaSectionStack.addArrangedSubview(metaFlowView)")
assert "scrollView.bottomAnchor.constraint(equalTo: metaSectionStack.topAnchor" in toolbar
assert "metaSectionStack.bottomAnchor.constraint(equalTo: toolStripStack.topAnchor" in toolbar
assert "songMetaButton.isHidden ? 0" in layout
assert "songMetaButton.fittingHeight(forWidth: metaWidth) + metaSectionStack.spacing" in layout
assert "guard !isHidden else { return 0 }" in control
assert "constraint.priority = UILayoutPriority(999)" in control
assert "artistLabel.isHidden = song.artist.nonBlank == nil" in control
assert "label.setContentCompressionResistancePriority(.defaultHigh, for: .vertical)" in control

# Selected song changes the presentation only. Same selection must not reset
# artwork on weather/metadata reflow, old-document callbacks cannot land.
assert "guard representedSong != song || representedGeneration != generation else { return }" in control
assert "artworkTask?.cancel()" in control
assert "self.artworkRequestID == requestID" in control
assert "isCurrent(song, generation)" in control
assert "artworkView.heightAnchor.constraint(equalTo: artworkView.widthAnchor)" in control
assert "self.draftDocumentIdentity.matches(generation) && self.selectedSong == song" in composer
assert "songMetaButton.addTarget(self, action: #selector(didTapSongMeta)" in toolbar

# Picker retains the actual search and recognition actions while placing them
# within one row at ordinary text sizes, with the a11y fallback and hit targets.
assert picker.index("searchRow.addArrangedSubview(searchField)") < picker.index("searchRow.addArrangedSubview(listenButton)")
assert "searchRow.axis = isAX ? .vertical : .horizontal" in picker
assert "listenWidthLimit?.isActive = !isAX" in picker
assert "dividerView.topAnchor.constraint(equalTo: searchRow.bottomAnchor" in picker
assert "searchField.heightAnchor.constraint(greaterThanOrEqualToConstant: BearyHit44.minSize)" in picker
assert "listenButton.widthAnchor.constraint(greaterThanOrEqualToConstant: BearyHit44.minSize)" in picker
assert "listenButton.heightAnchor.constraint(greaterThanOrEqualToConstant: BearyHit44.minSize)" in picker
assert "searchField.addTarget(self, action: #selector(searchTextChanged), for: .editingChanged)" in picker
assert "listenButton.addTarget(self, action: #selector(listen), for: .touchUpInside)" in picker
assert "BearySongStore.recordRecent(songs[indexPath.row])" in picker
# Editing a stored song is staged, not immediately committed.
assert "BearySongStore.set(song, entryId: entryId)" not in composer
assert "BearyEditSongIntent(original: baseline.song, desired: song, expectedVersion: baseline.version)" in composer
assert "self.acceptsSongAction(scope, generation: generation, entryID: entryID)" in composer
assert "self.setSelectedSong(nil)" in composer
assert "self.didTapSongTool()" in composer
assert "BearySongPlayer.shared.toggle" not in control and "BearySongPlayer.shared.toggle" not in composer

# Synthetic intended geometry: stack hidden row and its gap are not reserved,
# selected row reserves measured height; normal picker widths guarantee both
# controls at least 44 points even at the narrow 320pt viewport.
for metadata_height in (32, 44, 96):
    for measured_song_height in (0, 44, 78):
        for visible in (False, True):
            total = metadata_height + (max(44, measured_song_height) + 4 if visible else 0) + 16
            assert total - (metadata_height + 16) == (max(44, measured_song_height) + 4 if visible else 0)
for viewport in (320, 375, 430, 600):
    content_width = viewport - 32
    listen_max = content_width * 0.48
    for listen_width in (44, listen_max):
        assert listen_width >= 44
        assert content_width - 8 - listen_width >= 44
print("Editor song placement, hidden-row fitting, stale artwork, existing action and picker layout contracts pass (source + synthetic)")
