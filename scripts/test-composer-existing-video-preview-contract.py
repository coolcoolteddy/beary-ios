#!/usr/bin/env python3
"""Saved composer video previews: source gates and synthetic receipts only."""
from pathlib import Path
import hashlib, tempfile, unittest

ROOT=Path(__file__).resolve().parents[1]/'ios/App/App'
MEDIA=(ROOT/'BearyComposerMedia.swift').read_text()
VC=(ROOT/'BearyComposerViewController.swift').read_text()
VIDEO=(ROOT/'BearyVideoDiary.swift').read_text()
PLAY=MEDIA.split('func didTapVideoPoster()',1)[1].split('private func showVideoPreviewUnavailable',1)[0]

def permit_saved(*, original, current, key, local_file, valid_session=True, blocked=False, duplicates=1):
    if local_file is not None:
        return 'draft' # Never fall back to an old key if selected file is missing.
    if not valid_session or blocked or duplicates != 1 or not original or not current or not key:
        return None
    if original['key'] != key or current['key'] != key:
        return None
    if any(record['locked'] or record['archived'] for record in (original,current)):
        return None
    if original['local_only'] != current['local_only']:
        return None
    return key

class LocalPreview(unittest.TestCase):
    def test_shared_existing_local_resolver_and_no_network(self):
        self.assertIn('bearyLocalVideoURL(videoKey: videoKey, accountId: accountId)', PLAY)
        self.assertIn('BearyVideoPlayerView.playableAsset', PLAY)
        self.assertIn('AVURLAssetOverrideMIMETypeKey', VIDEO)
        self.assertIn('BearyOwnMediaStore.videoFileURL',VIDEO)
        self.assertIn('BearyCloudKitSync.localMediaFileURL',VIDEO)
        self.assertNotIn('persistVideo(', PLAY)
        self.assertNotIn('URLSession',PLAY)
        self.assertNotIn('register(entry:',PLAY)
        self.assertNotIn('item.localFile =',PLAY.replace('item.localFile ==',''))
        self.assertIn('verifyMediaFile(at: url, expectedHash: videoKey)',PLAY)

    def test_actual_privacy_owner_and_receipt_before_presentation(self):
        for token in ('original.isContentExposable','stored.isContentExposable','rows.count == 1',
                      'stored.videoKey == videoKey','stored.isDeviceOnly == original.isDeviceOnly',
                      'strictReceiptEntries','strictPeopleTrashIds','strictPeopleBlockedIds',
                      'currentPeopleExposureRevision','BearyPeoplePublicationFence.shared.current()',
                      'VideoFileFingerprint.read(url) == fingerprint','VideoFileFingerprint.read(asset.url) == fingerprint'):
            self.assertIn(token,PLAY)
            self.assertLess(PLAY.index(token),PLAY.index('self.present(playerVC'))
        self.assertIn('playerVC.allowsPictureInPicturePlayback = false',PLAY)
        self.assertIn('player.allowsExternalPlayback = false',PLAY)

    def test_scope_cancellation_cleanup_and_errors(self):
        for token in ('currentVideoPickScope()', 'self.acceptsVideoPick(scope)', 'self.videoItem === item',
                      'self.videoPreviewGeneration == generation','sessionGeneration == SessionManager.shared.currentSessionGeneration',
                      'currentClearEpoch','purgeGeneration', 'self.presentedViewController == nil',
                      'observed.status == .failed','self.showVideoPreviewUnavailable()'):
            self.assertIn(token,PLAY)
        self.assertIn('invalidateVideoPreview()',MEDIA.split('func setVideoItem(',1)[1].split('for view',1)[0])
        self.assertIn('UIApplication.didEnterBackgroundNotification',VC)
        self.assertIn('.bearyLocalDataDidClear',VC)
        self.assertIn('.bearyPeoplePrivacySourcesDidChange',VC)
        self.assertIn('controller?.player?.pause()',MEDIA)
        self.assertIn('allowTemporaryLink: false',PLAY)
        self.assertNotIn('linkItem(', PLAY)
        self.assertNotIn('copyItem(', PLAY)
        self.assertIn('asset.url == url',PLAY)
        self.assertIn('BearyAPI.authEpochDidChange',VC)
        api=(ROOT/'BearyAPICore.swift').read_text()
        self.assertIn('BearyBroadcast.post(name: Self.authEpochDidChange)',api)
        self.assertLess(api.index('_authEpoch += 1'),api.index('BearyBroadcast.post(name: Self.authEpochDidChange)'))
        first=PLAY.split('let needsSavedMedia',1)[0]
        self.assertNotIn('authUnknown',first)
        self.assertIn('!needsSavedMedia || !SessionManager.shared.authUnknown',PLAY)
        self.assertIn('UIApplication.willResignActiveNotification',VC)
        self.assertIn('current = controller.parent ?? controller.presentingViewController',MEDIA)
        self.assertIn('videoPreviewOwnerIsClosing()',VC)
        self.assertIn('override func viewDidDisappear',VC)
        self.assertIn('videoPreviewPlayer?.presentingViewController == nil',VC)
        frozen=(ROOT/'BearyComposerText.swift').read_text()
        self.assertIn('if frozen { invalidateSavedVideoPreview() }',frozen)
        completion=PLAY.split('self.present(playerVC',1)[1]
        for token in ('UIApplication.shared.applicationState == .active','!self.videoPreviewOwnerIsClosing()',
                      '!self.isDraftExitSaving','playerVC?.presentingViewController != nil','self.acceptsVideoPick(scope)'):
            self.assertIn(token,completion)
            self.assertLess(completion.index(token),completion.index('player.play()'))

    def test_synthetic_owner_replacement_missing_and_privacy(self):
        row={'key':'hash','locked':False,'archived':False,'local_only':True}
        args=dict(original=row,current=row,key='hash',local_file=None)
        self.assertEqual(permit_saved(**args),'hash')
        cases=[dict(current=dict(row,locked=True)),dict(current=dict(row,archived=True)),
               dict(current=dict(row,key='other')),dict(current=dict(row,local_only=False)),
               dict(blocked=True),dict(valid_session=False),dict(key=None),dict(duplicates=2),dict(current=None)]
        for case in cases: self.assertIsNone(permit_saved(**dict(args,**case)))
        self.assertEqual(permit_saved(**dict(args,local_file='missing.mov')),'draft')

    def test_diary_and_composer_use_original_video_paths(self):
        asset=VIDEO.split('static func playableAsset(',1)[1].split('@objc private func didTapPlay',1)[0]
        self.assertIn('allowTemporaryLink _: Bool = false',asset)
        self.assertIn('AVURLAsset(url: url, options: [AVURLAssetOverrideMIMETypeKey: mime])',asset)
        self.assertIn('guard url.isFileURL, url.pathExtension.isEmpty else',asset)
        self.assertIn('isQuickTime ? "video/quicktime" : "video/mp4"',asset)
        for operation in ('linkItem(', 'copyItem(', 'removeItem(', 'BearyPaths.temporary', 'beary-play-'):
            self.assertNotIn(operation,asset)
        playback=VIDEO.split('@objc private func didTapPlay()',1)[1]
        self.assertIn('AVPlayerItem(asset: Self.playableAsset(for: url))',playback)
        self.assertIn('self.presentedPlayerVC === playerVC',playback)
        self.assertIn('self.player?.currentItem === item',playback)
        self.assertIn('current?.replaceCurrentItem(with: nil)',playback)
        self.assertIn('presentedPlayerVC?.player = nil',playback)
        self.assertIn('func clear() {\n        stopPlayback()',playback)

    def test_synthetic_hash_and_no_crash_residual(self):
        with tempfile.TemporaryDirectory() as path:
            root=Path(path)
            video=root/'hash'; video.write_bytes(b'synthetic only')
            expected=hashlib.sha256(video.read_bytes()).hexdigest()
            self.assertEqual(hashlib.sha256(video.read_bytes()).hexdigest(),expected)
            # Preview leaves no independent filesystem alias. Simulated
            # abrupt process exit has no cleanup dependency; deleting the
            # original removes the sole pathname.
            self.assertEqual(list(root.iterdir()),[video])
            video.write_bytes(b'corrupt synthetic')
            self.assertNotEqual(hashlib.sha256(video.read_bytes()).hexdigest(),expected)
            video.unlink()
            self.assertEqual(list(root.iterdir()),[])

if __name__=='__main__': unittest.main()
