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
assert "BearyProfileAssetsStore.detailCommentRead" in reload
assert "owner == BearyBookmarkStore.currentOwner()" in reload and "isAuthor" in reload
assert reload.index("owner == BearyBookmarkStore.currentOwner()") < reload.index("comments = projection.records")
assert "commentsLoadFailed = !projection.isComplete" in reload
assert "updateCommentsSection()" in helpers.split("func handleUserChangedNotification()",1)[1]
assert "renderComments()" in update.split("if bodyChanged || gifMappingChanged",1)[1].split("if bodyChanged, !bodyLabel.isHidden",1)[0]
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
assert reload.index("let proof = CommentProjectionProof(owner: owner, entryId: entryId)") < reload.index("BearyProfileAssetsStore.detailCommentRead")
assert reload.index("owner == BearyBookmarkStore.currentOwner()") < reload.index("commentProjectionProof = proof")
assert "BearyAnnotationInputs.sameText(old.content, merged.content)" in update
assert "let commentPlacement = self.commentPlacement" in render
assert "let items = commentDisplayItems(placement: commentPlacement, baseText: annotationBaseText)" in render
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

receipt=assets.split("static func detailCommentRead(",1)[1].split("/// Read-only numeric card snapshot",1)[0]
primary=assets.split("private static func readDetailPrimary(",1)[1].split("static func detailCommentRead(",1)[0]
assert "withLocalMutation(ticket)" in receipt and "guard mutationLock.try()" in receipt
assert "mutationLock.lock()" not in receipt and "mutationLock.lock()" not in primary
assert "cachedSetData == bytes" in primary and "acceptsLocalMutation(clearTicket)" in primary
assert "defaults.data(forKey: storeKey) == bytes" in primary and "recoveryProof(forKey: storeKey) == proof" in primary
assert "detailSourceVerdict(bytes)" in primary and "proof == .absent && !backupExists" in primary
assert "evidence?.isCurrent(forKey: storeKey) == true" in primary
assert "case .confirmed(let source, let quarantine)" in primary and "source == sourceFingerprint" in primary
assert "evidence?.fingerprint == quarantine" in primary and "backupBytes == bytes" in primary
verdict=assets.split("private static func detailSourceVerdict(",1)[1].split("private struct RecoveryEvidence",1)[0]
assert verdict.index("cached.bytes == bytes") < verdict.index("BearyStoreSchema.isNewerThanSupported(bytes)")
assert "BearyCrypto.sha256Hex(bytes)" in verdict and "cachedSet" not in verdict
assert "markProfileRecoveryPending(forKey: storeKey)" in assets
assert '"state": "pending"' in assets and '"sourceSHA256": digest, "quarantineSHA256": evidence.fingerprint' in assets
save=assets.split("private static func save(_ set: BearyProfileAssetsSet",1)[1].split("private static func postChanged()",1)[0]
assert "withLocalMutation(readTicket)" in save and "captureLocalMutation()" not in save
assert save.index("withLocalMutation(readTicket)") < save.index("defaults.set(data, forKey: storeKey)")
recovery=assets.split("private static func recoverCorruptProfileSet(",1)[1].split("/// 写记录集",1)[0]
assert "guard mutationLock.try()" in recovery and "withLocalMutation(ticket)" in recovery
assert recovery.index("isEqual(expected)") < recovery.index("markProfileRecoveryPending") < recovery.index("quarantineDefaultsValue")
assert "setStrictUnderMutationLock(accountId: accountId, recoveryTicket: ticket)" in receipt
assert primary.index("let records = liveForMCP ? assets.liveComments(entryId: entryId) : assets.displayableComments") < primary.rindex("defaults.data(forKey: storeKey) == bytes")
assert "cached.proof == proof, cached.clearTicket == clearTicket, cached.evidence.revision == revision" in assets
assert 'withDefaultsEvidenceMutation(forKey: key)' in assets
assert "defaultsEvidenceRoot(forKey: key)" in assets
evidence=assets.split("private static func currentRecoveryEvidence(",1)[1].split("private static func historicalRecoveryEvidence(",1)[0]
assert "before.isIdle" in evidence and "before == BearyAuxStoreGuard.defaultsEvidenceRevision(forKey: storeKey)" in evidence
assert "let evidence = currentRecoveryEvidence(storeKey: storeKey)" in save and "evidence.isCurrent(forKey: storeKey)" in save
cache=assets.split("private static func cacheDecodedPrimary(",1)[1].split("/// 该账号的记录集",1)[0]
assert cache.index("UserDefaults.standard.data(forKey: storeKey) == data") < cache.index("cachedSetData = data")
assert "cacheDecodedPrimary(decoded, data: bytes, storeKey: storeKey)" in primary
assert assets.count("save(current, accountId: accountId, readTicket: readTicket)") == 5
assert assets.count("save(merged, accountId: accountId, readTicket: readTicket)") == 3
assert "save(merged, accountId: -1, readTicket: readTicket)" in assets
print("shared renderable comment projection and durable nonblocking detail receipt contracts passed")

remove=assets.split("static func removeConfirmedComment(",1)[1].split("private static func confirmsCommentMutationSave",1)[0]
restore=assets.split("static func restoreConfirmedComment(",1)[1].split("/// 撤销删除",1)[0]
assert "withLocalMutation(clearTicket)" in remove and "withLocalMutation(receipt.clearTicket)" in restore
assert "save(current, accountId: accountId, readTicket: clearTicket)" in remove
assert "save(current, accountId: accountId, readTicket: receipt.clearTicket)" in restore
assert "captureLocalMutation()" not in remove and "captureLocalMutation()" not in restore
assert "activeCommentDeletions = activeCommentDeletions.filter" in save
assert "byUUID[pair.key] == [pair.value.tombstone]" in save
assert remove.index("postChanged()") < remove.index("guard confirmsCommentMutationSave")
assert restore.index("postChanged()") < restore.index("guard confirmsCommentMutationSave")
assert "activeCommentDeletions[original.uuid]?.token == receipt.token" in restore
print("shared B4 authority also preserves exact C3 confirm and undo tickets and token invalidation")
