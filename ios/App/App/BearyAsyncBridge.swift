import Foundation

// ===== 异步桥单一所有权盒（专家 A 组 27-1／27-3 根治件）=====
// 回调桥的结果只能有一个所有者：回调路径与超时／取消路径谁先
// 在锁内定局谁赢，输家迟到直接丢弃。禁止再写「回调写捕获
// 变量＋信号量超时后读变量」或「无锁 resumed 旗＋continuation」
// 的桥——超时醒来与迟到回调并发读写捕获变量是数据竞态，
// 无锁守卫挡不住并发双回调的二次 resume。
// 本文件只依赖 Foundation，App 与 BearyCoreTests 共编同一份，
// 契约测试见 BearyAsyncBridgeTests。

/// 信号量桥结果盒：回调 `complete`、等待方超时或成功后
/// `sealAndTake` 封口取走。封口后迟到 complete 写不进来，
/// 已取走的结果不被迟到回调改变；先 complete 后封口取到
/// 的就是回调值。complete 返回是否被接受（首个定局者胜）。
final class BearySemaphoreBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T?
    private var finished = false

    @discardableResult
    func complete(_ newValue: T?) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !finished else { return false }
        value = newValue
        finished = true
        return true
    }

    func sealAndTake() -> T? {
        lock.lock()
        defer { lock.unlock() }
        finished = true
        let taken = value
        value = nil
        return taken
    }
}

/// continuation 单次 resume 盒：终态回调、超时、取消三路
/// 并发竞争，只有锁内首个 `resume(returning:)` 真正 resume，
/// 其余返回 false 直接丢弃，checked continuation 不会二次
/// resume。回调可能先于 `attach` 到达（任务先启动、等待方
/// 后挂 continuation），先到的结果暂存，attach 时立即交付。
/// attach 只调用一次。
final class BearyResumeOnceBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Never>?
    private var result: T?
    private var finished = false

    func attach(_ newContinuation: CheckedContinuation<T, Never>) {
        lock.lock()
        if finished, let result {
            lock.unlock()
            newContinuation.resume(returning: result)
            return
        }
        continuation = newContinuation
        lock.unlock()
    }

    /// Claim the terminal state before canceling the provider. Some providers
    /// synchronously invoke their error callback during cancellation; that
    /// callback must not turn a timeout or cancellation into a successful result.
    @discardableResult
    func resumeBeforeCancellation(returning value: T, cancel: () -> Void) -> Bool {
        guard resume(returning: value) else { return false }
        cancel()
        return true
    }

    @discardableResult
    func resume(returning value: T) -> Bool {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return false
        }
        finished = true
        result = value
        let waiting = continuation
        continuation = nil
        lock.unlock()
        waiting?.resume(returning: value)
        return true
    }
}
