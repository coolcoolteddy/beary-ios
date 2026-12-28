import UIKit

/// 设置附属数据只认已由 /me 确认的云端归属。离线资料仍可单独显示。
struct BearySettingsAuxOwner: Equatable {
    /// 只提示重新取当前证明，不把广播内容当作授权。
    static let sessionDidRefresh = Notification.Name("bearySettingsSessionDidRefresh")

    let accountId: Int
    let epoch: Int

    static var current: Self? {
        let session = SessionManager.shared
        guard let id = session.currentUser?.id, id > 0 else { return nil }
        let owner = Self(accountId: id, epoch: session.currentAuthEpoch)
        return owner.isCurrent ? owner : nil
    }

    var isCurrent: Bool {
        SessionManager.shared.hasCurrentConfirmedMeCredential(accountId: accountId, epoch: epoch)
    }
}

/// 可见页面没有在途请求时也要撤下已失效的数据。随页面释放，所有回调只读最新归属。
@MainActor
final class BearySettingsAuxObservation: NSObject {
    private let recheck: @MainActor () -> Void

    init(recheck: @escaping @MainActor () -> Void) {
        self.recheck = recheck
        super.init()
        let center = NotificationCenter.default
        for name in [BearyAPI.authEpochDidChange, // local-first: allow Observe credential invalidation only.
                     BearySettingsAuxOwner.sessionDidRefresh,
                     UIScene.didEnterBackgroundNotification, UIScene.willEnterForegroundNotification,
                     UIScene.didActivateNotification] {
            center.addObserver(self, selector: #selector(authorityChanged), name: name, object: nil)
        }
        center.addObserver(self, selector: #selector(cookiesChanged),
                           name: .NSHTTPCookieManagerCookiesChanged, object: nil)
    }

    @objc private func authorityChanged() { recheck() }

    // 系统可能在后台线程或存储更新期间发出通知，离开该调用栈后再核验。
    @objc private nonisolated func cookiesChanged() {
        DispatchQueue.main.async { [weak self] in self?.recheck() }
    }
}

/// Plus 与设备各自共用一份已确认归属的在途请求和成功结果。
/// 所有调用与交付均在主线程，失效时同步取消旧等候方。
final class BearySharedLoad<Value> {
    private struct InFlight {
        let owner: BearySettingsAuxOwner
        let generation: Int
        var waiters: [(Result<Value, APIError>) -> Void]
    }
    private var cached: (owner: BearySettingsAuxOwner, value: Value)?
    private var inFlight: InFlight?
    private var generation = 0
    private let fetch: (@escaping (Result<Value, APIError>) -> Void) -> Void

    init(fetch: @escaping (@escaping (Result<Value, APIError>) -> Void) -> Void) {
        self.fetch = fetch
    }

    /// 安全页可能先于设置主页收到用户变化广播，保留已由它启动的新请求。
    func invalidateUnlessOwned(by owner: BearySettingsAuxOwner?) {
        if let owner, cached?.owner == owner || inFlight?.owner == owner { return }
        invalidate()
    }

    func isLoading(for owner: BearySettingsAuxOwner) -> Bool {
        inFlight?.owner == owner && owner.isCurrent
    }

    /// 取一份结果：在途则排队等同一份回包；本轮已取到则直接回缓存；
    /// 未取或上次失败则发一次请求。
    func load(for owner: BearySettingsAuxOwner, completion: @escaping (Result<Value, APIError>) -> Void) {
        guard owner.isCurrent else { completion(.failure(.cancelled)); return }
        if let cached, cached.owner == owner {
            completion(.success(cached.value))
            return
        }
        if var flight = inFlight, flight.owner == owner {
            flight.waiters.append(completion)
            inFlight = flight
            return
        }
        if cached != nil || inFlight != nil {
            invalidate()
            // 同步取消可能已改变归属或启动新请求，重新检查并合并等候方。
            load(for: owner, completion: completion)
            return
        }
        let gen = generation
        inFlight = InFlight(owner: owner, generation: gen, waiters: [completion])
        fetch { [weak self] result in
            DispatchQueue.main.async {
                guard let self, let flight = self.inFlight, flight.generation == gen else { return }
                self.inFlight = nil
                if owner.isCurrent, case .success(let value) = result {
                    self.cached = (owner, value)
                }
                for waiter in flight.waiters {
                    let accepted = self.generation == gen && owner.isCurrent
                    waiter(accepted ? result : .failure(.cancelled))
                }
            }
        }
    }

    /// 丢弃本轮已缓存的成功结果并作废在途旧请求（新一轮 loadAll、账号变化、
    /// 撤销后刷新时调用）；新轮次调用 load 时另发请求，不接旧代次回包。
    /// 作废时在途等候方一律收到 .failure(.cancelled)，不再无声丢弃——
    /// 否则子页靠回调结束加载，等候方会一直转圈（第 18 轮第 13 项）。
    func invalidate() {
        cached = nil
        generation += 1
        let waiters = inFlight?.waiters ?? []
        inFlight = nil
        for waiter in waiters { waiter(.failure(.cancelled)) }
    }
}
