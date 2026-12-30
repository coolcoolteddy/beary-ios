#!/usr/bin/env python3
"""Source contracts + synthetic layout arithmetic. No UIKit execution."""
from pathlib import Path
import re
import unittest

APP = Path(__file__).resolve().parents[1] / 'ios/App/App'

def read(name):
    return (APP / ('BearyComposer' + name + '.swift')).read_text(encoding='utf8')

bar, vc, layout, draft = map(read, ('Toolbar', 'ViewController', 'Layout', 'Draft'))
order = 'template image camera voice quote file song mention'.split()


def rows(width, count):
    capacity = max(1, int(width // 44))
    n = (count + capacity - 1) // capacity
    columns = (count + n - 1) // n
    inset = min(16, (width - columns * 44) // 2)
    for start in range(0, count, columns):
        size = min(count - start, columns)
        yield [inset + (width - 2 * inset) * k / size for k in range(size + 1)]


class ComposerToolLayout(unittest.TestCase):
    def test_frames_not_expanded_icons(self):
        self.assertNotIn('maxSideExpansion', vc)
        self.assertNotIn('adaptiveToolbarToolRowSpacing', bar)
        self.assertIn('row.distribution = .fillEqually', bar)
        self.assertIn('row.heightAnchor.constraint(equalToConstant: BearyHit44.minSize)', bar)
        model = (APP / 'BearyToolbarOrder.swift').read_text(encoding='utf8')
        self.assertIn('ToolbarGrid(width: width, count: buttons.count, minimum: BearyHit44.minSize, inset: BearySpace.lg)', bar)
        self.assertIn('let capacity = max(1, Int(width / minimum))', model)
        self.assertIn('columns = max(1, (count + rowCount - 1) / rowCount)', model)
        self.assertIn('toolbarTools.directionalLayoutMargins', bar)
        self.assertIn('updateToolbarRows(width: toolbarContainer.bounds.width)', vc)
        self.assertIn('toolbarContainer.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor)', layout)
        self.assertIn('toolbarContainer.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor)', layout)

    def test_order_labels_actions_and_camera(self):
        model = (APP / 'BearyToolbarOrder.swift').read_text(encoding='utf8')
        ui = (APP / 'BearyToolbarOrganizer.swift').read_text(encoding='utf8')
        seq = model.split('static let tools = [', 1)[1].split(']', 1)[0]
        self.assertEqual(re.findall(r'"(\w+)"', seq), order)
        self.assertEqual(dict(re.findall(r'"(\w+)": (\w+)ToolButton', ui)), {k:k for k in order})
        self.assertIn('toolbarOrder.compactMap { mapping[$0] }', bar)
        self.assertIn('!current.elementsEqual', bar)
        self.assertIn('lastToolLayoutWidth = nil', ui)
        self.assertIn('value.list(false, !cameraToolButton.isHidden)', ui)
        self.assertIn('camera || $0 != "camera"', model)
        self.assertIn('cameraToolButton.isHidden = !UIImagePickerController.isSourceTypeAvailable(.camera)', bar)
        self.assertIn('button.accessibilityLabel = label', bar)
        for tool, icon in zip(order, ('icon_file_text ink_form_composer_add_image ink_form_composer_camera '
                                      'icon_mic ink_form_composer_quote icon_attachment ink_form_composer_song icon_at').split()):
            lines = [s for s in bar.splitlines() if 'configureToolButton(button: ' + tool + 'ToolButton,' in s]
            self.assertEqual(len(lines), 1)
            self.assertIn('"' + icon + '", pointSize: 24', lines[0])
            self.assertIn('"' + icon + '", pointSize: 24', ui)
            self.assertIn('label: NSLocalizedString(', lines[0])
            self.assertIn('action: #selector(', lines[0])
            self.assertIn('let ' + tool + 'ToolButton = UIButton(type: .system)', vc)

    def test_synthetic_touch_partitions(self):
        for count in (7, 8):
            for width in range(176, 1025):
                lines = list(rows(width, count))
                self.assertEqual(sum(len(r)-1 for r in lines), count)
                self.assertEqual(len(lines), 1 if width >= 44 * count else 2)
                for edges in lines:
                    self.assertTrue(0 <= edges[0] < edges[-1] <= width)
                    for scale in (2, 3):
                        px = [round(e * scale) for e in edges]
                        self.assertTrue(all(b-a >= 44*scale for a,b in zip(px, px[1:])))
        for width, margin in [(352, 0), (375, 11), (390, 16)]:
            self.assertEqual(list(rows(width, 8))[0][0], margin)
        self.assertEqual([len(x)-1 for x in rows(320, 8)], [4,4])
        self.assertEqual([len(x)-1 for x in rows(320, 7)], [7])

    def test_single_multiline_status_and_retry(self):
        for obsolete in ['draftStatusBannerLabel', 'draftStatusGroup', 'draftStatusSlotWidth']:
            self.assertNotIn(obsolete, bar + vc + draft)
        self.assertEqual(bar.count('addArrangedSubview(draftStatusLabel)'), 1)
        self.assertIn('draftStatusLabel.numberOfLines = 0', bar)
        self.assertIn('draftStatusLabel.adjustsFontForContentSizeCategory = true', bar)
        self.assertIn('draftStatusRetryButton.isHidden = level != 0', bar)
        self.assertIn('draftStatusRetryButton.titleLabel?.adjustsFontForContentSizeCategory = true', bar)
        self.assertIn('draftStatusRetryButton.widthAnchor.constraint(greaterThanOrEqualToConstant: BearyHit44.minSize)', bar)
        self.assertIn('draftStatusRetryButton.heightAnchor.constraint(greaterThanOrEqualToConstant: BearyHit44.minSize)', bar)
        self.assertIn('draftStatusRetryButton.accessibilityLabel', bar)
        self.assertRegex(bar, r'func didTapDraftStatusRetry\(\) \{\s*saveDraftNow\(\)')
        self.assertIn('draftStatusRetryButton.isEnabled = !frozen', read('Text'))
        self.assertIn('guard !isEditMode, let level = draftStatusLevel else', bar)
        for key in ['composer.draft_save_failed','composer.draft_saved_image_uploading','composer.voice.saved']:
            self.assertIn('NSLocalizedString("' + key + '"', bar)

    def test_slow_exit_and_completion(self):
        self.assertEqual(draft.count('showSavingBanner()'), 2)
        self.assertIn('self.showDraftSavingUI()', draft)
        self.assertIn('deadline: .now() + 0.4, execute: showWork', draft)
        self.assertIn('deadline: .now() + 1.2, execute: hideWork', draft)
        self.assertIn('self.draftStatusLevel = hasUnsavedImageSnapshot ? 1 : 2', draft)
        self.assertIn('self.draftStatusLevel = 0', draft)
        self.assertIn('self.editorEditVersion == saveBaselineVersion', draft)
        self.assertIn('draftStatusRetryButton.isHidden = true', bar)
        self.assertIn('BearyIconMotion.stopSpin', bar)
        self.assertIn('BearyMotion.animated(true)', bar)

    def test_keyboard_and_scroll_contract(self):
        for item in ['keyboardLayoutGuide.topAnchor', 'scrollView.bottomAnchor.constraint(equalTo: toolStripStack.topAnchor)',
                     'toolStripStack.bottomAnchor.constraint(equalTo: toolbarContainer.topAnchor)',
                     'let availableHeight = scrollView.bounds.height', 'max(140, availableHeight - othersHeight)']:
            self.assertIn(item, layout)
        self.assertIn('toolbarBottomToKeyboardConstraint?.isActive = true', vc)
        self.assertIn('abs(h - lastLayoutHeight)', vc)
        self.assertIn('scrollView.bottomAnchor.constraint(equalTo: metaSectionStack.topAnchor', bar)
        self.assertIn('metaSectionStack.bottomAnchor.constraint(equalTo: toolStripStack.topAnchor', bar)


    def test_margins_remain_inside_safe_area_at_fractional_widths(self):
        self.assertIn('floor((width - CGFloat(columns) * minimum) / 2)', (APP / 'BearyToolbarOrder.swift').read_text(encoding='utf8'))
        self.assertIn('toolbarTools.isLayoutMarginsRelativeArrangement = true', bar)
        self.assertIn('toolbarTools.insetsLayoutMarginsFromSafeArea = false', bar)
        self.assertIn('button.bearyAddPressFeedback()', bar)
        self.assertIn('row.addArrangedSubview(button)', bar)
        self.assertIn('toolbarTools.addArrangedSubview(row)', bar)
        self.assertNotIn('toolRow.addArrangedSubview(draftStatus', bar)
        for width in (307.5, 308, 319.5, 351.5, 352, 352.5, 374.5, 375, 383.5, 384, 390, 600):
            for count in (7, 8):
                for r in rows(width, count):
                    self.assertGreaterEqual(r[0], 0)
                    self.assertLessEqual(r[-1], width)
                    for left, right in zip(r, r[1:]):
                        self.assertGreaterEqual(right - left, 44 - 1e-6)
                        for x in (left, left + 0.5, (left + right) / 2, right - 0.5):
                            self.assertEqual(sum(a <= x < b for a, b in zip(r, r[1:])), 1)

    def test_status_cannot_move_tools_or_duplicate_keyboard_insets(self):
        self.assertIn('toolbarTools.bottomAnchor.constraint(equalTo: toolbarContainer.bottomAnchor', bar)
        self.assertIn('toolbarTools.topAnchor.constraint(equalTo: draftStatusBanner.bottomAnchor', bar)
        self.assertIn('toolbarTools.topAnchor.constraint(equalTo: toolbarSeparator.bottomAnchor', bar)
        for anchor in ('Separator','Banner'):
            for active in ('true','false'):
                self.assertIn(f'toolbarToolRowTopTo{anchor}Constraint?.isActive = {active}', bar)
        self.assertIn('draftStatusBanner.addArrangedSubview(draftStatusRetryButton)', bar)
        self.assertIn('draftStatusIcon.isAccessibilityElement = false', bar)
        self.assertIn('draftStatusLabel.lineBreakMode = .byWordWrapping', bar)
        self.assertIn('keyboardSavedContentOffset = scrollView.contentOffset', read('Keyboard'))
        self.assertIn('keyboardConstraint.isActive = false', vc)
        self.assertIn('toolbarBottomToSafeAreaConstraint?.isActive = false', vc)
        self.assertIn('draftStatusHideWorkItem?.cancel()', draft)
        # Synthetic heights only. Actual text metrics and focus require UIKit.
        for width, height in [(320,568), (352,740), (375,667), (390,844), (600,960)]:
            for keyboard in [0,240,280,0]:
                bottom = height - keyboard - 6
                tools = list(rows(width, 8))
                tool_top = bottom - len(tools) * 44
                for banner in [0,18,44,72,44,18,0]:
                    viewport = tool_top - (banner + 16 if banner else 12) - 60
                    self.assertGreater(viewport, 0)
                    self.assertEqual(viewport + 60 + (banner + 16 if banner else 12), tool_top)
                    self.assertEqual(tools, list(rows(width, 8)))

if __name__ == '__main__':
    unittest.main()
