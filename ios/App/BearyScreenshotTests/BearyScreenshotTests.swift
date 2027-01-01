import UIKit
import XCTest

/// 截图测试（Li 2026-11-30 点头：CI 加截图测试，合入前先过一遍图）。
///
/// 跑模拟器，依次打开各页面并截图。共 42 个测试：01–46 号段为各页单张
/// （编号沿历史号段、删页后不补号，实有 29 个，其中 07 个人页恒跳过、
/// 22 邮箱登录与 26 地图在模拟器上跳过）；47–55 为矩阵子集 9 个——深色
/// （47 时间线／48 设置）、AX3 最大字号（49 时间线／50 设置英文）、
/// 英文（50／51 设置／52 登录）、空态（53）与失败态（54）、iPad
/// （55，仅 iPad 目的地跑，iPhone 上跳过）；56–58 为后加 4 个——底栏
/// （56）、编辑器 AX3 meta 与写存冒烟（57 两个同号）、年报金句几何
/// （58）。CI 现行 workflow 只跑 iPhone 模拟器：42 个里跳过 4 个、
/// 实际跑 38 个，截 40 张（56／58 各截 2 张）；iPad 目的地要改
/// screenshots.yml（gh token 推不了 workflow 文件），55 先就位、
/// 目的地加上即跑。
/// 数据来自 App 侧种子（-BearyScreenshotSeed），全程离线、不碰后端。
/// 截图以 XCTAttachment 附在 xcresult 里；CI 产物靠 screenshots.yml
/// 里 `xcrun xcresulttool export attachments` 从 xcresult 导出。
/// 截图 workflow 每天定时跑最新 main＋手动触发，不卡 PR 合入；
/// 任一页规定时间内没渲染出目标内容即失败。
final class BearyScreenshotTests: XCTestCase {

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    // Run only on a disposable, empty simulator. The unseeded screenshot route
    // clears the synthetic session and must never run against a personal install.
    func testLocalNameRoundTrip() throws {
        #if targetEnvironment(simulator)
        try XCTSkipUnless(ProcessInfo.processInfo.environment["BEARY_EMPTY_SIMULATOR"] == "1")
        let sample = "Maple12"
        func open(_ app: XCUIApplication, expected: String) {
            let row = app.buttons["settings.localName"]
            XCTAssertTrue(row.waitForExistence(timeout: 30))
            for _ in 0..<5 where !row.isHittable { app.swipeUp() }
            XCTAssertTrue(row.isHittable)
            XCTAssertFalse(row.label.isEmpty)
            XCTAssertEqual(row.value as? String ?? "", expected)
            XCTAssertTrue(app.windows.firstMatch.frame.contains(row.frame))
            row.tap()
            let field = app.textFields["profile.localName"]
            XCTAssertTrue(field.waitForExistence(timeout: 5))
            XCTAssertEqual(app.textFields.count, 1)
            XCTAssertEqual(app.secureTextFields.count, 0)
            XCTAssertFalse(app.buttons["登录"].exists)
            XCTAssertFalse(app.buttons["注册"].exists)
            if !expected.isEmpty { XCTAssertEqual(field.value as? String, expected) }
            field.tap()
            field.typeText(expected.isEmpty ? sample : String(repeating: XCUIKeyboardKey.delete.rawValue, count: sample.count))
            app.buttons["profile.localSave"].tap()
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            XCTAssertEqual(row.value as? String ?? "", expected.isEmpty ? sample : "")
        }
        let app = launch(page: "settings", seeded: false)
        open(app, expected: "")
        app.terminate()
        let reopened = launch(page: "settings", seeded: false, ax3: true)
        open(reopened, expected: sample)
        reopened.terminate()
        let cleared = launch(page: "settings", seeded: false)
        let row = cleared.buttons["settings.localName"]
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        XCTAssertEqual(row.value as? String ?? "", "")
        #else
        throw XCTSkip("Requires an empty simulator")
        #endif
    }

    func testIdentityRestoresScrolledRowsAndFooter() throws {
        try checkIdentityScrollReturn(rotate: false)
    }

    func testIdentityScrollReturnReducedMotion() throws {
        try XCTSkipUnless(UIAccessibility.isReduceMotionEnabled, "Use a Reduce Motion simulator")
        try checkIdentityScrollReturn(rotate: false)
    }

    func testIdentityScrollReturnAfterIPadRotation() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        try checkIdentityScrollReturn(rotate: true)
    }

    private func checkIdentityScrollReturn(rotate: Bool) throws {
        #if targetEnvironment(simulator)
        try XCTSkipUnless(ProcessInfo.processInfo.environment["BEARY_EMPTY_SIMULATOR"] == "1")
        let device = XCUIDevice.shared
        let initialOrientation = device.orientation
        defer { if rotate { device.orientation = initialOrientation } }
        if rotate { device.orientation = .portrait }
        let app = launch(page: "settings", seeded: false, language: "en")
        let row = app.buttons["settings.localName"]
        let entry = app.buttons["settings.identity"]
        let back = app.buttons["settings.identity.back"]
        let footer = app.buttons["settings.footer.privacy"]
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        let list = app.scrollViews.firstMatch
        let initialY = row.frame.midY
        func scrollStep() {
            let from = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.76))
            let to = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.54))
            from.press(forDuration: 0.1, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.25)
        }
        func expectPosition(_ element: XCUIElement, _ y: CGFloat) {
            let match = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                element.exists && element.isHittable && abs(element.frame.midY - y) < 2
            }, object: nil)
            wait(for: [match], timeout: 6)
        }
        scrollStep()
        for _ in 0..<16 where !row.isHittable { scrollStep() }
        XCTAssertTrue(row.isHittable)
        let rowY = row.frame.midY
        XCTAssertLessThan(rowY, initialY - 30)
        row.tap()
        let field = app.textFields["profile.localName"]
        waitForHittable(app, field, name: "identity-nickname")
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "Disable the simulator hardware keyboard")
        if rotate {
            device.orientation = .landscapeLeft
            XCTAssertGreaterThan(app.frame.width, app.frame.height)
            waitForHittable(app, back, name: "identity-landscape")
            device.orientation = .portrait
            XCTAssertGreaterThan(app.frame.height, app.frame.width)
        }
        back.tap()
        expectPosition(row, rowY)
        for _ in 0..<18 where !footer.isHittable { list.swipeUp() }
        XCTAssertTrue(footer.isHittable)
        list.swipeUp()
        let bottomY = footer.frame.midY
        entry.tap()
        waitForHittable(app, back, name: "identity-bottom")
        back.tap()
        expectPosition(footer, bottomY)
        XCTAssertTrue(app.buttons["settings.footer.terms"].isHittable)
        XCTAssertFalse(app.buttons["settings.account.logout"].exists)
        XCTAssertFalse(app.buttons["teddyhn.com/app"].exists)
        let about = app.buttons["settings.about"]
        for _ in 0..<10 where !about.isHittable {
            list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
                .press(forDuration: 0.1, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55)),
                       withVelocity: .slow, thenHoldForDuration: 0.25)
        }
        XCTAssertTrue(about.isHittable)
        about.tap()
        XCTAssertTrue(app.buttons["teddyhn.com/app"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["settings.about.uid"].exists)
        let licenses = app.buttons["settings.about.licenses"]
        if !licenses.isHittable { app.scrollViews.firstMatch.swipeUp() }
        waitForHittable(app, licenses, name: "about-licenses")
        licenses.tap()
        XCTAssertTrue(app.buttons["Lottie"].waitForExistence(timeout: 6))
        #else
        throw XCTSkip("Requires an empty simulator")
        #endif
    }

    func testLocalIdentityAdaptiveSheet() throws {
        #if targetEnvironment(simulator)
        try XCTSkipUnless(ProcessInfo.processInfo.environment["BEARY_EMPTY_SIMULATOR"] == "1")
        let app = launch(page: "settings", seeded: false)
        let entry = app.buttons["settings.identity"]
        let last = app.buttons["settings.avatar.19"]
        XCTAssertTrue(entry.waitForExistence(timeout: 30))
        let screen = app.windows.firstMatch.frame
        try XCTSkipUnless(screen.height >= 800 && screen.width < 500)
        let top = entry.frame.minY
        for _ in 0..<2 {
            entry.tap()
            waitForHittable(app, last, name: "identity-last")
            let compact = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                last.frame.maxY > screen.maxY - 90 && last.frame.maxY <= screen.maxY
                    && app.buttons["settings.identity.back"].frame.minY > top + 80
            }, object: nil)
            wait(for: [compact], timeout: 5)
            app.buttons["settings.identity.back"].tap()
            let restored = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                entry.exists && abs(entry.frame.minY - top) < 2 && !last.exists
            }, object: nil)
            wait(for: [restored], timeout: 5)
        }
        #else
        throw XCTSkip("Requires an empty simulator")
        #endif
    }

    func testSettingsAvatarDiscardSaveAndReopen() throws {
        #if targetEnvironment(simulator)
        try XCTSkipUnless(ProcessInfo.processInfo.environment["BEARY_EMPTY_SIMULATOR"] == "1")
        let app = launch(page: "settings", seeded: false, language: "en")
        let entry = app.buttons["settings.identity"]
        XCTAssertTrue(entry.waitForExistence(timeout: 30))
        entry.tap()
        let first = app.buttons["settings.avatar.0"]
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        let original = first.isSelected
        let choice = original ? "settings.avatar.1" : "settings.avatar.0"
        XCTAssertFalse(app.buttons["profile.localSave"].isEnabled)
        app.buttons[choice].tap()
        app.buttons["settings.identity.back"].tap()
        XCTAssertTrue(app.buttons["Discard"].waitForExistence(timeout: 5))
        app.buttons["Discard"].tap()
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        entry.tap()
        XCTAssertEqual(first.isSelected, original)
        app.buttons[choice].tap()
        app.buttons["profile.localSave"].tap()
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        app.terminate()
        let reopened = launch(page: "settings", seeded: false, language: "en", dark: true)
        XCTAssertTrue(reopened.buttons["settings.identity"].waitForExistence(timeout: 30))
        reopened.buttons["settings.identity"].tap()
        XCTAssertTrue(reopened.buttons[choice].waitForExistence(timeout: 5))
        XCTAssertTrue(reopened.buttons[choice].isSelected)
        #else
        throw XCTSkip("Requires an empty simulator")
        #endif
    }

    func testV21CrayonAvatarRoundTrip() throws {
        #if targetEnvironment(simulator)
        try XCTSkipUnless(ProcessInfo.processInfo.environment["BEARY_EMPTY_SIMULATOR"] == "1")
        let app = launch(page: "settings", seeded: false, language: "en")
        let entry = app.buttons["settings.identity"]
        XCTAssertTrue(entry.waitForExistence(timeout: 30))
        entry.tap()
        let pack = app.buttons["Crayon portraits"]
        XCTAssertTrue(pack.waitForExistence(timeout: 5))
        for _ in 0..<2 {
            pack.tap()
            app.buttons["Doodles"].tap()
            XCTAssertTrue(app.buttons["settings.avatar.0"].isEnabled)
            XCTAssertFalse(app.buttons["settings.avatar.20"].exists)
        }
        pack.tap()
        let loaded = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            (20..<40).allSatisfy { app.buttons["settings.avatar.\($0)"].isEnabled }
        }, object: nil)
        wait(for: [loaded], timeout: 15)
        for index in 20..<40 {
            let portrait = app.buttons["settings.avatar.\(index)"]
            XCTAssertTrue(portrait.exists && portrait.isEnabled)
            XCTAssertFalse(portrait.label.isEmpty)
        }
        let identifier = app.buttons["settings.avatar.20"].isSelected ? "settings.avatar.21" : "settings.avatar.20"
        let target = app.buttons[identifier]
        let save = app.buttons["profile.localSave"]
        XCTAssertFalse(save.isEnabled)
        target.tap()
        app.buttons["Doodles"].tap()
        XCTAssertTrue(app.buttons["settings.avatar.0"].exists)
        pack.tap()
        XCTAssertTrue(target.isSelected)
        app.buttons["settings.identity.back"].tap()
        XCTAssertTrue(app.buttons["Discard"].waitForExistence(timeout: 5))
        app.buttons["Discard"].tap()
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        entry.tap()
        pack.tap()
        XCTAssertFalse(target.isSelected)
        target.tap()
        save.tap()
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        app.terminate()
        let reopened = launch(page: "settings", seeded: false, language: "en", dark: true)
        XCTAssertTrue(reopened.buttons["settings.identity"].waitForExistence(timeout: 30))
        reopened.buttons["settings.identity"].tap()
        XCTAssertTrue(reopened.buttons[identifier].waitForExistence(timeout: 5))
        XCTAssertTrue(reopened.buttons[identifier].isSelected)
        XCTAssertFalse(reopened.buttons["profile.localSave"].isEnabled)
        #else
        throw XCTSkip("Requires an empty simulator")
        #endif
    }

    // MARK: - 启动与截图

    /// 矩阵维度（47–55 用）：语言／深色／AX3 最大字号／时间线强制态
    /// 都经启动参数传给 App 侧种子（BearyScreenshotSeed 解析），
    /// 默认值即原口径（简中、浅色、默认字号、无强制态）。
    private func launch(page: String, seeded: Bool, language: String = "zh-Hans", dark: Bool = false, ax3: Bool = false, forcedState: String? = nil, extraArgs: [String] = [], extraEnvironment: [String: String] = [:]) -> XCUIApplication {
        let app = XCUIApplication()
        var args = [
            "-BearyScreenshotPage", page,
            "-AppleLanguages", "(\(language))",
            "-AppleLocale", language,
        ]
        if seeded { args.append("-BearyScreenshotSeed") }
        if dark { args += ["-BearyScreenshotAppearance", "dark"] }
        if ax3 { args += ["-BearyScreenshotContentSize", "ax3"] }
        if let forcedState { args += ["-BearyScreenshotForcedState", forcedState] }
        args += extraArgs
        app.launchArguments = args
        if !extraEnvironment.isEmpty { app.launchEnvironment = extraEnvironment }
        app.launch()
        return app
    }

    /// 失败诊断：超时瞬间截一张图＋把无障碍层级全文附进 xcresult（作业日志
    /// 里只印前 8000 字），定位失败时屏幕上到底是什么（空态／登录门／
    /// 被盖住），下一轮不再靠猜。
    private func diagnose(_ app: XCUIApplication, name: String) {
        let shot = app.screenshot()
        let shotAttachment = XCTAttachment(screenshot: shot)
        shotAttachment.name = name + "-failure"
        shotAttachment.lifetime = .keepAlways
        add(shotAttachment)
        let desc = app.debugDescription
        let textAttachment = XCTAttachment(string: desc)
        textAttachment.name = name + "-hierarchy"
        textAttachment.lifetime = .keepAlways
        add(textAttachment)
        print("[ScreenshotTests] hierarchy \(name) (first 8000 chars):\n\(String(desc.prefix(8000)))")
    }

    /// 等目标元素出现（种子内容渲染出来才算页到了，不是空态／登录门）。
    private func waitFor(_ app: XCUIApplication, _ element: XCUIElement, name: String, timeout: TimeInterval = 120, file: StaticString = #filePath, line: UInt = #line) {
        if element.waitForExistence(timeout: timeout) { return }
        diagnose(app, name: name)
        XCTAssertTrue(false, "截图目标未在 \(timeout)s 内出现", file: file, line: line)
    }

    /// 等目标元素可点（不只是存在）：启动 veil 盖住全屏时登录页元素已存在
    /// 但点不到，只判存在会在闪屏阶段误命中；可点即 veil 已去、页已就绪。
    private func waitForHittable(_ app: XCUIApplication, _ element: XCUIElement, name: String, timeout: TimeInterval = 30, file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if element.exists && element.isHittable { return }
            sleep(1)
        }
        diagnose(app, name: name)
        XCTAssertTrue(false, "目标未在 \(timeout)s 内可点", file: file, line: line)
    }

    /// meta 流式行四项几何断言（2026-12-21 重做）：四项全部完整在
    /// 窗口内、宽达热区下限、互不重叠——旧实现天气/标签被藏掉或
    /// 日期被压截时，frame 或出窗、或塌窄、或与邻项重叠，此断言
    /// 任一都会红。AX3 下四项必然多行排布，同断言覆盖换行场景。
    private func assertMetaFlowGeometry(app: XCUIApplication, items: [XCUIElement], name: String) {
        for item in items {
            XCTAssertTrue(app.frame.contains(item.frame),
                          "\(name) meta 项须完整在窗口内，frame=\(item.frame) window=\(app.frame)")
            XCTAssertTrue(item.frame.width >= 44 && item.frame.height > 0,
                          "\(name) meta 项不得塌窄，frame=\(item.frame)")
        }
        for i in items.indices {
            for j in items.indices where j > i {
                XCTAssertFalse(items[i].frame.intersects(items[j].frame),
                               "\(name) meta 项不得重叠，\(items[i].frame) vs \(items[j].frame)")
            }
        }
    }

    /// 通用心跳等待（test07 的 waitForProfileSeed 通用化）：不要单次
    /// waitForExistence——应用崩溃／主线程卡住时它直接记一次测试失败，
    /// continueAfterFailure=false 时测试当场中止，diagnose() 跑不到。
    /// 改用 .exists 轮询＋app.state：目标出现即过；app.state 变 notRunning
    /// 即应用退出了，走失联诊断；主线程卡住时快照查询本身会挂住，心跳
    /// 停在哪一刻、两次心跳之间隔了多久就是证据；超时不走 diagnose()
    /// （它要查应用层级，卡住的应用上也会挂），改走 XCUIScreen 全屏截图
    /// ＋最后一次心跳附进 xcresult。
    private func waitForTargetWithHeartbeat(_ app: XCUIApplication, _ target: XCUIElement, name: String, timeout: TimeInterval = 120) {
        let start = Date()
        var lastHeartbeat = "t=0.0s no-poll-yet"
        var poll = 0
        while Date().timeIntervalSince(start) < timeout {
            poll += 1
            let elapsed = Date().timeIntervalSince(start)
            let state: String
            switch app.state {
            case .notRunning: state = "notRunning"
            case .runningBackground: state = "bg"
            case .runningBackgroundSuspended: state = "bgSusp"
            case .runningForeground: state = "fg"
            @unknown default: state = "unknown"
            }
            // 先打心跳再查目标：目标查询（快照）可能挂 30s，心跳停在哪一刻就是证据。
            lastHeartbeat = "t=\(String(format: "%.0f", elapsed))s poll#\(poll) state=\(state)"
            print("[ScreenshotTests] \(name) heartbeat \(lastHeartbeat)")
            if target.exists { return }
            lastHeartbeat += " target=false"
            if app.state == .notRunning {
                deathDiagnose(app, start: start, lastHeartbeat: lastHeartbeat, name: name)
                XCTFail("\(name) 应用在等待目标时退出了（state=notRunning）；最后心跳：\(lastHeartbeat)")
                return
            }
            sleep(2)
        }
        let shot = XCUIScreen.main.screenshot()
        let shotAttachment = XCTAttachment(screenshot: shot)
        shotAttachment.name = name + "-timeout"
        shotAttachment.lifetime = .keepAlways
        add(shotAttachment)
        let note = "target not found within \(timeout)s\nlastHeartbeat: \(lastHeartbeat)\napp.state: \(app.state.rawValue)"
        let textAttachment = XCTAttachment(string: note)
        textAttachment.name = name + "-timeout-note"
        textAttachment.lifetime = .keepAlways
        add(textAttachment)
        XCTFail("截图目标未在 \(timeout)s 内出现；最后心跳：\(lastHeartbeat)")
    }

    private func textContaining(_ app: XCUIApplication, _ text: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    private func capture(_ app: XCUIApplication, name: String) {
        // 多等一拍：入场动画／骨架切内容需要一点时间，截到半成品没意义。
        sleep(2)
        let shot = app.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = ProcessInfo.processInfo.environment["SCREENSHOT_OUTPUT_DIR"] {
            let png = shot.pngRepresentation
            let dirURL = URL(fileURLWithPath: dir)
            try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
            try? png.write(to: dirURL.appendingPathComponent(name + ".png"))
        }
    }

    // MARK: - 各页单张（01–46 号段，删页不补号；新页一律等标题／内容
    // 文案再截，离线空态也算页到了——空态本身就是要看的面貌，
    // 失败只判页没打开）





    func test12Search() {
        let app = launch(page: "search", seeded: true)
        waitFor(app, textContaining(app, "搜索"), name: "12-search", timeout: 60)
        capture(app, name: "12-search")
    }

    // Use the actual OS accessibility setting on the workflow's fresh
    // simulator. Unlike forcing XCTest's idle gate off, this exercises the
    // app's supported accessibility flow and retains real UI actions.
    private func enablePDFNativeReduceMotion() throws {
        let preferences = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        preferences.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        preferences.launch()
        defer { preferences.terminate() }
        func tapRow(_ label: String) throws {
            let row = preferences.staticTexts[label].firstMatch
            for _ in 0..<5 where !row.isHittable { preferences.swipeUp() }
            _ = try XCTUnwrap(row.isHittable ? row : nil, "System Settings row not reachable: " + label)
            row.tap()
        }
        try tapRow("Accessibility")
        try tapRow("Motion")
        let reduce = preferences.switches["Reduce Motion"].firstMatch
        _ = try XCTUnwrap(reduce.waitForExistence(timeout: 10) && reduce.isHittable ? reduce : nil,
                          "Reduce Motion switch not reachable")
        let initial = try XCTUnwrap(reduce.value as? String, "Reduce Motion has no accessible value")
        let frame = reduce.frame
        print("[PDFNative] system Reduce Motion initial=\(initial) frame=\(frame)")
        guard initial == "0" || initial == "1" else {
            XCTFail("Unexpected Reduce Motion switch state")
            return
        }
        if initial == "0" {
            // Settings can expose the whole labeled row as one accessibility
            // switch. Its default hit point can land on the non-toggle label.
            // For a row-wide element aim into the trailing switch control;
            // for a compact element the center already is the real switch.
            let x: CGFloat = frame.width > 100 ? max(0.5, 1 - 45 / frame.width) : 0.5
            let hit = reduce.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.5))
            print("[PDFNative] system Reduce Motion tapping normalized x=\(x)")
            hit.tap()
        }
        // The previous test sampled the value only 0.29s after event
        // synthesis. Wait for real AX state propagation; never blindly tap
        // again (a delayed first event could turn the switch back off).
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "1"), object: reduce)
        guard XCTWaiter.wait(for: [enabled], timeout: 8) == .completed else {
            XCTFail("Reduce Motion did not turn on; final AX value: \(String(describing: reduce.value))")
            return
        }
        // Require the state to remain enabled through a bounded stability
        // window before terminating Settings and launching the actual app.
        let reverted = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value != %@", "1"), object: reduce)
        reverted.isInverted = true
        XCTAssertEqual(XCTWaiter.wait(for: [reverted], timeout: 1), .completed,
                       "Reduce Motion must stay enabled before leaving Settings")
        XCTAssertEqual(reduce.value as? String, "1", "System Reduce Motion must be on")
        print("[PDFNative] system Reduce Motion enabled before app launch")
    }

    // Real app/PDFKit on an offline synthetic simulator. The same method
    // runs on iPhone and iPad. It does not claim to exercise physical printing.
    func testPDFNativeOrdinaryRenderAndFileExport() throws {
        let env = ProcessInfo.processInfo.environment
        guard let dedicatedDevice = env["BEARY_PDF_NATIVE_ACCEPTANCE"] else {
            throw XCTSkip("Only run on a newly created disposable PDF acceptance simulator")
        }
        // Never change system preferences on a shared or ordinary simulator.
        guard env["SIMULATOR_UDID"]?.uppercased() == dedicatedDevice.uppercased() else {
            XCTFail("PDF acceptance requires the exact disposable simulator")
            return
        }
        try enablePDFNativeReduceMotion()
        let app = launch(page: "settings", seeded: true, language: "en",
                         extraArgs: ["-BearyPDFNativeProbe", "-beary_app_language", "en"],
                         extraEnvironment: ["BEARY_PDF_NATIVE_ACCEPTANCE": dedicatedDevice])
        defer { app.terminate() }
        // No menu operation until the actual post-root physical seed receipt.
        let primary = app.descendants(matching: .any).matching(identifier: "pdf62.native.seed.ready").firstMatch
        waitFor(app, primary, name: "pdf-native-primary-receipt", timeout: 60)
        // The launch fixture now selects Today via the production page
        // switch, after physical receipt. Still tap the real Settings avatar.
        let settings = app.buttons["pdf62.native.today.settings"]
        waitForHittable(app, settings, name: "pdf-native-today-settings")
        XCTAssertEqual(settings.label, "Settings")
        let motionSnapshot = settings.value as? String ?? "missing"
        XCTAssertTrue(motionSnapshot.hasPrefix("before=[") && motionSnapshot.contains("] after=["))
        print("[PDFNative] motion snapshot " + motionSnapshot)
        guard motionSnapshot.hasSuffix(" reduceMotion=true uiAnimations=false") else {
            XCTFail("The real Beary process did not observe Reduce Motion and the dedicated functional animation policy")
            return
        }
        settings.tap()
        // Match the actual button accessibility labels, not the visually
        // drawn title alone. BearySheetCardView.makeActionRow combines a
        // subtitle with the title using U+FF0C. Assert the correct sheet
        // through its unique sibling before touching its intended action.
        func exactButton(_ title: String, subtitle: String? = nil, name: String) -> XCUIElement {
            let label = subtitle.map { title + "\u{FF0C}" + $0 } ?? title
            let matches = app.buttons.matching(NSPredicate(format: "label == %@", label))
            let element = matches.firstMatch
            waitForHittable(app, element, name: name)
            XCTAssertEqual(matches.count, 1, "Expected a unique actual button: " + label)
            return element
        }
        // The fresh simulator opens Settings at its top. The real Settings
        // AX hierarchy from the previous run shows this row in the viewport.
        let transferRow = app.buttons["Import & Export"]
        // The shorter fresh device may leave this group below the fold.
        for _ in 0..<4 where !transferRow.isHittable { app.swipeUp() }
        let transfer = exactButton("Import & Export", name: "pdf-native-transfer")
        transfer.tap()
        let importChoice = exactButton("Import", subtitle: "Import diaries, or restore a backup",
                                       name: "pdf-native-entry-choice-sheet")
        let export = exactButton("Export", name: "pdf-native-export")
        export.tap()
        _ = exactButton("Backup (restorable)", subtitle: "Diaries, media, drafts, trash, templates and settings",
                        name: "pdf-native-format-choice-sheet")
        XCTAssertFalse(importChoice.exists, "The first transfer choice sheet must have retired")
        XCTAssertFalse(export.exists, "The first Export action must have retired")
        let pdf = exactButton("Export PDF", subtitle: "Ordinary only · No locked or vault entries",
                              name: "pdf-native-format")
        pdf.tap()
        let page = app.descendants(matching: .any).matching(identifier: "pdf62.page").firstMatch
        func proof(_ value: String, _ name: String) {
            let expected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", value), object: page)
            if XCTWaiter.wait(for: [expected], timeout: 60) != .completed {
                // Only the disposable PDF fixture reaches here. The generic
                // hierarchy logger prints its first 8K, which can omit the
                // actual presented controller after the Settings content.
                let hierarchy = app.debugDescription
                let relevant = hierarchy.split(separator: "\n").filter {
                    $0.contains("pdf62") || $0.contains("Export PDF") || $0.contains("Share PDF")
                }.joined(separator: "\n")
                print("[PDFNative] expected=\(value) pageExists=\(page.exists) pageValue=\(page.exists ? String(describing: page.value) : "absent")")
                print("[PDFNative] relevant hierarchy:\n" + relevant)
                print("[PDFNative] trailing hierarchy:\n" + String(hierarchy.suffix(12000)))
                diagnose(app, name: name)
                XCTFail("Actual PDF/lease proof missing: " + value)
            }
        }
        proof("pdf62.native.single", "pdf-native-single")
        let collection = app.buttons["Collection"]
        waitForHittable(app, collection, name: "pdf-native-collection-option")
        collection.tap()
        proof("pdf62.native.collection", "pdf-native-multipage")
        let share = app.buttons["Share PDF"]
        waitForHittable(app, share, name: "pdf-native-share")
        XCTAssertTrue(app.frame.contains(share.frame))
        XCTAssertTrue(app.frame.contains(page.frame))
        XCTAssertLessThan(page.frame.midY, share.frame.midY)
        let save = app.buttons["Save PDF"]
        waitForHittable(app, save, name: "pdf-native-save")
        save.tap()
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let files = XCUIApplication(bundleIdentifier: "com.apple.DocumentsApp")
        let hosts = [app, system, files]
        // The picker is generally hosted inside Beary's process or a system
        // scene, not in a separately launched Files app. Merely querying
        // descendants of a non-running XCUIApplication fails the test.
        func foregroundHosts() -> [XCUIApplication] {
            hosts.filter { $0.state == .runningForeground }
        }
        // Select only an unambiguously local location. Never save into an
        // automatically selected iCloud/third-party folder or overwrite files.
        let local = UIDevice.current.userInterfaceIdiom == .pad ? "On My iPad" : "On My iPhone"
        func localNavigation(_ host: XCUIApplication) -> Bool {
            guard host.state == .runningForeground else { return false }
            return host.navigationBars[local].firstMatch.exists ||
                host.navigationBars.containing(.staticText, identifier: local).firstMatch.exists
        }
        func localSaveHost() -> XCUIApplication? {
            foregroundHosts().first { host in
                guard localNavigation(host) else { return false }
                let button = host.buttons["Save"].firstMatch
                return button.exists && button.isHittable
            }
        }
        func localRow(_ host: XCUIApplication) -> XCUIElement? {
            // A title isn't a row. The picker may already be on the local
            // root; don't tap its navigation title and inadvertently leave it.
            let rows = [host.cells.matching(NSPredicate(format: "label == %@", local)).firstMatch,
                        host.cells.containing(.staticText, identifier: local).firstMatch]
            return rows.first { $0.exists && $0.isHittable }
        }
        let localDeadline = Date().addingTimeInterval(30)
        var confirmedHost: XCUIApplication?
        repeat {
            confirmedHost = localSaveHost()
            if confirmedHost != nil { break }
            for host in foregroundHosts() {
                if localNavigation(host) { continue } // Wait for its Save control.
                if let row = localRow(host) { row.tap(); break }
                let navigation = [host.navigationBars.buttons["Browse"].firstMatch,
                                  host.tabBars.buttons["Browse"].firstMatch,
                                  host.navigationBars.buttons["Locations"].firstMatch,
                                  host.navigationBars.buttons["Back"].firstMatch]
                if let button = navigation.first(where: { $0.exists && $0.isHittable }) {
                    button.tap(); break
                }
            }
            sleep(1)
        } while Date() < localDeadline
        guard let saveHost = confirmedHost else {
            diagnose(app, name: "pdf-native-local-not-confirmed"); XCTFail("No confirmed local Files root and Save action on one foreground host"); return
        }
        // The product gives each request a random name. Verify the same
        // foreground host's local root immediately before Save.
        guard saveHost.state == .runningForeground, localNavigation(saveHost) else {
            XCTFail("Local Files destination changed before Save"); return
        }
        let candidateSave = saveHost.buttons["Save"].firstMatch
        let saveAction = try XCTUnwrap(candidateSave.exists && candidateSave.isHittable ? candidateSave : nil,
                                       "System Save button missing from confirmed local root")
        saveAction.tap()
        // Never approve overwrite or other unexpected confirmation. The
        // receipt reads only the exact final file URL provided by the OS.
        proof("|retired|file-saved", "pdf-native-final-file")
        waitForHittable(app, share, name: "pdf-native-share-after-save")
        share.tap()
        let listDeadline = Date().addingTimeInterval(30)
        var host: XCUIApplication?
        repeat {
            host = [app, system].first { $0.state == .runningForeground && $0.descendants(matching: .any).matching(identifier: "ActivityListView").firstMatch.exists }
            if host != nil { break }
            sleep(1)
        } while Date() < listDeadline
        let sheetHost = try XCTUnwrap(host, "Native share sheet missing")
        let list = sheetHost.descendants(matching: .any).matching(identifier: "ActivityListView").firstMatch
        XCTAssertTrue(list.exists)
        let copyID = UIActivity.ActivityType.copyToPasteboard.rawValue
        XCTAssertFalse(list.descendants(matching: .any).matching(identifier: copyID).firstMatch.exists,
                       "Unavailable Copy destination must not be offered")
        XCTAssertFalse(list.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Copy")).firstMatch.exists)
        let close = list.buttons.matching(identifier: "header.closeButton").firstMatch
        waitForHittable(app, close, name: "pdf-native-system-close")
        close.tap()
        let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: list)
        guard XCTWaiter.wait(for: [dismissed], timeout: 10) == .completed else {
            diagnose(app, name: "pdf-native-sheet-still-open"); XCTFail("Native share sheet remained visible after Close"); return
        }
        proof("|retired", "pdf-native-retired")
        print("[PDFNative] verified actual OS saved file and retired share lease")
    }

    func test13Settings() {
        let app = launch(page: "settings", seeded: true)
        waitFor(app, app.buttons["settings.identity"], name: "13-settings", timeout: 60)
        capture(app, name: "13-settings")
    }


    func test15Trash() {
        let app = launch(page: "trash", seeded: true)
        waitFor(app, textContaining(app, "回收站"), name: "15-trash", timeout: 60)
        capture(app, name: "15-trash")
    }

    func test16Composer() {
        let app = launch(page: "composer", seeded: true)
        // 编辑器没有「新日记」标题（顶栏只有返回／草稿／日记本）：等空正文
        // 占位「写一点，留一点」——编辑器打开即见，旧文案等不到。
        waitFor(app, textContaining(app, "写一点，留一点"), name: "16-composer", timeout: 60)
        // meta 行天气/标签入口常显断言（2026-12-20 Li 真机复发：
        // 只有地址、两 chip 被挤出画面，旧测试只等占位文案照样绿）。
        // 标签入口恒为「添加标签」；天气入口随取数状态为添加天气/
        // 重试/天气名，三态任一都须在窗口内且宽达下限。
        let tagChip = app.buttons["添加标签"]
        waitForHittable(app, tagChip, name: "16-composer-tag-chip", timeout: 30)
        XCTAssertTrue(tagChip.frame.width >= 44 && app.frame.contains(tagChip.frame),
                      "标签 chip 须完整在窗口内，frame=\(tagChip.frame) window=\(app.frame)")
        let weatherChip = app.buttons.matching(NSPredicate(format: "label CONTAINS '天气' OR label == '重试'")).firstMatch
        waitForHittable(app, weatherChip, name: "16-composer-weather-chip", timeout: 30)
        XCTAssertTrue(weatherChip.frame.width >= 44 && app.frame.contains(weatherChip.frame),
                      "天气 chip 须完整在窗口内，frame=\(weatherChip.frame) window=\(app.frame)")
        // 四项全显（流式换行）：日期/位置入口同须完整在窗口内。
        for label in ["添加位置"] {
            let item = app.buttons[label]
            waitForHittable(app, item, name: "16-composer-meta", timeout: 30)
            XCTAssertTrue(app.frame.contains(item.frame), "meta 项须完整在窗口内，frame=\(item.frame)")
        }
        let dateItem = app.buttons.matching(NSPredicate(format: "label CONTAINS '月' AND label CONTAINS '日'")).firstMatch
        waitForHittable(app, dateItem, name: "16-composer-date", timeout: 30)
        XCTAssertTrue(app.frame.contains(dateItem.frame), "日期须完整在窗口内，frame=\(dateItem.frame)")
        XCTAssertTrue(dateItem.frame.height >= 32 && weatherChip.frame.height >= 32 && tagChip.frame.height >= 32,
                      "日期/天气/标签高须达 32 下限，date=\(dateItem.frame) weather=\(weatherChip.frame) tag=\(tagChip.frame)")
        assertMetaFlowGeometry(app: app,
                               items: [dateItem, app.buttons["添加位置"], weatherChip, tagChip],
                               name: "16-composer")
        // @ 人钮常驻工具栏（2026-12-23 Li 定）：icon_at 钮可点在窗内。
        let mentionTool = app.buttons["人物"]
        waitForHittable(app, mentionTool, name: "16-composer-mention-tool", timeout: 30)
        XCTAssertTrue(app.frame.contains(mentionTool.frame),
                      "@ 钮须完整在窗口内，frame=\(mentionTool.frame) window=\(app.frame)")
        assertRenderedPixels(app: app, element: weatherChip, name: "16-composer-weather-pixels")
        assertRenderedPixels(app: app, element: tagChip, name: "16-composer-tag-pixels")
        capture(app, name: "16-composer")
    }

    func test57ComposerAX3Meta() {
        let app = launch(page: "composer", seeded: true, ax3: true)
        waitFor(app, textContaining(app, "写一点，留一点"), name: "57-composer-ax3", timeout: 60)
        let tagChipAX3 = app.buttons["添加标签"]
        for label in ["添加位置", "添加标签"] {
            let item = app.buttons[label]
            waitForHittable(app, item, name: "57-composer-ax3-meta", timeout: 30)
            XCTAssertTrue(app.frame.contains(item.frame), "大字号 meta 项须完整在窗口内，frame=\(item.frame)")
        }
        let weatherChip = app.buttons.matching(NSPredicate(format: "label CONTAINS '天气' OR label == '重试'")).firstMatch
        waitForHittable(app, weatherChip, name: "57-composer-ax3-weather", timeout: 30)
        XCTAssertTrue(app.frame.contains(weatherChip.frame), "大字号天气须完整在窗口内，frame=\(weatherChip.frame)")
        let dateItem = app.buttons.matching(NSPredicate(format: "label CONTAINS '月' AND label CONTAINS '日'")).firstMatch
        waitForHittable(app, dateItem, name: "57-composer-ax3-date", timeout: 30)
        XCTAssertTrue(app.frame.contains(dateItem.frame), "大字号日期须完整在窗口内，frame=\(dateItem.frame)")
        // AX3 四项必然换行多排：全在窗内＋互不重叠即换行不丢项、
        // 不压截的证据（长地名同走整项换行/标签内换行路径）。
        assertMetaFlowGeometry(app: app,
                               items: [dateItem, app.buttons["添加位置"], weatherChip, tagChipAX3],
                               name: "57-composer-ax3")
        capture(app, name: "57-composer-ax3")
    }


    /// 渲染像素断言（2026-12-22 pill 裁空教训：hittable/frame 全
    /// 健康但图层渲染为空，几何断言查不出）：截屏裁元素帧，数与
    /// 帧角背景色差异明显的像素，占比须超 5%，否则判不可见。
    private func assertRenderedPixels(app: XCUIApplication, element: XCUIElement, name: String) {
        sleep(1)
        let image = app.screenshot().image
        guard let cg = image.cgImage, app.frame.width > 0 else {
            XCTFail("\(name) 截屏取图失败"); return
        }
        let scale = CGFloat(cg.width) / app.frame.width
        let rect = CGRect(x: element.frame.minX * scale, y: element.frame.minY * scale,
                          width: element.frame.width * scale, height: element.frame.height * scale)
            .insetBy(dx: 2 * scale, dy: 2 * scale)
        guard let crop = cg.cropping(to: rect),
              let data = crop.dataProvider?.data as Data? else {
            XCTFail("\(name) 截屏裁切失败 frame=\(element.frame)"); return
        }
        let bpp = crop.bitsPerPixel / 8
        let bytesPerRow = crop.bytesPerRow
        func pixel(_ x: Int, _ y: Int) -> (Int, Int, Int) {
            let i = y * bytesPerRow + x * bpp
            return (Int(data[i]), Int(data[i + 1]), Int(data[i + 2]))
        }
        let bg = pixel(0, 0)
        var diff = 0; var total = 0
        for y in stride(from: 0, to: crop.height, by: 2) {
            for x in stride(from: 0, to: crop.width, by: 2) {
                let px = pixel(x, y); total += 1
                if abs(px.0 - bg.0) + abs(px.1 - bg.1) + abs(px.2 - bg.2) > 60 { diff += 1 }
            }
        }
        XCTAssertTrue(total > 0 && Double(diff) / Double(total) > 0.05,
                      "\(name) 渲染像素过少疑似不可见 diff=\(diff)/\(total) frame=\(element.frame)")
    }

    #if DEBUG && targetEnvironment(simulator)
    // 复用离线种子入口。选单按真实按钮操作；由应用在确定的批次边界输入，
    // 避免依赖 XCUI 等待动画空闲的时长或用 sleep 猜测首字落点。
    private func exerciseWeatherInput(_ argument: String) throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .phone ||
                      UIAccessibility.isReduceMotionEnabled || UIAccessibility.isReduceTransparencyEnabled ||
                      ProcessInfo.processInfo.isLowPowerModeEnabled, "需要允许天气动画的 iPhone 模拟器")
        let app = launch(page: "composer", seeded: true, extraArgs: [argument])
        defer { app.terminate() }
        let pick = app.buttons["weather.pick"]
        waitForHittable(app, pick, name: "weather-entry", timeout: 75)
        let clearTitle = argument == "-WeatherClearTitle"
        if clearTitle {
            let title = app.textViews["标题"]
            waitForHittable(app, title, name: "weather-title")
            XCTAssertEqual(title.value as? String, "73192")
            title.tap()
            let clear = app.buttons["清除标题"]
            waitForHittable(app, clear, name: "weather-clear")
            clear.tap()
            XCTAssertTrue(app.textViews["weather.silent"].waitForExistence(timeout: 5))
            waitForHittable(app, pick, name: "weather-after-clear")
        }
        pick.tap()
        let wind = app.buttons["风"]
        waitForHittable(app, wind, name: "weather-wind")
        wind.tap()
        let body = app.textViews[clearTitle ? "weather.manual" : "weather.interrupted"]
        waitForHittable(app, body, name: "weather-result", timeout: 10)
        body.tap()
        body.typeText("8")
        XCTAssertEqual(body.value as? String, "8")
        body.typeText(XCUIKeyboardKey.delete.rawValue)
    }

    func testWeatherTitleClearSuppressesLateWeatherButAllowsManualWind() throws {
        try exerciseWeatherInput("-WeatherClearTitle")
    }

    func testWeatherFirstCharacterDuringWindStaging() throws {
        try exerciseWeatherInput("-WeatherMidBatch")
    }

    func testWeatherFirstCharacterDuringWindPlayback() throws {
        try exerciseWeatherInput("-WeatherMounted")
    }
    #endif

    func test17DraftBox() {
        let app = launch(page: "draftbox", seeded: true)
        waitFor(app, textContaining(app, "草稿箱"), name: "17-draftbox", timeout: 60)
        capture(app, name: "17-draftbox")
    }

    func test18EditProfile() {
        let app = launch(page: "editprofile", seeded: true)
        waitFor(app, textContaining(app, "编辑资料"), name: "18-editprofile", timeout: 60)
        capture(app, name: "18-editprofile")
    }




    func test22EmailLogin() throws {
        // 模拟器跳过（2026-12-09 变基核实，run 47975039667：点「使用邮箱继续」
        // 后 203s 邮箱页始终没出现，欢迎页仍在）：真机待 Li 验证。
        try XCTSkipIf(ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] != nil, "模拟器上邮箱登录页点按无反应，真机待验证")
        // 游客态登录页 → 点「使用邮箱继续」进邮箱登录页（2026-12-11 改版：
        // 拖拽抽屉已拆，邮箱按钮直接可见，不用先点拖钮抬卡）。
        // 邮箱页标题就是「使用邮箱继续」（2026-11-30 定版），与欢迎页按钮
        // 同文、不能当进页信号；「使用邮箱登录」这串字邮箱页上根本没有。
        // 改等邮箱输入框（占位「邮箱地址」，欢迎页没有）。
        let app = launch(page: "login", seeded: false)
        // 本地免登后登录门已撤（见 test02）：点顶栏「登录」钮进登录页。
        let loginButton = app.buttons["登录"]
        waitForHittable(app, loginButton, name: "22-emaillogin-button")
        loginButton.tap()
        waitFor(app, app.otherElements["screenshot.login"], name: "22-emaillogin", timeout: 60)
        // 定位授权弹窗会打断点按（r7 实证：拖钮点按被弹窗吞掉，默认处理器
        // 约 4 秒后才处理完）：先挂中断监控、主动点一下屏幕触发它处理掉，
        // 再点邮箱钮；中断监控只在测试做点按动作时才会触发，轮询等不到它。
        let locationMonitor = addUIInterruptionMonitor(withDescription: "Location permission") { alert in
            if alert.buttons["Don’t Allow"].exists {
                alert.buttons["Don’t Allow"].tap()
                return true
            }
            return false
        }
        defer { removeUIInterruptionMonitor(locationMonitor) }
        app.tap()
        sleep(2)
        let emailButton = app.buttons["使用邮箱继续"]
        waitForHittable(app, emailButton, name: "22-emaillogin")
        emailButton.tap()
        // 点按后先确认欢迎页是不是还在：邮箱页若没出来，分两种死法——
        // 点按被吞（欢迎页还在，按钮还在）vs 页出来了但输入框没出现
        // （欢迎页已走）。两种死法根因不同，分开报，下一轮不再靠猜。
        // r7 根因未定：两次干净点按（按钮可点、无弹窗、无崩溃）后邮箱页
        // 始终没出现；本版只加诊断区分，不谎称已修。
        let emailField = app.textFields["邮箱地址"]
        if !emailField.waitForExistence(timeout: 10) {
            if emailButton.exists && emailButton.isHittable { emailButton.tap() }
            if !emailField.waitForExistence(timeout: 10) {
                diagnose(app, name: "22-emaillogin")
                if app.buttons["使用邮箱继续"].exists {
                    XCTFail("点「使用邮箱继续」后邮箱页未出现，欢迎页仍在（点按被吞或 present 未生效）")
                } else {
                    XCTFail("邮箱页已出现但「邮箱地址」输入框 20s 内未出现")
                }
                return
            }
        }
        waitFor(app, emailField, name: "22-emaillogin", timeout: 60)
        capture(app, name: "22-emaillogin")
    }

    func test25YearReview() {
        let app = launch(page: "yearreview", seeded: true)
        waitFor(app, textContaining(app, "年度回顾"), name: "25-yearreview", timeout: 60)
        capture(app, name: "25-yearreview")
    }

    func test26Map() throws {
        // 模拟器跳过（2026-12-09 变基核实，run 47975039667：120s 内地图目标
        // 未出现，心跳到 119s 仍 false）：真机待 Li 验证。
        try XCTSkipIf(ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] != nil, "模拟器上地图超时不出，真机待验证")
        let app = launch(page: "map", seeded: true)
        // 心跳等待：r7 里单次 waitForExistence 在 30s 快照超时上直接记失败、
        // diagnose 跑不到；改心跳轮询，主线程卡住时心跳间隔本身就是证据，
        // 超时走全屏截图＋心跳附进 xcresult。
        waitForTargetWithHeartbeat(app, textContaining(app, "日记地图"), name: "26-map")
        capture(app, name: "26-map")
    }

    func test27WishWall() {
        let app = launch(page: "wishwall", seeded: true)
        // 许愿墙已是原生页（#3127 替换了 WKWebView 网页弹窗）：等原生标题
        // 「许愿墙」（wishwall.title）出现再截；离线种子态列表拉不到也不影响标题。
        waitFor(app, textContaining(app, "许愿墙"), name: "27-wishwall", timeout: 60)
        capture(app, name: "27-wishwall")
    }

    func test28Feedback() {
        let app = launch(page: "feedback", seeded: true)
        waitFor(app, textContaining(app, "撰写反馈邮件"), name: "28-feedback", timeout: 60)
        capture(app, name: "28-feedback")
    }

    func testTodayLocalScenery() throws {
        let app = launch(page: "timeline", seeded: true, extraArgs: ["-BearySceneryProbe"])
        let button = app.buttons["scenery.next"]
        let expected = [
            "newyear", "lisbon", "iceland", "morocco", "china", "usa",
            "japan", "spring", "lantern", "easter", "qixi", "midautumn",
            "halloween", "muertos", "christmas", "halloween", "usa", "halloween",
            "germany", "canada", "korea", "eve", "duanwu", "children",
            "dongzhi", "christmas", "valentine", "diwali", "chongyang", "tanabata",
            "qingming", "muertos", "diwali", "eve", "spring"
        ]
        let files = [
            "eve": "1_1-snow.png,1_1-cottage.png,1_1-drift.png",
            "lisbon": "2_2-bay.png,2_2-town.png,2_2-terrace.png",
            "qingming": "3_3-rain.png,3_3-bridge.png,3_3-willow.png",
            "iceland": "4_4-sky.png,4_4-beach.png,4_4-basalt.png",
            "duanwu": "5_2-hills.png,5_2-river.png,5_2-bamboo.png,5_2-wood.png,5_2-mugwort.png,5_2-plate.png",
            "morocco": "6_6-wall.png,6_6-patio.png,6_6-arch.png",
            "children": "7_7-trees.png,7_7-field.png,7_7-plane.png",
            "dongzhi": "8_8-snow.png,8_8-pine.png,8_8-bowl.png",
            "valentine": "9_9-wall.png,9_9-flowers.png,9_9-vine.png",
            "diwali": "10_10-sky.png,10_10-lake.png,10_10-lamps.png",
            "chongyang": "11_11-sky.png,11_11-climb.png,11_11-mums.png",
            "tanabata": "12_12-sky.png,12_12-lake.png,12_12-bamboo.png",
            "usa": "13_13-sky.png,13_13-skyline-road.png,13_13-station.png",
            "china": "14_14-hills.png,14_14-canal.png,14_14-boat.png",
            "japan": "15_15-sky.png,15_15-sea.png,15_15-veranda.png",
            "germany": "16_16-alps.png,16_16-gondola.png,16_16-quay.png",
            "canada": "17_0-mountains.png,17_0-lake.png,17_0-pines.png,17_0-floatplane.png,17_0-branch.png",
            "korea": "18_18-sunset.png,18_18-ridge.png,18_18-pavilion.png",
            "qixi": "19_19-sky.png,19_19-thread.png,19_19-magpies.png",
            "christmas": "20_20-village.png,20_20-trees.png,20_20-room.png",
            "newyear": "21_21-sky.png,21_21-fireworks.png,21_21-roofs.png",
            "easter": "22_1-hills.png,22_1-hedge.png,22_1-meadow.png,22_1-rabbit.png,22_1-flowers-eggs.png",
            "lantern": "23_23-sky.png,23_23-bridge.png,23_23-temple.png",
            "midautumn": "24_24-sky.png,24_moon.png,24_sea.png,24_24-osmanthus.png",
            "muertos": "25_25-sky.png,25_25-village.png,25_25-altar.png",
            "halloween": "26_26-sky.png,26_26-hills.png,26_26-pumpkin.png",
            "spring": "27_27-sky.png,27_27-village.png,27_27-lantern.png"
        ]
        XCTAssertEqual(Set(expected), Set(files.keys))
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        for (index, name) in expected.enumerated() {
            if index > 0 { button.tap() }
            let layers = try XCTUnwrap(files[name])
            let predicate = NSPredicate(format: "value == %@", "\(index) \(name) \(layers)")
            let match = XCTNSPredicateExpectation(predicate: predicate, object: button)
            XCTAssertEqual(XCTWaiter.wait(for: [match], timeout: 5), .completed)
            let frame = XCTAttachment(screenshot: app.screenshot())
            frame.name = "Today-\(index)-\(name)"
            frame.lifetime = .keepAlways
            add(frame)
        }
    }

    // Run on a foreground Debug simulator with Reduce Motion off. Every stage needs
    // the app scene. The hostless push/pop test cannot satisfy this contract.
    func testTwilightFullScreenModalLifecycle() throws {
        let app = launch(page: "plus", seeded: true, extraArgs: ["-BearyTwilightModalProbe"])
        func inspect(_ identifier: String, covered: Bool) throws -> XCUIElement {
            let button = app.buttons[identifier]
            waitFor(app, button, name: identifier, timeout: 5)
            XCTAssertTrue(button.isHittable)
            let value = try XCTUnwrap(button.value as? String)
            let evidence = XCTAttachment(string: value)
            evidence.name = identifier
            evidence.lifetime = .keepAlways
            add(evidence)
            let fields = value.split(separator: " ")
            let page = covered ? "detached" : "attached"
            let cover = covered ? "attached" : "detached"
            for field in [
                "active=true", "presented=\(covered)", "presenting=\(covered)", "clear=\(!covered)", "cover=\(cover)",
                "page=\(page)", "host=\(page)", "crown=\(page)", "visible=\(!covered)",
                "sameOpening=true", "sameCrown=true", "bindings=1", "settled=true",
                "starts=1", "duration=1.55"
            ] {
                XCTAssertTrue(fields.contains(Substring(field)), "\(identifier) expected \(field), got \(value)")
            }
            if covered { XCTAssertTrue(fields.contains("fullScreen=true"), value) }
            let elapsed = try XCTUnwrap(fields.first { $0.hasPrefix("elapsed=") })
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(Double(elapsed.dropFirst("elapsed=".count))), 1.55)
            return button
        }

        try inspect("twilight.present", covered: false).tap()
        try inspect("twilight.dismiss", covered: true).tap()
        _ = try inspect("twilight.returned", covered: false)
    }

    func test29PlusBenefits() {
        let app = launch(page: "plusbenefits", seeded: true)
        waitFor(app, textContaining(app, "权益"), name: "29-plusbenefits", timeout: 60)
        capture(app, name: "29-plusbenefits")
    }

    func test30SnapshotList() {
        let app = launch(page: "snapshotlist", seeded: true)
        waitFor(app, textContaining(app, "云端快照"), name: "30-snapshotlist", timeout: 60)
        capture(app, name: "30-snapshotlist")
    }


    func test32ProfilePhotos() {
        let app = launch(page: "profilephotos", seeded: true)
        waitFor(app, textContaining(app, "照片 · "), name: "32-profilephotos", timeout: 60)
        capture(app, name: "32-profilephotos")
    }

    func test35TagPicker() {
        let app = launch(page: "tagpicker", seeded: true)
        waitFor(app, textContaining(app, "标签"), name: "35-tagpicker", timeout: 60)
        capture(app, name: "35-tagpicker")
    }

    func test37DevMode() {
        let app = launch(page: "devmode", seeded: true)
        waitFor(app, textContaining(app, "开发者模式"), name: "37-devmode", timeout: 60)
        capture(app, name: "37-devmode")
    }

    func test38SettingsDevices() {
        let app = launch(page: "settingsDevices", seeded: true)
        waitFor(app, textContaining(app, "登录设备"), name: "38-settings-devices", timeout: 60)
        capture(app, name: "38-settings-devices")
    }

    func test41SettingsSync() {
        let app = launch(page: "settingsSync", seeded: true)
        waitFor(app, textContaining(app, "iCloud"), name: "41-settings-sync", timeout: 60)
        capture(app, name: "41-settings-sync")
    }

    func test42SettingsStorage() {
        let app = launch(page: "settingsStorage", seeded: true)
        waitFor(app, textContaining(app, "管理存储"), name: "42-settings-storage", timeout: 60)
        capture(app, name: "42-settings-storage")
    }

    func test43SettingsDataUsage() {
        let app = launch(page: "settingsDataUsage", seeded: true)
        waitFor(app, textContaining(app, "数据用量"), name: "43-settings-datausage", timeout: 60)
        capture(app, name: "43-settings-datausage")
    }

    func test44SettingsPrivacy() {
        let app = launch(page: "settingsPrivacy", seeded: true)
        waitFor(app, textContaining(app, "隐私"), name: "44-settings-privacy", timeout: 60)
        capture(app, name: "44-settings-privacy")
    }

    func test45SettingsSecurity() {
        let app = launch(page: "settingsSecurity", seeded: true)
        waitFor(app, textContaining(app, "安全"), name: "45-settings-security", timeout: 60)
        capture(app, name: "45-settings-security")
    }

    func test46SettingsNotif() {
        let app = launch(page: "settingsNotif", seeded: true)
        waitFor(app, textContaining(app, "通知"), name: "46-settings-notif", timeout: 60)
        capture(app, name: "46-settings-notif")
    }

    func test62PeopleList() {
        let app = launch(page: "people", seeded: true)
        waitFor(app, textContaining(app, "照片认人"), name: "62-people-list", timeout: 60)
        capture(app, name: "62-people-list")
    }

    func test61SettingsEditor() {
        let app = launch(page: "settingsEditor", seeded: true)
        waitForHittable(app, app.switches["首行缩进"], name: "61-settings-editor", timeout: 60)
        capture(app, name: "61-settings-editor")
    }

    func test61EditorSettingsRoundTrip() throws {
        let app = launch(page: "settings", seeded: true)
        let entry = app.buttons["编辑器"]
        waitFor(app, entry, name: "editor-entry", timeout: 60)
        for _ in 0..<8 where !entry.isHittable { app.swipeUp() }
        waitForHittable(app, entry, name: "editor-entry")
        entry.tap()
        let indent = app.switches["首行缩进"]
        let smart = app.switches["智能算法"]
        let preview = app.staticTexts["settings.editor.preview"]
        let done = app.buttons["完成"]
        waitForHittable(app, done, name: "editor-done")
        XCTAssertGreaterThanOrEqual(done.frame.height, 44)
        let initialText = preview.label
        let initialIndent = try XCTUnwrap(indent.value as? String)
        let initialSmart = try XCTUnwrap(smart.value as? String)
        let scroll = app.scrollViews["settings.editor.scroll"]
        func flipBoth(indentValue: String, smartValue: String) {
            let beforeIndent = preview.label
            if !indent.isHittable { scroll.swipeUp() }
            waitForHittable(app, indent, name: "editor-indent")
            indent.tap()
            XCTAssertEqual(indent.value as? String, indentValue)
            XCTAssertEqual(preview.label, beforeIndent)
            if !smart.isHittable { scroll.swipeUp() }
            waitForHittable(app, smart, name: "editor-calc")
            smart.tap()
            XCTAssertEqual(smart.value as? String, smartValue)
            XCTAssertEqual(preview.label.contains("= 48"), smartValue == "1")
        }
        let nextIndent = initialIndent == "1" ? "0" : "1"
        let nextSmart = initialSmart == "1" ? "0" : "1"
        flipBoth(indentValue: nextIndent, smartValue: nextSmart)
        done.tap()
        waitForHittable(app, entry, name: "editor-return")
        entry.tap()
        waitForHittable(app, done, name: "editor-reopen")
        XCTAssertEqual(indent.value as? String, nextIndent)
        XCTAssertEqual(smart.value as? String, nextSmart)
        XCTAssertEqual(preview.label.contains("= 48"), nextSmart == "1")
        flipBoth(indentValue: initialIndent, smartValue: initialSmart)
        XCTAssertEqual(preview.label, initialText)
        done.tap()
        waitForHittable(app, entry, name: "editor-restored")
    }

    func test61EditorSettingsDarkAX3() {
        let app = launch(page: "settings", seeded: true, language: "en", dark: true, ax3: true)
        let result = app.buttons["Editor"]
        waitFor(app, result, name: "editor-entry", timeout: 60)
        XCTAssertFalse(app.textFields["Search Settings"].exists)
        for _ in 0..<18 where !result.isHittable { app.swipeUp() }
        waitForHittable(app, result, name: "editor-entry")
        result.tap()
        let done = app.buttons["Done"].firstMatch
        waitForHittable(app, done, name: "editor-done")
        let smart = app.switches["Smart calculations"]
        waitFor(app, smart, name: "editor-calc")
        let scroll = app.scrollViews["settings.editor.scroll"]
        for _ in 0..<4 where !smart.isHittable { scroll.swipeUp() }
        waitForHittable(app, smart, name: "editor-calc")
        XCTAssertTrue(done.isHittable)
        capture(app, name: "61-settings-editor-dark-ax3")
        done.tap()
        waitForHittable(app, result, name: "editor-results-return")
    }

    /// 圣诞活动币 0 态（2026-12-23 真机）：主钮禁用态须可见、
    /// 关闭玻璃圆须可点真关闭（旧版主钮 999 圆角裁空、关闭钮被 scroll 盖住）。
    func test63ChristmasActivityNoCoin() {
        let app = launch(page: "christmas", seeded: true)
        waitFor(app, textContaining(app, "集圣诞表情"), name: "63-christmas", timeout: 60)
        let action = app.buttons["今日没有币了"]
        var swipes = 0
        while !(action.exists && action.isHittable) && swipes < 5 {
            app.swipeUp()
            swipes += 1
        }
        XCTAssertTrue(action.exists, "币 0 态主钮不存在")
        XCTAssertFalse(action.isEnabled, "币 0 态主钮应为禁用态")
        capture(app, name: "63-christmas-no-coin")
        app.swipeDown()
        let close = app.buttons["关闭"]
        waitForHittable(app, close, name: "63-christmas-close", timeout: 30)
        close.tap()
        let gone = NSPredicate(format: "exists == false")
        let exp = XCTNSPredicateExpectation(predicate: gone, object: textContaining(app, "集圣诞表情"))
        XCTAssertEqual(XCTWaiter().wait(for: [exp], timeout: 15), .completed, "点关闭后活动页未消失")
    }

    private func choosePaperSelection(_ app: XCUIApplication, row: XCUIElement) {
        row.press(forDuration: 0.65)
        let select = app.buttons["选择"].firstMatch
        waitForHittable(app, select, name: "paper-select")
        XCTAssertFalse(app.buttons["batch.done"].exists)
        select.tap()
    }

    func testBatchTimelineEntrySelectAllCancelAndReenter() {
        let app = launch(page: "timeline", seeded: true)
        let row = textContaining(app, "截图测试·时间线")
        XCTAssertTrue(row.waitForExistence(timeout: 60))
        let done = app.buttons["batch.done"]
        let all = app.buttons["batch.all"]
        let count = app.buttons["batch.count"]
        for _ in 0..<2 {
            choosePaperSelection(app, row: row)
            XCTAssertTrue(done.waitForExistence(timeout: 5))
            func number() -> Int? { Int(count.label.filter { $0.isNumber }) }
            XCTAssertEqual(number(), 1)
            all.tap()
            if number() != 0 { all.tap() }
            let cleared = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in number() == 0 }, object: count)
            XCTAssertEqual(XCTWaiter.wait(for: [cleared], timeout: 3), .completed)
            XCTAssertFalse(app.buttons["batch.delete"].isEnabled)
            done.tap()
            let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: done)
            XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 3), .completed)
        }
    }

    private func paperFixture(_ n: Int, today: Bool, handlers: Bool = false, reseal: Bool = false) throws -> XCUIApplication {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["BEARY_EMPTY_SIMULATOR"] == "1")
        let args = ["-BearyPile\(n)"] + (today ? ["-BearyPileToday"] : []) + (handlers ? ["-BearyPileAX"] : [])
            + (reseal ? ["-BearyPileReseal"] : [])
        let app = launch(page: "timeline", seeded: true, dark: n == 8, ax3: n == 32, extraArgs: args)
        let row = textContaining(app, "Paper fixture")
        XCTAssertTrue(row.waitForExistence(timeout: 60))
        for _ in 0..<4 where !row.isHittable { app.swipeUp() }
        choosePaperSelection(app, row: row)
        let count = app.buttons["batch.count"]
        XCTAssertTrue(count.waitForExistence(timeout: 5))
        XCTAssertEqual(count.label.filter { $0.isNumber }, "1")
        let all = app.buttons["batch.all"]
        all.tap()
        // Clear and reselect in source order so the gesture always begins on the first paper.
        all.tap()
        XCTAssertEqual(count.label.filter { $0.isNumber }, "0")
        all.tap()
        XCTAssertEqual(count.label.filter { $0.isNumber }, String(n))
        return app
    }

    private func paperPoint(_ face: XCUIElement, x: CGFloat = 110) -> XCUICoordinate {
        face.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: 23))
    }

    func testPaperStackBothPages() throws {
        for today in [false, true] {
            for n in [3, 8, 32] {
                let app = try paperFixture(n, today: today)
                let count = app.buttons["batch.count"]
                let open = app.descendants(matching: .any).matching(identifier: "paper.open")
                let face = open.firstMatch
                XCTAssertTrue(face.waitForExistence(timeout: 4))
                XCTAssertEqual(open.count, 1)
                let before = face.label
                XCTAssertTrue(before.contains("Paper fixture"))
                if n == 3 {
                    let covered = app.descendants(matching: .any).matching(identifier: "paper.covered").firstMatch
                    XCTAssertTrue(covered.isHittable)
                    let next = covered.label
                    XCTAssertNotEqual(before, next)
                    let start = paperPoint(face)
                    start.press(forDuration: 0.08, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -108)))
                    XCTAssertEqual(face.label, next)
                    let back = paperPoint(face)
                    back.press(forDuration: 0.08, thenDragTo: back.withOffset(CGVector(dx: 0, dy: 108)))
                    XCTAssertEqual(face.label, before)
                    paperPoint(covered).tap()
                    XCTAssertEqual(face.label, next)
                    paperPoint(face, x: 20).tap()
                    XCTAssertEqual(count.label.filter { $0.isNumber }, "2")
                    app.buttons["batch.all"].tap()
                    XCTAssertEqual(count.label.filter { $0.isNumber }, "3")
                }
                let focus = face.label
                count.tap()
                XCTAssertTrue(app.descendants(matching: .any)["paper.folded"].waitForExistence(timeout: 4))
                count.tap()
                XCTAssertTrue(face.waitForExistence(timeout: 4))
                XCTAssertEqual(open.count, 1)
                XCTAssertEqual(face.label, focus)
                app.buttons["batch.done"].tap()
                XCTAssertFalse(count.exists)
                app.terminate()
            }
        }
    }

    func testFoldAndAddThirtyThirdPaper() throws {
        for today in [false, true] {
            let app = try paperFixture(33, today: today)
            let count = app.buttons["batch.count"]
            let face = app.descendants(matching: .any)["paper.open"]
            let covered = app.descendants(matching: .any).matching(identifier: "paper.covered").firstMatch
            let focus = face.label
            let removed = String(covered.label.prefix(while: { $0 != "\n" }))
            XCTAssertTrue(removed.contains("Paper fixture"))
            paperPoint(covered, x: 20).tap()
            XCTAssertEqual(count.label.filter { $0.isNumber }, "32")
            count.tap()
            let folded = app.descendants(matching: .any)["paper.folded"]
            XCTAssertTrue(folded.waitForExistence(timeout: 4))
            let row = textContaining(app, removed)
            XCTAssertTrue(row.waitForExistence(timeout: 4))
            row.tap()
            XCTAssertEqual(count.label.filter { $0.isNumber }, "33")
            XCTAssertTrue(folded.exists)
            count.tap()
            XCTAssertEqual(face.label, focus)
            XCTAssertEqual(app.tables.containing(.any, identifier: "paper.open").count, 1)
            app.buttons["batch.done"].tap()
            app.terminate()
        }
    }

    func testSelectedPaperResealsInPlace() throws {
        for today in [false, true] {
            let app = try paperFixture(3, today: today, handlers: true, reseal: true)
            defer { app.terminate() }
            let face = app.descendants(matching: .any)["paper.open"]
            XCTAssertTrue(face.label.contains("Paper fixture"))
            paperPoint(face).tap()
            XCTAssertEqual(app.buttons["batch.count"].value as? String, "handler.ok")
            XCTAssertTrue(face.label.contains("Rebound fixture"))
            XCTAssertFalse(face.label.contains("Paper fixture"))
            paperPoint(face, x: 20).tap()
            XCTAssertEqual(app.buttons["batch.count"].label.filter { $0.isNumber }, "2")
        }
    }

    func testPaperAccessibilityHandlersAndTagPicker() throws {
        let app = try paperFixture(3, today: true, handlers: true)
        defer { app.terminate() }
        let count = app.buttons["batch.count"]
        let face = app.descendants(matching: .any)["paper.open"]
        let covered = app.descendants(matching: .any).matching(identifier: "paper.covered").firstMatch
        if ProcessInfo.processInfo.environment["BEARY_EXPECT_RM"] == "1" {
            XCTAssertEqual(count.value as? String, "system.rm")
        }
        let next = covered.label
        paperPoint(face).tap()
        XCTAssertEqual(count.value as? String, "handler.noop")
        paperPoint(covered).tap()
        XCTAssertEqual(count.value as? String, "handler.ok")
        XCTAssertEqual(face.label, next)
        paperPoint(face, x: 20).tap()
        XCTAssertEqual(count.value as? String, "handler.ok")
        XCTAssertEqual(count.label.filter { $0.isNumber }, "2")
        app.buttons["batch.more"].tap()
        let tagAction = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "batch.menu.tag", "标签")).firstMatch
        waitForHittable(app, tagAction, name: "batch-tag-action")
        tagAction.tap()
        XCTAssertTrue(app.buttons["确定"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["标签"].exists)
        // No confirmation or write. The disposable simulator is terminated with the picker open.
    }

    func test01Timeline() {
        let app = launch(page: "timeline", seeded: true)
        waitFor(app, textContaining(app, "截图测试·时间线"), name: "01-timeline")
        capture(app, name: "01-timeline")
    }

    /// Native UI probe: a real response picker must own its gestures.
    /// A scrollable, DEBUG-only synthetic timeline proves the outside pan
    /// would actually move the list when the sheet is gone.
    // Real XCUITest: enter Review via the actual bottom tab, not a preview or
    // private test view. The app's DEBUG probe reads actual mounted images,
    // current geometry and the real UIScrollView recognizer/offset.
    private struct HeatmapTraceReadback: Decodable {
        struct Cell: Decodable {
            let key: String
            let x: Double
            let y: Double
            let hit: Bool
        }
        let ready: Bool
        let cells: [Cell]
        let x: Double
        let y: Double
        let width: Double
        let height: Double
        let offsetY: Double
        let minOffsetY: Double
        let maxOffsetY: Double
        let scrollEnabled: Bool
        let panEnabled: Bool
        let began: Int
        let changed: Int
        let ended: Int
        let images: [String]
        let mounted: Int
        let acceptedDuringTouch: Int
        let actionRan: Bool
        let actionSucceeded: Bool
        let maxOffsetDelta: Double
        let reduceMotion: Bool
        struct FullscreenRetirement: Decodable {
            let beforeImages: Int
            let afterImages: Int
            let wasPanLocked: Bool
            let panRestored: Bool
            let axHidden: Bool
            let tableHidden: Bool
            let durableStillCurrent: Bool
        }
        let fullscreenRetirement: FullscreenRetirement?
    }

    private func heatmapTraceReadback(_ element: XCUIElement) throws -> HeatmapTraceReadback {
        let value = element.value as? String
        let fallback = element.label.components(separatedBy: "[HeatmapTrace]").dropFirst().first
        let payload = try XCTUnwrap(value?.hasPrefix("{") == true ? value : fallback)
        return try JSONDecoder().decode(HeatmapTraceReadback.self, from: Data(payload.utf8))
    }

    private func heatmapTraceCoordinate(_ app: XCUIApplication, x: Double, y: Double) -> XCUICoordinate {
        app.coordinate(withNormalizedOffset: .zero).withOffset(
            CGVector(dx: CGFloat(x) - app.frame.minX, dy: CGFloat(y) - app.frame.minY))
    }

    private func launchHeatmapTrace(mode: String? = nil) -> (XCUIApplication, XCUIElement) {
        var arguments = ["-BearyHeatmapTraceProbe"]
        if let mode { arguments.append(mode) }
        let app = launch(page: "timeline", seeded: true, extraArgs: arguments)
        let review = app.buttons["回顾"]
        waitForHittable(app, review, name: "heatmap-review-tab", timeout: 60)
        review.tap()
        let title = app.descendants(matching: .any)["beary.heatmapTrace.embedded"]
        waitFor(app, title, name: "heatmap-actual-review", timeout: 90)
        return (app, title)
    }

    private func waitForHeatmapTrace(_ app: XCUIApplication, title: XCUIElement,
                                     eligible: Int) throws -> HeatmapTraceReadback {
        let deadline = Date().addingTimeInterval(30)
        var last: HeatmapTraceReadback?
        while Date() < deadline {
            if title.exists, let actual = try? heatmapTraceReadback(title), actual.ready {
                last = actual
                let center = CGPoint(x: CGFloat(actual.x + actual.width / 2),
                                     y: CGFloat(actual.y + actual.height / 2))
                if actual.cells.filter(\.hit).count >= eligible && app.frame.contains(center) { return actual }
                if center.y < app.frame.minY { app.swipeDown() } else { app.swipeUp() }
            }
            sleep(1)
        }
        diagnose(app, name: "heatmap-trace-not-ready")
        XCTFail("Real grid with hit-tested eligible dates never appeared")
        return try XCTUnwrap(last)
    }

    private func assertHeatmapOrdinaryDrag(_ app: XCUIApplication, title: XCUIElement,
                                            before: HeatmapTraceReadback) throws {
        // Start on the real canvas, not a separate gesture proxy.
        let start = try XCTUnwrap(before.cells.first(where: \.hit))
        let canScrollDown = before.maxOffsetY - before.offsetY > 80
        XCTAssertTrue(canScrollDown || before.offsetY - before.minOffsetY > 80,
                      "Fixture must have real vertical scroll travel")
        let endY = start.y + (canScrollDown ? -65 : 65)
        XCTAssertTrue(app.frame.contains(CGPoint(x: CGFloat(start.x), y: CGFloat(endY))))
        heatmapTraceCoordinate(app, x: start.x, y: start.y).press(
            forDuration: 0.05, thenDragTo: heatmapTraceCoordinate(app, x: start.x, y: endY),
            withVelocity: .slow, thenHoldForDuration: 0.2)
        sleep(1)
        let after = try heatmapTraceReadback(title)
        XCTAssertGreaterThan(abs(after.offsetY - before.offsetY), 8, "Ordinary drag must move actual scroll")
        XCTAssertEqual(after.began, before.began, "Ordinary drag must not begin mood trace")
        XCTAssertTrue(after.scrollEnabled && after.panEnabled)
    }

    func testReviewHeatmapRealHoldDragAndSameReadRefresh() throws {
        // On the first day of a civil month only one current-month writing
        // date can exist. Never fabricate a future day to force this test.
        try XCTSkipIf(Calendar.current.component(.day, from: Date()) < 2, "Requires two real current-month dates")
        let (app, title) = launchHeatmapTrace(mode: "-BearyHeatmapTraceRefresh")
        let initial = try waitForHeatmapTrace(app, title: title, eligible: 2)
        XCTAssertEqual(initial.cells.count, 2, "Locked and archived synthetic mood rows must not be eligible")
        XCTAssertTrue(initial.scrollEnabled && initial.panEnabled)
        let targets = initial.cells.filter(\.hit)
        let start = try XCTUnwrap(targets.first)
        let end = targets[1]
        capture(app, name: "heatmap-before-real-hold")
        heatmapTraceCoordinate(app, x: start.x, y: start.y).press(
            forDuration: 1.4, thenDragTo: heatmapTraceCoordinate(app, x: end.x, y: end.y),
            withVelocity: .slow, thenHoldForDuration: 0.2)
        sleep(1)
        let actual = try heatmapTraceReadback(title)
        XCTAssertEqual(actual.began, 1)
        XCTAssertGreaterThan(actual.changed, 0)
        XCTAssertEqual(actual.ended, 1)
        XCTAssertEqual(Set(actual.images), Set([start.key, end.key]), "Actual images must have mounted on both writing dates")
        XCTAssertTrue(actual.actionRan && actual.actionSucceeded)
        XCTAssertGreaterThan(actual.acceptedDuringTouch, 0, "Identical real model must actually be admitted during hold")
        XCTAssertLessThanOrEqual(actual.maxOffsetDelta, 3)
        XCTAssertEqual(actual.offsetY, initial.offsetY, accuracy: 3)
        XCTAssertTrue(actual.scrollEnabled && actual.panEnabled)
        XCTAssertEqual(actual.mounted, 0, "Residual images should fade/retire after release")
        try assertHeatmapOrdinaryDrag(app, title: title, before: actual)

        // Re-find the real grid after the ordinary drag and exercise short tap.
        let ready = try waitForHeatmapTrace(app, title: title, eligible: 1)
        let tap = try XCTUnwrap(ready.cells.first(where: \.hit))
        heatmapTraceCoordinate(app, x: tap.x, y: tap.y).tap()
        let full = app.descendants(matching: .any)["beary.heatmapTrace.fullscreen"]
        waitFor(app, full, name: "heatmap-short-tap-real-fullscreen", timeout: 15)
        XCTAssertTrue(full.exists)
    }

    func testReviewHeatmapActualRevocationDuringHold() throws {
        try XCTSkipIf(Calendar.current.component(.day, from: Date()) < 2, "Requires two current-month dates")
        let (app, title) = launchHeatmapTrace(mode: "-BearyHeatmapTraceRevoke")
        let initial = try waitForHeatmapTrace(app, title: title, eligible: 2)
        let targets = initial.cells.filter(\.hit)
        let start = try XCTUnwrap(targets.first)
        let end = targets[1]
        heatmapTraceCoordinate(app, x: start.x, y: start.y).press(
            forDuration: 1.4, thenDragTo: heatmapTraceCoordinate(app, x: end.x, y: end.y),
            withVelocity: .slow, thenHoldForDuration: 0.2)
        let actual = try waitForHeatmapTrace(app, title: title, eligible: 1)
        XCTAssertTrue(actual.actionRan && actual.actionSucceeded, "Real lock edit and primary-store write must succeed")
        XCTAssertTrue(actual.images.contains(start.key), "Positive control: real first image existed before revocation")
        XCTAssertFalse(actual.images.contains(end.key), "A revoked gesture must not expose another image")
        XCTAssertFalse(actual.cells.contains(where: { $0.key == start.key }), "Real locked day must no longer be eligible")
        XCTAssertEqual(actual.mounted, 0)
        XCTAssertTrue(actual.scrollEnabled && actual.panEnabled)
    }

    func testReviewHeatmapFullscreenActualRevocationDuringHold() throws {
        try XCTSkipIf(Calendar.current.component(.day, from: Date()) < 2, "Requires two current-month dates")
        let (app, title) = launchHeatmapTrace(mode: "-BearyHeatmapTraceRevoke")
        let initial = try waitForHeatmapTrace(app, title: title, eligible: 2)
        let tap = try XCTUnwrap(initial.cells.first(where: \.hit))
        heatmapTraceCoordinate(app, x: tap.x, y: tap.y).tap()
        let full = app.descendants(matching: .any)["beary.heatmapTrace.fullscreen"]
        waitFor(app, full, name: "heatmap-fullscreen-revoke", timeout: 15)
        let mounted = try waitForHeatmapTrace(app, title: full, eligible: 2)
        let cells = mounted.cells.filter(\.hit)
        let start = cells[0], end = cells[1]
        // Actual nonnil UIImageView insertion schedules the real store lock.
        // The opening presentation must then withdraw, including while held.
        heatmapTraceCoordinate(app, x: start.x, y: start.y).press(
            forDuration: 1.4, thenDragTo: heatmapTraceCoordinate(app, x: end.x, y: end.y),
            withVelocity: .slow, thenHoldForDuration: 0.2)
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: full)
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 10), .completed)
        let review = try waitForHeatmapTrace(app, title: title, eligible: 1)
        XCTAssertFalse(review.cells.contains(where: { $0.key == start.key }))
        XCTAssertEqual(review.mounted, 0)
        XCTAssertTrue(review.scrollEnabled && review.panEnabled)
    }

    func testReviewHeatmapFullscreenOptimisticRetirementBeforeDurableWrite() throws {
        try XCTSkipIf(Calendar.current.component(.day, from: Date()) < 2, "Requires two current-month dates")
        let (app, title) = launchHeatmapTrace(mode: "-BearyHeatmapTraceOptimisticOnly")
        let initial = try waitForHeatmapTrace(app, title: title, eligible: 2)
        let tap = try XCTUnwrap(initial.cells.first(where: \.hit))
        heatmapTraceCoordinate(app, x: tap.x, y: tap.y).tap()
        let full = app.descendants(matching: .any)["beary.heatmapTrace.fullscreen"]
        waitFor(app, full, name: "heatmap-fullscreen-optimistic", timeout: 15)
        let mounted = try waitForHeatmapTrace(app, title: full, eligible: 2)
        let cells = mounted.cells.filter(\.hit)
        let start = cells[0], end = cells[1]
        // First actual mounted image schedules real optimistic applyEditedEntry.
        // The test intentionally does not publish any durable row change.
        heatmapTraceCoordinate(app, x: start.x, y: start.y).press(
            forDuration: 1.4, thenDragTo: heatmapTraceCoordinate(app, x: end.x, y: end.y),
            withVelocity: .slow, thenHoldForDuration: 0.2)
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: full)
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 10), .completed)
        let actual = try waitForHeatmapTrace(app, title: title, eligible: 1)
        let retirement = try XCTUnwrap(actual.fullscreenRetirement)
        XCTAssertTrue(retirement.durableStillCurrent, "Optimistic boundary must be observed before real durable invalidation")
        XCTAssertGreaterThan(retirement.beforeImages, 0, "A real image must have been mounted")
        XCTAssertTrue(retirement.wasPanLocked, "Actual fullscreen pan was owned by the press")
        XCTAssertEqual(retirement.afterImages, 0)
        XCTAssertTrue(retirement.panRestored && retirement.axHidden && retirement.tableHidden)
        XCTAssertFalse(actual.cells.contains(where: { $0.key == start.key }))
        XCTAssertTrue(actual.scrollEnabled && actual.panEnabled)
        // The old opening stays dead even before any disk publication. The
        // newly admitted model alone can open a fresh fullscreen read.
        let remaining = try XCTUnwrap(actual.cells.first(where: \.hit))
        heatmapTraceCoordinate(app, x: remaining.x, y: remaining.y).tap()
        waitFor(app, full, name: "heatmap-new-admitted-fullscreen", timeout: 15)
        let reopened = try waitForHeatmapTrace(app, title: full, eligible: 1)
        XCTAssertFalse(reopened.cells.contains(where: { $0.key == start.key }))
        XCTAssertTrue(reopened.images.isEmpty)
    }

    func testReviewHeatmapEmptyScopeDoesNotEnterTrace() throws {
        let (app, title) = launchHeatmapTrace(mode: "-BearyHeatmapTraceEmpty")
        let initial = try waitForHeatmapTrace(app, title: title, eligible: 0)
        XCTAssertTrue(initial.cells.isEmpty, "Older month has mood but current month has none")
        // Hit actual grid interior using mounted dimensions; a long held
        // drag must scroll/no images rather than locking the whole ancestor.
        let x = initial.x + initial.width * 0.5
        let y = initial.y + initial.height * 0.5
        XCTAssertTrue(app.frame.contains(CGPoint(x: CGFloat(x), y: CGFloat(y))))
        let delta: Double = initial.maxOffsetY - initial.offsetY > 80 ? -65 : 65
        XCTAssertTrue(app.frame.contains(CGPoint(x: CGFloat(x), y: CGFloat(y + delta))))
        heatmapTraceCoordinate(app, x: x, y: y).press(
            forDuration: 0.8, thenDragTo: heatmapTraceCoordinate(app, x: x, y: y + delta),
            withVelocity: .slow, thenHoldForDuration: 0.2)
        sleep(1)
        let actual = try heatmapTraceReadback(title)
        XCTAssertEqual(actual.began, 0)
        XCTAssertTrue(actual.images.isEmpty)
        XCTAssertTrue(actual.scrollEnabled && actual.panEnabled)
        XCTAssertGreaterThan(abs(actual.offsetY - initial.offsetY), 8)

        // Prove the negative control really contains an eligible older mood
        // by toggling the actual native scope control, not by trusting seed.
        let year = app.segmentedControls["beary.heatmapTrace.scope.embedded"].buttons.element(boundBy: 1)
        for _ in 0..<3 {
            if year.exists && year.isHittable { break }
            app.swipeDown()
        }
        waitForHittable(app, year, name: "heatmap-year-positive-control")
        year.tap()
        let yearly = try waitForHeatmapTrace(app, title: title, eligible: 1)
        XCTAssertEqual(yearly.cells.count, 1, "Only the actual older month mood should be reachable in year scope")
    }

    func testReviewHeatmapRealReduceMotion() throws {
        try XCTSkipIf(Calendar.current.component(.day, from: Date()) < 2, "Requires two current-month dates")
        let (app, title) = launchHeatmapTrace()
        let initial = try waitForHeatmapTrace(app, title: title, eligible: 2)
        try XCTSkipUnless(initial.reduceMotion, "Run this test in a separate simulator with actual system Reduce Motion enabled")
        let cells = initial.cells.filter(\.hit)
        let start = cells[0], end = cells[1]
        heatmapTraceCoordinate(app, x: start.x, y: start.y).press(
            forDuration: 0.7, thenDragTo: heatmapTraceCoordinate(app, x: end.x, y: end.y))
        let actual = try heatmapTraceReadback(title)
        XCTAssertEqual(Set(actual.images), Set([start.key, end.key]))
        XCTAssertEqual(actual.mounted, 0, "System Reduce Motion must not retain animated residual images")
        XCTAssertTrue(actual.scrollEnabled && actual.panEnabled)
    }

    func testResponseSheetOwnsScrollAndDismissesOutside() throws {
        let app = launch(page: "timeline", seeded: true, extraArgs: ["-BearySheetModalityProbe"])
        // A UITableView/UICollectionView is a container, not a tappable
        // accessibility element. Probe the actual controls it renders;
        // DEBUG identifiers are attached to those controls, not proxy views.
        let responsePrefix = "beary.sheetProbe.response."
        let itemPrefix = "beary.sheetProbe.item."
        let add = app.buttons[responsePrefix + "seed-entry-1"]
        let title = app.descendants(matching: .any)["beary.sheetProbe.title"]
        let responses = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", responsePrefix))
        let items = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", itemPrefix))
        func visibleFrames(_ query: XCUIElementQuery) -> [String: CGRect] {
            var result: [String: CGRect] = [:]
            for element in query.allElementsBoundByIndex where element.isHittable {
                result[element.identifier] = element.frame
            }
            return result
        }
        func coordinate(_ point: CGPoint) -> XCUICoordinate {
            app.coordinate(withNormalizedOffset: .zero).withOffset(
                CGVector(dx: point.x - app.frame.minX, dy: point.y - app.frame.minY))
        }
        func moved(_ before: [String: CGRect], _ after: [String: CGRect]) -> Bool {
            before.contains { identifier, previous in
                guard let current = after[identifier] else { return false }
                return abs(current.minY - previous.minY) > 8
            }
        }
        // Wait for a real seeded timeline control, not its scroll container.
        // Scroll only if needed to bring the named diary's actual + into view.
        waitFor(app, responses.firstMatch, name: "sheet-modality-timeline-ready", timeout: 60)
        for _ in 0..<3 {
            if add.exists && add.isHittable { break }
            let lower = coordinate(CGPoint(x: app.frame.midX, y: app.frame.minY + app.frame.height * 0.72))
            let upper = coordinate(CGPoint(x: app.frame.midX, y: app.frame.minY + app.frame.height * 0.48))
            lower.press(forDuration: 0.05, thenDragTo: upper)
            sleep(1)
        }
        waitForHittable(app, add, name: "sheet-modality-card-add", timeout: 30)
        sleep(1)
        let before = add.frame
        XCTAssertFalse(before.isEmpty)
        add.tap()

        // XCUI's hittable option may be partially clipped or lie behind
        // the floating capsule; its raw frame center is not a valid pan
        // origin. Read actual UIKit viewport geometry and hit-tested
        // interior points from the real title's DEBUG diagnostics.
        struct PickerReadback: Decodable {
            let start: [Double]
            let end: [Double]
            let startHitsGrid: Bool
            let endHitsGrid: Bool
            let cardTop: Double
            let offsetY: Double
            let maxOffsetY: Double
            let contentHeight: Double
            let viewportHeight: Double
            let scrollEnabled: Bool
            let panEnabled: Bool
            let began: Int
            let changed: Int
            let ended: Int
            let cancelled: Int
            let translationY: Double
        }
        func readback(_ phase: String) throws -> PickerReadback {
            let value = title.value as? String
            let fallback = title.label.components(separatedBy: "[SheetModality]").dropFirst().first
            let payload = try XCTUnwrap(value?.hasPrefix("{") == true ? value : fallback,
                                       "Missing actual collection diagnostics: \(phase)")
            print("[SheetModality] \(phase): \(payload)")
            return try JSONDecoder().decode(PickerReadback.self, from: Data(payload.utf8))
        }
        waitFor(app, title, name: "sheet-modality-title", timeout: 10)
        waitFor(app, items.firstMatch, name: "sheet-modality-item", timeout: 10)
        let initialItems = visibleFrames(items)
        XCTAssertFalse(initialItems.isEmpty)
        let initial = try readback("before-inside-pan")
        XCTAssertTrue(initial.scrollEnabled && initial.panEnabled)
        XCTAssertGreaterThan(initial.maxOffsetY - initial.offsetY, 40, "Picker must have actual vertical scroll range")
        XCTAssertEqual(initial.start.count, 2)
        XCTAssertEqual(initial.end.count, 2)
        XCTAssertTrue(initial.startHitsGrid && initial.endHitsGrid, "Both interior points must hit the actual grid, not a clipped cell or capsule")
        let insideStart = CGPoint(x: CGFloat(initial.start[0]), y: CGFloat(initial.start[1]))
        let insideEnd = CGPoint(x: CGFloat(initial.end[0]), y: CGFloat(initial.end[1]))
        XCTAssertTrue(app.frame.contains(insideStart) && app.frame.contains(insideEnd))
        XCTAssertEqual(insideStart.x, insideEnd.x, accuracy: 1)
        XCTAssertGreaterThan(insideStart.y - insideEnd.y, 40)
        coordinate(insideStart).press(forDuration: 0.05, thenDragTo: coordinate(insideEnd),
                                      withVelocity: .slow, thenHoldForDuration: 0.2)
        sleep(1)
        XCTAssertTrue(title.exists, "The in-sheet drag must not dismiss the sheet")
        let scrolledItems = visibleFrames(items)
        XCTAssertFalse(scrolledItems.isEmpty)
        let scrolled = try readback("after-inside-pan")
        if scrolled.began <= initial.began || scrolled.changed <= initial.changed || scrolled.offsetY - initial.offsetY <= 8 {
            diagnose(app, name: "sheet-modality-real-grid-did-not-scroll")
        }
        XCTAssertGreaterThan(scrolled.began, initial.began, "Actual collection pan must begin")
        XCTAssertGreaterThan(scrolled.changed, initial.changed, "Actual collection pan must change")
        // Authoritative real UIScrollView offset, not just the AX item list.
        // Report actual visible geometry too, for diagnosing AX snapshots.
        print("[SheetModality] option frame change: \(moved(initialItems, scrolledItems)), new IDs: \(Set(scrolledItems.keys).subtracting(initialItems.keys))")
        XCTAssertGreaterThan(scrolled.offsetY - initial.offsetY, 8, "Real picker collection must scroll")

        // Derive the outside drag from the actual mounted sheet top.
        let startY = CGFloat(scrolled.cardTop) - 24
        let endY = max(app.frame.minY + 88, startY - 140)
        XCTAssertGreaterThan(startY - endY, 40, "Need a real outside drag region")
        let start = coordinate(CGPoint(x: app.frame.midX, y: startY))
        let end = coordinate(CGPoint(x: app.frame.midX, y: endY))
        start.press(forDuration: 0.05, thenDragTo: end)
        sleep(1)
        XCTAssertTrue(title.exists, "An outside pan must not dismiss the picker")
        let afterOutside = visibleFrames(items)
        let outside = try readback("after-outside-pan")
        XCTAssertEqual(outside.offsetY, scrolled.offsetY, accuracy: 3, "Outside pan must not change actual collection offset")
        XCTAssertEqual(outside.began, scrolled.began, "Outside pan must not enter the actual collection recognizer")
        XCTAssertEqual(Set(scrolledItems.keys), Set(afterOutside.keys), "Outside pan must not scroll picker options")
        XCTAssertFalse(moved(scrolledItems, afterOutside))
        end.tap()
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: title)
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 5), .completed, "Outside tap still dismisses")
        waitForHittable(app, add, name: "sheet-modality-return")
        sleep(1)
        XCTAssertEqual(add.frame.minY, before.minY, accuracy: 3, "Picker and outside drags must not move the presenting diary")

        // Positive control: same physical screen drag must demonstrably
        // displace at least one identical synthetic diary response control.
        // Disappearance / hit-test failure alone cannot pass.
        let timelineBefore = visibleFrames(responses)
        XCTAssertTrue(timelineBefore.keys.contains(responsePrefix + "seed-entry-1"))
        start.press(forDuration: 0.05, thenDragTo: end)
        sleep(1)
        XCTAssertTrue(moved(timelineBefore, visibleFrames(responses)),
                      "Positive control: the same open-timeline drag must actually move a diary")

    }

    /// 日历返回今天：同一个可见月份中，显隐按钮不能挤动排序按钮。
    /// 离线种子只有今天与邻近旧日；碰上周/月边界没有同月可点旧日时跳过。
    func test66CalendarTodayStableHeader() throws {
        let app = launch(page: "timeline", seeded: true, dark: true)
        waitFor(app, textContaining(app, "截图测试·时间线"), name: "66-calendar-today", timeout: 60)
        let today = app.buttons["calendar.returnToday"]
        if today.exists && today.isHittable {
            today.tap()
        }
        XCTAssertFalse(app.staticTexts["calendar.monthStats"].exists)
        let order = app.buttons["calendar.paperOrder"]
        waitFor(app, order, name: "66-calendar-order", timeout: 30)
        let days = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "calendar.day."))
        guard let selected = days.allElementsBoundByIndex.first(where: { $0.isSelected }) else {
            throw XCTSkip("种子未建立今天选中态")
        }
        let monthPrefix = String(selected.identifier.prefix("calendar.day.".count + 7))
        guard let past = days.allElementsBoundByIndex.first(where: {
            $0.identifier.hasPrefix(monthPrefix) && $0.identifier < selected.identifier && $0.isEnabled && $0.isHittable
        }) else {
            throw XCTSkip("同周同月内没有可点的旧日种子")
        }
        let originalX = order.frame.minX
        past.tap()
        waitForHittable(app, today, name: "66-calendar-return-button", timeout: 10)
        XCTAssertEqual(order.frame.minX, originalX, accuracy: 1, "显示今天按钮不能移动排序按钮")
        XCTAssertTrue(past.isSelected)
        capture(app, name: "66-calendar-away")
        today.tap()
        let hidden = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: today)
        XCTAssertEqual(XCTWaiter().wait(for: [hidden], timeout: 10), .completed)
        XCTAssertEqual(order.frame.minX, originalX, accuracy: 1, "隐藏今天按钮不能移动排序按钮")
        XCTAssertTrue(selected.isSelected)
        capture(app, name: "66-calendar-today")
    }

    func test40TimelineDrawer() {
        // 时间线抽屉（负一屏，#3080 合入）：顶栏菜单钮（读屏「菜单」）或
        // 左边缘右滑打开，面板标题「整理」，里面是空的。
        let app = launch(page: "timeline", seeded: true)
        waitFor(app, textContaining(app, "截图测试·时间线"), name: "40-timeline-drawer", timeout: 60)
        let menuButton = app.buttons["菜单"]
        if menuButton.waitForExistence(timeout: 10) && menuButton.isHittable {
            menuButton.tap()
        } else {
            // 菜单钮点不开时改走左边缘右滑（从左缘横拖到约 1/3 宽处）。
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5))
            start.press(forDuration: 0.1, thenDragTo: end)
        }
        waitFor(app, textContaining(app, "整理"), name: "40-timeline-drawer", timeout: 30)
        capture(app, name: "40-timeline-drawer")
    }

    func test02Login() {
        // 游客态：不带种子。本地免登后时间线不再走登录门（#3096，run
        // 48135454377 实证：未登录时间线只剩顶栏「登录」钮，欢迎页不自动弹），
        // 改点顶栏「登录」钮进登录页（真实入口，didTapLogin → presentLogin）。
        // screenshot.login 这个 identifier 在闪屏阶段就已存在（欢迎页
        // view 已加载进层级、veil 还盖着），只等它出现会在闪屏阶段误命中；
        // 改等登录页主按钮可点——veil 盖住时按钮点不到，可点即登录页真到了。
        // 2026-12-11 改版：雨当底、登录固定模块，拖拽抽屉已拆——邮箱按钮
        // 直接可见可点，不用先点拖钮抬卡。
        let app = launch(page: "login", seeded: false)
        let loginButton = app.buttons["登录"]
        waitForHittable(app, loginButton, name: "02-login-button")
        loginButton.tap()
        waitFor(app, app.otherElements["screenshot.login"], name: "02-login")
        waitForHittable(app, app.buttons["使用邮箱继续"], name: "02-login")
        capture(app, name: "02-login")
    }



    func test05Detail() {
        let app = launch(page: "detail", seeded: true)
        // 心跳等待：详情页曾因 cappedFont 二次缩放崩溃（r7，pid 9988）；
        // 单次 waitForExistence 在失联时直接记失败、diagnose 跑不到，
        // 改心跳轮询，崩了能立刻看到 notRunning＋死亡诊断。
        waitForTargetWithHeartbeat(app, textContaining(app, "截图测试·详情日记"), name: "05-detail")
        capture(app, name: "05-detail")
    }

    func testBatchTagRowToggleCancelAndReenter() {
        let app = launch(page: "tag", seeded: true)
        let row = textContaining(app, "截图测试·标签日记")
        waitForHittable(app, row, name: "batch-tag")
        let point = row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let action = app.buttons["移除此标签"]
        for _ in 0..<2 {
            point.press(forDuration: 0.65)
            XCTAssertTrue(action.waitForExistence(timeout: 5))
            XCTAssertTrue(app.staticTexts["已选 1 篇"].waitForExistence(timeout: 3))
            point.tap()
            XCTAssertTrue(app.staticTexts["已选 0 篇"].waitForExistence(timeout: 3))
            XCTAssertFalse(action.isEnabled)
            point.tap()
            XCTAssertTrue(app.staticTexts["已选 1 篇"].waitForExistence(timeout: 3))
            XCTAssertTrue(action.isEnabled)
            app.buttons["完成"].tap()
            let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: action)
            XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 3), .completed)
        }
    }

    func test06Tag() {
        let app = launch(page: "tag", seeded: true)
        waitFor(app, textContaining(app, "截图测试·标签日记"), name: "06-tag")
        capture(app, name: "06-tag")
    }

    func test07Profile() throws {
        // 跳过（2026-12-09 变基核实）：个人页日记列表已随 #3139 撤掉（只留
        // 模块），本测试等的种子日记文案在新个人页上没有固定落点——唯一可能
        // 出文案的随机漫步模块每次随机抽一篇，三篇里只中一篇，等它等于抽奖。
        // 模拟器／真机都不跑：等 test07 按新个人页重写（改等模块标题）再恢复。
        throw XCTSkip("个人页已无日记列表，等它的种子日记文案无固定落点，需按新个人页重写")
    }

    // MARK: - 矩阵子集（47–55：深色／AX3／英文／空态／失败态／iPad）

    func test47TimelineDark() {
        let app = launch(page: "timeline", seeded: true, dark: true)
        waitFor(app, textContaining(app, "截图测试·时间线"), name: "47-timeline-dark", timeout: 60)
        capture(app, name: "47-timeline-dark")
    }

    func test48SettingsDark() {
        let app = launch(page: "settings", seeded: true, dark: true)
        waitFor(app, textContaining(app, "设置"), name: "48-settings-dark", timeout: 60)
        capture(app, name: "48-settings-dark")
    }

    func test49TimelineAX3() {
        let app = launch(page: "timeline", seeded: true, ax3: true)
        waitFor(app, textContaining(app, "截图测试·时间线"), name: "49-timeline-ax3", timeout: 60)
        capture(app, name: "49-timeline-ax3")
    }

    /// 英文＋AX3 叠加：英文长文在最大字号下最容易截断，设置页行
    /// 标签最密，拿它当英文截断验收面。
    func test50SettingsEnglishAX3() {
        let app = launch(page: "settings", seeded: true, language: "en", ax3: true)
        waitFor(app, textContaining(app, "Settings"), name: "50-settings-en-ax3", timeout: 60)
        capture(app, name: "50-settings-en-ax3")
    }

    func test51SettingsEnglish() {
        let app = launch(page: "settings", seeded: true, language: "en")
        waitFor(app, textContaining(app, "Settings"), name: "51-settings-en", timeout: 60)
        capture(app, name: "51-settings-en")
    }

    /// 英文登录页：同 test02 路径（顶栏 Sign in → 登录页），
    /// 等英文主按钮可点再截。
    func test52LoginEnglish() {
        let app = launch(page: "login", seeded: false, language: "en")
        let loginButton = app.buttons["Sign in"]
        waitForHittable(app, loginButton, name: "52-login-en-button")
        loginButton.tap()
        waitFor(app, app.otherElements["screenshot.login"], name: "52-login-en")
        waitForHittable(app, app.buttons["Continue with email"], name: "52-login-en")
        capture(app, name: "52-login-en")
    }

    /// 时间线空态：种子在位但强制空态（开发者模式同款 forcedTimeline），
    /// 等空态标题「把日子留在这里」出现再截。
    func test53TimelineEmpty() {
        let app = launch(page: "timeline", seeded: true, forcedState: "empty")
        waitFor(app, textContaining(app, "把日子留在这里"), name: "53-timeline-empty", timeout: 60)
        capture(app, name: "53-timeline-empty")
    }

    /// 时间线失败态：强制失败态，等「加载失败」出现再截。
    /// 同步失败的横幅／重试条不在本子集内（种子全程离线、无同步队列）。
    func test54TimelineFailed() {
        let app = launch(page: "timeline", seeded: true, forcedState: "error")
        waitFor(app, textContaining(app, "加载失败"), name: "54-timeline-failed", timeout: 60)
        capture(app, name: "54-timeline-failed")
    }

    /// iPad 时间线：现行 workflow 只跑 iPhone 目的地，本测试在 iPhone
    /// 上跳过；screenshots.yml 加上 iPad 目的地后自动真跑（宽屏
    /// 600 居中列是 iPad 独有面貌，iPhone 截图验不到）。
    func test55TimelineIPad() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad 目的地未进 workflow，iPhone 上跳过")
        let app = launch(page: "timeline", seeded: true)
        waitFor(app, textContaining(app, "截图测试·时间线"), name: "55-timeline-ipad", timeout: 60)
        capture(app, name: "55-timeline-ipad")
    }

    /// 底栏官方 UITabBar 原型（Li 2026-12-19 同意原型）：两 item
    /// 纯图标、读屏名时间线／回顾、选中态、点按切换与重拍已选。
    /// 帧打印到日志作排布证据；截图供底栏特写裁图。
    func test56BottomTabBarPrototype() {
        let app = launch(page: "timeline", seeded: true)
        waitFor(app, textContaining(app, "截图测试·时间线"), name: "56-bottom-tabbar", timeout: 60)
        let timeline = app.buttons["时间线"]
        let review = app.buttons["回顾"]
        XCTAssertTrue(timeline.waitForExistence(timeout: 10), "底栏时间线 item 不存在或无读屏名")
        XCTAssertTrue(review.waitForExistence(timeout: 10), "底栏回顾 item 不存在或无读屏名")
        print("[ScreenshotTests] TABBAR_PROTO timeline frame=\(timeline.frame) selected=\(timeline.isSelected) review frame=\(review.frame) selected=\(review.isSelected)")
        capture(app, name: "56-bottom-tabbar")
        review.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        sleep(2)
        print("[ScreenshotTests] TABBAR_PROTO after review tap timeline selected=\(timeline.isSelected) review selected=\(review.isSelected)")
        capture(app, name: "56-bottom-tabbar-review")
        XCTAssertTrue(timeline.isSelected == false && review.isSelected, "点回顾后应选中回顾")
    }

    #if targetEnvironment(simulator)
    // Disposable offline simulator only. Exercise the existing developer setting
    // and normal SceneDelegate installation. Never add a shield from the test.
    func testReviewForegroundUncovered() throws {
        try checkReviewForeground(covered: false, cycles: 1)
    }

    func testReviewForegroundCovered() throws {
        try checkReviewForeground(covered: true, cycles: 1)
    }

    func testReviewForegroundRapidReturn() throws {
        try checkReviewForeground(covered: false, cycles: 2)
    }

    func testReviewForegroundMaskDisabled() throws {
        try checkReviewForeground(covered: true, cycles: 1, maskOff: true)
    }

    func testReviewForegroundDaySheet() throws {
        try checkReviewForeground(covered: true, cycles: 1, sheet: true)
    }

    func testReviewForegroundClearTicket() throws {
        try checkReviewForeground(covered: true, cycles: 1, clear: true)
    }

    private struct ReviewCounters {
        let uncovers, drains, activeFirst, clears: Int
        let resigns, activations, events, deferrals, footers, layouts, inactiveLayouts, failures, generation, shields: Int

        init?(_ value: Any?) {
            guard let text = value as? String else { return nil }
            let n = text.split(separator: ",").compactMap { Int($0) }
            guard n.count == 14 else { return nil }
            shields = n[9]
            (uncovers, drains, activeFirst, clears) = (n[10], n[11], n[12], n[13])
            (resigns, activations, events, deferrals) = (n[0], n[1], n[2], n[3])
            (footers, layouts, inactiveLayouts, failures, generation) = (n[4], n[5], n[6], n[7], n[8])
        }
    }

    func testReviewForegroundNearBottom() throws {
        try checkReviewViewport(reverse: false)
    }

    func testReviewForegroundRapidReverse() throws {
        try checkReviewViewport(reverse: true)
    }

    // Geometry is in tenths of a point. Keep the raw range even when withdrawal shrinks it.
    private struct ReviewViewport: Equatable {
        let y, offset, lower, upper, kind: Int
        let bounds: [Int]
        let idle, visible: Bool

        init?(_ value: String) {
            let n = value.split(separator: ",").compactMap { Int($0) }
            guard n.count == 11 else { return nil }
            kind = n[10]
            (y, offset, lower, upper) = (n[0], n[1], n[2], n[3])
            bounds = Array(n[4...7])
            idle = n[8] == 1
            visible = n[9] == 1
        }
    }

    private func checkReviewViewport(reverse: Bool) throws {
        let app = launch(page: "timeline", seeded: true, ax3: true, extraArgs: [
            "-BearyReviewForegroundProbe", "-BearyReviewViewportProbe",
            "-beary_developer_mode_enabled", "YES", "-beary_developer_mode_plus_override_mode", "forceOn"
        ])
        XCTAssertTrue(textContaining(app, "截图测试·时间线").waitForExistence(timeout: 60))
        let review = app.buttons["回顾"]
        XCTAssertTrue(review.waitForExistence(timeout: 10))
        review.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let scroll = app.scrollViews["beary.review.viewport"]
        XCTAssertTrue(scroll.waitForExistence(timeout: 10))
        typealias Reading = (counts: ReviewCounters, live: ReviewViewport, fields: [String])
        func settled(_ generation: Int) throws -> Reading {
            let deadline = Date().addingTimeInterval(30)
            var previous: ReviewViewport?
            var latest: [String] = []
            repeat {
                if let value = scroll.value as? String {
                    latest = value.components(separatedBy: "|")
                    if latest.count == 5, let counts = ReviewCounters(latest[0]), counts.generation >= generation,
                       let live = ReviewViewport(latest[1]), live.idle {
                        if live == previous { return (counts, live, latest) }
                        previous = live
                    } else {
                        previous = nil
                    }
                }
                Thread.sleep(forTimeInterval: 0.15)
            } while Date() < deadline
            let missing: Reading? = nil
            return try XCTUnwrap(missing, "HOLD: no stable current proof and anchor. \(latest)")
        }

        var start = try settled(0)
        XCTAssertTrue(review.isSelected)
        for _ in 0..<5 where start.live.upper - start.live.offset > 10 {
            scroll.swipeUp(velocity: .fast)
            start = try settled(start.counts.generation)
        }
        let bottom = start.live
        XCTAssertGreaterThanOrEqual(bottom.upper - bottom.lower, 1000, "HOLD: need at least 100 pt of real scroll range")
        XCTAssertLessThanOrEqual(abs(bottom.upper - bottom.offset), 10)
        if reverse {
            let center = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
            let distance = min(90, CGFloat(bottom.upper - bottom.lower) / 30)
            let lower = center.withOffset(CGVector(dx: 0, dy: distance))
            // Make room for an actual upward drag, then immediately reverse direction.
            center.press(forDuration: 0.05, thenDragTo: lower, withVelocity: .fast, thenHoldForDuration: 0.2)
            let backedOff = try settled(start.counts.generation)
            XCTAssertGreaterThan(bottom.offset - backedOff.live.offset, 100)
            lower.press(forDuration: 0.05, thenDragTo: center, withVelocity: .fast, thenHoldForDuration: 0)
            center.press(forDuration: 0.05, thenDragTo: lower, withVelocity: .fast, thenHoldForDuration: 0.2)
            start = try settled(start.counts.generation)
            XCTAssertGreaterThan(bottom.offset - start.live.offset, 100)
            XCTAssertGreaterThan(start.live.offset - start.live.lower, (bottom.upper - bottom.lower) / 2)
        }
        XCTAssertTrue(start.live.visible)
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended)
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        let result = try settled(start.counts.generation + 1)
        let trace = XCTAttachment(string: [start.fields, result.fields].map { $0.joined(separator: "|") }.joined(separator: "\n"))
        trace.name = "Review viewport before and after"
        trace.lifetime = .keepAlways
        add(trace)
        let a = start.counts, b = result.counts
        XCTAssertEqual(b.resigns - a.resigns, 1)
        XCTAssertEqual(b.activations - a.activations, 1)
        XCTAssertGreaterThan(b.shields, a.shields)
        XCTAssertGreaterThan(b.deferrals, a.deferrals)
        XCTAssertEqual(b.uncovers - a.uncovers, 1)
        XCTAssertEqual(b.drains - a.drains, 1)
        XCTAssertEqual(b.inactiveLayouts, a.inactiveLayouts)
        XCTAssertEqual(b.failures, 0, "Old controls or accessibility survived withdrawal")
        let before = try XCTUnwrap(ReviewViewport(result.fields[2]), "Missing original anchor")
        let drain = try XCTUnwrap(ReviewViewport(result.fields[3]), "Missing shielded drain")
        let removal = try XCTUnwrap(ReviewViewport(result.fields[4]), "Missing actual removal")
        for sample in [start.live, before, drain, removal, result.live] {
            XCTAssertTrue(sample.visible && sample.idle)
            XCTAssertEqual(sample.kind, before.kind)
            XCTAssertEqual(sample.bounds, before.bounds)
            XCTAssertGreaterThanOrEqual(sample.offset, sample.lower - 10)
            XCTAssertLessThanOrEqual(sample.offset, sample.upper + 10)
            XCTAssertLessThanOrEqual(abs(sample.y - before.y), 10, "Surviving module moved more than 1 pt")
        }
        func sameScroll(_ lhs: ReviewViewport, _ rhs: ReviewViewport) {
            XCTAssertLessThanOrEqual(abs(lhs.offset - rhs.offset), 10)
            XCTAssertLessThanOrEqual(abs(lhs.lower - rhs.lower), 10)
            XCTAssertLessThanOrEqual(abs(lhs.upper - rhs.upper), 10)
        }
        sameScroll(start.live, before)
        sameScroll(drain, removal)
        sameScroll(before, result.live)
    }

    private func checkReviewForeground(covered: Bool, cycles: Int, maskOff: Bool = false,
                                       sheet: Bool = false, clear: Bool = false) throws {
        var args = [
            "-BearyReviewForegroundProbe", "-beary_developer_mode_enabled", "YES",
            "-beary_developer_mode_plus_override_mode", covered ? "forceOn" : "forceOff"
        ]
        if maskOff { args.append("-BearyReviewMaskOff") }
        if clear { args.append("-BearyReviewClearTicket") }
        let app = launch(page: "timeline", seeded: true, extraArgs: args)
        XCTAssertTrue(textContaining(app, "截图测试·时间线").waitForExistence(timeout: 60))
        let review = app.buttons["回顾"]
        XCTAssertTrue(review.waitForExistence(timeout: 10))
        review.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let title = app.descendants(matching: .any).matching(identifier: "beary.review.foreground").firstMatch
        func currentWeek(minimumGeneration: Int) throws -> ReviewCounters {
            let deadline = Date().addingTimeInterval(30)
            var latest: ReviewCounters?
            repeat {
                if title.exists, let counters = ReviewCounters(title.value) {
                    latest = counters
                    if counters.generation >= minimumGeneration { return counters }
                }
                Thread.sleep(forTimeInterval: 0.15)
            } while Date() < deadline
            let result = try XCTUnwrap(latest, "Review title probe missing")
            XCTAssertGreaterThanOrEqual(result.generation, minimumGeneration, "No current, visible week")
            return result
        }
        let before = try currentWeek(minimumGeneration: 0)
        XCTAssertTrue(review.isSelected)
        XCTAssertGreaterThan(before.layouts, 0)
        let dayRows = app.tables.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "截图测试·标签日记"))
        if sheet {
            let more = app.buttons["beary.review.more"]
            XCTAssertTrue(more.waitForExistence(timeout: 10))
            more.tap()
            XCTAssertTrue(dayRows.firstMatch.waitForExistence(timeout: 10))
        }
        for _ in 0..<cycles {
            XCUIDevice.shared.press(.home)
            XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10)
                          || app.state == .runningBackgroundSuspended)
            app.activate()
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        }
        let after = try currentWeek(minimumGeneration: before.generation + cycles)
        XCTAssertEqual(after.resigns - before.resigns, cycles)
        XCTAssertEqual(after.activations - before.activations, cycles)
        XCTAssertGreaterThanOrEqual(after.events - before.events, cycles)
        XCTAssertEqual(after.failures, 0, "Sensitive controls or accessibility survived withdrawal")
        XCTAssertGreaterThan(after.footers, before.footers)
        XCTAssertGreaterThan(after.layouts, before.layouts)
        XCTAssertEqual(after.clears - before.clears, clear ? 1 : 0)
        if sheet { XCTAssertFalse(dayRows.firstMatch.exists) }
        let masked = covered && !maskOff
        XCTAssertEqual(after.uncovers - before.uncovers, masked ? cycles : 0)
        let deferred = after.deferrals - before.deferrals
        let drained = after.drains - before.drains
        let activeFirst = after.activeFirst - before.activeFirst
        if !masked { XCTAssertEqual(after.shields, before.shields) }
        if !masked || sheet || clear { XCTAssertEqual(deferred, 0) }
        if deferred == 0 {
            // Includes scene-first removal. Every subsequent inactive event must fall back.
            XCTAssertEqual(drained, 0)
            XCTAssertEqual(activeFirst, 0)
            XCTAssertGreaterThanOrEqual(after.inactiveLayouts - before.inactiveLayouts, after.events - before.events)
        } else {
            XCTAssertGreaterThan(after.shields, before.shields)
            XCTAssertEqual(drained + activeFirst, cycles)
            XCTAssertEqual(after.inactiveLayouts, before.inactiveLayouts)
        }
        if masked && !sheet && !clear {
            XCTAssertGreaterThan(deferred, 0, "HOLD until the real shield overlaps invalidation")
            XCTAssertEqual(drained, cycles, "HOLD until withdrawal layout completes under the original shield")
        }
        app.swipeUp()
        XCTAssertTrue(review.isSelected)
    }
    #endif

    /// 核心流程冒烟（专家审计 15 主要 2）：新建写字→保存→
    /// 时间线出现。种子离线会话本地保存，不碰后端；其余两条
    /// （编辑保存、删进回收站恢复）待本条在截图 workflow 跑稳
    /// 后同法补，不一次堆三条未验的交互。
    func test57ComposerTypeAndSaveSmoke() {
        let app = launch(page: "composer", seeded: true)
        let placeholder = textContaining(app, "写一点，留一点")
        waitFor(app, placeholder, name: "57-composer-smoke", timeout: 60)
        placeholder.tap()
        app.typeText("smoke diary entry")
        let save = app.buttons["保存"]
        waitForHittable(app, save, name: "57-composer-save", timeout: 30)
        XCTAssertTrue(save.isEnabled, "输入正文后保存钮应可用")
        save.tap()
        waitFor(app, textContaining(app, "smoke diary entry"),
                name: "57-composer-saved", timeout: 60)
        capture(app, name: "57-composer-saved")
    }

    /// 年度报告金句页几何断言（2026-12-21 Li 真机：很多页一字一行
    /// 竖排，根因页 frame 与页内约束混用、列宽按零宽求解；年报此前
    /// 无截图覆盖才漏检）。翻到金句页（第 2 页），金句 label 须横排
    /// 撑满内容列：宽达下限、高不超三行量级，竖排时宽约一字、高数百
    /// pt，两条任一都会红。
    func test58AnnualReportQuoteGeometry() {
        let app = launch(page: "annualreport", seeded: true)
        waitFor(app, textContaining(app, "年度报告"), name: "58-annualreport", timeout: 60)
        capture(app, name: "58-annualreport-cover")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)).tap()
        let quote = textContaining(app, "重要的不是写了多少篇")
        waitFor(app, quote, name: "58-annualreport-quote", timeout: 30)
        XCTAssertTrue(quote.frame.width >= 240,
                      "金句须横排撑满内容列，frame=\(quote.frame) window=\(app.frame)")
        XCTAssertTrue(quote.frame.height <= 320,
                      "金句高须为三行量级（一字一行时数百 pt），frame=\(quote.frame)")
        capture(app, name: "58-annualreport-quote")
    }

    // Exercise the actual year card and its strict local read. The existing direct
    // annualreport screenshot remains a separate regression for the old controller.
    func testAnnualEnglishDecemberImage() {
        checkEnglishAnnual(january:false)
    }

    func testAnnualEnglishJanuaryFallback() {
        checkEnglishAnnual(january:true)
    }

    func testAnnualPrivatePhotoReadResumesOnlyAfterForeground() {
        checkEnglishAnnual(january: false, resumeProbe: true)
    }

    func testAnnualIPadSharePausesOutstandingWorkAndResumesAfterCancel() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        checkEnglishAnnual(january: false, shareProbe: true)
    }

    private func checkEnglishAnnual(january: Bool, resumeProbe: Bool = false, shareProbe: Bool = false) {
        let args = ["-BearyAnnualEnglish2026", "-beary_app_language", "en",
                    "-beary_developer_mode_enabled", "YES", "-beary_developer_mode_plus_override_mode", "forceOn"]
        let fixtureArgs = args + (january ? ["-AnnualJanuary","-AnnualImageFailure"] : []) + (shareProbe ? ["-AnnualSharePauseProbe"] : [])
        var app=launch(page:"timeline",seeded:true,language:"en",extraArgs:fixtureArgs)
        let prefix=january ? "annual-en-jan" : "annual-en-dec"
        func find(_ label: String) -> XCUIElement {
            app.descendants(matching:.any).matching(NSPredicate(format:"label CONTAINS %@",label)).firstMatch
        }
        func tapVisible(_ item: XCUIElement, _ name: String) {
            for _ in 0..<10 {
                if item.exists && item.isHittable { break }
                app.swipeUp()
            }
            waitForHittable(app,item,name:prefix+name)
            item.tap()
        }
        let review=app.buttons["Review"]
        waitForHittable(app,review,name:prefix+"-tab",timeout:60)
        review.tap()
        let entrance=app.buttons.matching(NSPredicate(format:"label BEGINSWITH %@","2026 Year in Review")).firstMatch
        waitFor(app,entrance,name:prefix+"-entrance",timeout:60)
        tapVisible(entrance,"-open")
        // Verify the real ordinary yearly review remains while its report
        // entry is gone. Exercise the historical album in a separate seed run.
        waitFor(app,app.staticTexts["Year in Review"],name:prefix+"-ordinary",timeout:30)
        XCTAssertFalse(app.buttons["annual.report.capsule"].waitForExistence(timeout:3))
        XCTAssertFalse(app.buttons["2026 Annual Report"].exists)
        XCTAssertFalse(app.descendants(matching:.any).matching(identifier:"annual.reader.page").firstMatch.exists)
        capture(app,name:prefix+"-no-report")
        app.terminate()
        app=launch(page:"annualreport",seeded:true,language:"en",extraArgs:fixtureArgs + ["-BearyAnnualAlbumFixture"])
        let cover=app.descendants(matching:.any).matching(identifier:"annual.reader.page").firstMatch
        waitFor(app,cover,name:prefix+"-cover",timeout:60)
        XCTAssertTrue(cover.label.contains("Page 1 of 17. Annual Report"))
        XCTAssertTrue(cover.label.contains("2026"))
        XCTAssertTrue(cover.label.contains("16 entries"))
        XCTAssertTrue(cover.label.contains("16 days"))
        capture(app,name:prefix+"-01")
        func jump(_ n:Int,_ title:String) {
            let menu=app.buttons["Contents"]
            waitForHittable(app,menu,name:prefix+"-menu")
            menu.tap()
            let row=app.tables.cells.matching(NSPredicate(format:"label ENDSWITH %@",title)).firstMatch
            tapVisible(row,"-jump-\(n)")
            waitFor(app,find("Page \(n) of 17. "+title),name:prefix+"-page-\(n)")
            if n==17 {
                let summary=app.descendants(matching:.any).matching(identifier:"annual.reader.page").firstMatch
                XCTAssertTrue(summary.label.contains("characters in all"))
                XCTAssertFalse(summary.label.contains("this year"))
            }
            capture(app,name:prefix+"-\(n)")
        }
        if resumeProbe {
            // Existing fixture contains legacy noncanonical photo keys. No real
            // photo is loaded, and the same chapter must remain usable after a
            // real scene resign/activation instead of an old callback revival.
            jump(13,"Photos")
            XCUIDevice.shared.press(.home)
            app.activate()
            waitFor(app,find("Page 13 of 17. Photos"),name:prefix+"-private-resume",timeout:60)
            XCTAssertTrue(app.buttons["Contents"].isHittable)
            capture(app,name:prefix+"-private-resume")
            app.terminate()
            return
        }
        jump(4,"Your writing calendar")
        let jan=app.buttons.matching(NSPredicate(format:"label BEGINSWITH %@","January, 2 days, 2 entries")).firstMatch
        waitForHittable(app,jan,name:prefix+"-jan")
        jan.tap()
        waitFor(app,find("January, 2 days, 2 entries total"),name:prefix+"-jan-detail")
        capture(app,name:prefix+"-january")
        tapVisible(app.tables.cells["Back"],"-back")
        jump(9,"When you wrote")
        jump(10,"A late-night entry")
        jump(11,"Words you used")
        jump(15,"Moods")
        jump(17,"Year in review")
        let save=app.buttons["Save page"]
        waitForHittable(app,save,name:prefix+"-save");save.tap()
        waitFor(app,find("Only the year and totals"),name:prefix+"-preview")
        capture(app,name:prefix+"-keepsake")
        tapVisible(app.tables.cells["annual.send"],"-send")
        let id=shareProbe ? "annual.share.paused" : (january ? "annual.text.past.2026.16" : "annual.image.1080x1440")
        let payload=app.descendants(matching:.any).matching(identifier:id).firstMatch
        waitFor(app,payload,name:prefix+"-payload",timeout:30)
        XCTAssertTrue(payload.exists)
        if shareProbe {
            // Tap outside the real iPad popover, not a share destination.
            XCTAssertFalse(app.tables.cells["annual.send"].isHittable)
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.05)).tap()
            waitForHittable(app, app.tables.cells["annual.send"], name: prefix+"-share-cancel", timeout: 30)
            // Start another attempt, then resign the actual scene; old grant
            // must not lend the new report a private photo authorization.
            app.tables.cells["Back"].tap()
            waitForHittable(app,save,name:prefix+"-save-again");save.tap()
            tapVisible(app.tables.cells["annual.send"],"-send-again")
            waitFor(app,payload,name:prefix+"-pause-again",timeout:30)
            XCUIDevice.shared.press(.home)
            app.activate()
            waitFor(app,find("Page 17 of 17. Year in review"),name:prefix+"-share-foreground",timeout:60)
            XCTAssertFalse(payload.exists)
        }
        // No destination selection, file write or external handoff.
        app.terminate()
    }

    func testAnnualChineseFreeJanuary() {
        checkAnnualCapsule(chinese:true,plus:false,flags:["-AnnualJanuary"])
    }

    func testAnnualChinesePlusDecember() {
        checkAnnualCapsule(chinese:true,plus:true,flags:[])
    }

    func testAnnualEnglishFreeAccessibility() {
        checkAnnualCapsule(chinese:false,plus:false,flags:["-AnnualJanuary"],large:true)
    }

    func testAnnualLockedOnlyHasNoReport() {
        checkAnnualCapsule(chinese:false,plus:true,flags:["-AnnualLockedOnly"])
    }

    func testAnnualOutsideSeasonHasNoYearCard() {
        checkAnnualCapsule(chinese:false,plus:true,flags:["-AnnualFebruary"])
    }

    private func checkAnnualCapsule(chinese: Bool, plus: Bool, flags: [String], large: Bool = false) {
        let language = chinese ? "zh-Hans" : "en"
        let args = ["-BearyAnnualEnglish2026", "-beary_app_language", language,
                    "-beary_developer_mode_enabled", "YES", "-beary_developer_mode_plus_override_mode", plus ? "forceOn" : "forceOff"]
        let fixtureArgs = args+flags+(large ? ["-UIPreferredContentSizeCategoryName","UICTContentSizeCategoryAccessibilityXL"] : [])
        var app = launch(page:"timeline",seeded:true,language:language,ax3:large,extraArgs:fixtureArgs)
        defer { app.terminate() }
        let prefix = "annual-"+language+(plus ? "-plus" : "-free")+(flags.first ?? "-dec")
        let tab = app.buttons[chinese ? "回顾" : "Review"]
        waitForHittable(app,tab,name:prefix+"-tab",timeout:60)
        tab.tap()
        let year = chinese ? "2026 年度回顾" : "2026 Year in Review"
        let card = app.buttons.matching(NSPredicate(format:"label BEGINSWITH %@",year)).firstMatch
        if flags.contains("-AnnualFebruary") {
            waitFor(app,textContaining(app,"16 entries"),name:prefix+"-corpus",timeout:60)
            XCTAssertTrue(tab.isSelected)
            XCTAssertFalse(card.waitForExistence(timeout:3))
            capture(app,name:prefix+"-no-year")
            return
        }
        waitFor(app,card,name:prefix+"-card",timeout:60)
        for _ in 0..<10 where !card.isHittable { app.swipeUp() }
        waitForHittable(app,card,name:prefix+"-card-tap")
        card.tap()
        waitFor(app,app.staticTexts[chinese ? "年度回顾" : "Year in Review"],name:prefix+"-fancy")
        XCTAssertFalse(app.buttons["annual.report.capsule"].waitForExistence(timeout:3))
        XCTAssertFalse(app.buttons[chinese ? "2026 年度报告" : "2026 Annual Report"].exists)
        XCTAssertFalse(app.descendants(matching:.any).matching(identifier:"annual.reader.page").firstMatch.exists)
        capture(app,name:prefix+"-no-report")
        if flags.contains("-AnnualLockedOnly") { return }
        app.terminate()
        app=launch(page:"annualreport",seeded:true,language:language,ax3:large,extraArgs:fixtureArgs + ["-BearyAnnualAlbumFixture"])
        let menu = chinese ? "章节目录" : "Contents"
        if large {
            waitFor(app,app.tables.cells[menu],name:prefix+"-large-menu",timeout:60)
            XCTAssertTrue(app.tables.cells[menu].isHittable)
            app.tables.cells[menu].tap()
        } else {
            let first = app.descendants(matching:.any).matching(identifier:"annual.reader.page").firstMatch
            waitFor(app,first,name:prefix+"-first",timeout:60)
            let count = plus ? 17 : 5
            let expected = chinese ? "第 1 页，共 \(count) 页。年度报告" : "Page 1 of \(count). Annual Report"
            XCTAssertTrue(first.label.hasPrefix(expected))
            XCTAssertTrue(first.label.contains("2026"))
            app.buttons[menu].tap()
        }
        let title = plus ? "年度纪念页" : chinese ? "完整版" : "Full report"
        let target=app.tables.cells.matching(NSPredicate(format:"label ENDSWITH %@",title)).firstMatch
        for _ in 0..<12 where !target.isHittable { app.swipeUp() }
        waitForHittable(app,target,name:prefix+"-target")
        target.tap()
        let end = plus ? "保存纪念页" : chinese ? "查看 Plus 说明" : "Explore Plus"
        let action=app.descendants(matching:.any).matching(NSPredicate(format:"label == %@",end)).firstMatch
        for _ in 0..<6 where !action.isHittable { app.swipeUp() }
        waitFor(app,action,name:prefix+"-end")
        if !plus {
            XCTAssertFalse(app.buttons["Save page"].exists)
            XCTAssertFalse(app.buttons["保存纪念页"].exists)
            XCTAssertFalse(app.tables.cells["annual.send"].exists)
        }
        capture(app,name:prefix+"-end")
    }

    func test64SongPicker() {
        let app = launch(page: "songpicker", seeded: true)
        waitFor(app, textContaining(app, "这一天的歌"), name: "64-song-picker", timeout: 60)
        capture(app, name: "64-song-picker-recent")
    }

    func test65SongPickerDark() {
        let app = launch(page: "songpicker", seeded: true, dark: true)
        waitFor(app, textContaining(app, "这一天的歌"), name: "65-song-picker-dark", timeout: 60)
        capture(app, name: "65-song-picker-dark-recent")
    }

    // Real app-hosted editor row and AVPlayer, synthetic local silent PCM only.
    // The seed never reads user data or contacts a music provider.
    func testEditorSongPreviewGeometryAndActualPlayerLifecycle() {
        let app = launch(page: "composer", seeded: true, language: "en",
                         extraArgs: ["-BearySongPreviewProbe"])
        let player = app.buttons["beary.songProbe.play"]
        let selection = app.buttons["beary.songProbe.select"]
        let geometry = app.staticTexts["beary.songProbe.geometry"]
        let terminal = app.staticTexts["beary.songProbe.terminal"]
        waitFor(app, geometry, name: "song-preview-geometry")
        for width in ["320:", "393:", "600:"] { XCTAssertTrue(geometry.label.contains(width), geometry.label) }
        waitForHittable(app, selection, name: "song-preview-selection")
        waitForHittable(app, player, name: "song-preview-player")
        XCTAssertGreaterThanOrEqual(selection.frame.width, 44)
        XCTAssertGreaterThanOrEqual(selection.frame.height, 44)
        XCTAssertGreaterThanOrEqual(player.frame.width, 44)
        XCTAssertGreaterThanOrEqual(player.frame.height, 44)
        XCTAssertLessThanOrEqual(selection.frame.maxX, player.frame.minX)
        selection.tap()
        waitFor(app, app.buttons["Change song"], name: "song-preview-original-change")
        XCTAssertTrue(app.buttons["Delete"].exists)
        app.buttons["Cancel"].tap()
        waitForHittable(app, player, name: "song-preview-back-from-menu")
        func progress() -> Int? { (player.value as? String).flatMap { Int($0.filter { $0.isNumber }) } }
        func wait(_ name: String, seconds: TimeInterval = 12, _ condition: () -> Bool) {
            let limit = Date().addingTimeInterval(seconds)
            while Date() < limit {
                if condition() { return }
                Thread.sleep(forTimeInterval: 0.2)
            }
            diagnose(app, name: name)
            XCTFail(name)
        }
        player.tap()
        wait("song-preview-start") { player.label.hasPrefix("Pause") && (progress() ?? 0) > 0 }
        player.tap()
        wait("song-preview-pause") { player.label.hasPrefix("Play") && progress() != nil }
        let frozen = progress()
        Thread.sleep(forTimeInterval: 1.2)
        XCTAssertEqual(progress(), frozen, "actual AVPlayer time must stop while paused")
        player.tap()
        wait("song-preview-resume") { player.label.hasPrefix("Pause") && (progress() ?? 0) > (frozen ?? 0) }
        app.buttons["beary.songProbe.B"].tap()
        wait("song-preview-rebind") { player.label.hasPrefix("Play") && player.label.contains("Probe B") && progress() == nil }
        player.tap()
        wait("song-preview-B-start") { player.label.hasPrefix("Pause") && (progress() ?? 0) > 0 }
        // Same song ID, different source and owner, old terminal must not
        // clear new playback even past the old clip's full eight seconds.
        app.buttons["beary.songProbe.A"].tap()
        player.tap()
        wait("song-preview-A-new-start") { player.label.hasPrefix("Pause") && (progress() ?? 0) > 0 }
        Thread.sleep(forTimeInterval: 9)
        XCTAssertTrue(player.label.hasPrefix("Pause"))
        XCTAssertNotNil(progress())
        XCTAssertEqual(terminal.value as? String, "none")
        app.buttons["beary.songProbe.cancel"].tap()
        wait("song-preview-cancel") { player.label.hasPrefix("Play") && progress() == nil }
        app.buttons["beary.songProbe.B"].tap()
        player.tap()
        wait("song-preview-B-actual-end", seconds: 18) {
            terminal.value as? String == "end" && player.label.hasPrefix("Play") && progress() == nil
        }
        app.buttons["beary.songProbe.bad"].tap()
        player.tap()
        wait("song-preview-actual-failure") {
            (terminal.value as? String)?.contains("failed") == true && player.label.hasPrefix("Play") && progress() == nil
        }
        app.buttons["beary.songProbe.none"].tap()
        wait("song-preview-unavailable") { !player.isEnabled && progress() == nil }
        app.buttons["beary.songProbe.A"].tap()
        player.tap()
        wait("song-preview-background-start") { player.label.hasPrefix("Pause") && (progress() ?? 0) > 0 }
        XCUIDevice.shared.press(.home)
        app.activate()
        wait("song-preview-background-revocation") { player.label.hasPrefix("Play") && progress() == nil }
    }

    func testEditorSongPreviewAXGeometryWithoutAudio() {
        let app = launch(page: "composer", seeded: true, language: "en", dark: true, ax3: true,
                         extraArgs: ["-BearySongPreviewProbe"])
        let geometry = app.staticTexts["beary.songProbe.geometry"]
        waitFor(app, geometry, name: "song-preview-AX-geometry")
        for width in ["320:", "393:", "600:"] { XCTAssertTrue(geometry.label.contains(width), geometry.label) }
        let selection = app.buttons["beary.songProbe.select"]
        let player = app.buttons["beary.songProbe.play"]
        waitFor(app, selection, name: "song-preview-AX-selection")
        waitFor(app, player, name: "song-preview-AX-player")
        XCTAssertGreaterThanOrEqual(selection.frame.width, 44)
        XCTAssertGreaterThanOrEqual(player.frame.width, 44)
        XCTAssertGreaterThanOrEqual(player.frame.height, 44)
        XCTAssertLessThanOrEqual(selection.frame.maxX, player.frame.minX)
        app.buttons["beary.songProbe.none"].tap()
        XCTAssertFalse(player.isEnabled)
    }

    func test66SettingsSync() {
        let app = launch(page: "settingsSync", seeded: true)
        waitFor(app, textContaining(app, "删除数据"), name: "66-settings-sync", timeout: 60)
        capture(app, name: "66-settings-sync")
    }

    func test67SettingsSyncDeleteData() {
        let app = launch(page: "settingsSyncDeleteData", seeded: true)
        waitFor(app, textContaining(app, "仅删本机"), name: "67-settings-sync-delete-data", timeout: 60)
        capture(app, name: "67-settings-sync-delete-data")
    }

    private func captureImmediate(_ app: XCUIApplication, name: String) {
        let shot = app.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = ProcessInfo.processInfo.environment["SCREENSHOT_OUTPUT_DIR"] {
            let dirURL = URL(fileURLWithPath: dir)
            try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
            try? shot.pngRepresentation.write(to: dirURL.appendingPathComponent(name + ".png"))
        }
    }

    /// 失联诊断：应用已退出（state=notRunning）时，XCUIScreen 截全屏
    /// （不依赖应用进程），把退出时间＋最后一次心跳附进 xcresult。
    /// diagnose() 此时跑不了（它要查应用层级），不要调它。
    private func deathDiagnose(_ app: XCUIApplication, start: Date, lastHeartbeat: String, name: String) {
        let shot = XCUIScreen.main.screenshot()
        let shotAttachment = XCTAttachment(screenshot: shot)
        shotAttachment.name = name + "-death"
        shotAttachment.lifetime = .keepAlways
        add(shotAttachment)
        let note = "app exited at t=\(String(format: "%.1f", Date().timeIntervalSince(start)))s\nlastHeartbeat: \(lastHeartbeat)\napp.state: \(app.state.rawValue)"
        let textAttachment = XCTAttachment(string: note)
        textAttachment.name = name + "-death-note"
        textAttachment.lifetime = .keepAlways
        add(textAttachment)
        print("[ScreenshotTests] \(name) APP EXITED at t=\(String(format: "%.1f", Date().timeIntervalSince(start)))s lastHeartbeat=\(lastHeartbeat)")
    }
}

extension BearyScreenshotTests {
    /// Offline seed only. The probe marks actual animation endpoints, never a button tap.
    func testDetailEditPaperCommitAndDiscard() throws {
        try exerciseDetailEditPaper(interrupt: false)
    }

    func testDetailEditPaperForegroundBeforeSave() throws {
        try exerciseDetailEditPaper(interrupt: true)
    }

    #if targetEnvironment(simulator)
    private func paperFault(_ argument: String) throws -> XCUIApplication {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .phone || UIAccessibility.isReduceMotionEnabled
                      || UIAccessibility.isVoiceOverRunning, "Requires an iPhone with motion enabled")
        let app = launch(page: "timeline", seeded: true, extraArgs: ["-BearyDetailPaperProbe", argument])
        let row = textContaining(app, "截图测试·时间线")
        waitForHittable(app, row, name: "fault-row", timeout: 60)
        row.tap()
        let more = app.buttons["更多操作"]
        waitForHittable(app, more, name: "fault-more", timeout: 30)
        more.tap()
        let edit = app.buttons["编辑内容"]
        waitForHittable(app, edit, name: "fault-edit", timeout: 30)
        edit.tap()
        return app
    }

    func testDetailPaperCloudOnlyAndNonTextStayNative() throws {
        for argument in ["-PaperCloudOnly", "-PaperRowOnly", "-PaperSidecar", "-PaperLegacyVoice", "-PaperUnknownVoice"] {
            let app = try paperFault(argument)
            let body = app.textViews["paper.native"]
            waitForHittable(app, body, name: "native" + argument, timeout: 30)
            XCTAssertTrue((body.value as? String)?.contains("截图测试") == true, argument)
            XCTAssertFalse(app.textViews["paper.editor"].exists, argument)
            body.tap()
            body.typeText("73192")
            app.buttons["返回"].tap()
            let discard = app.buttons["丢弃修改"]
            waitForHittable(app, discard, name: "native-dirty" + argument, timeout: 30)
            discard.tap()
            waitForHittable(app, textContaining(app, "截图测试·时间线"), name: "native-return" + argument, timeout: 30)
            XCTAssertFalse(body.exists, argument)
            XCTAssertFalse(textContaining(app, "73192").exists, argument)
            app.terminate()
        }
    }

    func testDetailPaperLateCloudEpochCannotClaimEndpointOrRetireEditor() throws {
        let app = try paperFault("-PaperLateCloud")
        let body = app.textViews["paper.expired"]
        waitForHittable(app, body, name: "paper-expired", timeout: 30)
        XCTAssertFalse(app.textViews["paper.editor"].exists)
        XCTAssertFalse(app.textViews["paper.withdrawn"].exists)
        body.tap()
        body.typeText("82931")
        XCTAssertTrue((body.value as? String)?.contains("82931") == true)
        app.buttons["返回"].tap()
        let discard = app.buttons["丢弃修改"]
        waitForHittable(app, discard, name: "expired-dirty", timeout: 30)
        discard.tap()
        waitForHittable(app, app.buttons["paper.rechecked"], name: "expired-detail", timeout: 30)
        XCTAssertFalse(textContaining(app, "82931").exists)
        XCTAssertFalse(app.buttons["paper.saved"].exists)
    }

    func testDetailPaperRecoverySurvivesUnrelatedPublication() throws {
        let app = try paperFault("-PaperRecovery")
        let restore = app.buttons["恢复"]
        waitForHittable(app, restore, name: "paper-receipt", timeout: 30)
        restore.tap()
        let body = app.textViews["paper.editor"]
        waitForHittable(app, body, name: "paper-recovered", timeout: 30)
        let restored = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", "62431"), object: body)
        wait(for: [restored], timeout: 10)
        body.tap()
        body.typeText("72964")
        let dirty = try XCTUnwrap(body.value as? String)
        XCTAssertTrue(dirty.contains("72964"))
        app.buttons["返回"].tap()
        let discard = app.buttons["丢弃修改"]
        waitForHittable(app, discard, name: "paper-still-dirty", timeout: 30)
        discard.tap()
        waitForHittable(app, app.buttons["更多操作"], name: "paper-restored-detail", timeout: 30)
        XCTAssertFalse(textContaining(app, "72964").exists)
    }

    func testDetailPaperTimedOutReplyCannotCloseRetriedDetail() throws {
        let app = try paperFault("-PaperTimeout")
        let retry = app.buttons["重试"]
        waitForHittable(app, retry, name: "paper-timeout", timeout: 30)
        XCTAssertFalse(textContaining(app, "截图测试·时间线").exists)
        XCTAssertFalse(app.buttons["更多操作"].exists)
        retry.tap()
        let more = app.buttons["更多操作"]
        waitForHittable(app, more, name: "paper-retry", timeout: 30)
        XCTAssertFalse(app.buttons["保存"].waitForExistence(timeout: 1))
        XCTAssertTrue(more.isHittable)
        more.tap()
        app.buttons["编辑内容"].tap()
        waitForHittable(app, app.textViews["paper.editor"], name: "paper-next-tap", timeout: 30)
    }

    func testDetailPaperMountedClearUsesDocumentRetirement() throws {
        let app = try paperFault("-PaperMountedClear")
        let retired = app.descendants(matching: .any)["paper.retired"]
        waitFor(app, retired, name: "paper-retired", timeout: 30)
        waitForHittable(app, textContaining(app, "截图测试·时间线"), name: "paper-cleared", timeout: 30)
        XCTAssertFalse(app.buttons["保存"].exists)
    }

    func testDetailPaperStaleOwnerAndCompletedClearCannotReopen() throws {
        for argument in ["-PaperOwnerABA", "-PaperClear"] {
            let app = try paperFault(argument)
            let row = textContaining(app, "截图测试·时间线")
            waitForHittable(app, row, name: "paper-rejected", timeout: 30)
            XCTAssertFalse(app.buttons["保存"].waitForExistence(timeout: 2))
            XCTAssertFalse(app.textViews["paper.editor"].exists)
            // It must actually be the list again. An old detail or an editor cannot open this row.
            row.tap()
            waitForHittable(app, app.buttons["更多操作"], name: "paper-fresh-detail", timeout: 30)
            app.terminate()
        }
    }
    #endif

    private func exerciseDetailEditPaper(interrupt: Bool) throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .phone || UIAccessibility.isReduceMotionEnabled
                      || UIAccessibility.isVoiceOverRunning, "Requires an iPhone with motion enabled")
        let app = launch(page: "timeline", seeded: true, extraArgs: ["-BearyDetailPaperProbe"])
        func tap(_ target: XCUIElement, _ name: String) {
            waitForHittable(app, target, name: name, timeout: 30)
            target.tap()
        }
        let row = textContaining(app, "截图测试·时间线")
        waitFor(app, row, name: "paper-row", timeout: 60)
        row.tap()
        let more = app.buttons.matching(NSPredicate(format: "label == %@", "更多操作")).firstMatch
        let body = app.textViews["paper.editor"]
        func edit() {
            tap(more, "paper-detail")
            tap(app.buttons["编辑内容"], "paper-edit")
            waitForHittable(app, body, name: "paper-editor", timeout: 30)
        }
        edit()
        XCTAssertTrue((body.value as? String)?.contains("截图测试") == true)
        body.tap()
        body.typeText("71625")
        let accepted = try XCTUnwrap(body.value as? String)
        XCTAssertTrue(accepted.contains("71625"))
        if interrupt {
            XCUIDevice.shared.press(.home)
            XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10)
                          || app.state == .runningBackgroundSuspended)
            app.activate()
            let protected = app.textViews["paper.withdrawn"]
            waitForHittable(app, protected, name: "paper-foreground", timeout: 30)
            XCTAssertEqual(protected.value as? String, accepted)
            XCTAssertFalse(body.exists)
        }
        let save = app.buttons["保存"]
        tap(save, "paper-save")
        let saved = app.buttons["paper.saved"]
        if interrupt {
            waitFor(app, textContaining(app, "71625"), name: "paper-interrupted-list", timeout: 60)
            XCTAssertFalse(save.exists)
            XCTAssertFalse(saved.exists)
            XCTAssertFalse(app.textViews["paper.withdrawn"].exists)
            return
        }
        waitForHittable(app, saved, name: "paper-return", timeout: 60)
        XCTAssertFalse(save.exists)
        XCTAssertEqual(saved.exists, !interrupt)
        XCTAssertTrue(app.descendants(matching: .any).matching(
            NSPredicate(format: "value == %@ OR label == %@", accepted, accepted)).firstMatch.exists)
        captureImmediate(app, name: "paper-committed-detail")

        edit()
        XCTAssertEqual(body.value as? String, accepted)
        body.tap()
        body.typeText("92834")
        tap(app.buttons["返回"], "paper-cancel")
        tap(app.buttons["丢弃修改"], "paper-discard")
        waitForHittable(app, saved, name: "paper-original", timeout: 30)
        edit()
        let value = try XCTUnwrap(body.value as? String)
        XCTAssertEqual(value, accepted)
        XCTAssertFalse(value.contains("92834"))
        tap(app.buttons["返回"], "paper-clean-cancel")
        waitForHittable(app, saved, name: "paper-clean-return", timeout: 30)
        tap(app.buttons["返回"], "paper-close-detail")
        waitFor(app, textContaining(app, "71625"), name: "paper-list", timeout: 30)
    }

    /// Manual visual evidence only. Capture real navigation, not deep-linked page mocks.

    private func parity161Device() throws {
        #if targetEnvironment(simulator)
        let env = ProcessInfo.processInfo.environment
        guard let device = env["BEARY_PARITY_DEVICE"] else { throw XCTSkip("Manual capture only") }
        guard UUID(uuidString: device) != nil, device.uppercased() == env["SIMULATOR_UDID"]?.uppercased() else {
            throw NSError(domain: "Parity161: dedicated simulator required", code: 1)
        }
        #else
        throw XCTSkip("Simulator only")
        #endif
    }

    private func parity161Start(_ segment: String) throws {
        let tmp = FileManager.default.temporaryDirectory
        let url = { (name: String) in tmp.appendingPathComponent("parity161-\(segment)-\(name)") }
        try Data().write(to: url("start"))
        let deadline = Date().addingTimeInterval(15)
        while !FileManager.default.fileExists(atPath: url("ready").path) && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.1)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: url("ready").path), "No recorder")
    }

    private func parity161Stop(_ segment: String) throws {
        try Data().write(to: FileManager.default.temporaryDirectory.appendingPathComponent("parity161-\(segment)-stop"))
    }

    private func parity161Shot(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "parity161-" + name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func parity161Tap(_ app: XCUIApplication, _ item: XCUIElement, _ name: String, timeout: TimeInterval = 12) {
        waitForHittable(app, item, name: name, timeout: timeout)
        item.tap()
    }

    private func parity161Diary() throws -> (XCUIApplication, XCUIElement) {
        try parity161Device()
        let app = launch(page: "timeline", seeded: true, extraArgs: ["-BearyPile3", "-BearyParity161"])
        let tab = app.tabBars.firstMatch.buttons["时间线"]
        waitForHittable(app, tab, name: "diary-tab", timeout: 50)
        if !tab.isSelected { parity161Tap(app, tab, "select-diary") }
        let row = app.descendants(matching: .any).matching(
            NSPredicate(format: "(elementType == %@ OR elementType == %@) AND label CONTAINS %@",
                        NSNumber(value: XCUIElement.ElementType.button.rawValue),
                        NSNumber(value: XCUIElement.ElementType.staticText.rawValue), "Paper fixture 0")
        ).firstMatch
        waitForHittable(app, row, name: "diary", timeout: 30)
        XCTAssertTrue(tab.isSelected)
        return (app, row)
    }

    func testParity161Navigation() throws {
        let (app, row) = try parity161Diary()
        let tabs = app.tabBars.firstMatch.buttons
        let timeline = tabs["时间线"], today = tabs["今天"], review = tabs["回顾"]
        let profile = app.buttons["设置"].firstMatch
        let week = app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@ OR label CONTAINS %@", "近七天", "近七日")
        ).firstMatch
        func tab(_ target: XCUIElement, _ content: XCUIElement, _ name: String) {
            parity161Tap(app, target, name)
            XCTAssertTrue(content.waitForExistence(timeout: 12), "Missing \(name) content")
            Thread.sleep(forTimeInterval: 0.8)
            XCTAssertTrue(target.isSelected && content.exists && content.frame.intersects(app.frame))
            parity161Shot(app, name)
        }
        parity161Shot(app, "diary")
        try parity161Start("navigation")
        tab(today, profile, "today")
        tab(review, week, "review")
        tab(timeline, row, "diary-return")
        tab(review, week, "review-return")
        tab(today, profile, "today-return")
        tab(timeline, row, "diary-final")
        try parity161Stop("navigation")
    }

    func testParity161Detail() throws {
        let (app, row) = try parity161Diary()
        try parity161Start("detail")
        parity161Tap(app, row, "open-card")
        waitForHittable(app, app.buttons["更多操作"], name: "detail")
        XCTAssertTrue(app.buttons["返回"].isHittable)
        parity161Shot(app, "detail")
        parity161Tap(app, app.buttons["返回"], "close-detail")
        waitForHittable(app, row, name: "restored")
        parity161Shot(app, "detail-return")
        try parity161Stop("detail")
    }

    private func verifyPaperTools(_ app: XCUIApplication) {
        let buttons = ["batch.count", "batch.move", "batch.bookmark", "batch.more", "batch.delete"]
            .map { app.buttons[$0] }
        for control in buttons {
            XCTAssertTrue(control.waitForExistence(timeout: 3))
            XCTAssertTrue(control.isHittable)
        }
        for (a, b) in zip(buttons, buttons.dropFirst()) {
            XCTAssertLessThan(a.frame.midX, b.frame.midX)
            XCTAssertFalse(a.frame.intersects(b.frame))
        }
        for key in ["batch.tag", "batch.pin", "batch.vault"] {
            XCTAssertFalse(app.buttons[key].exists)
        }
    }

    // Manual, disposable simulator only. The external recorder covers this
    // test continuously; screenshots cannot establish follow-through.
    func testParity161PaperArrival() throws {
        try parity161Device()
        let app = launch(page: "timeline", seeded: true,
                         extraArgs: ["-BearyPile32", "-BearyParity161", "-BearyPileToday", "-BearyArrivalProbe"])
        let tab = app.tabBars.firstMatch.buttons["今天"]
        waitForHittable(app, tab, name: "arrival-tab", timeout: 30)
        if !tab.isSelected { parity161Tap(app, tab, "arrival-today") }
        XCTAssertTrue(tab.isSelected)
        let row = app.descendants(matching: .any).matching(
            NSPredicate(format: "(elementType == %@ OR elementType == %@) AND label CONTAINS %@",
                        NSNumber(value: XCUIElement.ElementType.button.rawValue),
                        NSNumber(value: XCUIElement.ElementType.staticText.rawValue), "Paper fixture")
        ).firstMatch
        waitForHittable(app, row, name: "arrival-first", timeout: 30)
        let low = app.coordinate(withNormalizedOffset: CGVector(dx: 0.53, dy: 0.76))
        let high = app.coordinate(withNormalizedOffset: CGVector(dx: 0.53, dy: 0.31))
        let firstY = row.frame.midY
        let firstLabel = row.label
        low.press(forDuration: 0.06, thenDragTo: high, withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertTrue(!row.exists || row.label != firstLabel || abs(row.frame.midY - firstY) > 30,
                      "The first slow drag did not move the papers")
        low.press(forDuration: 0.06, thenDragTo: high, withVelocity: .slow, thenHoldForDuration: 0.2)
        high.press(forDuration: 0.06, thenDragTo: low, withVelocity: .slow, thenHoldForDuration: 0.2)
        app.swipeUp(velocity: .fast)
        XCTAssertTrue(tab.isSelected)
        XCTAssertFalse(app.buttons["batch.count"].exists)
    }

    func testParity161Batch() throws {
        try parity161Device()
        for today in [false, true] {
            for (n, size) in [(3, "three"), (8, "eight"), (32, "many")] {
                let key = (today ? "today-" : "diary-") + size
                let args = ["-BearyPile\(n)", "-BearyParity161"] + (today ? ["-BearyPileToday"] : [])
                let app = launch(page: "timeline", seeded: true, extraArgs: args)
                let tab = app.tabBars.firstMatch.buttons[today ? "今天" : "时间线"]
                waitForHittable(app, tab, name: key, timeout: 30)
                if !tab.isSelected { parity161Tap(app, tab, key) }
                XCTAssertTrue(tab.isSelected)
                let row = app.descendants(matching: .any).matching(
                    NSPredicate(format: "(elementType == %@ OR elementType == %@) AND label CONTAINS %@",
                                NSNumber(value: XCUIElement.ElementType.button.rawValue),
                                NSNumber(value: XCUIElement.ElementType.staticText.rawValue), "Paper fixture")
                ).firstMatch
                waitForHittable(app, row, name: key)
                let initial = !today && n == 3
                if initial { try parity161Start("batch") }
                choosePaperSelection(app, row: row)
                let count = app.buttons["batch.count"]
                XCTAssertTrue(count.waitForExistence(timeout: 8))
                XCTAssertEqual(count.label.filter { $0.isNumber }, "1")
                if initial { parity161Shot(app, "batch-single") }
                parity161Tap(app, app.buttons["batch.all"], "all")
                XCTAssertEqual(count.label.filter { $0.isNumber }, String(n))
                verifyPaperTools(app)
                let face = app.descendants(matching: .any)["paper.open"].firstMatch
                XCTAssertTrue(face.waitForExistence(timeout: 4))
                if initial { parity161Shot(app, "batch") }
                parity161Shot(app, key + "-stack")
                if n == 8 {
                    let covered = app.descendants(matching: .any).matching(identifier: "paper.covered").firstMatch
                    let target = covered.label
                    paperPoint(covered).tap()
                    XCTAssertEqual(face.label, target)
                    parity161Shot(app, key + "-open")
                }
                let before = face.label
                parity161Tap(app, count, "fold")
                XCTAssertTrue(app.descendants(matching: .any)["paper.folded"].waitForExistence(timeout: 4))
                parity161Shot(app, key + "-folded")
                parity161Tap(app, count, "unfold")
                XCTAssertTrue(face.waitForExistence(timeout: 4))
                XCTAssertEqual(face.label, before)
                paperPoint(face, x: 27).tap()
                XCTAssertEqual(count.label.filter { $0.isNumber }, String(n - 1))
                parity161Shot(app, key + "-deselect")
                parity161Tap(app, app.buttons["batch.done"], "cancel")
                XCTAssertFalse(count.exists)
                XCTAssertTrue(tab.waitForExistence(timeout: 5))
                XCTAssertTrue(tab.isSelected)
                if initial {
                    waitForHittable(app, row, name: "batch-return")
                    parity161Shot(app, "batch-return")
                }
                if today && n == 32 { try parity161Stop("batch") }
                app.terminate()
            }
        }
    }

    func testParity161Settings() throws {
        try parity161Device()
        // Script creates a separate clean device for this unseeded local identity.
        let app = launch(page: "timeline", seeded: false)
        let today = app.tabBars.firstMatch.buttons["今天"]
        waitForHittable(app, today, name: "today-tab", timeout: 50)
        if !today.isSelected { parity161Tap(app, today, "today-tab") }
        let profile = app.buttons["设置"].firstMatch
        waitForHittable(app, profile, name: "profile", timeout: 25)
        parity161Shot(app, "today-settings")
        try parity161Start("settings")
        parity161Tap(app, profile, "settings")
        let identity = app.buttons["settings.identity"]
        waitForHittable(app, identity, name: "identity")
        parity161Shot(app, "settings")
        parity161Tap(app, identity, "edit-avatar")
        waitForHittable(app, app.buttons["settings.avatar.0"], name: "avatar")
        let back = app.buttons["settings.identity.back"]
        XCTAssertTrue(back.exists)
        parity161Shot(app, "avatar")
        parity161Tap(app, back, "avatar-return")
        waitForHittable(app, identity, name: "settings-return")
        parity161Shot(app, "avatar-return")
        try parity161Stop("settings")
    }
}
