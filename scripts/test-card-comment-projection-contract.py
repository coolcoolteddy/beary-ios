#!/usr/bin/env python3
from pathlib import Path
r=Path(__file__).resolve().parents[1]/"ios/App/App"
store=(r/"BearyBookmarkStore.swift").read_text()
assets=(r/"BearyProfileAssetsSync.swift").read_text()
cell=(r/"BearyTimelineCell.swift").read_text()
timeline=(r/"BearyTimelineViewController.swift").read_text()
table=(r/"BearyTimelineTableView.swift").read_text()
assert 'includeCardChanges' in store and 'BearyProfileAssetsStore.changedName' in store
assert '.bearyLocalEntriesDidChange' in store and '.bearyLocalDataDidClear' in store
projection=store.split('static func cardCommentProjection(',1)[1].split('/// Local bookmark action',1)[0]
assert 'readOnlyCardCounts' in projection and 'dayFileURL(' in projection
assert 'decoded.badRawItems.isEmpty' in projection and 'verifiedCardCommentIDs' in projection
assert 'loadDay(' not in projection and 'loadAllEntries' not in projection
count=assets.split('static func readOnlyCardCounts',1)[1].split('/// 某篇活评论条数',1)[0]
assert 'cachedSetData == data' in count and 'strictCardCountSource' in count
assert 'quarantine' not in count and 'save(' not in count and 'restoreDefaults' not in count
assert 'copies.count == 1 && copies[0].isContentExposable' in assets
assert 'BearyCommentSyncRecord.merge' in assets and 'records.allSatisfy({ $0.entryId == first.entryId })' in assets
assert 'footerRenderedOwner = nil' in cell and 'footerRenderedOwner = footerSourceOwner' in cell
assert 'commentCountStack.accessibilityLabel = nil' in cell and 'footStack.removeArrangedSubview(commentCountStack)' in cell
assert 'footStack.addArrangedSubview(commentCountStack)' in cell
assert 'footerRenderedOwner == projection.owner' in cell and 'currentDays.contains(day)' in cell
assert 'generation == self.footerProjectionGeneration' in timeline
assert 'owner == BearyBookmarkStore.currentOwner()' in timeline
assert 'DispatchQueue.global' in timeline.split('private func enqueueCardFooterProjection()',1)[1].split('func pageDidEnter()',1)[0]
assert 'scheduleCardFooterProjection()' in table
assert 'onFooterNeedsProjection?()' in cell and 'onFooterNeedsProjection = nil' in cell
assert table.index('cell.onFooterNeedsProjection =') < table.index('cell.configure(entry:')
assert 'BearyBookmarkStore.Observation(includeCardChanges: true' in timeline
assert 'liveCommentCount(' not in cell
print('card comment count projection source contract passed')

assert 'strictPeopleTrashIds' in projection and 'strictPeopleBlockedIds' in projection
assert 'guard privacy.isCurrent(), assetSource.isCurrent()' in projection
assert 'sourcesCurrent()' in timeline
assert 'currentDays.count == projection.dayFingerprints.count' in timeline
assert 'raw.append(entry)' in projection and 'verifiedCardCommentIDs(requested: targetIDs, liveEntries: raw)' in projection
assert 'footerCorpusRows.contains(source)' in timeline and 'footerCorpusOwner(for:' in table
assert 'bindFooterSourceIfUnproved' in timeline and 'if footerRenderedOwner == nil' in cell
assert 'footerRenderedOwner = BearyBookmarkStore.currentOwner()' not in cell
fetch=(r/"BearyTimelineFetch.swift").read_text()
entry=(r/"BearyTimelineEntry.swift").read_text()
day=(r/"BearyTimelineDayPanel.swift").read_text()
assert 'sourceOwner.authEpoch == authEpoch' in fetch and 'registerFooterCorpus' in fetch
assert 'registerFooterCorpus' in entry and 'sourceOwner.accountId == accountId' in entry
assert 'registerFooterCorpus' in day and 'requestEpoch' in day
assert 'CardCountSnapshot' in assets and 'strictCardCountSource(accountId: accountId) == sourceData' in assets
print('C4 privacy, exact source and corpus provenance contracts passed')

strict=assets.split('private static func strictCardCountSource',1)[1].split('struct CardCountSnapshot',1)[0]
assert 'mutationLock.try()' in strict and 'dictionaryRepresentation()' in strict
assert 'storeKey + ".corrupt-"' in strict and 'backupKey + ".corrupt-"' in strict
assert 'backup == data' in strict and 'isNewerThanSupported(data)' in strict
assert 'defaults.set(' not in strict and 'restoreDefaults' not in strict
lastGate=timeline.split('let currentDays = Set',1)[1].split('for case let cell',1)[0]
assert 'generation == self.footerProjectionGeneration' in lastGate
assert 'owner == BearyBookmarkStore.currentOwner()' in lastGate
assert 'projection.sourcesCurrent()' in lastGate and 'projection.privacy.isCurrent()' in lastGate
print('strict asset recovery evidence and final publication gate contracts passed')

privacy=store.split('struct CardPrivacyProof',1)[1].split('struct CardRowSource',1)[0]
proof=privacy.split('func isCurrent() -> Bool',1)[1]
assert proof.count('BearyPeoplePublicationFence.shared.current() == publication') == 2
assert proof.rindex('BearyPeoplePublicationFence.shared.current() == publication') > proof.index('BearyTombstoneStore.currentPeopleExposureRevision() == tombstoneRevision')
print('privacy proof fences revision check at both ends')

detail=(r/"BearyDetailViewControllerComments.swift").read_text()
helpers=(r/"BearyDetailViewControllerHelpers.swift").read_text()
update=(r/"BearyDetailViewControllerUpdate.swift").read_text()
shared=assets.split("func displayableComments(visibleEntryIDs:",1)[1].split("/// 活评论引用",1)[0]
assert "BearyCommentSyncRecord.merge" in shared and "!winner.deleted" in shared
assert "winner.content.trimmingCharacters(in: Self.invisibleOnlyCharacters)" in shared
assert "winner.imageHash = hash.isEmpty ? nil : hash" in shared
assert "for record in displayableComments(visibleEntryIDs:" in shared
assert "displayableComments(visibleEntryIDs: [entryId]).sorted" in shared
reload=detail.split("func reloadLocalComments(",1)[1].split("/// profile-assets",1)[0]
assert "BearyProfileAssetsStore.displayableComments" in reload
assert "owner == BearyBookmarkStore.currentOwner()" in reload and "isAuthor" in reload
assert "comments = projected" in reload
assert "updateCommentsSection()" in helpers.split("func handleUserChangedNotification()",1)[1]
assert "renderComments()" in update.split("if old.content != merged.content",1)[1].split("if !bodyLabel.isHidden",1)[0]
render=detail.split("func renderComments()",1)[1].split("func commentsRetryTapped",1)[0]
assert render.index("refreshBodyAnnotations()") < render.index("let items = commentDisplayItems")
assert render.count("refreshBodyAnnotations()") == 1
assert "!commentPlacement.inlineIDs.isEmpty" in render
assert "appliedRanges: annotationLayoutItems.map" in detail
assert "appliedTextLength: bodyLabel.isHidden ? nil : bodyLabel.attributedText?.length" in detail
assert "commentPlacement.footerRecords.map" in detail
assert "guard hasCurrentCommentProjection else { return [] }" in detail.split("private var commentDisplayItems:",1)[1].split("/// polish",1)[0]
proof=detail.split("var hasCurrentCommentProjection:",1)[1].split("private var commentPlacement:",1)[0]
assert "guard isAuthor" in proof and "proof.entryId == entry.id" in proof and "proof.owner == BearyBookmarkStore.currentOwner()" in proof
assert "commentProjectionProof = CommentProjectionProof(owner: owner, entryId: entryId)" in reload
assert reload.index("owner == BearyBookmarkStore.currentOwner()") < reload.index("commentProjectionProof = CommentProjectionProof")
assert render.index("if !hasCurrentCommentProjection") < render.index("refreshBodyAnnotations()")
assert "|| !hasCurrentCommentProjection" in render
controller=(r/"BearyDetailViewController.swift").read_text()
trait=controller.split("override func traitCollectionDidChange",1)[1].split("override func viewDidLayoutSubviews",1)[0]
assert "if hasCurrentCommentProjection" in trait and "updateCommentsSection()" in trait
assert "commentsSectionStack.superview != nil" in trait
assert "let author = isAuthor && hasCurrentCommentProjection" in detail.split("func refreshBodyAnnotations()",1)[1]
assert "commentProjectionProof?.owner != owner || commentProjectionProof?.entryId != entryId" in reload
assert "range.length <= length - range.location" in assets
print("shared renderable comment projection and actual placement/identity source contracts passed")
