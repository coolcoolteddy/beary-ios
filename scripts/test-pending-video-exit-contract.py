"""Offline draft-exit source contracts. No real files, picker or UI automation."""
import unittest
from pathlib import Path
app = Path(__file__).resolve().parents[1] / 'ios/App/App'
media, publish, draft = [(app / f'BearyComposer{n}.swift').read_text() for n in ('Media','Publish','Draft')]

class VideoExitTests(unittest.TestCase):
    def test_close_paths_guard_before_saving_or_discarding(self):
        edge = publish.split('func canBeginEdgeCancel()', 1)[1].split('func didTapCancelFromEdgeSwipe',1)[0]
        self.assertIn('return canLeavePendingVideoSelection()', edge)
        self.assertLess(edge.index('if presentedViewController != nil'),edge.index('return canLeavePendingVideoSelection()'))
        self.assertIn('let proceeding = didTapCancel()',publish)
        close = publish.split('func didTapCancel()',1)[1].split('func didTapPublish()',1)[0]
        gate = close.index('guard canLeavePendingVideoSelection() else { return false }')
        for mutation in ('isClosing = true','commitPendingRemoval()', 'performCloseSave(closeVersion:'):
            self.assertLess(gate, close.index(mutation))
    def test_box_and_switch_do_not_omit_selection(self):
        box = draft.split('func didTapDraftBox()',1)[1].split('func openBlankDraftFromBox()',1)[0]
        self.assertLess(box.index('guard canLeavePendingVideoSelection()'),box.index('if hasEditorContent()'))
        self.assertLess(box.index('guard self.canLeavePendingVideoSelection()'),box.index('self.isDraftBoxPresenting = true'))
        for start, end in [('func openBlankDraftFromBox()', 'if hasEditorContent()'), ('func loadDraftFromBox(', 'replaceDraftDocument(')]:
            self.assertIn('guard canLeavePendingVideoSelection()',draft.split(start,1)[1].split(end,1)[0])
        self.assertNotIn('canLeavePendingVideoSelection', draft.split('func didTapDraftBox()',1)[0])
    def test_cancel_is_scoped_not_a_removal(self):
        gate = media.split('func canLeavePendingVideoSelection()',1)[1].split('private func finishVideoSelection',1)[0]
        invalidate = gate.index('self.videoPickGeneration &+= 1')
        for check in ('self.editDocumentClearIsCurrent','self.pendingVideoPick == scope','self.currentVideoPickScope() == scope'):
            self.assertLess(gate.index(check),invalidate)
        self.assertLess(invalidate,gate.index('self.pendingVideoPick = nil'))
        self.assertNotIn('setVideoItem(',gate)
        self.assertNotIn('onCancelled',gate)
        accept = media.split('func acceptVideoSelection(',1)[1].split('pendingVideoPick = scope',1)[0]
        for guard in ('!isClosing', '!isDraftExitSaving', '!isDraftBoxPresenting'):
            self.assertIn(guard, accept)

if __name__ == '__main__':
    unittest.main()
