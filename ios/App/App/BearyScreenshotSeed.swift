import Foundation
import UIKit

/// 截图测试种子（Li 2026-11-30 点头：CI 加截图测试，合入前先过一遍图）。
///
/// 只在启动参数带 `-BearyScreenshotPage <页>` 时生效；正常启动（无参数）
/// 下 `applyIfNeeded` 直接返回，生产行为一字不动。
///
/// 种子账号是本地假账号（id 90001），不走 demo 账号、不碰真实登录、不发
/// 任何网络请求：网络模拟切 `.offline`，全部页面只读本地种子缓存。
/// 每个 UI 测试启动一次 App 进程，种子每次重写（幂等）。
enum BearyScreenshotPage: String {
    case timeline
    case login
    case dmList
    case dmChat
    case detail
    case tag
    case profile
    // r6：Li 2026-12-04 15:49 追加——所有页都截。新增页按页名排。
    case home
    case messages
    case notif
    case friends
    case search
    case settings
    case plus
    case trash
    case composer
    case draftbox
    case editprofile
    case invite
    case userprofile
    case onboarding
    case blindbox
    case historytoday
    case yearreview
    case map
    case wishwall
    case feedback
    case plusbenefits
    case snapshotlist
    case dmphotopicker
    case profilephotos
    case profilesetup
    case letter
    case tagpicker
    case depthbg
    case devmode
    case settingsDevices
    case settingsOfflineSave
    case settingsTheme
    case settingsLanguage
    case settingsStorage
    case settingsDataUsage
    case settingsPrivacy
    case settingsSecurity
    case settingsNotif
}

enum BearyScreenshotSeed {
    static let seedUserId = 90001
    static let seedToken = "screenshot-seed-token"
    static let peerUserId = 90002
    static let tagName = "日常"

    static var requestedPage: BearyScreenshotPage? {
        let args = ProcessInfo.processInfo.arguments
        guard let idx = args.firstIndex(of: "-BearyScreenshotPage"), idx + 1 < args.count else { return nil }
        return BearyScreenshotPage(rawValue: args[idx + 1])
    }

    static var isSeedEnabled: Bool {
        ProcessInfo.processInfo.arguments.contains("-BearyScreenshotSeed")
    }

    /// 诊断：种子准备的结果（save／restore／currentUser），applyIfNeeded 时
    /// 写到 chrome 根 view 的 accessibilityIdentifier 上，测试失败时的层级
    /// 里能直接看到会话到底立没立起来（NSLog 进模拟器日志、CI 读不到）。
    static var seedDiagnosis = "not-run"

    /// 个人页快照诊断（test07 抓因用）：profileVC 在每次 load／apply 快照时
    /// 把结果写进这里，并同步到个人页根 view 的 accessibilityIdentifier 上，
    /// 测试的心跳轮询从层级里读。NSLog 进模拟器日志、CI 读不到，所以不用它；
    /// chrome 根 view 的 identifier 之前几轮层级里从没出现过 seed[，那条路
    /// 不可靠，才改写个人页根 view（它是容器，层级里一定出现）。
    static var profileSnapshotTrace = "not-run"

    /// 种子准备（SceneDelegate.willConnectTo 里、建窗之前调；见该处注释）：
    /// 离线＋引导已看＋种子会话，必须在容器 viewDidLoad 之前立起来——
    /// 容器 viewDidLoad 里各页已做一次首载（读 currentUser／confirmedBucket
    /// 定桶），种子晚到一步，首载就按游客／旧号走了，之后 /me 成功也不重载
    /// 它们（私信列表快照只在 viewDidLoad 读一次、私信聊天 init 即定
    /// storeAccountId、个人页快照同理）。本函数不碰 chrome、不导航。
    static func prepareIfNeeded() {
        guard requestedPage != nil else { return }
        // 离线模拟：/me、列表、历史等全部请求直接失败、不发包；各页只读种子缓存。
        BearyDevPreviewState.networkSimulation = .offline
        // 首次启动引导页不再挡路（种子态默认已看过）。
        UserDefaults.standard.set(true, forKey: BearyOnboardingViewController.seenKey)
        if isSeedEnabled {
            seedAll()
            // 会话必须在建窗前立起来：容器 viewDidLoad 里各页已做一次首载
            // （读 currentUser／confirmedBucket 定桶），种子晚到一步首载
            // 就按游客走了，事后 /me 补调又时灵时不灵。保管库在 CI 模拟器
            // 里写不进盘（save=false），restore 立不起来；改走罐头 /me——
            // perform 离线分支同步回 200，但 fetchMe 回包经 main.async 才
            // 写 currentUser，所以这里转几圈 runloop 等它落定（上限 2 秒），
            // 建窗时 currentUser 已是 90001，首载直接读种子桶。
            // 只在种子模式做，生产不动；罐头没生效时等满 2 秒照常继续，
            // 不比原来更差（导航前还有一次 refreshMe 兜底）。
            SessionManager.shared.refreshMe { _ in }
            let deadline = Date().addingTimeInterval(2.0)
            while SessionManager.shared.currentUser == nil && Date() < deadline {
                RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05))
            }
            seedDiagnosis += " prepareMe=\(SessionManager.shared.currentUser?.id ?? -1)"
            NSLog("[ScreenshotSeed] prepareMe currentUser=\(SessionManager.shared.currentUser?.id ?? -1)")
        } else {
            clearSeedSession()
        }
    }

    /// SceneDelegate.willConnectTo 里调用（根容器建好后、首帧刷新前）：只负责
    /// 导航到目标页；种子数据与会话已由 prepareIfNeeded 在建窗前备好。
    static func applyIfNeeded(chrome: BearyChromeViewController) {
        guard let page = requestedPage else { return }
        // 种子写盘是异步串行队列：留 1.5 秒让写盘落定，再导航；各页读缓存
        // 时写操作已入队在前，同队列 FIFO 保证读到种子。
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak chrome] in
            guard let chrome = chrome else { return }
            let navigate = {
                // 导航前重写私信种子（幂等）：prepare 时的写盘若因时序丢了，
                // 这里在会话立起后、列表首载前再写一次，同队列 FIFO 保证
                // 列表读到最新；再把诊断（含本地会话数、缓存文件落盘）写进
                // identifier，测试失败时的无障碍层级里能直接看到（NSLog 进
                // 模拟器日志、CI 读不到）。
                if isSeedEnabled {
                    seedDMData()
                    // 种子写盘是异步串行队列，CI 模拟器上 1.5 秒未必落盘
                    // （第 7 轮 test01 里 tlCache/dmCache 全是 missing，
                    // r16 里 10 秒等待后仍是 missing）；等三个快照文件都
                    // 落盘再导航（上限 60 秒），否则首载读到空快照、走网络
                    // 失败、列表一直空。个人页文件先前没在等——它的首载在
                    // 建窗时就读过了，导航前不等它，个人页永远空。
                    waitForCacheFiles(timeout: 60)
                    let dmLocal = BearyDMStore.localConversations(accountId: seedUserId).count
                    let diagnosis = "seed[\(seedDiagnosis)] navUser=\(SessionManager.shared.currentUser?.id ?? -1) loggedIn=\(SessionManager.shared.isLoggedIn) dmLocal=\(dmLocal) \(cacheFilesDiagnosis()) \(timelineCacheContentDiagnosis())"
                    chrome.view.accessibilityIdentifier = diagnosis
                    // 种子诊断行：导航瞬间会话是否立起来（run 日志里搜 ScreenshotSeed）。
                    NSLog("[ScreenshotSeed] navigate page=\(page.rawValue) \(diagnosis)")
                }
                chrome.screenshotNavigate(to: page, entry: makeDetailEntry(), peer: makePeer(), tag: tagName)
            }
            // 导航前确认会话：prepare 的保管库恢复在模拟器冷启动时偶发立不
            // 起来，会话没立起来时 showPage 的登录门会拦住时间线／私信／个人页。
            // 这里用罐头 /me 再立一次——refreshMe 走 perform 的离线分支，
            // /api/account/me 直接回 200 种子用户，不发包；已立起时直接导航。
            // 只在种子模式做（登录页测试不带种子，不重试）。
            if isSeedEnabled, SessionManager.shared.currentUser == nil {
                SessionManager.shared.refreshMe { _ in navigate() }
            } else {
                navigate()
            }
        }
    }

    /// 私信种子（幂等）：会话列表快照＋聊天记录（store 本地库）。
    /// seedAll 里写一次；applyIfNeeded 导航前再写一次——prepare 时的写盘
    /// 若因时序丢了，导航前这次补上，同队列 FIFO 保证列表首载读到最新。
    static func seedDMData() {
        let bucket = BearyFeedCache.bucket(userId: seedUserId)
        BearyDMConversationsCache.save(bucket: bucket, conversations: [makeConversation()])
        BearyDMStore.persistMessages(accountId: seedUserId, peer: makePeer(), messages: makeMessages())
    }

    /// 缓存落盘检查（诊断用）：时间线／私信会话快照文件是否在盘上、有多大。
    /// 只读，不写盘；失败层级里能看到种子到底写没写进去。
    static func cacheFilesDiagnosis() -> String {
        guard let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return "dir=?" }
        func size(_ name: String) -> String {
            let url = dir.appendingPathComponent(name)
            if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
               let bytes = attrs[.size] as? NSNumber {
                return "\(bytes.intValue)"
            }
            return "missing"
        }
        let tl = size("beary_timeline_cache_\(seedUserId).json")
        let dm = size("beary_dm_conversations_cache_\(seedUserId).json")
        let pf = size("beary_profile_cache_\(seedUserId).json")
        return "tlCache=\(tl) dmCache=\(dm) pfCache=\(pf)"
    }

    /// 等两个快照文件落盘（轮询＋转 runloop，上限 timeout 秒）：
    /// 种子写盘走异步串行队列，CI 模拟器上可能慢；不等它落盘就导航，
    /// 首载读到空快照、走网络失败，列表一直空。只在种子模式调。
    static func waitForCacheFiles(timeout: TimeInterval) {
        guard let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
        let names = ["beary_timeline_cache_\(seedUserId).json",
                     "beary_dm_conversations_cache_\(seedUserId).json",
                     "beary_profile_cache_\(seedUserId).json"]
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let allExist = names.allSatisfy { name in
                FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path)
            }
            if allExist { return }
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.1))
        }
    }

    /// 时间线快照文件内容诊断（只读）：解析 JSON 数里面有几篇日记。
    /// 文件在但解析失败／0 篇，说明种子写盘内容有问题；文件有效但页
    /// 面仍空，说明问题在页面读快照的路径上。
    static func timelineCacheContentDiagnosis() -> String {
        guard let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return "tlContent=dir?" }
        let url = dir.appendingPathComponent("beary_timeline_cache_\(seedUserId).json")
        guard let data = try? Data(contentsOf: url) else { return "tlContent=noread" }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = obj["entries"] as? [[String: Any]] else { return "tlContent=badjson" }
        return "tlContent=\(entries.count)"
    }

    // MARK: - 种子数据

    /// r6：系统信种子文案（放进 i18n 豁免的种子文件，不进 SceneDelegate——
    /// i18n-guard 只扫 App 源码里的硬编码中文，种子文件在豁免表里）。
    static let letterTitle = "截图测试·系统消息"
    static let letterBody = "截图测试·这是一封系统信的正文。"
    static let letterSource = "系统消息"

    /// 假用户（JSON 解码进 MeUser，不走登录）。
    static func makeSeedUser() -> MeUser? {
        let json = """
        {"id":\(seedUserId),"email":"screenshot@beary.test","displayName":"截图用户","handle":"screenshot_user"}
        """.data(using: .utf8) ?? Data()
        return try? JSONDecoder().decode(MeUser.self, from: json)
    }

    /// 假个人资料（JSON 解码进 BearyUserProfile）。
    static func makeSeedProfile() -> BearyUserProfile? {
        let json = """
        {"profileIdValue":\(seedUserId),"displayName":"截图用户","handle":"screenshot_user","diaryCount":3,"signature":"截图测试种子账号"}
        """.data(using: .utf8) ?? Data()
        return try? JSONDecoder().decode(BearyUserProfile.self, from: json)
    }

    /// r6：他人页种子资料（id 90002，配 makePeer 的好友）。
    static func makePeerProfile() -> BearyUserProfile? {
        let json = """
        {"profileIdValue":\(peerUserId),"displayName":"截图好友","handle":"screenshot_friend","diaryCount":3,"signature":"截图测试种子账号"}
        """.data(using: .utf8) ?? Data()
        return try? JSONDecoder().decode(BearyUserProfile.self, from: json)
    }

    static func nowMs() -> Int {
        Int(Date().timeIntervalSince1970 * 1000)
    }

    static func makeEntries() -> [Entry] {
        let now = nowMs()
        let hour = 3_600_000
        var e1 = Entry()
        e1.id = "seed-entry-1"
        e1.authorId = seedUserId
        e1.authorName = "截图用户"
        e1.authorHandle = "screenshot_user"
        e1.content = "截图测试·时间线日记，今天写了一点，留一点。"
        e1.tags = [tagName]
        e1.createdAt = now - 2 * hour
        e1.isPublic = true
        e1.visibility = "public"
        e1.tzName = "Asia/Shanghai"
        e1.likeCount = 12
        e1.bookmarkCount = 3
        var e2 = Entry()
        e2.id = "seed-entry-2"
        e2.authorId = seedUserId
        e2.authorName = "截图用户"
        e2.authorHandle = "screenshot_user"
        e2.content = "截图测试·标签日记，贴了一个日常标签。"
        e2.tags = [tagName]
        e2.createdAt = now - 3 * hour
        e2.isPublic = true
        e2.visibility = "public"
        e2.tzName = "Asia/Shanghai"
        e2.likeCount = 5
        e2.bookmarkCount = 1
        var e3 = Entry()
        e3.id = "seed-entry-3"
        e3.authorId = seedUserId
        e3.authorName = "截图用户"
        e3.authorHandle = "screenshot_user"
        e3.content = "截图测试·详情日记，点开看排版有没有被切。"
        e3.tags = [tagName]
        e3.createdAt = now - 26 * hour
        e3.isPublic = true
        e3.visibility = "public"
        e3.tzName = "Asia/Shanghai"
        e3.likeCount = 8
        e3.bookmarkCount = 0
        return [e1, e2, e3]
    }

    /// 详情页那篇（直接传模型开页，不读缓存）。
    static func makeDetailEntry() -> Entry {
        makeEntries()[2]
    }

    static func makePeer() -> BearyAPI.FriendUser {
        BearyAPI.FriendUser(id: peerUserId, displayName: "截图好友", handle: "screenshot_friend", avatarUrl: nil, createdAt: nil)
    }

    static func makeConversation() -> BearyAPI.DMConversation {
        BearyAPI.DMConversation(peer: makePeer(), lastBody: "截图测试·对3条末", lastAt: nowMs() - 8 * 60_000, unreadCount: 1)
    }

    /// 连发圆角夹具（r25）：自己／对方各 1 条、2 条、3 条三组，共 12 条。
    /// 组内间隔 1 分钟（< 5 分钟同人分组阈值），组与组之间换发件人断组——
    /// 同人 1/2/3 条若连着放会并成一个 6 条大组，测不到 1/2/3 三种位置，
    /// 所以三组按自／对交错排。每条一行短文本，12 条一屏放得下。
    static func makeMessages() -> [BearyAPI.DMMessage] {
        let now = nowMs()
        let minute = 60_000
        return [
            BearyAPI.DMMessage(id: 1, senderId: seedUserId, body: "截图测试·自1条", createdAt: now - 24 * minute),
            BearyAPI.DMMessage(id: 2, senderId: peerUserId, body: "截图测试·对1条", createdAt: now - 22 * minute),
            BearyAPI.DMMessage(id: 3, senderId: seedUserId, body: "截图测试·自2条首", createdAt: now - 20 * minute),
            BearyAPI.DMMessage(id: 4, senderId: seedUserId, body: "截图测试·自2条末", createdAt: now - 19 * minute),
            BearyAPI.DMMessage(id: 5, senderId: peerUserId, body: "截图测试·对2条首", createdAt: now - 17 * minute),
            BearyAPI.DMMessage(id: 6, senderId: peerUserId, body: "截图测试·对2条末", createdAt: now - 16 * minute),
            BearyAPI.DMMessage(id: 7, senderId: seedUserId, body: "截图测试·自3条首", createdAt: now - 14 * minute),
            BearyAPI.DMMessage(id: 8, senderId: seedUserId, body: "截图测试·自3条中", createdAt: now - 13 * minute),
            BearyAPI.DMMessage(id: 9, senderId: seedUserId, body: "截图测试·自3条末", createdAt: now - 12 * minute),
            BearyAPI.DMMessage(id: 10, senderId: peerUserId, body: "截图测试·对3条首", createdAt: now - 10 * minute),
            BearyAPI.DMMessage(id: 11, senderId: peerUserId, body: "截图测试·对3条中", createdAt: now - 9 * minute),
            BearyAPI.DMMessage(id: 12, senderId: peerUserId, body: "截图测试·对3条末", createdAt: now - 8 * minute),
        ]
    }

    // MARK: - 写种子

    static func seedAll() {
        guard let user = makeSeedUser() else { return }
        // 会话：保管库存假账号＋恢复进内存（与冷启动同路），再把桶提示钉住。
        // token 一年有效（Calendar 算，不写裸日界 86400）。
        guard let tokenExpiry = Calendar.current.date(byAdding: .day, value: 365, to: Date()) else { return }
        // 种子接管会话：冷启动首页首拉可能已发出真实请求、服务端 Set-Cookie
        // 会在共享桶里留一枚活 cookie；restore 遇活 cookie 只认 token 完全
        // 一致的账号，不匹配直接 return nil（SessionManager 注释），种子会话
        // 立不起来。种子态是丢弃型模拟器，先清掉桶里的 teddy_session 再建
        // 种子会话，恢复路径不再被旧 cookie 顶掉。
        if let cookies = HTTPCookieStorage.shared.cookies {
            for cookie in cookies where cookie.name == "teddy_session" {
                HTTPCookieStorage.shared.deleteCookie(cookie)
            }
        }
        // /me 罐头回包：种子模式下 perform 的 offline 分支对 /api/account/me
        // 直接回这份 200 体（见 BearyDevPreviewState.screenshotSeedMeJSON），
        // 使启动期 /me 走 refreshMe 成功分支立起会话、触发 onUserChanged、
        // 确认身份，各页才读种子缓存；其余请求仍按离线失败。
        BearyDevPreviewState.screenshotSeedMeJSON = "{\"user\":{\"id\":\(seedUserId),\"email\":\"screenshot@beary.test\",\"displayName\":\"截图用户\",\"handle\":\"screenshot_user\"}}"
        let saved = BearyAccountVault.shared.save(user: user, token: seedToken, tokenExpiresAtMs: tokenExpiry.timeIntervalSince1970 * 1000)
        // save 失败也照常 restore：模拟器复用时上一轮的保管库条目可能还在，
        // restore 仍能立起会话；成败都打日志，下一轮跑完读日志确认哪条路
        // 立起了会话。
        let restored = SessionManager.shared.restoreCachedUserFromVault()
        seedDiagnosis = "save=\(saved) restored=\(restored?.id ?? -1) current=\(SessionManager.shared.currentUser?.id ?? -1) cookie=\(SessionManager.shared.hasCachedSession)"
        NSLog("[ScreenshotSeed] seedAll save=\(saved) restoredUser=\(restored?.id ?? -1) currentUser=\(SessionManager.shared.currentUser?.id ?? -1) hasCachedSession=\(SessionManager.shared.hasCachedSession)")
        UserDefaults.standard.set(seedUserId, forKey: "beary.feed.lastUserId")
        let entries = makeEntries()
        let bucket = BearyFeedCache.bucket(userId: seedUserId)
        // 时间线：快照＋当天 day 桶（日历面板读 day 桶）。
        BearyTimelineCache.save(bucket: bucket, entries: entries, hasMore: false, trashCount: 0,
                                counts: TlCounts(total: 3, priv: 0, pub: 3, nextPub: nil))
        if let today = BearyBeijingDay.todayComponents(timeZone: .current) {
            let dayKey = BearyBeijingDay.dayKey(year: today.year, month: today.month, day: today.day)
            let todays = entries.filter { entry in
                guard let ms = entry.createdAt, let key = BearyBeijingDay.dayKey(ofMs: ms, tzName: entry.tzName) else { return false }
                return key == dayKey
            }
            if !todays.isEmpty {
                _ = BearyEntrySyncStore.saveDay(accountId: seedUserId, dayKey: dayKey, entries: todays)
            }
        }
        // 标签页：标签桶快照。
        BearyFeedCache.save(bucket: BearyFeedCache.tagBucket(ownerBucket: bucket, tag: tagName), entries: entries, hasMore: false)
        // 个人页：日记 tab＋头快照。
        BearyProfileCache.save(bucket: bucket, tab: .diary, entries: entries, hasMore: false, accountId: seedUserId, targetId: seedUserId)
        if let profile = makeSeedProfile() {
            BearyProfileCache.saveHeader(bucket: bucket, accountId: seedUserId, targetId: seedUserId, profile: profile)
        }
        // r6：他人页（90002）：头快照＋日记 tab——他人页首载读本机缓存，
        // 离线回包失败也不影响头渲染；日记 tab 用同批种子篇（作者仍是
        // 90001，页内按 target 桶取，不按作者过滤）。
        BearyProfileCache.save(bucket: bucket, tab: .diary, entries: entries, hasMore: false, accountId: seedUserId, targetId: peerUserId)
        if let peerProfile = makePeerProfile() {
            BearyProfileCache.saveHeader(bucket: bucket, accountId: seedUserId, targetId: peerUserId, profile: peerProfile)
        }
        // 私信：会话列表快照＋聊天记录（store 本地库）。
        seedDMData()
    }

    /// 游客态（登录页测试）：清掉种子会话，别让上一个测试的假账号复活。
    /// 只清种子自己的东西（保管库 90001 号、会话 cookie、桶提示），不动用户数据。
    static func clearSeedSession() {
        _ = BearyAccountVault.shared.remove(userId: seedUserId)
        if let cookies = HTTPCookieStorage.shared.cookies {
            for cookie in cookies where cookie.name == "teddy_session" {
                HTTPCookieStorage.shared.deleteCookie(cookie)
            }
        }
        UserDefaults.standard.removeObject(forKey: "beary.feed.lastUserId")
        SessionManager.shared.isGuestMode = false
        seedDiagnosis = "cleared current=\(SessionManager.shared.currentUser?.id ?? -1)"
    }
}
