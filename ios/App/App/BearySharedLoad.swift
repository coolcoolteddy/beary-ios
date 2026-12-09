import UIKit

// O-2 拆分：同会话在途加载复用 BearySharedLoad<Value>（自 BearySettingsViewController.swift 纯搬移，零行为变化）


/// A2：同会话内共用的一份在途加载结果（Plus / 登录设备各一份）。
/// 并发调用只发一次网络请求，回包后逐个通知等候方；成功结果在本轮内
/// 缓存复用（设置主页 loadAll 的两次调用点——缓存路径先拉 + /me 成功
/// 后再拉——与两明细子页都接同一份结果，同账号同轮次内各只发一次请求）；
/// 失败不缓存，下次调用重新拉取；新一轮 loadAll / 账号变化 / 撤销后刷新
/// 时由调用方 invalidate 丢弃旧结果，旧代次回包按代次丢弃（不通知本轮
/// 等候方、不写入缓存）。回包一律回主线程再通知等候方
/// （BearyAPI.request 的 completion 不在主线程，见各调用点的既有转主线程）。
/// 注：invalidate 的调用点全在设置主页自身动作（loadAll 开头、撤销后刷新），
/// 作废时等候方由 invalidate 以 .cancelled 通知，不会无声丢弃致转圈卡住。
final class BearySharedLoad<Value> {
    private struct InFlight {
        let generation: Int
        var waiters: [(Result<Value, APIError>) -> Void]
    }
    private var loadedValue: Value?
    private var inFlight: InFlight?
    private var generation = 0
    private let fetch: (@escaping (Result<Value, APIError>) -> Void) -> Void

    init(fetch: @escaping (@escaping (Result<Value, APIError>) -> Void) -> Void) {
        self.fetch = fetch
    }

    /// 本轮已取到的成功结果（无则为 nil）；子页凭它区分「还没取到」
    /// 与「确认是空」（取到空列表时这里是 []，不是 nil）。
    var currentValue: Value? { loadedValue }

    /// 取一份结果：在途则排队等同一份回包；本轮已取到则直接回缓存；
    /// 未取或上次失败则发一次请求。
    func load(completion: @escaping (Result<Value, APIError>) -> Void) {
        if let value = loadedValue {
            completion(.success(value))
            return
        }
        if var flight = inFlight, flight.generation == generation {
            flight.waiters.append(completion)
            inFlight = flight
            return
        }
        let gen = generation
        inFlight = InFlight(generation: gen, waiters: [completion])
        fetch { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                guard let flight = self.inFlight, flight.generation == gen else { return }
                self.inFlight = nil
                if case .success(let value) = result {
                    self.loadedValue = value
                }
                for waiter in flight.waiters { waiter(result) }
            }
        }
    }

    /// 丢弃本轮已缓存的成功结果并作废在途旧请求（新一轮 loadAll、账号变化、
    /// 撤销后刷新时调用）；新轮次调用 load 时另发请求，不接旧代次回包。
    /// 作废时在途等候方一律收到 .failure(.cancelled)，不再无声丢弃——
    /// 否则子页靠回调结束加载，等候方会一直转圈（第 18 轮第 13 项）。
    func invalidate() {
        loadedValue = nil
        generation += 1
        let waiters = inFlight?.waiters ?? []
        inFlight = nil
        for waiter in waiters { waiter(.failure(.cancelled)) }
    }
}
