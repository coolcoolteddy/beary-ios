import Foundation

// ===== 原生导航协调器（第一阶段；批一改原生路由）=====
// Route 是全 App 统一的页面地址；协调器不再持有网页视图、不执行任何 JS、不加载任何地址，
// 只把路由交给容器 handler（批一：tab → 原生页切换，单篇 → 原生详情，编辑器 → 原生编辑器）。
// webURL 是纯值地址构造：分享拼链的生产调用点与测试断言共用。
// 例外：.editor 的 webURL 为 nil——网页无 /beary/editor 路由（见 webURL 分支注释）。

enum BearyRoute: Equatable {
    case home
    case notifications
    case timeline
    case memory
    case profile
    case search
    case trash
    case editor
    case plus
    case entry(String)
    case userByHandle(String)
    case userById(Int)

    static func parse(url: URL) -> BearyRoute? {
        // 第三轮②收窄：beary:// 深链——scheme 在 Info.plist 已注册，
        // SceneDelegate 的 openURLContexts / handleDeepLink 链路已接通，
        // 此处只补解析：beary://d/<id> 与 https://teddyhn.com/beary/d/<id>
        // 同一条链路进详情；其余 beary:// 形态一律拒收。
        if url.scheme == "beary" {
            // 小组件深链：beary://editor 进编辑器、beary://plus 进 Plus 页、
            // beary://timeline 回时间线；其余 beary:// 形态一律拒收（与
            // 第三轮②收窄同口径，未知 host 不放行）。
            if url.host == "editor" { return .editor }
            if url.host == "plus" { return .plus }
            if url.host == "timeline" { return .timeline }
            guard url.host == "d" else { return nil }
            var id = url.path
            while id.hasPrefix("/") { id.removeFirst() }
            while id.count > 1 && id.hasSuffix("/") { id.removeLast() }
            return id.isEmpty || id.contains("/") ? nil : .entry(id)
        }
        guard url.host == "teddyhn.com" || url.host == "www.teddyhn.com" else { return nil }
        var path = url.path
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        if path == "/beary" { return .home }
        if path == "/beary/notifications" { return .notifications }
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
        if path.hasPrefix("/beary/@") {
            let handle = String(path.dropFirst("/beary/@".count))
            let allowed = "abcdefghijklmnopqrstuvwxyz0123456789_"
            guard handle.count >= 3 && handle.count <= 20 && handle.allSatisfy({ allowed.contains($0) }) else { return nil }
            return .userByHandle(handle)
        }
        if path.hasPrefix("/beary/u/") {
            let rest = String(path.dropFirst("/beary/u/".count))
            guard !rest.isEmpty && rest.allSatisfy({ "0123456789".contains($0) }), let id = Int(rest) else { return nil }
            return .userById(id)
        }
        return nil
    }

    /// 路由对应的网页地址（纯值构造；分享拼链的生产调用点与测试断言共用）。
    var webURL: URL? {
        switch self {
        case .home: return URL(string: "https://teddyhn.com/beary")
        case .notifications: return URL(string: "https://teddyhn.com/beary/notifications")
        case .timeline: return URL(string: "https://teddyhn.com/beary/timeline")
        // 记忆页无网页路由（底栏 tab 页，与编辑器同口径）。
        case .memory: return nil
        case .profile: return URL(string: "https://teddyhn.com/beary/profile")
        case .search: return URL(string: "https://teddyhn.com/beary/search")
        case .trash: return URL(string: "https://teddyhn.com/beary/trash")
        // 5-32：原值误指回 /beary，现删为 nil——网页端并无 /beary/editor
        // 独立路由（teddy_beary worker 静态页白名单只含 /beary、/@、/d/、
        // notifications|timeline|trash|profile；编辑器是 /beary 页内的
        // #editorModal 弹窗，不是路由）。误指的 URL 比无值更有害，
        // 故按任务条件删值而非改指 /beary/editor；测试只断言
        // entry/handle/id 三支的 webURL，本支改 nil 不影响测试。
        case .editor: return nil
        case .plus: return nil
        // 可见性已删：/beary/d/<id> 分享链已死（自 2026-12-05 起 301 到 /app 宣传页），
        // 不再拼出可分享的公开链接。
        case .entry: return nil
        // 主页直链已死（/beary/@handle 与 /beary/u/<id> 301 到 /app 宣传页），
        // 与 .entry 同口径不再拼链；深链解析（parse）是进 App 的路，不受影响。
        case .userByHandle: return nil
        case .userById: return nil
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
        case "notif": handler(.notifications)
        case "me": handler(.profile)
        // 9-2：未知 key 原先静默 break，联调时难发现——记一条日志。
        default: BearyLog.debug(tag: "BearyNavigator", "goTab unknown key: %@", key)
        }
    }

    func open(_ route: BearyRoute) {
        handler(route)
    }
}
