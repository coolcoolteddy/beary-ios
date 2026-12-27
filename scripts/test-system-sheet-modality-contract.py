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
        tap = SOURCE.split("private static func installOutsideTapDismiss", 1)[1].split("fileprivate static func floatingCardFrame", 1)[0]
        for required in ("previous.remove()", "shouldReceive touch: UITouch", "tap.cancelsTouchesInView = true",
                         "sheet.presentingViewController != nil", "sheet.presentedViewController == nil",
                         "!sheet.isBeingDismissed", "!sheet.isModalInPresentation",
                         "isOutside(touch.location(in: container)", "isOutside(gesture.location(in: containerView)",
                         "presentationControllerShouldDismiss?(pc) == false",
                         "presentationControllerDidAttemptToDismiss?(pc)",
                         "floatingCardPath(cardRect: cardFrame).contains(point)"):
            self.assertIn(required, tap)
        self.assertNotIn("shouldRecognizeSimultaneouslyWith", tap)
        present = SOURCE.split("static func present(", 1)[1].split("private static func installAccessibilityFocusHandoff", 1)[0]
        self.assertIn("if dismissable {\n                installOutsideTapDismiss(for: sheet)", present)
        self.assertIn("sheet.isModalInPresentation = true", present)

    def test_dismiss_and_keyboard_chrome_survive(self):
        for required in ("spc.prefersScrollingExpandsWhenScrolledToEdge = false",
                         "spc.prefersGrabberVisible = dismissable",
                         "spc.widthFollowsPreferredContentSizeWhenEdgeAttached = true",
                         ".containerConcentric(minimum: BearySheetChrome.cornerRadius)",
                         "spc.detents = detents(for: sheet)", "setKeyboardRaised",
                         "shadowView.isUserInteractionEnabled = false", "padView.isUserInteractionEnabled = false",
                         "shadowView.layer.shadowPath", "context.isCancelled", "shadowView.alpha = finalPresented ? 1 : 0",
                         "removeFloatingShadow", "UIAccessibility.post(notification: .screenChanged"):
            self.assertIn(required, SOURCE)
        # Centered modal and other independently-owned surfaces retain their original dim token.
        self.assertIn("BearyColors.sheetScrim", (APP / "BearyConfirmSheet.swift").read_text())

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
        self.assertIn("guard !defaults.bool(forKey: seenKey)", onboarding)
        mark = onboarding.split("static func markSeen()", 1)[1].split("static func devReplay", 1)[0]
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
        # The combined timeline body is a real accessibility button.
        # Reusing the staticTexts helper silently searches a different AX type.
        timeline_cell = (APP / "BearyTimelineCell.swift").read_text()
        self.assertIn("label.accessibilityTraits = label === host ? .button : []", timeline_cell)
        self.assertIn('let anchors = app.buttons.matching(marker)', probe)
        self.assertNotIn('textContaining(app, "截图测试·时间线")', probe)
        self.assertIn('guard anchors.count == 1', probe)
        self.assertIn("table.cells.allElementsBoundByIndex.filter", probe)
        self.assertIn("cell.frame.contains(anchorCenter)", probe)
        self.assertIn("button.isHittable && card.frame.contains", probe)
        self.assertIn("candidates.count == 1", probe)
        self.assertIn("XCTAssertNotNil(targetAdd()", probe)
        self.assertNotIn("!row.isHittable", probe)
        self.assertIn("row.exists && abs(row.frame.minY - before.minY) > 8", probe)
        self.assertIn("!row.exists && laterRows.allElementsBoundByIndex.contains", probe)
        for required in ('seeded: true', 'app.buttons.matching(identifier: "贴一只小熊")', 'grid.swipeUp()',
                         'start.press(forDuration: 0.05, thenDragTo: end)',
                         "end.tap()", "XCTAssertEqual(row.frame.minY, before.minY",
                         "Positive control"):
            self.assertIn(required, probe)


if __name__ == "__main__":
    unittest.main()
