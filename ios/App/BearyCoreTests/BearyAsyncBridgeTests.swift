import XCTest
import Foundation

/// Contract tests for the shared async-bridge boxes (expert A
/// 27-1 / 27-3): a callback bridge has exactly one owner, so a
/// late callback after a timeout seal cannot change the taken
/// result, and concurrent terminal callbacks resume a checked
/// continuation exactly once.
final class BearyAsyncBridgeTests: XCTestCase {

    func testSemaphoreBoxLateCompleteAfterSealDoesNotChangeTakenResult() {
        // Timeout path seals first: the late callback is dropped
        // and cannot resurrect a value for the waiting side.
        let timedOut = BearySemaphoreBox<String>()
        XCTAssertNil(timedOut.sealAndTake())
        XCTAssertFalse(timedOut.complete("late"))
        XCTAssertNil(timedOut.sealAndTake())

        // Callback wins before the seal: the taken value is the
        // callback value and a second complete changes nothing.
        let completed = BearySemaphoreBox<String>()
        XCTAssertTrue(completed.complete("first"))
        XCTAssertFalse(completed.complete("second"))
        XCTAssertEqual(completed.sealAndTake(), "first")
        XCTAssertFalse(completed.complete("late"))
        XCTAssertNil(completed.sealAndTake())
    }

    func testSemaphoreBoxFailureBeforeDuplicateSuccessOwnsTerminal() {
        // A failed provider callback signals before the waiter can seal.
        // A duplicate success delivered in that interval must not win.
        let photoKey = BearySemaphoreBox<String>()
        XCTAssertTrue(photoKey.complete(nil))
        XCTAssertFalse(photoKey.complete("duplicate upload key"))
        XCTAssertNil(photoKey.sealAndTake())

        let conversion = BearySemaphoreBox<[String: String]>()
        XCTAssertTrue(conversion.complete(nil))
        XCTAssertFalse(conversion.complete(["local": "duplicate remote"]))
        XCTAssertNil(conversion.sealAndTake())
    }

    func testSemaphoreBoxConcurrentCompletesAcceptExactlyOne() {
        let box = BearySemaphoreBox<Int>()
        let counterLock = NSLock()
        var accepted = 0
        DispatchQueue.concurrentPerform(iterations: 100) { index in
            if box.complete(index) {
                counterLock.lock()
                accepted += 1
                counterLock.unlock()
            }
        }
        XCTAssertEqual(accepted, 1)
        let taken = box.sealAndTake()
        XCTAssertNotNil(taken)
        XCTAssertTrue((0..<100).contains(taken ?? -1))
    }

    func testResumeOnceBoxConcurrentCallbacksResumeExactlyOnce() async {
        let box = BearyResumeOnceBox<Int>()
        async let value: Int = withCheckedContinuation { continuation in
            box.attach(continuation)
        }
        let counterLock = NSLock()
        var accepted = 0
        DispatchQueue.concurrentPerform(iterations: 100) { index in
            if box.resume(returning: index) {
                counterLock.lock()
                accepted += 1
                counterLock.unlock()
            }
        }
        let result = await value
        XCTAssertEqual(accepted, 1)
        XCTAssertTrue((0..<100).contains(result))
        // A terminal callback arriving after the winner (timeout
        // or cancellation racing success) is dropped, never a
        // second resume of the checked continuation.
        XCTAssertFalse(box.resume(returning: 999))
    }

    func testTimeoutAndExternalCancellationClaimBeforeSynchronousProviderError() async {
        for terminal in ["timeout", "external cancellation"] {
            let box = BearyResumeOnceBox<String>()
            var cancellationCount = 0
            XCTAssertTrue(box.resumeBeforeCancellation(returning: terminal) {
                cancellationCount += 1
                // SFSpeech cancellation may synchronously deliver an error.
                // The existing ASR error branch maps it to empty success.
                XCTAssertFalse(box.resume(returning: "empty success"))
            })
            XCTAssertEqual(cancellationCount, 1)
            let result: String = await withCheckedContinuation { box.attach($0) }
            XCTAssertEqual(result, terminal)
            XCTAssertFalse(box.resumeBeforeCancellation(returning: "other terminal") {
                XCTFail("Losing terminal must not cancel the provider again")
            })
        }
    }

    func testCompletedRecognitionDoesNotCancelProviderAfterSuccess() async {
        let box = BearyResumeOnceBox<String>()
        XCTAssertTrue(box.resume(returning: "recognized"))
        XCTAssertFalse(box.resumeBeforeCancellation(returning: "timeout") {
            XCTFail("Completed recognition must not be canceled by the late timer")
        })
        let result: String = await withCheckedContinuation { box.attach($0) }
        XCTAssertEqual(result, "recognized")
    }

    func testResumeOnceBoxDeliversResultThatArrivedBeforeAttach() async {
        // The recognition task starts before the waiting side
        // attaches its continuation; an early terminal callback
        // must be delivered on attach, not lost.
        let box = BearyResumeOnceBox<String>()
        XCTAssertTrue(box.resume(returning: "early"))
        XCTAssertFalse(box.resume(returning: "late"))
        let value: String = await withCheckedContinuation { continuation in
            box.attach(continuation)
        }
        XCTAssertEqual(value, "early")
    }
}
