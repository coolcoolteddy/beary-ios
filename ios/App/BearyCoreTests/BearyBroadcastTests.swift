import XCTest

// ===== 广播线程契约（第三轮专家 L1／14 号 G3）=====
// #4008 闪退形态：后台线程发广播、selector 观察者同步改 UI。
// 这里用 selector＋queue:nil 手工观察者复现该形态，断言 BearyBroadcast
// 后台发时观察者恒在主线程收到；主线程发时同步到达（保现行时序）。
// BearyBroadcast.swift 直接编入测试 target，不依赖宿主 App。

final class BearyBroadcastTests: XCTestCase {

    private final class Probe: NSObject {
        private let lock = NSLock()
        private(set) var receivedOnMain: [Bool] = []
        private(set) var payloads: [String] = []
        var onReceive: (() -> Void)?

        @objc func handle(_ note: Notification) {
            lock.lock()
            receivedOnMain.append(Thread.isMainThread)
            payloads.append(note.userInfo?["value"] as? String ?? "")
            lock.unlock()
            onReceive?()
        }
    }

    private var probe: Probe!
    private var notificationName: Notification.Name!

    override func setUp() {
        super.setUp()
        probe = Probe()
        notificationName = Notification.Name("bearyBroadcastTests.\(UUID().uuidString)")
        NotificationCenter.default.addObserver(
            probe, selector: #selector(Probe.handle(_:)), name: notificationName, object: nil)
    }

    override func tearDown() {
        NotificationCenter.default.removeObserver(probe, name: notificationName, object: nil)
        probe = nil
        notificationName = nil
        super.tearDown()
    }

    func testBackgroundPostDeliversOnMainThread() {
        let delivered = expectation(description: "observer delivered")
        probe.onReceive = { delivered.fulfill() }
        DispatchQueue.global(qos: .userInitiated).async { [notificationName] in
            BearyBroadcast.post(name: notificationName!, userInfo: ["value": "bg"])
        }
        wait(for: [delivered], timeout: 5)
        XCTAssertEqual(probe.receivedOnMain, [true])
        XCTAssertEqual(probe.payloads, ["bg"])
    }

    func testMainThreadPostDeliversSynchronously() {
        XCTAssertTrue(Thread.isMainThread)
        BearyBroadcast.post(name: notificationName, userInfo: ["value": "main"])
        // 不等待：主线程发须在 post 返回前已送达（现行同步时序）。
        XCTAssertEqual(probe.receivedOnMain, [true])
        XCTAssertEqual(probe.payloads, ["main"])
    }

    func testBackgroundPostsKeepFIFOOrder() {
        let delivered = expectation(description: "both delivered")
        delivered.expectedFulfillmentCount = 2
        probe.onReceive = { delivered.fulfill() }
        let queue = DispatchQueue(label: "beary.broadcast.tests")
        queue.async { [notificationName] in
            BearyBroadcast.post(name: notificationName!, userInfo: ["value": "first"])
            BearyBroadcast.post(name: notificationName!, userInfo: ["value": "second"])
        }
        wait(for: [delivered], timeout: 5)
        XCTAssertEqual(probe.receivedOnMain, [true, true])
        XCTAssertEqual(probe.payloads, ["first", "second"])
    }
}
