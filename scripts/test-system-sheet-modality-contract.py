#!/usr/bin/env python3
"""Native sheet modality source contract; real gesture routing is exercised by UI XCTest."""
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[1]
SOURCE = (ROOT / "ios/App/App/BearySystemSheet.swift").read_text()
APP = ROOT / "ios/App/App"


class SheetModality(unittest.TestCase):
    def test_uikit_owns_every_detent_and_only_one_dimming_layer(self):
        config = SOURCE.split("static func configure(", 1)[1].split("static func applyPreferredContentSize(", 1)[0]
        self.assertIn("spc.largestUndimmedDetentIdentifier = nil", config)
        self.assertEqual(SOURCE.count("largestUndimmedDetentIdentifier"), 1)
        self.assertNotIn("scrimView", SOURCE)
        self.assertNotIn("BearyColors.sheetScrim", SOURCE)
        self.assertNotIn("isScrollEnabled =", SOURCE)
        self.assertIn("sheet.view.accessibilityViewIsModal = true", config)

    def test_outside_tap_is_only_outside_and_never_double_routes(self):
        tap = SOURCE.split("private static func installOutsideTapDismiss", 1)[1].split("fileprivate static func installKeyboardDetentObserver", 1)[0]
        for required in ("previous.remove()", "shouldReceive touch: UITouch", "tap.cancelsTouchesInView = true",
                         "sheet.presentingViewController != nil", "sheet.presentedViewController == nil",
                         "!sheet.isBeingDismissed", "!sheet.isModalInPresentation",
                         "isOutside(touch.location(in: container)", "isOutside(gesture.location(in: containerView)",
                         "presentationControllerShouldDismiss?(pc) == false",
                         "presentationControllerDidAttemptToDismiss?(pc)",
                         "pc.containerView === containerView", "content.window === window",
                         "content.isDescendant(of: containerView)",
                         "content.convert(content.bounds, to: containerView)",
                         "contentFrame.contains(point)",
                         "hit === content || hit.isDescendant(of: content)",
                         "contentFrame.minX.isFinite", "contentFrame.maxY.isFinite", "!contentFrame.isEmpty"):
            self.assertIn(required, tap)
        self.assertNotIn("shouldRecognizeSimultaneouslyWith", tap)
        for old_geometry in ("floatingCardPath", "floatingCardFrame", "floatingMargin", "insetBy"):
            self.assertNotIn(old_geometry, tap)
        present = SOURCE.split("static func present(", 1)[1].split("private static func installAccessibilityFocusHandoff", 1)[0]
        self.assertIn("if dismissable {\n                installOutsideTapDismiss(for: sheet)", present)
        self.assertIn("sheet.isModalInPresentation = true", present)

    def test_native_shell_owns_corners_and_keyboard_detent_survives(self):
        config = SOURCE.split("static func configure(", 1)[1].split("static func applyPreferredContentSize(", 1)[0]
        for required in ("spc.prefersScrollingExpandsWhenScrolledToEdge = false",
                         "spc.prefersGrabberVisible = false",
                         "spc.widthFollowsPreferredContentSizeWhenEdgeAttached = true",
                         "spc.preferredCornerRadius = nil", "sheet.view.clipsToBounds = true",
                         "spc.detents = detents(for: sheet)", "setKeyboardRaised",
                         "installKeyboardDetentObserver", "removeKeyboardDetentObserver",
                         "UIAccessibility.post(notification: .screenChanged"):
            self.assertIn(required, SOURCE)
        for forbidden in ("sheet.view.cornerConfiguration", "sheet.view.layer.cornerRadius"):
            self.assertNotIn(forbidden, config)
        self.assertEqual(SOURCE.count("preferredCornerRadius ="), 1)
        for old_shell in ("floatingCardPath", "FloatingShadowHandler", "shadowView.layer.shadowPath",
                          "padView", "keyboardPadTopCornerRadius", "CADisplayLink"):
            self.assertNotIn(old_shell, SOURCE)
        keyboard = SOURCE.split("private final class KeyboardDetentHandler", 1)[1].split("private var keyboardDetentHandlerKey", 1)[0]
        for required in ("UIResponder.keyboardWillShowNotification",
                         "UIResponder.keyboardWillChangeFrameNotification", "UIResponder.keyboardWillHideNotification",
                         "containerView.bounds.width < 821", "!Self.isLoginSheet(sheet)",
                         "frame.intersects(containerView.bounds)", "frame.maxY >= containerView.bounds.maxY - 1",
                         "docked && Self.hasFirstResponderTextInput(sheet.view)",
                         "view.isFirstResponder", "vc.children.contains { isLoginSheet($0) }",
                         "if sheet.isBeingDismissed", "isKeyboardRaised = raised",
                         "setKeyboardRaised(raised, for: sheet, animated: !sheet.isBeingPresented)",
                         "keyboardTokens.forEach { NotificationCenter.default.removeObserver($0) }",
                         "deinit { remove() }"):
            self.assertIn(required, keyboard)
        self.assertIn("if previous.isInstalled(in: containerView) { return }", SOURCE)
        self.assertIn("sheet.isBeingDismissed || sheet.presentingViewController == nil", SOURCE)
        # Centered modal and inner groups are independent of system shell geometry.
        self.assertIn("BearyColors.sheetScrim", (APP / "BearyConfirmSheet.swift").read_text())
        self.assertIn("cardView.layer.cornerRadius = BearyCorners.groupedCard", (APP / "BearyConfirmSheet.swift").read_text())
        self.assertIn("layer.cornerRadius = BearyCorners.groupedCard", SOURCE)

    def test_writing_sheet_uses_system_corners_without_changing_editor_guards(self):
        entry = (APP / "BearyChromeEntry.swift").read_text()
        writing = entry.split("private func configureWritingSheet(", 1)[1].split("func configureComposerPresentation(", 1)[0]
        for token in ("composer.modalPresentationStyle = .pageSheet",
                      "composer.isModalInPresentation = true",
                      "composer.sheetPresentationController?.detents = [.large()]",
                      "composer.sheetPresentationController?.prefersGrabberVisible = false",
                      "composer.sheetPresentationController?.preferredCornerRadius = nil",
                      "composer.sheetPresentationController?.prefersScrollingExpandsWhenScrolledToEdge = false",
                      "composer.presentationController?.delegate = composer"):
            self.assertIn(token, writing)

    def test_probe_starts_with_completed_onboarding_before_root_eligibility(self):
        seed = (APP / "BearyScreenshotSeed.swift").read_text()
        prepare = seed.split("static func prepareIfNeeded()", 1)[1].split("static func applyIfNeeded", 1)[0]
        self.assertIn('if requestedPage == .timeline, isSeedEnabled,', prepare)
        self.assertIn('ProcessInfo.processInfo.arguments.contains("-BearySheetModalityProbe") {\n            BearyImportOnboarding.markSeen()', prepare)
        self.assertLess(prepare.index("BearyImportOnboarding.markSeen()"), prepare.index("seedAll()"))
        self.assertLess(seed.index("#if DEBUG"), seed.index("static func prepareIfNeeded()"))
        scene = (APP / "SceneDelegate.swift").read_text()
        self.assertLess(scene.index("BearyScreenshotSeed.prepareIfNeeded()"),
                        scene.index("window?.rootViewController = BearyChromeViewController()"))
        self.assertIn("BearyImportOnboarding.captureLaunchEligibility()", scene)
        onboarding = (APP / "BearyImportOnboardingSheet.swift").read_text()
        history = onboarding.split("private static func hasHistory", 1)[1].split("static func captureStoreBeforeLaunchWrites", 1)[0]
        self.assertIn("defaults.bool(forKey: seenKey)", history)
        launch = onboarding.split("static func captureLaunchEligibility()", 1)[1]
        self.assertLess(launch.index("!hasHistory(defaults)"), launch.index("BearyCloudKitSync.isEnabled = false"))
        mark = onboarding.split("static func markSeen()", 1)[1].split("static func presentContactFeedback", 1)[0]
        self.assertIn("UserDefaults.standard.set(true, forKey: seenKey)", mark)
        self.assertIn("UserDefaults.standard.removeObject(forKey: pendingKey)", mark)

    def test_actual_picker_ui_probe_uses_synthetic_seed_and_positive_control(self):
        picker = (APP / "BearyEmotePickerSheet.swift").read_text()
        seed = (APP / "BearyScreenshotSeed.swift").read_text()
        ui = (ROOT / "ios/App/BearyScreenshotTests/BearyScreenshotTests.swift").read_text()
        probe = ui.split("func testResponseSheetOwnsScrollAndDismissesOutside()", 1)[1].split("func test66CalendarTodayStableHeader", 1)[0]
        self.assertIn('collection.accessibilityIdentifier = "beary.emotePicker.grid"', picker)
        self.assertIn('if isSeedEnabled, ProcessInfo.processInfo.arguments.contains("-BearySheetModalityProbe")', seed)
        self.assertIn("#if DEBUG", seed)
        # Both the diary and grid are real AX controls; do not require the
        # scroll containers to be hittable or exist in a flattened AX tree.
        timeline_cell = (APP / "BearyTimelineCell.swift").read_text()
        self.assertIn("label.accessibilityTraits = label === host ? .button : []", timeline_cell)
        self.assertIn("accessibilityTraits = [.button]", picker)
        helper = seed.split("static var isSheetModalityProbe:", 1)[1].split("///", 1)[0]
        for token in ('requestedPage == .timeline && isSeedEnabled', '"-BearySheetModalityProbe"',
                      'entry.authorId == seedUserId', '"seed-entry-1"', '"seed-sheet-modality-"',
                      '"beary.sheetProbe.response."'):
            self.assertIn(token, helper)
        actual_add = timeline_cell.split("let add = BearyDiaryCardDashedAddButton.makeEmoteAddButton()", 1)[1].split("footStack.addArrangedSubview(add)", 1)[0]
        for token in ("#if DEBUG", "BearyScreenshotSeed.sheetModalityResponseIdentifier(entry: entry)",
                      "add.accessibilityIdentifier = identifier", "#endif", "#selector(responseTapped)"):
            self.assertIn(token, actual_add)
        self.assertIn('#if DEBUG\n        if BearyScreenshotSeed.isSheetModalityProbe {\n            titleLabel.accessibilityIdentifier = "beary.sheetProbe.title"', picker)
        self.assertIn('#if DEBUG\n        if BearyScreenshotSeed.isSheetModalityProbe {\n            cell.accessibilityIdentifier = "beary.sheetProbe.item.', picker)
        for forbidden in ("app.tables", "grid.cells", "waitForHittable(app, grid", "textContaining(app,", "row.isHittable", "XCTSkip", "table.coordinate"):
            self.assertNotIn(forbidden, probe)
        for required in ('seeded: true', 'app.buttons[responsePrefix + "seed-entry-1"]',
                         'element.isHittable', 'waitForHittable(app, add', 'add.tap()',
                         'coordinate(insideStart).press(forDuration: 0.05, thenDragTo: coordinate(insideEnd)',
                         'withVelocity: .slow, thenHoldForDuration: 0.2',
                         'insideStart.y - insideEnd.y, 40', 'moved(initialItems, scrolledItems)',
                         'initial.startHitsGrid && initial.endHitsGrid',
                         'initial.maxOffsetY - initial.offsetY, 40',
                         'scrolled.began, initial.began', 'scrolled.changed, initial.changed',
                         'scrolled.offsetY - initial.offsetY, 8',
                         'outside.offsetY, scrolled.offsetY, accuracy: 3',
                         'outside.began, scrolled.began',
                         'start.press(forDuration: 0.05, thenDragTo: end)',
                         'XCTAssertEqual(Set(scrolledItems.keys), Set(afterOutside.keys)',
                         'end.tap()', 'XCTAssertEqual(add.frame.minY, before.minY',
                         'XCTAssertTrue(moved(timelineBefore, visibleFrames(responses))',
                         'guard let current = after[identifier] else { return false }',
                         'abs(current.minY - previous.minY) > 8', "Positive control"):
            self.assertIn(required, probe)
        self.assertEqual(probe.count("start.press(forDuration: 0.05, thenDragTo: end)"), 2)

    def test_picker_probe_reads_live_geometry_and_real_pan_only(self):
        picker = (APP / "BearyEmotePickerSheet.swift").read_text()
        ui = (ROOT / "ios/App/BearyScreenshotTests/BearyScreenshotTests.swift").read_text()
        probe = ui.split("func testResponseSheetOwnsScrollAndDismissesOutside()", 1)[1].split("func test66CalendarTodayStableHeader", 1)[0]
        diagnostic = picker.split("private func sheetModalityProbeReadback()", 1)[1].split("#endif", 1)[0]
        for token in ("Thread.isMainThread, BearyScreenshotSeed.isSheetModalityProbe",
                      "let collection = emoteCollectionView", "collection.bounds",
                      "capsuleBar.map", "to: collection).minY - 16",
                      "window.hitTest(collection.convert(point, to: window), with: nil)",
                      "hit === collection || hit.isDescendant(of: collection)",
                      "UIAccessibility.convertToScreenCoordinates",
                      "collection.contentOffset.y", "collection.contentSize.height",
                      "collection.isScrollEnabled", "collection.panGestureRecognizer.isEnabled", "probePanBegan", "probePanChanged"):
            self.assertIn(token, diagnostic)
        for forbidden in ("setContentOffset", "scrollToItem", "reloadData", "layoutIfNeeded",
                          "sendActions", "addTarget", "isScrollEnabled =", "panGestureRecognizer.delegate",
                          "DispatchQueue", "Timer("):
            self.assertNotIn(forbidden, diagnostic)
        self.assertIn("if BearyScreenshotSeed.isSheetModalityProbe { return SheetModalityProbeTitleLabel() }", picker)
        self.assertIn("get { readback?() ?? super.accessibilityValue }", picker)
        self.assertIn("self?.sheetModalityProbeReadback()", picker)
        self.assertIn("private var probePanBegan = 0", picker)
        pan = picker.split("@objc private func handleCollectionPan", 1)[1].split("#endif", 1)[0]
        for token in ("#if DEBUG", "if BearyScreenshotSeed.isSheetModalityProbe", "probePanBegan += 1",
                      "probePanChanged += 1", "probePanEnded += 1", "probePanCancelled += 1",
                      "probePanTranslationY = translation.y"):
            self.assertIn(token, pan)
        self.assertNotIn("sheetModalityProbeReadback", pan)  # No diagnostic serialization per frame.
        self.assertIn('let initial = try readback("before-inside-pan")', probe)
        self.assertIn('let scrolled = try readback("after-inside-pan")', probe)
        self.assertIn('let outside = try readback("after-outside-pan")', probe)
        self.assertIn('CGFloat(scrolled.cardTop) - 24', probe)
        self.assertNotIn("initialItems.values.map", probe)


if __name__ == "__main__":
    unittest.main()
