"""Source wiring and frame probes. Native hit tests live in BearyToolbarOrderTests."""
import unittest
from pathlib import Path

APP = Path(__file__).resolve().parents[1] / 'ios/App/App'
def read(name):
    return (APP / ('Beary' + name + '.swift')).read_text(encoding='utf8')

ui = read('ToolbarOrganizer')
order = read('ToolbarOrder')
vc = read('ComposerViewController')

class Toolbar(unittest.TestCase):
    def test_grid(self):
        self.assertIn('ToolbarGrid(', read('ComposerToolbar'))
        self.assertIn('ToolbarGrid(', ui)
        self.assertNotIn('scroll.bounds.width - 32', ui)
        self.assertIn('layout.margin', ui)

    def test_hold(self):
        self.assertIn('guard let id, let editor = beginOrganizing', ui)
        self.assertIn('!editOriginFrozen', ui)
        self.assertIn('canBeginEdgeCancel()', ui)
        self.assertIn('toolbarHold.cancelsTouchesInView = true', ui)
        self.assertIn('dismissTap.require(toFail: toolbarHold)', read('ComposerLayout'))
        self.assertIn('gestureRecognizer === toolbarDismissTap', read('ComposerKeyboard'))
        self.assertIn('case .cancelled', ui)
        self.assertNotIn('endEditing(', ui)
        self.assertNotIn('resignFirstResponder', ui)

    def test_cancel(self):
        publish = read('ComposerPublish')
        for sig in ['func canBeginEdgeCancel()', 'func didTapCancel()']:
            self.assertIn('toolbarEditor', publish.split(sig)[1].split('\n')[1])
        self.assertIn('if let toolbarEditor { toolbarEditor.abort(); return }', vc)
        self.assertIn('presentationControllerDidDismiss', ui)
        self.assertIn('UISwipeGestureRecognizer.Direction.left, .right', ui)
        self.assertIn('backdrop.addGestureRecognizer(swipe)', ui)
        self.assertIn('argument: done', ui)
        self.assertIn('showsMenuAsPrimaryAction', ui)

    def test_drop_and_scroll(self):
        self.assertIn('filter { $0 != source }', ui)
        self.assertIn('ToolbarDrop.index', ui)
        self.assertIn('move(source, concealed, index)', ui)
        self.assertIn('frame.midX', order)
        self.assertIn('frame.midY', order)
        self.assertIn('RunLoop.main.add', ui)
        self.assertIn('timer?.invalidate()', ui)
        self.assertIn('clearDrag()', ui.split('private func finish')[1])

    def test_owner(self):
        for token in ['session.handoffLocalOwner()', 'session.currentSessionGeneration',
                      'shared.authEpoch', 'accepts(ToolbarSession(), initial: initial, stored: read())',
                      'guard !closed', 'willResignActiveNotification', 'if save && lifted == nil']:
            self.assertIn(token, ui)
        self.assertIn('current == self && stored() == initial', order)
        self.assertEqual(ui.count('UserDefaults.standard.set('), 1)
        self.assertLess(ui.index('closed = true'), ui.index('session.save('))

if __name__ == '__main__':
    unittest.main()
