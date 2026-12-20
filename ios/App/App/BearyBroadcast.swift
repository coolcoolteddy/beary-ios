import Foundation

/// 业务广播唯一入口（2026-12-20 第三轮专家 L1 收口：#4008 加密状态
/// 广播后台线程动 Auto Layout 闪退的同类全扫）。
///
/// 此前 32 处广播各发各的：多数靠调用方自觉包 DispatchQueue.main.async，
/// 非隔离 async／同步队列／任意线程可达的 store 一漏包，selector 观察者
/// 就在后台线程同步改 UI。现广播只走这里，线程契约只剩这一处：
///
/// - 已在主线程调用：同步发出，观察者在 post 返回前跑完（保现行时序）。
/// - 不在主线程调用：投递到主队列异步发出，post 返回不等于观察者已跑，
///   调用方不得假设观察者副作用已落地；与随后主线程同步发出的广播
///   之间不保证先后（后台那条可能后到）。
/// - selector 观察者与 queue 为 nil／.main 的 block 观察者恒在主线程
///   收到，可直接改 UI；注册到其他 queue 的 block 观察者不在此保证内。
/// - object／userInfo 只传不可变快照（值类型或发后不再改的对象）：
///   后台发出时观察者延迟执行，载荷里的可变对象会被两边同时碰。
/// - 系统通知（键盘／前台／reduceMotion 等）不走这里，仍由系统发出。
///
/// 新增业务广播一律走 BearyBroadcast.post，禁止直发
/// NotificationCenter.default.post（beary-lint 新增行拦截，本文件除外）。
enum BearyBroadcast {

    static func post(name: Notification.Name, object: Any? = nil,
                     userInfo: [AnyHashable: Any]? = nil) {
        if Thread.isMainThread {
            NotificationCenter.default.post(name: name, object: object, userInfo: userInfo)
        } else {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: name, object: object, userInfo: userInfo)
            }
        }
    }
}
