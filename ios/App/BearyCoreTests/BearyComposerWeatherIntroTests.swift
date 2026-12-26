import XCTest
import UIKit

final class BearyComposerWeatherIntroTests: XCTestCase {
    private let cases = [
        ("sun", 5), ("cloud", 2), ("cloudy", 1), ("rain", 9), ("snow", 3), ("fog", 2),
        ("thunder", 5), ("wind", 2), ("night", 3), ("drizzle", 3), ("hail", 4), ("overcast", 2)
    ]

    @MainActor
    private final class Editor {
        let stack = CALayer()
        let body = CALayer()
        let intro = BearyComposerWeatherIntro()

        init() {
            body.frame = CGRect(x: 16, y: 181, width: 361, height: 340)
            stack.addSublayer(body)
        }

        func play(empty: Bool = true, today: Bool = true, active: Bool = true,
                  reduceMotion: Bool = false, constrained: Bool = false,
                  rtl: Bool = false, hint: CGFloat = 219, dark: Bool = false) {
            intro.play(in: stack, below: body, frame: body.frame, hintWidth: hint,
                       empty: empty, today: today, active: active, reduceMotion: reduceMotion,
                       constrained: constrained, rightToLeft: rtl, dark: dark)
        }
    }

    @MainActor
    func testPaperBelowBodyInBothAppearances() throws {
        for dark in [false, true] {
            for (key, count) in cases {
                let editor = Editor()
                let original = editor.body.frame
                editor.intro.request(key, offscreen: false)
                editor.play(dark: dark)
                let scene = try XCTUnwrap(editor.intro.scene)
                XCTAssertTrue(editor.stack.sublayers?.first === scene)
                XCTAssertTrue(editor.stack.sublayers?.last === editor.body)
                XCTAssertEqual(editor.body.frame, original)
                XCTAssertEqual(scene.frame, CGRect(x: 16, y: 181, width: 361, height: 120))
                XCTAssertTrue(scene.masksToBounds)
                XCTAssertEqual(scene.mask?.frame, scene.bounds)
                let paper = try XCTUnwrap(scene.sublayers?.first)
                XCTAssertTrue(paper.masksToBounds)
                XCTAssertEqual(paper.frame, CGRect(x: 225, y: 0, width: 136, height: 120))
                XCTAssertEqual(paper.sublayers?.count, count)
                let fade = try XCTUnwrap(scene.animation(forKey: "fade") as? CAKeyframeAnimation)
                XCTAssertEqual(fade.duration, 1.9, accuracy: 0.00001)
                XCTAssertEqual(fade.keyTimes?.map { $0.doubleValue }, [0, 0.152 / 1.9, 1.5 / 1.9, 1])
                XCTAssertEqual(scene.opacity, 0)
                XCTAssertNil(editor.intro.pending)
                editor.intro.finish(scene)
                XCTAssertNil(scene.superlayer)
                XCTAssertEqual(editor.stack.sublayers?.count, 1)
            }
        }
    }

    @MainActor
    func testSuppressedRequestsAreConsumedWithoutReplay() {
        let editor = Editor()
        let suppressions: [() -> Void] = [
            { editor.play(empty: false) }, { editor.play(today: false) },
            { editor.play(active: false) }, { editor.play(reduceMotion: true) },
            { editor.play(constrained: true) }, { editor.play(rtl: true) },
            { editor.play(hint: 290) }
        ]
        for (key, _) in cases {
            for suppress in suppressions {
                editor.intro.request(key, offscreen: false)
                suppress()
                XCTAssertNil(editor.intro.pending)
                editor.play()
                XCTAssertNil(editor.intro.scene)
                XCTAssertEqual(editor.stack.sublayers?.count, 1)
            }
        }
        editor.body.removeFromSuperlayer()
        editor.intro.request("snow", offscreen: false)
        editor.play()
        XCTAssertNil(editor.intro.scene)
        editor.stack.addSublayer(editor.body)
        editor.body.frame.size.height = 90
        editor.intro.request("sun", offscreen: false)
        editor.play()
        XCTAssertNil(editor.intro.scene)
    }

    @MainActor
    func testRapidTypingExitBackgroundAndReturnDoNotResume() throws {
        let editor = Editor()
        editor.intro.request("sun", offscreen: false)
        editor.intro.cancel() // 输入早于首次布局
        editor.play()
        XCTAssertNil(editor.intro.scene)
        for (key, _) in cases {
            editor.intro.request(key, offscreen: false)
            editor.play()
            let old = try XCTUnwrap(editor.intro.scene)
            editor.intro.cancel() // 组词、退出、后台及辅助功能通知共用撤销路径
            editor.intro.cancel()
            XCTAssertNil(old.superlayer)
            editor.intro.request("snow", offscreen: true)
            editor.play()
            XCTAssertNil(editor.intro.scene)
            editor.intro.request("sun", offscreen: false)
            editor.play()
            let replacement = try XCTUnwrap(editor.intro.scene)
            editor.intro.finish(old)
            XCTAssertTrue(editor.intro.scene === replacement)
            XCTAssertEqual(editor.stack.sublayers?.count, 2)
        }
        editor.intro.cancel()
    }

    @MainActor
    func testMissingAndOtherKeysNeverBorrowAnEffect() {
        let editor = Editor()
        let keys: [String?] = [nil, "", "invalid", "moon", " ", "SUN", "99"]
        for key in keys {
            editor.intro.request("sun", offscreen: false)
            editor.play()
            editor.intro.request(key, offscreen: false)
            editor.play()
            XCTAssertNil(editor.intro.pending)
            XCTAssertNil(editor.intro.scene)
            XCTAssertEqual(editor.stack.sublayers?.count, 1)
        }
    }

    @MainActor
    func testBoundedLayersAndOneShotAnimations() throws {
        let editor = Editor()
        for (key, _) in cases {
            editor.intro.request(key, offscreen: false)
            editor.play()
            var layers = [try XCTUnwrap(editor.intro.scene)]
            var count = 0
            while let layer = layers.popLast() {
                count += 1
                if let mask = layer.mask { layers.append(mask) }
                layers.append(contentsOf: layer.sublayers ?? [])
                for name in layer.animationKeys() ?? [] {
                    let animation = try XCTUnwrap(layer.animation(forKey: name) as? CAKeyframeAnimation)
                    XCTAssertEqual(animation.duration, 1.9)
                    XCTAssertEqual(animation.repeatCount, 0)
                    XCTAssertFalse(animation.autoreverses)
                    XCTAssertTrue(animation.isRemovedOnCompletion)
                    XCTAssertLessThanOrEqual(animation.values?.count ?? 0, 21)
                }
            }
            XCTAssertLessThanOrEqual(count, 19, key)
            editor.intro.cancel()
        }
    }

    @MainActor
    func testThunderDistantLightHasOnlyOneSlowRiseAndFall() throws {
        let editor = Editor()
        editor.intro.request("thunder", offscreen: false)
        editor.play()
        let light = try XCTUnwrap(editor.intro.scene?.sublayers?.first?.sublayers?.first)
        let fade = try XCTUnwrap(light.animation(forKey: "fade") as? CAKeyframeAnimation)
        let values = try XCTUnwrap(fade.values as? [NSNumber]).map { $0.doubleValue }
        let times = try XCTUnwrap(fade.keyTimes).map { $0.doubleValue * fade.duration }
        XCTAssertEqual(values, [0, 0, 0.082, 0.082, 0, 0])
        guard times.count == 6 else { return XCTFail("Expected a single envelope") }
        XCTAssertGreaterThan(times[2] - times[1], 0.6)
        XCTAssertGreaterThan(times[4] - times[3], 0.6)
        editor.intro.cancel()
    }

    @MainActor
    func testNoExtraViewsOrChangesToEditorAccessibilityAndHitTesting() throws {
        let host = UIView(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        let body = UITextView(frame: CGRect(x: 16, y: 181, width: 361, height: 340))
        let expectedLabel = UUID().uuidString
        body.accessibilityLabel = expectedLabel
        host.addSubview(body)
        let traits = body.accessibilityTraits
        let point = CGPoint(x: 321, y: 220)
        let hit = try XCTUnwrap(host.hitTest(point, with: nil))
        let intro = BearyComposerWeatherIntro()
        for (key, _) in cases {
            intro.request(key, offscreen: false)
            intro.play(in: host.layer, below: body.layer, frame: body.frame, hintWidth: 201,
                       empty: true, today: true, active: true, reduceMotion: false,
                       constrained: false, rightToLeft: false, dark: false)
            XCTAssertNotNil(intro.scene)
            XCTAssertEqual(host.subviews.count, 1)
            XCTAssertTrue(host.subviews.first === body)
            XCTAssertTrue(host.hitTest(point, with: nil) === hit)
            XCTAssertEqual(body.accessibilityLabel, expectedLabel)
            XCTAssertEqual(body.accessibilityTraits, traits)
            XCTAssertEqual(body.textStorage.length, 0)
            intro.cancel()
        }
    }

    @MainActor
    func testPerformanceOfBuildingAndCancellingAllWeatherLayers() {
        let editor = Editor()
        measure {
            for (key, _) in self.cases {
                editor.intro.request(key, offscreen: false)
                editor.play()
                editor.intro.cancel()
            }
        }
        XCTAssertEqual(editor.stack.sublayers?.count, 1)
    }
}
