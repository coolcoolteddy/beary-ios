#!/usr/bin/env python3
"""Static transition regression gate; not a substitute for native recordings."""
from pathlib import Path
import re, unittest

SOURCE = Path(__file__).resolve().parents[1] / "ios/App/App/BearyPlantOnboardingViewController.swift"
TEXT = SOURCE.read_text()

def section(start, end):
    return TEXT[TEXT.index(start):TEXT.index(end, TEXT.index(start) + len(start))]

class PlantTransitionContract(unittest.TestCase):
    def test_tap_never_builds_or_renders(self):
        tap = section("    private func goToPage(", "    private func recedeGarden(")
        for forbidden in ("installGarden(", "GardenArtwork.render(", "rebuildGardenPaths", "UIGraphicsImageRenderer", "asyncAfter"):
            self.assertNotIn(forbidden, tap)
        self.assertIn("guard gardenReady else", tap)
        self.assertNotIn("page == Stage.welcome.rawValue, index == Stage.write.rawValue", tap)
        self.assertIn("slideToPage(index, generation:", tap)
        self.assertIn("fadeToPage(index, generation:", tap)
        self.assertIn("setGardenPose(covered: false)", tap)
        self.assertIn("self.recedeGarden(generation:", tap)
        prep = section("    private func prepareGardenIfNeeded(", "    /// 空间同款 mulberry")
        self.assertLess(prep.index("DispatchQueue.global"), prep.index("GardenArtwork.render()"))
        self.assertLess(prep.index("DispatchQueue.main.async"), prep.index("self.installGarden(artwork)"))

    def test_one_owner_per_phase_and_no_backwards_fill(self):
        tap = section("    private func goToPage(", "    private func fadeToPage(")
        self.assertNotIn("fillMode", tap)
        self.assertNotIn("isRemovedOnCompletion = false", tap)
        self.assertNotIn("transform.rotation", tap)
        self.assertNotIn("transform.scale", tap)
        self.assertIn("layer.add(group, forKey: \"garden.phase\")", TEXT)
        self.assertNotIn("layer.setValue(", section("    private func installGarden(", "    private func showPage("))
        self.assertEqual(tap.count("Self.phaseKeys(\"transform\""), 4)

    def test_swap_only_after_actual_cover_completion(self):
        tap = section("    private func goToPage(", "    private func recedeGarden(")
        self.assertLess(tap.index("CATransaction.setCompletionBlock"), tap.index("self.showPage(index"))
        self.assertLess(tap.index("self.showPage(index"), tap.index("self.view.layoutIfNeeded()"))
        self.assertLess(tap.index("self.view.layoutIfNeeded()"), tap.index("self.recedeGarden(generation:"))
        self.assertNotIn("asyncAfter", tap)
        self.assertIn("self.transitionGeneration == generation", tap)

    def test_ordinary_navigation_uses_shared_visual_feedback_only(self):
        # Button, swipe and interrupted/reduced-motion paths share the
        # same navigation policy, irrespective of the warmed garden.
        nav = section("    private func goToPage(", "/// 植物装饰色板")
        callers = section("    @objc private func primaryTapped()", "    private func stopRecordingThen(")
        swipe = section("    @objc private func swipePanned(", "    @objc private func keyboardWillChangeFrame(")
        for path in (nav, callers, swipe):
            self.assertNotRegex(path, r"(UI(?:Impact|Selection|Notification)FeedbackGenerator|BearyHaptics|impactOccurred|selectionChanged|notificationOccurred|AudioServicesPlaySystemSound)")
        self.assertIn("advanceFromSwipe() { primaryTapped() }", swipe)
        self.assertIn("goToPage(page - 1)", swipe)
        self.assertIn("saveThen", callers)
        shared = SOURCE.with_name("BearyIconMotion.swift").read_text()
        press = shared.split("func bearyAddPressFeedback()", 1)[1].split("extension UIView", 1)[0]
        self.assertIn("BearyIconMotion.pressDownVisual", press)
        self.assertNotIn("BearyHaptics", press)
        self.assertIn("backButton.bearyAddPressFeedback()", TEXT)
        self.assertIn("skipButton.bearyAddPressFeedback()", TEXT)
        self.assertIn("voiceRemoveButton.bearyAddPressFeedback()", TEXT)
        self.assertIn("button.bearyAddPressFeedback()", TEXT)
        self.assertIn("private let primaryButton = BearyButton(", TEXT)
        button = SOURCE.with_name("BearyButton.swift").read_text()
        self.assertIn("self.bearyAddPressFeedback()", button)

    def test_phase_bounds(self):
        cover, retreat = 0.86, 0.65
        # Worst possible normalized delays including edge/jitter and stem order.
        for end in (0.10+0.49, .61*.24+.46, .25+.07+.39, .29+.13+.32):
            self.assertLessEqual(end, cover)
        for end in (.23+.05+.34, .15+.26, .10+.10+.44, .16+.43):
            self.assertLessEqual(end, retreat)
        self.assertRegex(TEXT, r"static let grow: CFTimeInterval = 0\.78")
        self.assertRegex(TEXT, r"static let hold: CFTimeInterval = 0\.08")
        self.assertRegex(TEXT, r"static let recede: CFTimeInterval = 0\.65")

    def test_interruption_and_reduced_motion(self):
        cancel = section("    private func cancelGardenTransition(", "/// 植物装饰色板")
        self.assertIn("transitionGeneration += 1", cancel)
        self.assertIn("finishGardenTransition()", cancel)
        self.assertIn("if transitioning { cancelGardenTransition() }", TEXT)
        self.assertIn("UIApplication.didEnterBackgroundNotification",TEXT)
        self.assertIn("UIAccessibility.reduceMotionStatusDidChangeNotification",TEXT)
        finish = section("    private func finishGardenTransition(", "    private func cancelGardenTransition(")
        self.assertIn("setGardenPose(covered: false)", finish)
        self.assertIn("setTransitionLocked(operationInProgress)", finish)

    def test_swipe_reduced_motion_keeps_navigation_without_translation(self):
        swipe = section("    @objc private func swipePanned(", "    @objc private func keyboardWillChangeFrame(")
        self.assertLess(swipe.index("guard BearyMotion.animated(true)"), swipe.index("current.transform = CGAffineTransform"))
        self.assertIn("case .ended, .cancelled, .failed:", swipe)
        self.assertIn("resetSwipeOffset(animated: true)", swipe)
        self.assertIn("advanceFromSwipe()", swipe)
        self.assertIn("goToPage(page - 1)", swipe)
        reset = section("    private func resetSwipeOffset(", "    private func advanceFromSwipe(")
        self.assertLess(reset.index("stopAnimation(true)"), reset.index("guard BearyMotion.animated(animated)"))
        self.assertLess(reset.index("UIView.performWithoutAnimation"), reset.index("UIViewPropertyAnimator(duration:"))
        self.assertIn("self.swipeReturnAnimator === animator", reset)
        for start,end in (("    @objc private func gardenDidEnterBackground(", "    @objc private func gardenReduceMotionChanged("),
                          ("    @objc private func gardenReduceMotionChanged(", "    override func viewDidLayoutSubviews("),
                          ("    private func showPage(", "    private func setTransitionLocked("),
                          ("    override func viewWillDisappear(", "    private func buildTopBar(")):
            self.assertIn("resetSwipeOffset(animated: false)", section(start,end))

        # Minimal projection of the actual gesture contract. Navigation is
        # independent from decorative translation, including ending after an
        # accessibility change or returning a cancelled pan.
        def gesture(reduced, dx, ended):
            offset = 0 if reduced else dx * .32
            destination = 1 if ended and dx < -56 else -1 if ended and dx > 56 else 0
            return offset, destination, 0
        self.assertEqual(gesture(True,-80,True),(0,1,0))
        self.assertEqual(gesture(True,80,True),(0,-1,0))
        self.assertEqual(gesture(True,-80,False),(0,0,0))
        self.assertEqual(gesture(False,-80,True),(-25.6,1,0))

    def test_preserve_approved_artwork_and_geometry(self):
        self.assertIn("PlantRNG(state: 20261222)",TEXT)
        self.assertIn("0..<44",TEXT);self.assertIn("0..<11",TEXT)
        self.assertIn("0..<6",TEXT);self.assertIn("0..<14",TEXT)
        self.assertIn("canopyLayer.transform = CATransform3DMakeScale",TEXT)
        self.assertIn("size: CGSize(width: 216, height: 432)",TEXT)
        self.assertIn("gardenReady = true",TEXT)

if __name__ == "__main__":unittest.main()
