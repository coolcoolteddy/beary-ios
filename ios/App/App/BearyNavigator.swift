import Foundation

// ===== 原生导航协调器（第一阶段；批一改原生路由）=====
// Route 是全 App 统一的页面地址；协调器不再持有网页视图、不执行任何 JS、不加载任何地址，
// 只把路由交给容器 handler（批一：tab → 原生页切换，单篇 → 原生详情，编辑器 → 原生编辑器）。
// webURL 是纯值地址构造：分享拼链的生产调用点与测试断言共用。
// 例外：.editor 的 webURL 为 nil——网页无 /beary/editor 路由（见 webURL 分支注释）。

/// Handoff carries only a draft ID, never diary contents or account
/// metadata. Its route is not publicly constructible from a URL.
struct BearyHandoffDraftTarget: Equatable {
    static let activityType = "com.teddyhn.beary.write"
    let draftId: String
    let accountId: Int
    let sessionGeneration: Int
    let authEpoch: Int
    let purgeGeneration: Int
    let clearEpoch: Int
    let localClearTicket = BearyLocalClearDurableState.captureLocalMutation()

    static func draftId(activityType: String, userInfo: [AnyHashable: Any]?) -> String? {
        guard activityType == Self.activityType, let id = userInfo?["draftId"] as? String,
              !id.isEmpty, id.utf8.count <= 128,
              id.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0)
                  || (97...122).contains($0) || $0 == 45 || $0 == 95 }) else { return nil }
        return id
    }

    static func current(draftId: String) -> Self? {
        let session = SessionManager.shared
        guard let accountId = session.handoffLocalOwner(),
              BearyLocalClearDurableState.captureLocalMutation() != nil else { return nil }
        return Self(draftId: draftId, accountId: accountId, sessionGeneration: session.currentSessionGeneration,
            authEpoch: session.currentAuthEpoch,
            purgeGeneration: BearyEntrySync.shared.purgeGeneration(forAccountId: accountId),
            clearEpoch: BearyCloudKitCheckpointStore.currentClearEpoch)
    }

    // Presentation only. Never use a matching row as a dequeue receipt.
    func capturePrefill(saved: BearyDraft, rows: [BearyDraft]?) -> BearyDraft? {
        guard isRevisionCurrent, saved.draftId == draftId, saved.clientReq == draftId,
              let expected = saved.publicationFingerprint,
              let matches = rows?.filter({ $0.draftId == draftId }), matches.count == 1,
              let row = matches.first, row.clientReq == draftId, row.updatedAt == saved.updatedAt,
              !row.deviceOnly, !row.sourcePublished, row.committedReceipt == nil,
              row.publicationFingerprint == expected else { return nil }
        return row
    }

    var isRevisionCurrent: Bool {
        BearyLocalClearDurableState.acceptsLocalMutation(localClearTicket)
            && SessionManager.shared.currentSessionGeneration == sessionGeneration
            && SessionManager.shared.currentAuthEpoch == authEpoch
            && BearyEntrySync.shared.purgeGeneration(forAccountId: accountId) == purgeGeneration
            && BearyCloudKitCheckpointStore.currentClearEpoch == clearEpoch
    }
    var isCurrent: Bool { isRevisionCurrent && Self.current(draftId: draftId) == self }
    var routeOwner: BearyReminderRouteQueue<BearyRoute>.Owner {
        .init(accountId: accountId, sessionGeneration: sessionGeneration, authEpoch: authEpoch)
    }
}

/// Ephemeral owner resolution scope: only the originally installed credential's
/// first /me establishment may advance both generations. Never serialized.
struct BearyHandoffOwnerResolution {
    let token: String?
    let authEpoch: Int
    let generation: Int
    let clearEpoch: Int
    let localClearTicket = BearyLocalClearDurableState.captureLocalMutation()

    func admits(currentToken: String?, auth: Int, session: Int, clear: Int,
                confirmedFirstOwner: Bool) -> Bool {
        guard token == currentToken, clear == clearEpoch,
              BearyLocalClearDurableState.acceptsLocalMutation(localClearTicket) else { return false }
        if auth == authEpoch, session == generation { return true }
        return token != nil && auth == authEpoch + 1 && session == generation + 1
            && confirmedFirstOwner
    }
}

/// An internal notification-only writing intent. The ordinary editor URL and
/// FAB retain their existing resume-latest behavior. This intent survives
/// the FIFO and first-owner wait without authorizing another account.
struct BearyReminderDraftIntent: Equatable {
    let accountId: Int
    let sessionGeneration: Int
    let authEpoch: Int
    let localClearTicket: BearyLocalClearDurableState.LocalMutationTicket

    static func current() -> Self? {
        let session = SessionManager.shared
        guard let ticket = BearyLocalClearDurableState.captureLocalMutation() else { return nil }
        return .init(accountId: session.currentUser?.id ?? SessionManager.localAccountId,
            sessionGeneration: session.currentSessionGeneration, authEpoch: session.currentAuthEpoch,
            localClearTicket: ticket)
    }

    var routeOwner: BearyReminderRouteQueue<BearyRoute>.Owner {
        .init(accountId: accountId, sessionGeneration: sessionGeneration, authEpoch: authEpoch)
    }

    var isCurrent: Bool {
        let current = SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId
        return current == accountId
            && SessionManager.shared.currentSessionGeneration == sessionGeneration
            && SessionManager.shared.currentAuthEpoch == authEpoch
            && BearyLocalClearDurableState.acceptsLocalMutation(localClearTicket)
    }
}

enum BearyRoute: Equatable {
    case home
    case timeline
    case memory
    case profile
    case search
    case trash
    case editor
    case reminderEditor(BearyReminderDraftIntent)
    case handoffDraft(BearyHandoffDraftTarget)
    case plus
    /// 直达编辑器（小组件／锁屏／控制中心／快捷指令点按）：
    /// mode 为 text（键盘）／voice（录音态）／photo（选图态）／
    /// prefill（分享／文字意图队列件预填进编辑器）。
    case capture(String)
    case entry(String)

    static func parse(url: URL) -> BearyRoute? {
        // 第三轮②收窄：beary:// 深链——scheme 在 Info.plist 已注册，
        // SceneDelegate 的 openURLContexts / handleDeepLink 链路已接通，
        // 此处只补解析：beary://d/<id> 与 https://teddyhn.com/beary/d/<id>
        // 同一条链路进详情；其余 beary:// 形态一律拒收。
        if url.scheme == "beary" {
            // 小组件／快速记录深链：beary://editor 进编辑器、beary://plus
            // 进 Plus 页、beary://timeline 回时间线；其余形态一律拒收。
            // scheme 无法校验来源，外部网页也能触发这三条——落点均在
            // App 锁之后（锁未解时排队），只构成打扰、不泄露内容；
            // 小组件与锁屏／控制中心入口依赖此 scheme，保留。
            if url.host == "editor" { return .editor }
            if url.host == "plus" { return .plus }
            if url.host == "timeline" { return .timeline }
            if url.host == "capture" {
                var mode = url.path
                while mode.hasPrefix("/") { mode.removeFirst() }
                // 只认四态，其余形态拒收（外部网页触发也只开
                // 编辑器、锁后排队，不泄露内容）。
                return ["text", "voice", "photo", "prefill"].contains(mode)
                    ? .capture(mode) : nil
            }
            guard url.host == "d" else { return nil }
            var id = url.path
            while id.hasPrefix("/") { id.removeFirst() }
            while id.count > 1 && id.hasSuffix("/") { id.removeLast() }
            return id.isEmpty || id.contains("/") ? nil : .entry(id)
        }
        // entitlements applinks 只声明 teddyhn.com，www 链接不会被系统
        // 当通用链接打开；只认 teddyhn.com，不留死分支。
        guard url.scheme == "https", url.host == "teddyhn.com" else { return nil }
        var path = url.path
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        if path == "/beary" { return .home }
        if path == "/beary/timeline" { return .timeline }
        if path == "/beary/profile" { return .profile }
        if path == "/beary/search" { return .search }
        if path == "/beary/trash" { return .trash }
        // 5-32：补 /beary/editor 解析——handler 侧 case .editor 早已接
        // presentComposer（SceneDelegate），此前只是 parse 漏了本分支导致
        // 深链不可达；本分支补上后即接通，无需改 handler。
        if path == "/beary/editor" { return .editor }
        if path.hasPrefix("/beary/d/") {
            let id = String(path.dropFirst("/beary/d/".count))
            return id.isEmpty || id.contains("/") ? nil : .entry(id)
        }
        return nil
    }

    /// 路由对应的网页地址（纯值构造；分享拼链的生产调用点与测试断言共用）。
    var webURL: URL? {
        switch self {
        case .home: return URL(string: "https://teddyhn.com/beary")
        case .timeline: return URL(string: "https://teddyhn.com/beary/timeline")
        // 记忆页无网页路由（底栏 tab 页，与编辑器同口径）。
        case .memory: return nil
        case .profile: return URL(string: "https://teddyhn.com/beary/profile")
        case .search: return URL(string: "https://teddyhn.com/beary/search")
        case .trash: return URL(string: "https://teddyhn.com/beary/trash")
        // 5-32：原值误指回 /beary，现删为 nil——网页端并无 /beary/editor
        // 独立路由（teddy_beary worker 静态页白名单只含 /beary、/@、/d/、
        // timeline|trash|profile；编辑器是 /beary 页内的
        // #editorModal 弹窗，不是路由）。误指的 URL 比无值更有害，
        // 故按任务条件删值而非改指 /beary/editor；测试只断言
        // entry 一支的 webURL，本支改 nil 不影响测试。
        case .editor, .reminderEditor, .handoffDraft: return nil
        case .plus: return nil
        case .capture: return nil
        // 可见性已删：/beary/d/<id> 分享链已死（自 2026-12-05 起 301 到 /app 宣传页），
        // 不再拼出可分享的公开链接。
        case .entry: return nil
        }
    }
}

final class BearyNavigationCoordinator {
    private let handler: (BearyRoute) -> Void

    init(handler: @escaping (BearyRoute) -> Void) {
        self.handler = handler
    }

    /// 底栏 tab（键与原网页 bnavGo 同名，批一直接映射到原生页）。
    func goTab(_ key: String) {
        switch key {
        case "timeline": handler(.timeline)
        case "memory": handler(.memory)
        case "home": handler(.home)
        case "me": handler(.profile)
        // 9-2：未知 key 原先静默 break，联调时难发现——记一条日志。
        default: BearyLog.debug(tag: "BearyNavigator", "goTab unknown key: %@", key)
        }
    }

    func open(_ route: BearyRoute) {
        handler(route)
    }
}
