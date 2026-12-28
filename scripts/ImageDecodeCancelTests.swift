// Assembled by test-image-decode-cancel.py. Each test drains the production queue.
import Foundation
import XCTest

private final class UIImage {
    let scale: CGFloat = 1
    let size = CGSize(width: 2, height: 2)
}

private enum BearyImageLoadError: Error { case cancelled, notSynced, invalidData }
private struct BearySearchThumbnail {
    func memoryKey(base: NSString) -> NSString { base }
    func decode(data: Data) -> UIImage? { fatalError("unexpected search decode") }
}

final class ImageDecodeCancelTests: XCTestCase {
    private let loader = BearyImageLoader()
    private let url = URL(string: "https://example.invalid/synthetic.png")!
    private let permits = BearyImageLoader.permits

    override func tearDown() {
        BearyImageLoader.drain()
        let delivered = expectation(description: "main queue drained")
        DispatchQueue.main.async { delivered.fulfill() }
        wait(for: [delivered], timeout: 3)
        var acquired = 0
        while acquired < 3 && permits.wait(timeout: .now()) == .success { acquired += 1 }
        XCTAssertEqual(acquired, 2)
        for _ in 0..<acquired { permits.signal() }
        BearyImageLoader.decode = { XCTFail("unexpected decode"); return nil }
        super.tearDown()
    }

    private func cancelledRequest() throws -> URLSessionDataTask {
        try XCTUnwrap(loader.loadDetailed(url: url) { _ in XCTFail("stale delivery") })
    }

    func testLastCancellationDuringPermitWait() throws {
        let first = try cancelledRequest()
        let last = try cancelledRequest()
        XCTAssertEqual(loader.starts, 1)
        permits.wait()
        permits.wait()
        loader.reply()
        XCTAssertEqual(loader.beforeWait.wait(timeout: .now() + 3), .success)
        first.cancel()
        last.cancel()
        permits.signal()
        permits.signal()
        BearyImageLoader.drain()
        XCTAssertNil(loader.cachedImage(url: url))
        XCTAssertEqual(loader.starts, 1)
    }

    func testOneOfTwoCancelsWhileQueued() throws {
        let first = try cancelledRequest()
        let image = UIImage()
        let done = expectation(description: "survivor")
        done.assertForOverFulfill = true
        BearyImageLoader.decode = { image }
        let second = try XCTUnwrap(loader.loadDetailed(url: url) { result in
            XCTAssertTrue((try? result.get()) === image)
            done.fulfill()
        })
        XCTAssertEqual(loader.starts, 1)
        BearyImageLoader.suspendQueue()
        loader.reply()
        first.cancel()
        BearyImageLoader.resumeQueue()
        wait(for: [done], timeout: 3)
        XCTAssertTrue(loader.cachedImage(url: url) === image)
        withExtendedLifetime(second) {}
    }

    func testCancelBeforeQueueRuns() throws {
        let task = try cancelledRequest()
        BearyImageLoader.suspendQueue()
        loader.reply()
        task.cancel()
        BearyImageLoader.resumeQueue()
        BearyImageLoader.drain()
        XCTAssertNil(loader.cachedImage(url: url))
        XCTAssertEqual(loader.beforeWait.wait(timeout: .now()), .timedOut)
        XCTAssertEqual(loader.starts, 1)
    }

    func testReplacementRejectsStaleSuccess() throws { try replace(during: UIImage()) }
    func testReplacementRejectsStaleFailure() throws { try replace(during: nil) }

    private func replace(during stale: UIImage?) throws {
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        BearyImageLoader.decode = {
            entered.signal()
            XCTAssertEqual(release.wait(timeout: .now() + 5), .success)
            return stale
        }
        let old = try cancelledRequest()
        loader.reply()
        XCTAssertEqual(entered.wait(timeout: .now() + 3), .success)
        old.cancel()
        let fresh = UIImage()
        let done = expectation(description: "replacement")
        done.assertForOverFulfill = true
        let next = loader.loadDetailed(url: url) { result in
            XCTAssertTrue((try? result.get()) === fresh)
            done.fulfill()
        }
        old.cancel()
        release.signal()
        BearyImageLoader.drain()
        XCTAssertNotNil(next)
        XCTAssertEqual(loader.starts, 2)
        XCTAssertNil(loader.cachedImage(url: url))
        BearyImageLoader.decode = { fresh }
        loader.reply()
        wait(for: [done], timeout: 3)
        XCTAssertTrue(loader.cachedImage(url: url) === fresh)
    }

    func testLiveFailureRetriesOnlyOnce() {
        let done = expectation(description: "terminal failure")
        done.assertForOverFulfill = true
        BearyImageLoader.decode = { nil }
        loader.loadDetailed(url: url) { result in
            guard case .failure(.invalidData) = result else { return XCTFail("incorrect failure") }
            done.fulfill()
        }
        loader.reply()
        BearyImageLoader.drain()
        XCTAssertEqual(loader.starts, 2)
        loader.reply()
        wait(for: [done], timeout: 3)
        XCTAssertEqual(loader.starts, 2)
        XCTAssertNil(loader.cachedImage(url: url))
    }

    func testOtherURLEvictionBlocksCacheButStillDelivers() throws {
        let done = expectation(description: "unaffected URL")
        let image = UIImage()
        BearyImageLoader.decode = { image }
        let task = try XCTUnwrap(loader.loadDetailed(url: url) { result in
            XCTAssertTrue((try? result.get()) === image)
            done.fulfill()
        })
        loader.evictOtherURL()
        loader.reply()
        wait(for: [done], timeout: 3)
        XCTAssertNil(loader.cachedImage(url: url))
        withExtendedLifetime(task) {}
    }

    func testCancelDuringRetryRegistration() throws {
        let task = try cancelledRequest()
        BearyImageLoader.decode = { nil }
        loader.onRetry = { task.cancel() }
        loader.reply()
        BearyImageLoader.drain()
        XCTAssertEqual(loader.starts, 2)
        XCTAssertEqual(loader.detached, loader.ids)
        XCTAssertNil(loader.cachedImage(url: url))
    }
}

private final class BearyImageLoader {
    let currentAccountId: Int? = nil
    let beforeWait = DispatchSemaphore(value: 0)
    static var permits: DispatchSemaphore { networkDecodeSemaphore }
    static func drain() { diskAndDecodeQueue.sync(flags: .barrier) {} }
    static func suspendQueue() { diskAndDecodeQueue.suspend() }
    static func resumeQueue() { diskAndDecodeQueue.resume() }
    static var decode: () -> UIImage? = { XCTFail("unexpected decode"); return nil }
    static func decodedImage(data: Data, downsampleToWidth: CGFloat?) -> UIImage? { decode() }
    static func fullImageURLIfThumb(_ url: URL) -> URL? { nil }

    var ids = [UUID]()
    var detached = [UUID]()
    var starts: Int { ids.count }
    var onRetry: (() -> Void)?
    func reply() { let callback = pending; callback() }
    private var pending: () -> Void = { XCTFail("missing raw subscription") }
    private func loadRawData(for url: URL, bucket: Int?,
        completion: @escaping (Result<(data: Data, expiresAt: Date), BearyImageLoadError>) -> Void
    ) -> (NSString, UUID) {
        let id = UUID()
        ids.append(id)
        pending = { completion(.success((Data([1]), Date().addingTimeInterval(60)))) }
        if starts == 2 { onRetry?() }
        return (url.absoluteString as NSString, id)
    }
    private func cancelRawData(key: NSString, id: UUID) { detached.append(id) }
    func evictOtherURL() {
        bumpGeneration(for: nil)
        recordEvictionStamps(prefixes: ["local|https://example.invalid/other.png"], bucket: nil)
    }
    // INSERT LOADER
}
