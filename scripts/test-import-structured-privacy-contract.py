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
        self.assertIn('post(fileKind: structure.fileKind, mode: nil, structure: sample.structure, samples: sample.samples)', analyze)
        self.assertIn('guard let decoded = sample.plan.decodeMapping(rawMapping) else', analyze)
        self.assertIn('!result.values.contains(field)', redact)
        self.assertIn('result["dateField"] != nil, result["bodyField"] != nil', redact)
        self.assertIn('!selections.values.contains(value)', retry)
        self.assertIn('guard selectionIsUsable else', retry)
        self.assertIn('mapping.hasDistinctRequiredFields', importer)
        self.assertIn('selectedFieldsAreUnique(selected, among: structure.fields)', importer)
        self.assertIn('selectedFieldsAreUnique(Array(selections.values), among: structure.fields)', retry)
        for route in (settings,retry):
            self.assertIn('BearyDiaryImportAnalyze.analyze(structure: structure)', route)
            self.assertNotIn('structure.aiStructure', route)
            self.assertNotIn('structure.aiSamples', route)
if __name__ == '__main__': unittest.main()
