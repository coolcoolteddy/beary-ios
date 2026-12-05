import XCTest

/// 截图测试（Li 2026-11-30 点头：CI 加截图测试，合入前先过一遍图）。
///
/// 跑模拟器，依次打开全部页面并截图（r6：Li 2026-12-04 15:49 追加——
/// 不只 7 个主页面，所有页都截；共 46 张：01–07 主页面、08–46 其余页）。
/// 数据来自 App 侧种子（-BearyScreenshotSeed），全程离线、不碰后端、
/// 截图写 PNG 到 SCREENSHOT_OUTPUT_DIR（best-effort：UI 测试跑在模拟器内
/// 进程里，宿主机路径／环境变量透不进来，基本写不出去）并以 XCTAttachment
/// 附在 xcresult 里；CI 产物真正靠 workflow 里 `xcrun xcresulttool export
/// attachments` 从 xcresult 导出（见 ios.yml）。任一页规定时间内没渲染出种子
/// 内容即失败，卡住 PR。
final class BearyScreenshotTests: XCTestCase {

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    // MARK: - 启动与截图

    private func launch(page: String, seeded: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        var args = [
            "-BearyScreenshotPage", page,
            "-AppleLanguages", "(zh-Hans)",
            "-AppleLocale", "zh-Hans",
        ]
        if seeded { args.append("-BearyScreenshotSeed") }
        app.launchArguments = args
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

    // MARK: - 6 个主页面（各 1 张；私信列表＋聊天各 1 张，共 7 张）

    // MARK: - r6 其余页（08–46；各 1 张；新页一律等标题／内容文案再截，
    // 离线空态也算页到了——空态本身就是要看的面貌，失败只判页没打开）

    func test08Home() {
        let app = launch(page: "home", seeded: true)
        waitFor(app, textContaining(app, "广场"), name: "08-home", timeout: 60)
        capture(app, name: "08-home")
    }

    func test09Messages() {
        let app = launch(page: "messages", seeded: true)
        waitFor(app, textContaining(app, "消息"), name: "09-messages", timeout: 60)
        capture(app, name: "09-messages")
    }

    func test10Notif() {
        let app = launch(page: "notif", seeded: true)
        waitFor(app, textContaining(app, "互动消息"), name: "10-notif", timeout: 60)
        capture(app, name: "10-notif")
    }

    func test11Friends() {
        let app = launch(page: "friends", seeded: true)
        waitFor(app, textContaining(app, "好友"), name: "11-friends", timeout: 60)
        capture(app, name: "11-friends")
    }

    func test12Search() {
        let app = launch(page: "search", seeded: true)
        waitFor(app, textContaining(app, "搜索"), name: "12-search", timeout: 60)
        capture(app, name: "12-search")
    }

    func test13Settings() {
        let app = launch(page: "settings", seeded: true)
        waitFor(app, textContaining(app, "设置"), name: "13-settings", timeout: 60)
        capture(app, name: "13-settings")
    }

    func test14Plus() {
        let app = launch(page: "plus", seeded: true)
        waitFor(app, textContaining(app, "Plus 会员"), name: "14-plus", timeout: 60)
        capture(app, name: "14-plus")
    }

    func test15Trash() {
        let app = launch(page: "trash", seeded: true)
        waitFor(app, textContaining(app, "回收站"), name: "15-trash", timeout: 60)
        capture(app, name: "15-trash")
    }

    func test16Composer() {
        let app = launch(page: "composer", seeded: true)
        waitFor(app, textContaining(app, "新日记"), name: "16-composer", timeout: 60)
        capture(app, name: "16-composer")
    }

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

    func test19Invite() {
        let app = launch(page: "invite", seeded: true)
        waitFor(app, textContaining(app, "邀请好友"), name: "19-invite", timeout: 60)
        capture(app, name: "19-invite")
    }

    func test20UserProfile() {
        let app = launch(page: "userprofile", seeded: true)
        waitFor(app, textContaining(app, "截图好友"), name: "20-userprofile", timeout: 60)
        capture(app, name: "20-userprofile")
    }

    func test21Onboarding() {
        let app = launch(page: "onboarding", seeded: true)
        waitFor(app, textContaining(app, "在这里写日记"), name: "21-onboarding", timeout: 60)
        capture(app, name: "21-onboarding")
    }

    func test22EmailLogin() {
        // 游客态登录页 → 拖起卡片 → 点「使用邮箱继续」进邮箱登录页。
        let app = launch(page: "login", seeded: false)
        waitFor(app, app.otherElements["screenshot.login"], name: "22-emaillogin", timeout: 60)
        let dragButton = app.buttons["上滑查看登录方式"]
        waitForHittable(app, dragButton, name: "22-emaillogin-drag")
        dragButton.tap()
        let emailButton = app.buttons["使用邮箱继续"]
        waitForHittable(app, emailButton, name: "22-emaillogin")
        emailButton.tap()
        waitFor(app, textContaining(app, "使用邮箱登录"), name: "22-emaillogin", timeout: 60)
        capture(app, name: "22-emaillogin")
    }

    func test23BlindBox() {
        let app = launch(page: "blindbox", seeded: true)
        waitFor(app, textContaining(app, "开盒"), name: "23-blindbox", timeout: 60)
        capture(app, name: "23-blindbox")
    }

    func test24HistoryToday() {
        let app = launch(page: "historytoday", seeded: true)
        waitFor(app, textContaining(app, "历史上的今天"), name: "24-historytoday", timeout: 60)
        capture(app, name: "24-historytoday")
    }

    func test25YearReview() {
        let app = launch(page: "yearreview", seeded: true)
        waitFor(app, textContaining(app, "年度回顾"), name: "25-yearreview", timeout: 60)
        capture(app, name: "25-yearreview")
    }

    func test26Map() {
        let app = launch(page: "map", seeded: true)
        waitFor(app, textContaining(app, "日记地图"), name: "26-map", timeout: 60)
        capture(app, name: "26-map")
    }

    func test27WishWall() {
        let app = launch(page: "wishwall", seeded: true)
        waitFor(app, textContaining(app, "功能许愿墙"), name: "27-wishwall", timeout: 60)
        capture(app, name: "27-wishwall")
    }

    func test28Feedback() {
        let app = launch(page: "feedback", seeded: true)
        waitFor(app, textContaining(app, "撰写反馈邮件"), name: "28-feedback", timeout: 60)
        capture(app, name: "28-feedback")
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

    func test31DmPhotoPicker() {
        let app = launch(page: "dmphotopicker", seeded: true)
        waitFor(app, textContaining(app, "最近"), name: "31-dmphotopicker", timeout: 60)
        // 首次启动会弹相册／相机授权（各一次）：点掉再截，否则截到的是系统弹窗。
        dismissPermissionAlerts(app)
        capture(app, name: "31-dmphotopicker")
    }

    func test32ProfilePhotos() {
        let app = launch(page: "profilephotos", seeded: true)
        waitFor(app, textContaining(app, "照片 · "), name: "32-profilephotos", timeout: 60)
        capture(app, name: "32-profilephotos")
    }

    func test33ProfileSetup() {
        let app = launch(page: "profilesetup", seeded: true)
        waitFor(app, textContaining(app, "完善你的个人资料"), name: "33-profilesetup", timeout: 60)
        capture(app, name: "33-profilesetup")
    }

    func test34Letter() {
        let app = launch(page: "letter", seeded: true)
        waitFor(app, textContaining(app, "截图测试·系统消息"), name: "34-letter", timeout: 60)
        capture(app, name: "34-letter")
    }

    func test35TagPicker() {
        let app = launch(page: "tagpicker", seeded: true)
        waitFor(app, textContaining(app, "标签"), name: "35-tagpicker", timeout: 60)
        capture(app, name: "35-tagpicker")
    }

    func test36DepthBg() {
        let app = launch(page: "depthbg", seeded: true)
        waitFor(app, textContaining(app, "景深背景"), name: "36-depthbg", timeout: 60)
        capture(app, name: "36-depthbg")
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

    func test39SettingsOfflineSave() {
        let app = launch(page: "settingsOfflineSave", seeded: true)
        waitFor(app, textContaining(app, "离线保存"), name: "39-settings-offlinesave", timeout: 60)
        capture(app, name: "39-settings-offlinesave")
    }

    func test40SettingsTheme() {
        let app = launch(page: "settingsTheme", seeded: true)
        waitFor(app, textContaining(app, "主题"), name: "40-settings-theme", timeout: 60)
        capture(app, name: "40-settings-theme")
    }

    func test41SettingsLanguage() {
        let app = launch(page: "settingsLanguage", seeded: true)
        waitFor(app, textContaining(app, "语言"), name: "41-settings-language", timeout: 60)
        capture(app, name: "41-settings-language")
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

    /// 系统授权弹窗（相册／相机）依次点掉：优先点含「允许」的按钮，
    /// 没有时点「好」，再没有点第一个；最多 3 个，超时无弹窗直接返回。
    private func dismissPermissionAlerts(_ app: XCUIApplication) {
        for _ in 0..<3 {
            let alert = app.alerts.firstMatch
            guard alert.waitForExistence(timeout: 3) else { return }
            let allow = alert.buttons.matching(NSPredicate(format: "label CONTAINS %@", "允许")).firstMatch
            if allow.exists {
                allow.tap()
            } else {
                let ok = alert.buttons["好"]
                if ok.exists { ok.tap() } else { alert.buttons.firstMatch.tap() }
            }
            sleep(1)
        }
    }

    func test01Timeline() {
        let app = launch(page: "timeline", seeded: true)
        waitFor(app, textContaining(app, "截图测试·时间线"), name: "01-timeline")
        capture(app, name: "01-timeline")
    }

    func test02Login() {
        // 游客态：不带种子，时间线 tab 应走登录门、弹出欢迎页。
        // screenshot.login 这个 identifier 在闪屏阶段就已存在（欢迎页
        // view 已加载进层级、veil 还盖着），只等它出现会在闪屏阶段误命中；
        // 改等登录页主按钮可点——veil 盖住时按钮点不到，可点即登录页真到了。
        // 欢迎页初始态卡片全盖住登录区（cardLift=0），邮箱按钮被整张卡盖住、
        // 永远点不到；真实流程是点拖钮（「上滑查看登录方式」）把卡片抬起、
        // 露出登录区，再等邮箱按钮可点。
        let app = launch(page: "login", seeded: false)
        waitFor(app, app.otherElements["screenshot.login"], name: "02-login")
        let dragButton = app.buttons["上滑查看登录方式"]
        waitForHittable(app, dragButton, name: "02-login-drag")
        dragButton.tap()
        waitForHittable(app, app.buttons["使用邮箱继续"], name: "02-login")
        capture(app, name: "02-login")
    }

    func test03DmList() {
        let app = launch(page: "dmList", seeded: true)
        waitFor(app, textContaining(app, "截图好友"), name: "03-dm-list")
        capture(app, name: "03-dm-list")
    }

    func test04DmChat() {
        let app = launch(page: "dmChat", seeded: true)
        // 等最后一条（12 条一屏放得下，但末条一定在底栏上方可见；首条若被顶出屏会等不到）。
        waitFor(app, textContaining(app, "截图测试·对3条末"), name: "04-dm-chat")
        capture(app, name: "04-dm-chat")
    }

    func test05Detail() {
        let app = launch(page: "detail", seeded: true)
        waitFor(app, textContaining(app, "截图测试·详情日记"), name: "05-detail")
        capture(app, name: "05-detail")
    }

    func test06Tag() {
        let app = launch(page: "tag", seeded: true)
        waitFor(app, textContaining(app, "截图测试·标签日记"), name: "06-tag")
        capture(app, name: "06-tag")
    }

    func test07Profile() {
        let app = launch(page: "profile", seeded: true)
        // 个人页头（截图用户）由会话直接画，不等快照；只等它会在快照
        // 日记还没贴上时就截图，截到「还没有日记」空态。等一篇种子日记
        // 出现再截：快照贴上即过，快照没贴上 30s 超时失败并出诊断图，
        // 不静默过空页（其余 6 个测试等的都是内容，不是页头）。
        // r19 抓因：不要单次 waitForExistence——Lost connection 时它直接记一次
        // 测试失败，continueAfterFailure=false 时测试当场中止，diagnose()
        // 跑不到，r18 死前 26 秒静默无证据。改心跳轮询：每 2s 记一次应用状态
        // ＋页面标记＋种子诊断行，死前最后一次心跳＋全屏截图一定留下来。
        waitForProfileSeed(app, timeout: 120)
        capture(app, name: "07-profile")
    }

    /// test07 专用等待（心跳轮询＋失联诊断）。
    ///
    /// 注意：不要用 waitForExistence——它在失联时不抛 Swift 错误，而是直接
    /// 记一次测试失败，continueAfterFailure=false 时测试当场中止，诊断跑不到
    /// （r18 就是这么死的）。改用 .exists（安全布尔，不记失败）＋ app.state
    /// 轮询：目标出现即过；app.state 变 notRunning 即应用退出了，走失联诊断
    /// （XCUIScreen 截全屏，不依赖应用进程）＋最后一次心跳附进 xcresult；
    /// 主线程卡住时探针本身会变稀疏／停住——心跳停在哪一刻就是证据，120s
    /// 到时再走 diagnose()＋失败。不再等满 120s 才知道应用死了。
    private func waitForProfileSeed(_ app: XCUIApplication, timeout: TimeInterval = 120) {
        let target = textContaining(app, "截图测试·时间线日记")
        let start = Date()
        var lastHeartbeat = "t=0.0s no-poll-yet"
        var poll = 0
        while Date().timeIntervalSince(start) < timeout {
            poll += 1
            lastHeartbeat = profileHeartbeat(app, target: target, elapsed: Date().timeIntervalSince(start), poll: poll)
            print("[ScreenshotTests] 07-profile heartbeat \(lastHeartbeat)")
            if target.exists { return }
            if app.state == .notRunning {
                deathDiagnose(app, start: start, lastHeartbeat: lastHeartbeat)
                XCTFail("test07 应用在等待种子日记时退出了（state=notRunning）；最后心跳：\(lastHeartbeat)")
                return
            }
            sleep(2)
        }
        diagnose(app, name: "07-profile")
        XCTFail("截图目标未在 \(timeout)s 内出现；最后心跳：\(lastHeartbeat)")
    }

    /// 一次心跳：应用状态＋目标是否存在＋页面标记文案＋种子诊断行。
    /// 只读，不抛错；诊断行读不到时记 unavailable——那本身就是一条证据
    /// （之前几轮层级里从没出现过 seed[，这条路本身待验证）。
    /// 标记文案：header＝个人页头画出来了；empty＝日记 tab 空占位
    /// 「还没有日记」（精确匹配，不含「往年今天还没有日记。」）；
    /// gate＝登录页「使用邮箱继续」（走到登录门了，会话没立起来）。
    /// 诊断行只在每 5 轮读一次（全树查询贵），心跳行本身每轮都打。
    private func profileHeartbeat(_ app: XCUIApplication, target: XCUIElement, elapsed: TimeInterval, poll: Int) -> String {
        let state: String
        switch app.state {
        case .notRunning: state = "notRunning"
        case .runningBackground: state = "bg"
        case .runningBackgroundSuspended: state = "bgSusp"
        case .runningForeground: state = "fg"
        @unknown default: state = "unknown"
        }
        let header = app.staticTexts["截图用户"].exists
        let empty = app.staticTexts["还没有日记"].exists
        let gate = app.buttons["使用邮箱继续"].exists
        var trace = "unavailable"
        if poll % 5 == 1 {
            let profileQuery = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "profileSeed["))
            if profileQuery.firstMatch.exists {
                trace = profileQuery.firstMatch.identifier
            } else {
                let chromeQuery = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "seed["))
                if chromeQuery.firstMatch.exists {
                    trace = chromeQuery.firstMatch.identifier
                }
            }
            if trace.count > 200 { trace = String(trace.prefix(200)) }
        }
        return "t=\(String(format: "%.0f", elapsed))s poll#\(poll) state=\(state) target=\(target.exists) header=\(header) empty=\(empty) gate=\(gate) trace=\(trace)"
    }

    /// 失联诊断：应用已退出（state=notRunning）时，XCUIScreen 截全屏
    /// （不依赖应用进程），把退出时间＋最后一次心跳附进 xcresult。
    /// diagnose() 此时跑不了（它要查应用层级），不要调它。
    private func deathDiagnose(_ app: XCUIApplication, start: Date, lastHeartbeat: String) {
        let shot = XCUIScreen.main.screenshot()
        let shotAttachment = XCTAttachment(screenshot: shot)
        shotAttachment.name = "07-profile-death"
        shotAttachment.lifetime = .keepAlways
        add(shotAttachment)
        let note = "app exited at t=\(String(format: "%.1f", Date().timeIntervalSince(start)))s\nlastHeartbeat: \(lastHeartbeat)\napp.state: \(app.state.rawValue)"
        let textAttachment = XCTAttachment(string: note)
        textAttachment.name = "07-profile-death-note"
        textAttachment.lifetime = .keepAlways
        add(textAttachment)
        print("[ScreenshotTests] 07-profile APP EXITED at t=\(String(format: "%.1f", Date().timeIntervalSince(start)))s lastHeartbeat=\(lastHeartbeat)")
    }
}
