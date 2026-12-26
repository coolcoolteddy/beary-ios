#!/usr/bin/env python3
from pathlib import Path
r = Path(__file__).resolve().parents[1] / 'ios/App/App'
store = (r / 'BearyBookmarkStore.swift').read_text()
authority = (r / 'BearySyncTransport.swift').read_text().split('enum BearyBookmarkSyncStore {', 1)[1].split('// MARK: -',1)[0]
cell = (r / 'BearyTimelineCell.swift').read_text()
timeline = (r / 'BearyTimelineViewController.swift').read_text()
table = (r / 'BearyTimelineTableView.swift').read_text()
detail = (r / 'BearyDetailViewController.swift').read_text()
favorites = (r / 'BearyFavoritesViewController.swift').read_text()
assert authority.count('BearyBroadcast.post(name: bookmarksChangedName') == 1
assert 'let result = withStateLock' in authority
assert 'if case .changed = result { publishChange() }' in authority
assert 'if result == .changed { publishChange() }' in authority
assert 'guard desired.prefix(2).allSatisfy' in authority
assert 'guard desired.allSatisfy' in authority
assert 'return rollback()' in authority
assert 'stateLock.unlock()' in authority
assert 'quarantineVerifiedValue(key:' in authority
assert 'func clearLocalBookmarkTables() -> Bool' in authority
assert '.bookmarksChanged' not in store.split('static func toggle(',1)[1].split('static func currentOwner',1)[0]
assert 'guard current != bookmarked else { return .unchanged(current) }' in authority
assert 'perform(!bookmarked, entry: entry, owner: projection.owner' in store
assert 'owner == currentOwner()' in store
projection = cell.split('func refreshBookmarkProjection(',1)[1].split('func playPinTwist',1)[0]
assert 'projection.contains(currentEntry?.id)' in projection
assert 'bookmarkIconView.setMarked(' in projection
assert 'bookmark: bookmarkIconView, menu: moreButton' in cell
assert 'dateRow.setMarked(marked)' in projection
assert 'marked: !sealed && bookmarkIconView.marked' in cell
assert 'footStack.addArrangedSubview(bookmarkIconView)' not in cell
assert 'reloadData' not in projection
assert 'BearyBookmarkStore.Observation' in timeline
assert 'refreshVisibleBookmarkProjection(projection)' in timeline
assert 'refreshBookmarkProjection(BearyBookmarkStore.currentProjection())' in table
assert 'BearyBookmarkStore.Observation' in detail
assert 'bookmarkButton.isHidden = !bookmarked' in detail
assert 'emoteFlowView.addSubview(bookmarkButton)' not in detail
assert 'BearyBookmarkStore.perform(false, entry: entry, owner: bookmarkEntryOwner' in detail
assert 'self.bookmarkEntryOwner = BearyBookmarkStore.currentOwner()' in detail
assert 'projection.owner == bookmarkEntryOwner' in detail
assert 'bookmarkRenderedOwner = projection.owner' not in detail
menu=(r / 'BearyDiaryMoreMenu.swift').read_text()
detail_actions=(r / 'BearyDetailViewControllerActions.swift').read_text()
clear=(r / 'BearySettingsViewControllerDelete.swift').read_text()
assert 'expectedOwner: config.bookmarkOwner' in menu
assert 'bookmarkOwner: bookmarkEntryOwner' in detail_actions
assert 'BearyBookmarkSyncStore.clearLocalBookmarkTables()' in clear
assert '"beary.v2.bookmarks.-1",' not in clear
assert 'BearyBookmarkStore.Observation' in favorites
assert 'applyBookmarkMembership(projection)' in favorites
assert 'favoriteLoadGate.finish(request, current: current)' in favorites
assert 'if completion.accepted' in favorites and 'completion.next' in favorites
assert '.filter { $0.isContentVisible }' in favorites
assert 'for rowView in listStack.arrangedSubviews' not in favorites
assert 'self?.activateFavorite(entryId: entryId)' in favorites
assert 'current.owner == renderedBookmarkOwner, current.contains(entryId)' in favorites
print('local bookmark projection source contract passed')

assert 'BearyAuxStoreGuard.hasExportRecoveryEvidence(forKey: storeKey)' in authority
assert '== backup else { return nil }' in authority
assert 'clearGeneration = UUID()' in authority.split('static func clearLocalBookmarkTables()',1)[1].split('enum Mutation',1)[0]
assert 'guard admission == clearGeneration else { return .stale }' in authority
outbound = (r / 'BearyEntrySyncBookmark.swift').read_text().split('func runBookmarkLeg',1)[1].split('func abandonBookmarkLeg',1)[0]
assert outbound.index('remoteAdmission()') < outbound.index('transport.syncBookmarks')
assert 'admission: admission' in outbound
assert 'case .failed:' in outbound and 'succeeded: false' in outbound
incoming = (r / 'BearyLANSyncIncoming.swift').read_text().split('case Self.opSyncBookmarks:',1)[1].split('case Self.opSyncProfileAssets:',1)[0]
assert incoming.index('remoteAdmission()') < incoming.index('BearyLANJSON.decode')
assert 'commitIfAuthorized:' in incoming and 'self.transportLifetime.performIfActive' in incoming
assert 'self.currentConnection === connection' in incoming and 'authEpoch == ownerEpoch' in incoming
assert 'currentSessionGeneration == ownerGeneration' in incoming
server = (r / 'BearyLANLocalStoreServer.swift').read_text().split('func serveSyncBookmarks',1)[1].split('func serveSyncSettings',1)[0]
assert 'mergeRemote(' in server and 'admission: admission' in server
assert 'remoteAdmissionIsCurrent(admission)' in server and 'syncRecordsIfReadable' in server
assert 'SessionManager.localAccountId) == self.accountId' in server
print('bookmark quarantine evidence and in-flight clear generation contracts passed')

assert 'guard quarantineLocked(storeKey), defaults.object(forKey: storeKey) == nil' in authority
assert 'original.isEqual(copied)' in authority and 'original.isEqual(stillOriginal)' in authority
assert authority.index('original.isEqual(copied)') < authority.index('write(key, nil)')
assert 'return read(key) == nil' in authority
session = (r / 'SessionManager.swift').read_text()
gen = session.split('private var sessionGeneration: Int {',1)[1].split('///',1)[0]
assert gen.count('sessionGenerationLock.lock()') == 2
assert gen.count('defer { sessionGenerationLock.unlock() }') == 2
assert 'return _sessionGeneration' in gen and '_sessionGeneration = newValue' in gen
assert session.count('_sessionGeneration') == 3
print('verified quarantine and synchronized session generation source contracts passed')
