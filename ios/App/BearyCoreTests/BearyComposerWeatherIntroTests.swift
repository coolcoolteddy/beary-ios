import XCTest
import UIKit

final class BearyComposerWeatherIntroTests: XCTestCase {
    private let cases = [
        ("sun", 11), ("cloud", 10), ("cloudy", 2), ("rain", 27), ("snow", 10), ("fog", 5),
        ("thunder", 28), ("wind", 43), ("night", 7), ("drizzle", 16), ("hail", 12), ("overcast", 3)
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

        // Keep the stack in a visible render tree across task suspension and CA commits.
        // The standalone XCTest runner may have no UIWindowScene. Never take key status.
        func mount() -> UIWindow {
            let frame = CGRect(x: 0, y: 0, width: 393, height: 852)
            let window: UIWindow
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            if let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first {
                window = UIWindow(windowScene: scene)
            } else {
                window = UIWindow(frame: frame)
            }
            let host = UIViewController()
            window.rootViewController = host
            stack.frame = frame
            host.view.layer.addSublayer(stack)
            window.isHidden = false
            XCTAssertTrue(host.view.window === window)
            XCTAssertTrue(stack.superlayer === host.view.layer)
            return window
        }

        func play(empty: Bool = true, today: Bool = true, active: Bool = true,
                  reduceMotion: Bool = false, constrained: Bool = false,
                  rtl: Bool = false, hint: CGFloat = 219, dark: Bool = false) {
            intro.playFixture(in: stack, below: body, frame: body.frame, hintWidth: hint,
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
                let paper = try XCTUnwrap(scene.sublayers?.first)
                XCTAssertTrue(paper.masksToBounds)
                XCTAssertEqual(paper.frame, CGRect(x: 273, y: 34, width: 88, height: 76))
                XCTAssertEqual(paper.sublayers?.count, count)
                let fade = try XCTUnwrap(scene.animation(forKey: "opacity") as? CAKeyframeAnimation)
                XCTAssertEqual(fade.duration, 2.4, accuracy: 0.00001)
                XCTAssertEqual(paper.mask?.frame, paper.bounds)
                XCTAssertNotNil(paper.mask?.contents)
                XCTAssertTrue(paper.sublayers?.allSatisfy { $0.contents != nil } == true)
                let alpha = try XCTUnwrap(fade.values as? [NSNumber]).map { $0.doubleValue }
                XCTAssertEqual(alpha.count, 73)
                XCTAssertEqual(alpha.first, 0)
                XCTAssertEqual(alpha.last, 0)
                XCTAssertEqual(alpha.max(), dark ? 0.86 : 1)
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
            var samples = 0
            while let layer = layers.popLast() {
                count += 1
                if let mask = layer.mask { layers.append(mask) }
                layers.append(contentsOf: layer.sublayers ?? [])
                for name in layer.animationKeys() ?? [] {
                    let animation = try XCTUnwrap(layer.animation(forKey: name) as? CAKeyframeAnimation)
                    XCTAssertEqual(animation.duration, 2.4)
                    XCTAssertEqual(animation.repeatCount, 0)
                    XCTAssertFalse(animation.autoreverses)
                    XCTAssertTrue(animation.isRemovedOnCompletion)
                    let values = try XCTUnwrap(animation.values)
                    samples += values.count
                    XCTAssertLessThanOrEqual(values.count, 73)
                    if name != "opacity" || layer !== editor.intro.scene {
                        let times = try XCTUnwrap(animation.keyTimes).map { $0.doubleValue }
                        XCTAssertEqual(times.count, values.count)
                        XCTAssertEqual(times.first, 0)
                        XCTAssertEqual(times.last, 1)
                        XCTAssertTrue(zip(times, times.dropFirst()).allSatisfy { $0.0 < $0.1 })
                    }
                }
            }
            XCTAssertLessThanOrEqual(count, 46, key)
            XCTAssertLessThanOrEqual(samples, key == "wind" ? 4800 : 2050, key)
            editor.intro.cancel()
        }
    }

    @MainActor
    func testThunderDistantLightHasOnlyOneSlowRiseAndFall() throws {
        let editor = Editor()
        editor.intro.request("thunder", offscreen: false)
        editor.play()
        let strokes = try XCTUnwrap(editor.intro.scene?.sublayers?.first?.sublayers)
        for light in strokes.suffix(3) {
            let fade = try XCTUnwrap(light.animation(forKey: "opacity") as? CAKeyframeAnimation)
            let values = try XCTUnwrap(fade.values as? [NSNumber]).map { $0.doubleValue }
            let peak = try XCTUnwrap(values.firstIndex(of: 1))
            XCTAssertEqual(values.first, 0)
            XCTAssertEqual(values.last, 0)
            XCTAssertEqual(Array(values[...peak]), values[...peak].sorted())
            XCTAssertEqual(Array(values[peak...]), values[peak...].sorted(by: >))
            let times = try XCTUnwrap(fade.keyTimes).map { $0.doubleValue }
            let lastPeak = try XCTUnwrap(values.lastIndex(of: 1))
            let start = try XCTUnwrap(values[..<peak].lastIndex(of: 0))
            let end = try XCTUnwrap(values[lastPeak...].firstIndex(of: 0))
            XCTAssertGreaterThan((times[peak] - times[start]) * fade.duration, 0.4)
            XCTAssertGreaterThan((times[end] - times[lastPeak]) * fade.duration, 0.6)
        }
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
            intro.playFixture(in: host.layer, below: body.layer, frame: body.frame, hintWidth: 201,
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
    func testWrappedHintOnlyUsesFreeSpace() {
        let editor = Editor()
        editor.body.frame.size.width = 288
        for (height, bottom, fits) in [(340.0, 30.0, true), (340.0, 40.0, true),
                                       (340.0, 41.0, true), (340.0, 80.0, true), (340.0, 120.0, true),
                                       (120.0, 41.0, false), (140.0, 80.0, false)] {
            editor.body.frame.size.height = CGFloat(height)
            editor.intro.request("wind", offscreen: false)
            editor.intro.playFixture(in: editor.stack, below: editor.body, frame: editor.body.frame,
                              hintWidth: 280, hintBottom: CGFloat(bottom), empty: true, today: true,
                              active: true, reduceMotion: false, constrained: false, rightToLeft: false, dark: false)
            XCTAssertEqual(editor.intro.scene != nil, fits)
            if let scene = editor.intro.scene, let paper = scene.sublayers?.first {
                XCTAssertGreaterThanOrEqual(paper.frame.minY, CGFloat(bottom) + 4)
                XCTAssertEqual(paper.frame.maxX, 288)
                XCTAssertEqual(paper.frame.size, CGSize(width: 88, height: 76))
                XCTAssertEqual(scene.frame.height, max(120, paper.frame.maxY))
                XCTAssertLessThanOrEqual(scene.frame.height, editor.body.frame.height)
            }
        }
    }

    @MainActor
    func testLoaderRejectsInvalidAndCancelledRequests() async throws {
        let loader = BearyComposerWeatherIntro.Loader()
        let invalid = await loader.prepare("moon")
        XCTAssertNil(invalid)
        for (key, _) in cases {
            let result = await loader.prepare(key)
            XCTAssertEqual(result?.key, key)
            let cancelled = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                return await loader.prepare(key)
            }
            let stale = await cancelled.value
            XCTAssertNil(stale)
        }
    }

    @MainActor
    func testOldPreparationCannotConsumeReplacement() throws {
        let editor = Editor()
        let old = try XCTUnwrap(BearyComposerWeatherIntro.Prepared.read("wind"))
        editor.intro.request("rain", offscreen: false)
        editor.intro.play(old, in: editor.stack, below: editor.body, frame: editor.body.frame,
                          hintWidth: 0, empty: true, today: true, active: true, reduceMotion: false,
                          constrained: false, rightToLeft: false, dark: false)
        XCTAssertNil(editor.intro.scene)
        XCTAssertEqual(editor.intro.pending, "rain")
        editor.play()
        XCTAssertNotNil(editor.intro.scene)
        editor.intro.cancel()
    }

    @MainActor
    func testDeletingTextDoesNotRearmAutomaticWeatherButManualPickStillWorks() throws {
        let editor = Editor()
        let intro = editor.intro
        XCTAssertTrue(intro.allowsAutomaticPlayback(in: 7))
        intro.request("wind", offscreen: false)
        intro.recordInput(in: 7)
        intro.cancel()
        intro.recordInput(in: 7) // 删到空白
        intro.cancel()
        XCTAssertFalse(intro.allowsAutomaticPlayback(in: 7))
        XCTAssertNil(intro.pending)
        intro.request("rain", offscreen: false) // 空白稿主动选择
        editor.play()
        intro.finish(try XCTUnwrap(intro.scene))
        XCTAssertFalse(intro.allowsAutomaticPlayback(in: 7))
        XCTAssertTrue(intro.allowsAutomaticPlayback(in: 8))
    }

    @MainActor
    func testWindStaysDetachedUntilAllStrokesShareOneClock() async throws {
        let editor = Editor()
        let window = editor.mount()
        defer { window.isHidden = true }
        let prepared = try XCTUnwrap(BearyComposerWeatherIntro.Prepared.read("wind"))
        editor.intro.request("wind", offscreen: false)
        var counts = [Int]()
        let paper = try await BearyComposerWeatherIntro.stageWind(prepared) { partial, _ in
            counts.append(partial.sublayers?.count ?? 0)
            XCTAssertNil(partial.superlayer)
            XCTAssertEqual(partial.speed, 0)
            XCTAssertNil(editor.intro.scene)
            XCTAssertEqual(editor.stack.sublayers?.count, 1)
        }
        XCTAssertEqual(counts, [11, 22, 33, 43])
        XCTAssertNil(paper.superlayer)
        XCTAssertNil(editor.intro.scene)
        XCTAssertEqual(paper.speed, 0)
        XCTAssertEqual(editor.stack.sublayers?.count, 1)
        let strokes = try XCTUnwrap(paper.sublayers)
        XCTAssertEqual(strokes.count, 43)
        editor.intro.play(prepared, stagedWind: paper, in: editor.stack, below: editor.body,
                          frame: editor.body.frame, hintWidth: 0, empty: true, today: true, active: true,
                          reduceMotion: false, constrained: false, rightToLeft: false, dark: false)
        let root = try XCTUnwrap(editor.intro.scene)
        XCTAssertTrue(paper.superlayer === root)
        XCTAssertEqual(paper.speed, 1)
        CATransaction.flush()
        let fade = try XCTUnwrap(root.animation(forKey: "opacity"))
        XCTAssertEqual(fade.duration, 2.4)
        for stroke in strokes {
            let keys = try XCTUnwrap(stroke.animationKeys())
            XCTAssertEqual(keys.count, 3)
            for key in keys {
                let animation = try XCTUnwrap(stroke.animation(forKey: key))
                XCTAssertGreaterThan(animation.beginTime, 0)
                XCTAssertEqual(stroke.convertTime(animation.beginTime, to: root), fade.beginTime, accuracy: 0.00001)
                XCTAssertEqual(animation.duration, fade.duration)
            }
        }
        editor.intro.cancel()
        XCTAssertNil(root.superlayer)
    }

    @MainActor
    func testWindRestoresDiscardedDetachedTracksBeforeStartingClock() async throws {
        let editor = Editor()
        let window = editor.mount()
        defer { window.isHidden = true }
        let prepared = try XCTUnwrap(BearyComposerWeatherIntro.Prepared.read("wind"))
        editor.intro.request("wind", offscreen: false)
        let paper = try await BearyComposerWeatherIntro.stageWind(prepared)
        let stroke = try XCTUnwrap(paper.sublayers?.first)
        stroke.removeAllAnimations()
        XCTAssertTrue(stroke.animationKeys()?.isEmpty ?? true)
        editor.intro.play(prepared, stagedWind: paper, in: editor.stack, below: editor.body,
                          frame: editor.body.frame, hintWidth: 0, empty: true, today: true, active: true,
                          reduceMotion: false, constrained: false, rightToLeft: false, dark: false)
        CATransaction.flush()
        let root = try XCTUnwrap(editor.intro.scene)
        let fade = try XCTUnwrap(root.animation(forKey: "opacity"))
        let keys = try XCTUnwrap(stroke.animationKeys())
        XCTAssertEqual(keys.count, 3)
        for key in keys {
            let animation = try XCTUnwrap(stroke.animation(forKey: key))
            XCTAssertEqual(stroke.convertTime(animation.beginTime, to: root), fade.beginTime, accuracy: 0.00001)
            XCTAssertEqual(animation.duration, 2.4)
        }
        editor.intro.cancel()
        XCTAssertNil(root.superlayer)
    }

    @MainActor
    func testCancelledWindPreparationCannotReplaceANewerRequest() async throws {
        let editor = Editor()
        let prepared = try XCTUnwrap(BearyComposerWeatherIntro.Prepared.read("wind"))
        editor.intro.request("wind", offscreen: false)
        let task = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            _ = try await BearyComposerWeatherIntro.stageWind(prepared)
        }
        editor.intro.request("snow", offscreen: false)
        do {
            try await task.value
            XCTFail("Cancelled preparation returned a layer")
        } catch is CancellationError {}
        XCTAssertEqual(editor.intro.pending, "snow")
        XCTAssertNil(editor.intro.scene)
        XCTAssertEqual(editor.stack.sublayers?.count, 1)
    }

    @MainActor
    func testWindCancellationAtEveryBatchPreservesReplacement() async throws {
        let wind = try XCTUnwrap(BearyComposerWeatherIntro.Prepared.read("wind"))
        let snow = try XCTUnwrap(BearyComposerWeatherIntro.Prepared.read("snow"))
        let stops = [11, 22, 33, 43]
        for limit in stops {
            let editor = Editor()
            let window = editor.mount()
            defer { window.isHidden = true }
            editor.intro.request("wind", offscreen: false)
            var counts = [Int]()
            var replacement: CALayer?
            let task = Task { @MainActor in
                _ = try await BearyComposerWeatherIntro.stageWind(wind) { paper, _ in
                    let count = paper.sublayers?.count ?? 0
                    counts.append(count)
                    XCTAssertNil(paper.superlayer)
                    guard count == limit else { return }
                    withUnsafeCurrentTask { $0?.cancel() }
                    editor.intro.request("snow", offscreen: false)
                    editor.intro.play(snow, in: editor.stack, below: editor.body,
                                      frame: editor.body.frame, hintWidth: 0, empty: true, today: true,
                                      active: true, reduceMotion: false, constrained: false,
                                      rightToLeft: false, dark: false)
                    replacement = editor.intro.scene
                }
            }
            do {
                try await task.value
                XCTFail("Wind returned after cancellation at \(limit)")
            } catch is CancellationError {}
            XCTAssertEqual(counts, stops.filter { $0 <= limit })
            CATransaction.flush()
            let scene = try XCTUnwrap(replacement)
            XCTAssertNotNil(scene.animation(forKey: "opacity"))
            XCTAssertTrue(editor.intro.scene === scene)
            XCTAssertTrue(editor.stack.sublayers?.first === scene)
            XCTAssertEqual(scene.sublayers?.first?.sublayers?.count, 10)
            editor.intro.cancel()
            XCTAssertEqual(editor.stack.sublayers?.count, 1)
        }
    }

    @MainActor
    func testStagedWindPreparationAndInterruptionTimings() async throws {
        let editor = Editor()
        let window = editor.mount()
        defer { window.isHidden = true }
        let loader = BearyComposerWeatherIntro.Loader()
        // 秒。分批同步耗时不含 sleep；总准备时长含等待。这里不测渲染服务或屏幕掉帧。
        var rows = ["run,load,batch1,batch2,batch3,batch4,stageWall,mount,cancel"]
        for run in 1...6 {
            editor.intro.request("wind", offscreen: false)
            let start = CACurrentMediaTime()
            let result = await loader.prepare("wind")
            let prepared = try XCTUnwrap(result)
            let ready = CACurrentMediaTime()
            var times = [CFTimeInterval]()
            let paper = try await BearyComposerWeatherIntro.stageWind(prepared) { _, elapsed in
                times.append(elapsed)
            }
            let staged = CACurrentMediaTime()
            editor.intro.play(prepared, stagedWind: paper, in: editor.stack, below: editor.body,
                              frame: editor.body.frame, hintWidth: 0, empty: true, today: true, active: true,
                              reduceMotion: false, constrained: false, rightToLeft: false, dark: false)
            let mounted = CACurrentMediaTime()
            let root = try XCTUnwrap(editor.intro.scene)
            XCTAssertTrue(paper.superlayer === root)
            let interrupt = CACurrentMediaTime()
            editor.intro.cancel()
            let cancelled = CACurrentMediaTime()
            XCTAssertNil(root.superlayer)
            XCTAssertNil(editor.intro.scene)
            XCTAssertEqual(editor.stack.sublayers?.count, 1)
            XCTAssertEqual(times.count, 4)
            let seconds = [ready - start] + times + [staged - ready, mounted - staged, cancelled - interrupt]
            rows.append(([String(run)] + seconds.map { String($0) }).joined(separator: ","))
        }
        let sample = XCTAttachment(string: rows.joined(separator: "\n"))
        sample.name = "Wind staging seconds (first load, then five cache hits)"
        sample.lifetime = .keepAlways
        add(sample)
    }

    @MainActor
    func testPerformanceOfBuildingAndCancellingNonWindLayers() throws {
        let editor = Editor()
        let fixtures = try cases.filter { $0.0 != "wind" }.map { item in
            try XCTUnwrap(BearyComposerWeatherIntro.Prepared.read(item.0))
        }
        measure {
            for prepared in fixtures {
                editor.intro.request(prepared.key, offscreen: false)
                editor.intro.play(prepared, in: editor.stack, below: editor.body, frame: editor.body.frame,
                                  hintWidth: 0, empty: true, today: true, active: true, reduceMotion: false,
                                  constrained: false, rightToLeft: false, dark: false)
                editor.intro.cancel()
            }
        }
        XCTAssertEqual(editor.stack.sublayers?.count, 1)
    }
}

// 仅同步测试夹具直接读取资源。生产由 Loader 在后台准备。
private extension BearyComposerWeatherIntro {
    func playFixture(in stack: CALayer, below body: CALayer, frame: CGRect, hintWidth: CGFloat,
                     hintBottom: CGFloat = .infinity, empty: Bool, today: Bool, active: Bool,
                     reduceMotion: Bool, constrained: Bool, rightToLeft: Bool, dark: Bool) {
        guard let key = pending else { return }
        guard let prepared = Prepared.read(key) else { return XCTFail("Missing weather resources") }
        play(prepared, in: stack, below: body, frame: frame, hintWidth: hintWidth, hintBottom: hintBottom,
             empty: empty, today: today, active: active, reduceMotion: reduceMotion,
             constrained: constrained, rightToLeft: rightToLeft, dark: dark)
    }
}
