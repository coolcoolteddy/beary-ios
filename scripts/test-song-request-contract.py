#!/usr/bin/env python3
"""Run production song I/O entry points without UIKit, accounts or external I/O."""
from pathlib import Path
import json
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
app = root / 'ios/App/App'
source = (app / 'BearySong.swift').read_text()
composer = (app / 'BearyComposerViewController.swift').read_text()
toolbar = (app / 'BearyComposerToolbar.swift').read_text()
models = (app / 'BearyDraftModels.swift').read_text()
card = (app / 'BearyTimelineCell.swift').read_text()
timeline = (app / 'BearyTimelineViewController.swift').read_text()
timeline_table = (app / 'BearyTimelineTableView.swift').read_text()
timeline_entry = (app / 'BearyTimelineEntry.swift').read_text()
columns = (app / 'SceneDelegate.swift').read_text()
pages = (app / 'BearyChromePages.swift').read_text()
clear = (app / 'BearyDraftStore.swift').read_text()


def section(text, start, end):
    a = text.index(start)
    return text[a:text.index(end, a)]


# UIKit wiring, checked separately from URLProtocol execution below.
assert source.count('.loadOnTap(') == 3
assert 'performEditorTap(artworkOnly: false)' in section(source, 'func playbackTapped()', '\n    }')
assert 'self?.performEditorTap(artworkOnly: true)' in source
assert 'self?.playTapped(button, artworkOnly: true)' in source and 'self?.songTapped(button, artworkOnly: true)' in card
assert '#selector(pickerPrimaryTap(_:))' in source and '#selector(timelinePrimaryTap(_:))' in card
assert 'songTapped(sender, artworkOnly: false)' in source
assert 'cancelSongRequests()' in section(card, 'override func prepareForReuse()', '\n    }')
assert 'cancelSongRequests()' in section(card, 'private func configureSealedCard(', '\n    }')
assert 'footStack.insertArrangedSubview(chip, at: 0)' in card and 'footStack.insertArrangedSubview(add, at: 0)' in card
for handler in ('performEditorTap(', 'playTapped(', 'songTapped('):
    body = section(source, 'func ' + handler, '\n    }')
    assert 'action.perform(load:' in body and 'artworkOnly: artworkOnly' in body
    assert body.index('.loadOnTap(') < body.index('}, transport:') < body.index('BearySongPlayer.shared.toggle')
    assert '.loadOnTap(' in body and 'isCurrent:' in body
assert 'dataTask(' not in source and 'URLSession' not in card
assert source.count('session.data(') == 2
assert 'cell.playButton.cachedArtwork()' in source and 'playbackButton.cachedArtwork()' in source
assert 'songButton.cachedArtwork()' in card
assert 'boundOwner == BearyBookmarkStore.currentOwner()' in source
assert 'if window == nil { cancelRequests() }' in source
assert 'artwork.cancel()' in section(source, 'func cancelRequests()', '\n    }')
assert 'BearySongPlayer.shared.stop(request)' in source
assert 'guard editorLease == nil else { return }' in source
assert 'sender.previewRequest = BearySongPlayer.shared.toggle(song)' in source
assert 'cell.playButton.cancelRequests()' in source
for name in ('pageDidLeave()', 'viewWillDisappear('):
    assert 'cancelVisibleSongRequests()' in section(timeline, 'func ' + name, '\n    }')
assert 'cancelSongRequests()' in section(timeline, 'func tableView(_ tableView: UITableView, didEndDisplaying', '\n    }')

assert pages.index('timelineVC?.pageDidLeave()') < pages.index('outgoing.isUserInteractionEnabled = false')
assert 'timelineVC?.setSyncRefreshPageVisible(timelineColumnVisible)' in columns
assert 'songHost?.presentSongButton(songButton, in: self)' in card
assert 'retireSongPresentation()' in section(card, 'func cancelSongRequests()', '\n    }')
assert 'if window == nil, boundEntryID != nil { retireSongPresentation() }' in source
assert 'if view.isHidden || !view.isUserInteractionEnabled' in source
assert 'BearyLocalClearDurableState.acceptsLocalMutation(boundClear)' in source
assert 'bindingID = nil' in section(source, 'func retireSongPresentation()', '\n    }')
assert 'self.bindingID == id, self.admitsTap' in source
assert 'sender.admitsTap' in section(source, 'func songTapped(', '\n    }')

# Use the production Swift methods with stand-ins for framework objects.
# The only networking session is injected and intercepted by URLProtocol.
code = (root / 'scripts/fixtures/SongRequestTests.swift').read_text()
code += section(models, 'struct BearySong: Codable', '\n}') + '\n}\n'
code += section(models, 'struct BearySongPlaybackState {', '\n}') + '\n}\n'
code += (app / 'BearySongCatalogLogic.swift').read_text()
code += '\n' + section(source, '@MainActor\nfinal class BearySongArtwork', '/// A thin handwritten')
code += '\nextension SongRequestTests {\n' + section(source, '    private struct ITunesResponse', '    // MARK: - ShazamKit') + '}\n'
code += section(source, 'enum BearySongTapAction:', '/// Shared action semantics')
routes = (root / 'scripts/fixtures/SongRouteTests.swift').read_text()
owner = (app / 'BearySyncTransport.swift').read_text().split('struct BearyBookmarkProjection: Equatable {', 1)[1]
button = section(source, 'final class BearySongPlaybackButton:', '/// Rendering only looks up local bytes.')
def method(text, signature):
    return section(text, signature, '\n    }') + '\n    }\n'

control = section(source, 'final class BearyComposerSongSelectionControl:', 'final class BearySongCell:')
picker = section(source, 'final class BearySongPickerViewController:', '    func loadOriginalEditSongIfNeeded')
appear = method(composer, 'override func viewDidAppear(')
disappear = method(composer, 'override func viewWillDisappear(')
assert appear.index('validateInitialHandoffPresentation()') < appear.index('songMetaButton.composerVisible = true')
assert disappear.index('songMetaButton.composerVisible = false') < disappear.index('songMetaButton.stopPreview()')
assert composer.count('songMetaButton.composerVisible =') == 2
assert 'picker.isCurrentPresentation = isCurrent' in source
assert 'composerVisible' not in method(source, 'private func acceptsSongAction(')
assert 'playButton.bind(song: nil' in method(source, 'override func prepareForReuse()')
assert 'searchTextChanged()' not in method(picker, 'func checkPresentation(')
assert 'reloadData()' not in method(picker, 'func checkPresentation(')
code += section(models, 'struct BearyDraftDocumentIdentity {', '\n}') + '\n}\n'
parts = {
    'owner': method(owner, 'struct Owner: Equatable'),
    'stop': method(source, 'func stop(_ request:'),
    'button': (section(button, 'private(set) var boundSong:', '    fileprivate let artwork =')
               + section(button, 'fileprivate var previewRequest:', '    @objc private func revokeSongRequests')
               + section(button, 'func revokeSongRequests', '    deinit')
               + method(button, 'override func didMoveToWindow()')
               + method(button, 'private func refreshPlaybackAction()')),
    'picker': (method(picker, 'private var canInteract:')
               + method(picker, 'override func viewWillDisappear(') + method(picker, 'private func cancelRequests(')
               + method(picker, 'func checkPresentation(')
               + method(source, 'func pickerPrimaryTap(') + method(source, 'private func playTapped(')
               + 'func primary(_ sender: BearySongPlaybackButton) { pickerPrimaryTap(sender) }\n'
               + 'func secondary(_ sender: BearySongPlaybackButton) { playTapped(sender, artworkOnly: true) }'),
    'presentationScope': (section(method(source, 'func didTapSongTool()'), 'let scope = currentMetadataScope()', '        let picker =')
                          + section(method(source, 'func didTapSongTool()'), 'let isCurrent =', '        picker.onPick')),
    'editor': (section(control, 'var composerVisible =', '    @objc private func selectionTapped')
               + method(control, 'func playbackTapped()') + method(control, 'private func performEditorTap(')
               + method(control, 'func bind(song:')),
    # Keep both lifecycle entry points and all admission gates. Omit unrelated
    # UI effects (weather, toolbar, video, typing) after the song transitions.
    'composer': (method(composer, 'struct MetadataScope: Equatable')
                 + method(toolbar, 'func currentMetadataScope(') + method(toolbar, 'func acceptsMetadata(')
                 + method(source, 'func refreshSongMeta(') + method(source, 'private func acceptsSongAction(')
                 + section(appear, 'override func viewDidAppear(', '        #if DEBUG') + '    }\n'
                 + section(disappear, 'override func viewWillDisappear(', '        retireRealtimeEditor()')
                 + section(disappear, 'if isBeingDismissed {', '            reanchorToolbarForDismiss()') + '        }\n    }\n'),
    'cell': (method(source, 'func songTapped(') + method(source, 'func timelinePrimaryTap(')
             + section(card, 'private weak var songHost:', '    override func prepareForReuse()')),
    'clear': section(clear, 'struct LocalMutationTicket:', '    /// One lifecycle event'),
    'visibility': section(timeline, 'var syncRefreshAppearanceSuspended = true', '    /// 置顶区分区标识'),
    'host': (method(timeline_entry, 'func setSyncRefreshPageVisible(')
             + section(timeline, 'func presentSongButton(', '    /// 独立圣诞飘雪入口')
             + method(timeline, 'func pageDidEnter()')
             + method(timeline, 'override func viewWillDisappear(')
             + method(timeline, 'override func viewDidAppear(')
             + method(timeline, 'func tableView(_ tableView: UITableView, didEndDisplaying')),
    'display': section(timeline_table, '(cell as? BearyTimelineCell)?.receiveSongHost(self)', '        (cell as? BearyTimelineCell)?.refreshBookmarkProjection'),
    'column': section(columns, 'let timelineColumnVisible = currentPage', '\n    }'),
    'split': section(pages, 'let splitKeepsTimeline = BearyDesktop.isSplitLayout', '        let outgoingView:'),
    'leave': section(pages, 'if previousPage == .timeline {\n            timelineVC?.pageDidLeave()', '        } else if previousPage == .search') + '        }',
    'install': section(card, 'songButton.installArtworkAction', '            songButton.bearyAddPressFeedback'),

    'reconcile': section(card, 'let oldButton = footStack.', '        // 小熊回应行'),
}
for name, body in parts.items():
    marker = '// INSERT ' + name
    assert routes.count(marker) == 1
    routes = routes.replace(marker, body)
catalog = json.loads((app / 'Localizable.xcstrings').read_text())['strings']
assert catalog['song.load_artwork']['localizations']['zh-Hans']['stringUnit']['value'] == '加载封面'
code += '\nfunc NSLocalizedString(_ key: String, comment: String) -> String { switch key {\n'
for key in ('song.title_artist_format', 'song.playback_action_format', 'song.load_artwork'):
    value = catalog[key]['localizations']['en']['stringUnit']['value']
    code += f'case "{key}": return {json.dumps(value, ensure_ascii=False)}\n'
code += 'default: return key } }\n' + routes
with tempfile.TemporaryDirectory() as directory:
    path = Path(directory) / 'SongRequestTests.swift'
    path.write_text(code)
    binary = path.with_suffix('')
    subprocess.run(['swiftc', '-swift-version', '5', '-parse-as-library', str(path), '-o', str(binary)], check=True)
    subprocess.run([str(binary)], check=True, timeout=20)
