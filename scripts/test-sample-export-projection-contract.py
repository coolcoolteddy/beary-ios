#!/usr/bin/env python3
"""Synthetic sample/export projection regressions; no actual user content."""
import unittest
from pathlib import Path
app=Path(__file__).resolve().parents[1]/'ios/App/App'
book=(app/'BearyDiaryBookStore.swift').read_text()
json=(app/'BearySettingsViewControllerExport.swift').read_text()
backup=(app/'BearyBackup.swift').read_text()
collections=(app/'BearyProfileAssetsSync.swift').read_text()
markdown=(app/'BearyMarkdownExport.swift').read_text()
model=(app/'BearyAPIModels.swift').read_text()
class Contract(unittest.TestCase):
    def test_shared_reserved_id_and_complete_partial_projection(self):
        self.assertIn('static let sampleEntryIds: Set<String> = ["sample-1", "sample-2", "sample-3"]',model)
        self.assertIn('Self.sampleEntryIds.contains(id ?? "")',model)
        local=book.split('static func localExportEntries',1)[1].split('static func completeExportEntries',1)[0]
        self.assertIn('all.filter { !$0.isSample }, true',local)
        self.assertIn('readable.filter { !$0.isSample }, false',local)
        self.assertIn('hasUnreadableLocalArchive',local)
        merged=book.split('static func mergedExportEntries',1)[1].split('static func jsonShareEntries',1)[0]
        self.assertIn('serverEntries where !entry.isSample',merged)
        self.assertIn('localEntries where !entry.isSample',merged)
        projection=book.split('static func jsonShareEntries',1)[1].split('///',1)[0]
        self.assertIn('entries.filter(ordinaryExportAllows)',projection)
        self.assertIn('row.isContentExposable, !row.isDeviceOnly',book)
        self.assertIn('isContentVisible && !isSample && !isPlaceholder',model)
    def test_json_final_counts_and_collections_use_same_exclusion(self):
        self.assertIn('BearyDiaryBookStore.jsonShareEntries(projection.entries)',json)
        self.assertIn('counts["diaries"] = shareEntries.count',json)
        self.assertIn('data["diaries"] = shareEntries.map',json)
        self.assertIn('entryIds: includedIds, includeAllBooks: true',json)
        self.assertIn('entryIds: includedIds, includeAllBooks: true, requireComplete: false',json)
        self.assertIn('as NSString, shareEntries.count)',json)
        self.assertNotIn('counts["diaries"] = mineEntries.count',json)
        for token in ('assets.comments','snapshots\n            .filter','assignedEntryIds where included(entryId)','payload.bookmarks = bookmarks','payload.entryFiles = entryFiles.filter { included($0.entryId) }'):
            self.assertIn(token,collections)
        self.assertGreaterEqual(collections.count('.filter { included($0.entryId) }'),4)
    def test_backup_no_sample_tombstones_and_existing_markdown_projection(self):
        self.assertIn('entryIds: includedIds, includeAllBooks: true',backup)
        self.assertIn('scope.projection(includeTrash: true)',backup)
        self.assertIn('!item.isSample, unique(item.id)',json)
        self.assertIn('row.id == item.id, BearyDiaryBookStore.ordinaryExportAllows(row)',json)
        self.assertIn('payload.attachmentTombstones = tombstones\n                .filter { includedIds.contains($0.entryId) }',backup)
        self.assertIn('let projection = scope.projection()',markdown)
    def test_synthetic_same_text_real_diary_and_orphan_associations(self):
        reserved={'sample-1','sample-2','sample-3'}
        sample={'id':'sample-1','content':'fictional same text'}
        genuine=dict(sample,id='fixture-real')
        ordinary=dict(sample,id='sample-10')
        unknown=dict(sample,id=None)
        def exported(rows): return [x for x in rows if x['id'] and x['id'] not in reserved]
        self.assertEqual(exported([sample,genuine,ordinary,unknown]),[genuine,ordinary])
        self.assertEqual(exported([sample]),[])
        self.assertEqual([i for i in ['sample-1','sample-3','fixture-real','sample-10'] if i not in reserved],['fixture-real','sample-10'])
if __name__=='__main__':unittest.main()
