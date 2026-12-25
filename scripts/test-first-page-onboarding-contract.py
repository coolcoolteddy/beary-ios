#!/usr/bin/env python3
"""Independent, source-level onboarding contracts. Native screenshots and runtime still required."""
import json,re,unittest
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]
TEXT=(ROOT/'ios/App/App/BearyPlantOnboardingViewController.swift').read_text()
CAT=json.loads((ROOT/'ios/App/App/Localizable.xcstrings').read_text())['strings']
def part(a,b):
    i=TEXT.index(a)
    return TEXT[i:TEXT.index(b,i+len(a))]
class FirstPage(unittest.TestCase):
    def test_four_native_stages(self):
        self.assertIn('case welcome, write, storage, done',TEXT)
        stages=part('    private func buildPages()', '    private func makeMascot(')
        self.assertEqual(stages.count('_ = makePage(stack:'),4)
        self.assertNotIn('buildNamePage',TEXT)
        self.assertNotIn('goToPage(4)',TEXT)
        self.assertIn('Stage.allCases.count',TEXT)
        self.assertIn('onboarding.plant.name_optional_v2',TEXT)
    def test_real_native_six_tools(self):
        w=part('    private func buildWritePage()', '    private func buildStorePage()')
        for b in ('dateChip','weatherChip','photoButton','voiceButton','locationChip','tagChip'):
            self.assertIn('configureTool('+b,w)
        self.assertIn('toolScroller.contentLayoutGuide',w)
        self.assertIn('widthAnchor.constraint(greaterThanOrEqualToConstant: 44)',w)
        self.assertIn('weatherChip.showsMenuAsPrimaryAction = true',w)
    def test_all_exits_save_before_discarding(self):
        s=part('    @objc private func skipTapped()', '    private func stopRecordingThen(')
        self.assertIn('saveThen',s)
        imp=part('    @objc private func importTapped()', '// MARK: - 真存第一篇与草稿')
        self.assertLess(imp.index('saveThen'),imp.index('clearDraft()'))
        p=part('    @objc private func primaryTapped()', '    @objc private func backTapped()')
        self.assertIn('saveThen { [weak self] in self?.finish() }',p)
        self.assertNotIn('removeEntry(',TEXT)
        self.assertIn('guard ok else',TEXT)
    def test_save_serial_off_main_and_verified_receipt(self):
        s=part('    private func saveEntryIfNeeded(', '    private static func commitDraft(')
        self.assertLess(s.index('let draft = makeDraftSnapshot()'),s.index('DispatchQueue.global'))
        self.assertIn('runDiaryDiskWriteSync',s)
        self.assertIn('purgeGeneration(forAccountId: accountId) == generation',s)
        self.assertIn('DispatchQueue.main.async',s)
        c=part('    private static func commitDraft(', '    private func makeDraftSnapshot(')
        self.assertIn('BearyTombstoneStore.ids(.purge',c)
        self.assertIn('guard existing.isContentExposable',c)
        self.assertIn('guard let revision = draft.savedUpdatedAt',c)
        self.assertIn('readback.isContentExposable',c)
        self.assertIn('readback.voiceKey == entry.voiceKey',c)
        self.assertIn('ensurePersistentMedia(forKey: hash)',c)
        self.assertLess(c.index('BearyEntrySyncStore.upsertEntry'),c.index('BearyVoiceStore.adopt'))
        receipt=part('    private func refreshDonePage()', '    private func updatePrimaryTitle()')
        self.assertIn('let entry = savedReceipt.flatMap',receipt)
        self.assertIn('receiptCard.isHidden = !hasEntry',receipt)
        self.assertNotIn('textView.text',receipt)
    def test_no_permission_preflight_or_duplicate_recording(self):
        x=part('    private func stopRecordingThen(', '    private func saveThen(')
        self.assertIn('recorder?.isRecording != true && !voiceStopping',x)
        self.assertIn('voiceGeneration += 1',x)
        self.assertIn('recorder?.cancel()',x)
        self.assertIn('pendingAfterRecording == nil',x)
        p=part('    func picker(', '    @objc private func voiceTapped()')
        self.assertIn('DispatchQueue.global',p)
        self.assertIn('Self.preparePickedPhoto',p)
        self.assertIn('ensurePersistentMedia(forKey: key)',p)
    def test_sync_copy_and_default_unchanged(self):
        self.assertIn('iCloudSwitch.isOn = BearyCloudKitSync.isEnabled',TEXT)
        self.assertIn('lanSwitch.isOn = BearyLANSyncEnabled.isEnabled',TEXT)
        self.assertNotIn('onboarding.plant.subtitle_store"',TEXT)
        self.assertIn('onboarding.plant.sync_enabled_v2',TEXT)
        self.assertNotIn('BearyCloudKitSync.isEnabled = false',TEXT)
    def test_every_new_key_localized(self):
        # Only implemented onboarding keys, English and Simplified Chinese.
        keys=set(re.findall(r'"(onboarding\.plant\.[A-Za-z0-9_]+)"',TEXT))
        for k in keys:
            self.assertIn(k,CAT)
            for lang in ('en','zh-Hans'):
                self.assertIn(lang,CAT[k]['localizations'],(k,lang))
    def test_plant_transition_on_every_page_change(self):
        g=part('    private func goToPage(', '    private func recedeGarden(')
        self.assertIn('guard gardenReady else',g)
        self.assertNotIn('page == Stage.welcome.rawValue, index == Stage.write.rawValue',g)
        self.assertIn('slideToPage(index, generation:',g)
        self.assertIn('fadeToPage(index, generation:',g)
        self.assertIn('setGardenPose(covered: false)',g)
        self.assertIn('self.recedeGarden(generation:',g)
        self.assertNotIn('asyncAfter',g)
        self.assertIn('transitionGeneration == generation',g)
        self.assertIn('UIView.animate(withDuration: 0.28',TEXT)
    def test_backward_compatible_draft(self):
        self.assertIn('var step: Int?',TEXT)
        self.assertIn('var savedUpdatedAt: Int?',TEXT)
        r=part('    private func restoreDraft()', '    private func clearDraft()')
        self.assertIn('restoredStep = Stage.write.rawValue',r)
        self.assertIn('savedUpdatedAt = draft.savedUpdatedAt',r)

if __name__=='__main__':unittest.main()
