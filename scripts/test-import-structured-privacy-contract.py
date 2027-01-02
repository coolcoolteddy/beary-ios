#!/usr/bin/env python3
"""No real data or network: confirm structured mapping routes only use a single alias plan."""
from pathlib import Path
import unittest
root = Path(__file__).resolve().parents[1] / 'ios/App/App'
redact = (root / 'BearyDiaryImportDesensitize.swift').read_text()
importer = (root / 'BearyDiaryImport.swift').read_text()
analyze = (root / 'BearyDiaryImportAnalyze.swift').read_text()
settings = (root / 'BearySettingsViewControllerImport.swift').read_text()
retry = (root / 'BearyDiaryImportManualMappingViewController.swift').read_text()
class ImportStructuredPrivacy(unittest.TestCase):
    def test_aliases_and_no_value_passthrough(self):
        part = redact.split('struct FieldAliasPlan', 1)[1].split('/// 导入日期解析', 1)[0]
        self.assertIn('return "field_', part)
        self.assertIn('originalField(for alias:', part)
        self.assertIn('"[number]"', part)
        self.assertIn('"[boolean]"', part)
        self.assertIn('"[date]"', part)
        self.assertNotIn('number.stringValue', part)
        self.assertNotIn('dict.keys.sorted', part)
        self.assertNotIn('trimmed.prefix', part)
    def test_csv_uncertain_and_retry_same_route(self):
        self.assertIn('plan.names.contains(where: { fieldRole($0) == "date" })', redact)
        self.assertIn('plan.names.contains(where: { fieldRole($0) == "body" })', redact)
        self.assertIn('guard let sample = structure.aiMappingSample else', analyze)
        self.assertIn('post(fileKind: structure.fileKind, mode: nil, structure: sample.structure, samples: sample.samples, authorized: authorized)', analyze)
        self.assertIn('guard let decoded = sample.plan.decodeMapping(rawMapping) else', analyze)
        self.assertIn('!result.values.contains(field)', redact)
        self.assertIn('result["dateField"] != nil, result["bodyField"] != nil', redact)
        self.assertIn('!selections.values.contains(value)', retry)
        self.assertIn('guard !didReportExit, selectionIsUsable else', retry)
        self.assertIn('mapping.hasDistinctRequiredFields', importer)
        self.assertIn('selectedFieldsAreUnique(selected, among: structure.fields)', importer)
        self.assertIn('selectedFieldsAreUnique(Array(selections.values), among: structure.fields)', retry)
        for route in (settings,retry):
            self.assertIn('BearyDiaryImportAnalyze.analyze(structure: structure, authorized:', route)
            self.assertNotIn('structure.aiStructure', route)
            self.assertNotIn('structure.aiSamples', route)
    def test_broken_diary_database_does_not_fall_back_to_other_files(self):
        # A readable CSV next to a broken database must not be offered as
        # the import instead, including through automatic field mapping.
        picker = settings.split('private func handleDiaryImportPicked(', 1)[1].split(
            'private func presentBackupRestoreConfirm(', 1)[0]
        self.assertIn('nested.durianReadFailed', importer)
        self.assertIn('result?.durianReadFailed != true', picker.split('inspectUnrecognized(', 1)[0])
        failure = picker.index('if let result, result.durianReadFailed')
        preview = picker.index('self.presentImportPreview(')
        self.assertLess(failure, preview)
        block = picker[failure:preview].split('\n                }', 1)[0]
        for step in ('result.cleanupTempFiles()', 'self.resetDiaryImportState()',
                     'settings.import.failed_retry', 'return'):
            self.assertIn(step, block)

    def test_general_import_preflight_routes(self):
        def section(src, start, end):
            return src.split(start, 1)[1].split(end, 1)[0]
        picker = section(settings, 'private func handleDiaryImportPicked(', 'private func presentBackupRestoreConfirm(')
        self.assertLess(settings.index('generalImportScope = GeneralImportScope'), settings.index('coordinator.presentPicker()'))
        self.assertIn('guard self.admitsGeneralImport(accountId, generation: generation)', picker)
        consent = picker.split('settings.import.ai_consent_confirm', 1)[1].split('settings.import.manual_title', 1)[0]
        self.assertLess(consent.index('admitsGeneralImport(accountId, generation: generation)'), consent.index('recordConsent(accountId:'))
        preview = section(settings, 'private func presentImportPreview(', 'private func analyzeThenMap(')
        self.assertLess(preview.index('let generation = flowGeneration'), preview.index('DispatchQueue.global'))
        self.assertLess(preview.index('guard scope.isCurrent'), preview.index('BearyDiaryImport.previewForecast('))
        self.assertGreaterEqual(preview.count('admitsGeneralImport(accountId, generation: generation)'), 4)
        execute = section(importer, 'static func runImport(', 'private static func verifiedExistingVideoImport(')
        self.assertLess(execute.index('guard shouldContinue()'), execute.index('indexExistingEntries('))
        self.assertIn('if !shouldContinue()', execute)
        post = section(analyze, 'private static func post(', 'let body =')
        self.assertIn('guard authorized()', post)
        self.assertIn('hasConsent(accountId: accountId)', post)
        self.assertIn('guard authorized() else', analyze)
        self.assertIn('structure.allowsCloudAnalysis, cloudAuthorized()', retry)
        self.assertIn('guard self.cloudAuthorized() else', retry)
        self.assertIn('cloudConsentGeneration == generation', settings)
        self.assertIn('session.currentSessionGeneration == sessionGeneration', settings)
        self.assertIn('session.currentAuthEpoch == authEpoch', settings)
if __name__ == '__main__': unittest.main()
