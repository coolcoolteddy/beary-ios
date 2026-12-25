#!/usr/bin/env python3
from pathlib import Path
r=Path(__file__).resolve().parents[1]/'ios/App/App'
media=(r/'BearyComposerMedia.swift').read_text()
model=(r/'BearyDraftModels.swift').read_text()
disk=(r/'BearyDraftImageStore.swift').read_text()
publish=(r/'BearyComposerPublish.swift').read_text()
center=(r/'BearyPublishCenter.swift').read_text()
vc=(r/'BearyComposerViewController.swift').read_text()
crop=(r/'BearyComposerCrop.swift').read_text()
retry=media.split('func didTapVideoRetry()',1)[1].split('func currentVideoIntent()',1)[0]
assert 'removeVideoItem()' not in retry
assert 'bindVideoPicker(picker, replacing: item)' in retry and 'self.videoItem === item' in retry
assert 'self.currentVideoIntent() != .unresolved' in retry and 'DispatchQueue.global' in retry
assert 'replacementItem' in model and 'expectedVideoItem' in media
assert 'presentation.replacementItem != nil' in crop
assert 'asset.tracks(withMediaType: .video)' in disk and 'CGImageSourceCreateThumbnailAtIndex' in disk
assert 'isRegularFile' in disk and 'isSymbolicLink' in disk
assert 'if video.localFile != nil || video.posterFile != nil' in model
assert 'currentVideoIntent() == .unresolved' in publish
assert '!isLocalPublishMediaExempt && !isEditMode && hasFailedVideo()' not in publish
snapshot=vc.split('func makePublishSnapshot',1)[1].split('var didAutoFocus',1)[0]
assert 'guard intent != .unresolved' in snapshot and 'videoDuration: duration' in snapshot and 'videoLocalFiles: files' in snapshot
assert 'videoItem?.duration' not in snapshot
assert 'guard videoLocalFiles.count == 2, let duration = videoDuration' in center
local=center.split('private func buildLocalOnlyEntry',1)[1]
assert 'switch snapshot.checkedVideoIntent()' in local
assert 'case .unresolved:\n            return nil' in local
assert 'if videoKey != nil, !snapshot.localBucket' not in local
assert 'case .localPair(let videoName, let posterName, let duration)' in local
assert 'let checked = snapshot.checkedVideoMedia()' in center and 'result.ticket.isCurrent()' in center
assert 'guard intent != .unresolved, intent != .none' in publish
print('video retry and publication intent source contract passed')

assert 'st_ctimespec' in disk and 'st_ino' in disk
assert 'ticket.isCurrent() else' in disk
current=media.split('func currentVideoIntent()',1)[1].split('func cancelVideoUpload',1)[0]
assert 'ticketVideoIntent' in current and 'validatedVideoIntent' not in current
restore=media.split('func restoreVideoItem',1)[1].split('func fillVideoItemFromEntry',1)[0]
assert 'DispatchQueue.global' in restore and 'self.acceptsVideoPick(scope)' in restore
runpost=center.split('private func runPost',1)[1].split('private func uploadTransportVideoForPost',1)[0]
assert 'snapshot.checkedVideoIntent()' not in runpost
upload=center.split('private func uploadTransportVideoForPost',1)[1].split('private func sendValidatedTransportVideo',1)[0]
assert upload.index('DispatchQueue.global') < upload.index('snapshot.checkedVideoMedia()')
assert 'self.running[key] === runningJob' in upload and 'epoch == BearyAPI.shared.authEpoch' in upload
print('lightweight verified ticket and background transport source contracts passed')
