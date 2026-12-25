#!/usr/bin/env python3
"""Source wiring: synthetic tag-only checkpoint, no real diary."""
from pathlib import Path
import unittest
ROOT = Path(__file__).resolve().parents[1] / 'ios/App/App'
PUBLISH = (ROOT / 'BearyComposerPublish.swift').read_text()
TOOLBAR = (ROOT / 'BearyComposerToolbar.swift').read_text()


class EditTagContract(unittest.TestCase):
    def test_live_and_checkpoint_compare_same_tags(self):
        self.assertIn('BearyEditCheckpointTagIdentity.differs(selectedTags, original: originalTags)', PUBLISH)
        self.assertIn('BearyEditCheckpointTagIdentity.differs(checkpoint.tags, original: originalTags)', PUBLISH)
        self.assertIn('tags: selectedTags', PUBLISH)
        self.assertIn('if let tags = checkpoint.tags { selectedTags = tags }', PUBLISH)

    def test_pure_selection_schedules_checkpoint_without_text_delegate(self):
        callback = TOOLBAR.split('func didTapTagTool()', 1)[1].split('func didTapTemplateTool()', 1)[0]
        self.assertIn('tags != self.selectedTags', callback)
        self.assertLess(callback.index('self.selectedTags = tags'), callback.index('self.scheduleDraftSave()'))
        self.assertIn('self.editorEditVersion += 1', callback)


if __name__ == '__main__':
    unittest.main()
