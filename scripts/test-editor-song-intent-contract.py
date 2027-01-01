#!/usr/bin/env python3
"""Synthetic edit-song checkpoint/CAS and lifecycle assertions; no media."""
from pathlib import Path
root=Path(__file__).resolve().parents[1]
app=root/'ios/App/App'
read=lambda name: (app/name).read_text()
song=read('BearySong.swift')
model=read('BearyDraftModels.swift')
pub=read('BearyComposerPublish.swift')
draft=read('BearyComposerDraft.swift')
store=read('BearyDraftStore.swift')
toolbar=read('BearyComposerToolbar.swift')
vc=read('BearyComposerViewController.swift')
composer=song.split('extension BearyComposerViewController {',1)[1].split('extension BearyTimelineCell',1)[0]
select=composer.split('private func setSelectedSong',1)[1].split('@objc func didTapSongMeta',1)[0]
assert 'BearySongStore.set(' not in composer
assert 'BearyPublishedSongStore.commit' not in composer
assert 'metadataPickerGeneration == generation && acceptsMetadata(scope)' in composer
assert composer.count('self.acceptsSongAction(scope, generation: generation, entryID: entryID)')==3
assert 'editingEntry?.id == entryID' in composer and 'viewIfLoaded?.window != nil' in composer
assert 'editDocumentClearIsCurrent && scope == currentMetadataScope()' in toolbar
assert 'owner: BearyBookmarkStore.currentOwner()' in toolbar
assert 'metadataPickerGeneration &+= 1' in select and 'editorEditVersion += 1' in select
assert 'BearyEditSongIntent(original: baseline.song, desired: song, expectedVersion: baseline.version)' in select
assert 'if isEditMode || hasEditorContent() { scheduleDraftSave() }' in select
assert 'loadOriginalEditSongIfNeeded()' in draft and 'if editSongIntent == nil { selectedSong = baseline.song }' in composer
assert 'selectedSong = BearySongStore.song' not in toolbar
assert 'editSongIntent = nil' in draft
assert 'var songIntent: BearyEditSongIntent? = nil' in store
assert '&& songIntent == nil' in store and 'if editSongIntent != nil { return true }' in pub
assert 'songIntent: editSongIntent' in pub and 'if let songIntent = checkpoint.songIntent' in pub
assert 'selectedSong = songIntent.desired' in pub and 'editSongIntent = songIntent' in pub
assert 'try values.decode(BearySong?.self, forKey: .original)' in model
assert 'try values.decode(BearySong?.self, forKey: .desired)' in model
assert 'try values.encode(original, forKey: .original)' in model
assert 'try values.encode(desired, forKey: .desired)' in model
assert 'receipt.version == expectedVersion && receipt.song == original' in model
assert 'receipt.operationID == operationID && receipt.song == desired' in model
assert 'receipt.version.revision > expectedVersion.revision' in model
assert 'guard isCurrent(), var value = state(defaults), !value.hasTerminalPurge(entryID),\n              intent.admits(value.receipt(entryID))' in model
assert 'if !intent.isCompleted(by: value.receipt(entryID))' in model
assert 'guard state(defaults) == value else { return false }' in model
assert 'guard isCurrent(), persist(value, defaults: defaults)' in model
assert 'return isCurrent() && persist(value, defaults: defaults)' in model
assert 'BearyPublishedSongStore.read(entryID: entryId)?.song' in song
commit=pub.split('private func commitEditSave(',1)[1]
assert 'let songIntent = editSongIntent' in commit
assert 'let ticket = editDocumentClearTicket' in commit
assert 'BearyLocalClearDurableState.withLocalMutation(ticket)' in commit
assert commit.index('BearyPublishedSongStore.canCommit') < commit.index('BearyCommitCompletion.run(primary:')
assert commit.index('guard committed else { return false }') < commit.index('BearyPublishedSongStore.commit')
assert 'guard attemptIsCurrent() else { return false }\n                    savedSong = BearyPublishedSongStore.commit' in commit
assert commit.index('BearyPublishedSongStore.commit') < commit.index('guard complete, attemptIsCurrent()')
assert commit.index('guard complete, attemptIsCurrent()') < commit.index('self.editSongIntent = nil')
assert commit.index('guard complete, attemptIsCurrent()') < commit.index('if let checkpointReceipt {') < commit.index('BearyDraftStore.discardReadCheckpoint(checkpointReceipt)')

# New publications commit the exact song in the diary writer, not UI completion.
center=read('BearyPublishCenter.swift')
settings=read('BearySettingsViewControllerDelete.swift')
assert 'songClearTicket: editDocumentClearTicket' in vc
handover=pub.split('func handOverToPublishCenter(',1)[1].split('func hasFailedImage',1)[0]
assert 'publicationSong: selectedSong' in vc
assert 'onPublished: onPublished' in handover and 'BearySongStore.set(' not in handover
assert 'BearyPublishedSongStore.setPublished(song' not in song
publish = center.split('private func succeed(', 1)[1].split('private func finishCommittedPublish', 1)[0]
assert publish.index('publicationTombstonesAreClear(') < publish.index('guard success else') < publish.index('BearyPublishedSongStore.completeNewPublication(') < publish.index('BearyDraftStore.delete(')
assert 'BearyLocalClearDurableState.withLocalMutation(snapshot.songClearTicket,' in publish
assert 'existing.operationID == operation, existing.song == song' in model
assert 'existing.syncOwner == nil || existing.syncOwner == owner' in model
assert 'if retryReceipt != nil || requireExistingPrimary || snapshot.publicationSong != nil {' in publish
assert 'BearyDraftSongStore.matchesPublication(failed.job.snapshot.publicationSong' in center
assert publish.count('BearyDraftSongStore.matchesPublication(snapshot.publicationSong') == 3
assert 'job.snapshot.publicationSong != nil && job.snapshot.visibility == "private" && job.snapshot.draftId != nil' in center
assert 'snapshot.publicationSong != nil, !snapshot.deviceOnly, !snapshot.localBucket' in center
assert 'BearyLocalClearDurableState.acceptsLocalMutation(snapshot.songClearTicket)' in publish.split('func ownsSong()',1)[1].split('guard ownsSong()',1)[0]
assert 'value.apply(song, operation: "publish:" + UUID().uuidString' in model
assert 'guard isCurrent(), var value = state(defaults)' in model
assert 'withLocalMutation(snapshot.songClearTicket)' in center
assert 'songAdmission' not in center and 'commitPublication' not in center
assert 'BearyPublishedSongStore.clearDiarySongs()' in settings and 'BearyDraftSongStore.clearDiarySongs()' in settings
assert 'beary.song.recent.v1' not in settings
assert 'if let object = defaults.object(forKey: authorityKey)' in model
assert 'State(epoch: UUID().uuidString, sequence: 0, records: [:])' in model
assert 'return BearyDraftSongStore.set(songSnapshot' in draft
# Synthetic revision and exact receipt examples.
from dataclasses import dataclass
@dataclass(frozen=True)
class R:
    song: object
    epoch: str
    revision: int
    op: object
def apply(current,original,desired,expected,op,primary=True,others=True,admitted=True):
    if not (primary and others and admitted): return current,False
    if current.epoch==expected.epoch and current.revision>expected.revision and current.op==op and current.song==desired: return current,True
    if current.epoch!=expected.epoch or current.revision!=expected.revision or current.song!=original: return current,False
    return R(desired,current.epoch,current.revision+1,op),True
a=R('A','legacy',0,None)
c,_=apply(a,'A','C',a,'c')
again,_=apply(c,'C','A',c,'back')
assert not apply(again,'A','B',a,'old')[1]
done,_=apply(again,'A','B',again,'fresh')
assert apply(done,'A','B',again,'fresh')==(done,True)
assert not apply(done,'A','B',a,'old')[1]
gone,_=apply(done,'B',None,done,'delete')
assert apply(gone,'B',None,done,'delete')==(gone,True)
assert not apply(R(None,'new-epoch',0,None),'B',None,done,'delete')[1]
for primary in (True,False):
 for others in (True,False):
  for ticket in (True,False):
   result,ok=apply(a,'A','B',a,'x',primary,others,ticket)
   assert ok == (primary and others and ticket)
   assert result.song == ('B' if ok else 'A')
print('Exact edit-song revision/ABA, legacy publication versioning, original clear admission and clear epoch contracts pass')
