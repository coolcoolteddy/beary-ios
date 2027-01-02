#!/usr/bin/env python3
"""Compile real local transcription + batch move/undo paths with synthetic providers, no SDK or network."""
from pathlib import Path
from subprocess import run
from tempfile import TemporaryDirectory

APP = Path(__file__).resolve().parents[1] / "ios/App/App"


def source(file, start, end):
    text = (APP / (file + ".swift")).read_text(encoding="utf-8")
    first = text.index(start)
    return text[first:text.index(end, first)]


voice = "BearyVoiceTranscription"
batch = "BearyBatchOperations"
harness = r'''
import Foundation
var failed = false
func check(_ ok: Bool, _ name: String) {
    print(ok ? "PASS" : "FAIL", name)
    if !ok { failed = true }
}

final class SFSpeechURLRecognitionRequest {
    init(url: URL) {}
    var requiresOnDeviceRecognition = false
    var shouldReportPartialResults = true
}
struct SFSpeechRecognizer {
    enum Permission { case authorized }
    static func requestAuthorization(_ callback: (Permission) -> Void) { callback(.authorized) }
    init?(locale: Locale) {}
    let isAvailable = true, supportsOnDeviceRecognition = true
    struct Recognition {
        let formattedString: String
        let isFinal: Bool
        var bestTranscription: Self { self }
    }
    static var replies: [Result<String, NSError>] = []
    func recognitionTask(with request: SFSpeechURLRecognitionRequest,
                         handler: (Recognition?, Error?) -> Void) -> Self {
        precondition(request.requiresOnDeviceRecognition && !request.shouldReportPartialResults)
        handler(Recognition(formattedString: "partial", isFinal: false), nil)
        switch Self.replies.removeFirst() {
        case .success(let text): handler(Recognition(formattedString: text, isFinal: true), nil)
        case .failure(let error): handler(nil, error)
        }
        handler(Recognition(formattedString: "late", isFinal: true), nil)
        return self
    }
    func cancel() {}
}
enum BearyDiaryAttachmentStore { static func fileHash(at: URL) -> String? { "fixture" } }
extension String { var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) } }
''' + source(voice, "enum BearyTranscriptState", "enum BearyTranscriptQuota") + source(
    voice, "enum BearyTranscriptService", "    // MARK: - 切分计划"
) + source(voice, "    static func joinSegments", "    /// 逐 0.5 秒窗") + r'''
    static func segmentPlan(audioURL: URL, durationSeconds: Double, targetSeconds: Double) -> [Double] {
        [50, 50, 20]
    }
    static func exportSegment(audioURL: URL, start: Double, duration: Double) async throws -> URL {
        audioURL.appendingPathComponent(UUID().uuidString)
    }
    static func uploadSegment(fileURL: URL, durationSeconds: Double, jobId: String, chunkIndex: Int,
                              chunkCount: Int, accountId: Int?) async -> Result<String, Failure> {
        fatalError("Unexpected cloud fallback")
    }
}

typealias Record = BearyTranscriptRecord
@MainActor func transcribe(_ replies: [Result<String,NSError>], from initial: Record = Record()) async -> Record {
    SFSpeechRecognizer.replies = replies
    var current = initial
    let result: Result<Record, BearyTranscriptService.Failure> = await withCheckedContinuation { end in
        BearyTranscriptService.transcribe(key: "fixture", audioURL: URL(fileURLWithPath: "."),
            durationSeconds: 120, accountId: nil, initialRecord: initial, authorized: { true },
            onRecordChanged: { current = $0; return true }, completion: { end.resume(returning: $0) })
    }
    precondition((current.state == .done) == ((try? result.get()) != nil))
    precondition(!BearyTranscriptService.isInFlight(key: "fixture"))
    return current
}

// Exercise the real row title and tap routing, without creating a UIKit hierarchy.
final class Row {
    let record: Record
    init(_ record: Record) { self.record = record; refresh() }
    var title = "", expanded = false, retried = false
    let showsActions = true, canIdentifyCloudAccount = false, isTooLong = false
    var hasPriorText: Bool { !(record.transcriptText ?? "").trimmed.isEmpty }
    func showToast(_ message: String) {}
    func startTranscription(mode: BearyTranscriptService.Mode, userInitiated: Bool) {
        precondition(mode == .onDevice && userInitiated)
        retried = true
    }
''' + source(voice, "    private func refresh() {", "        rowLabel.text = text") + r'''
        _ = (chevronHidden, rowEnabled, showLimit)
        title = text
    }
''' + source(voice, "    func beginTranscription()", "        guard canIdentifyCloudAccount else").replace(
    "@objc private func", "func"
) + r'''
        fatalError("Unexpected cloud retry")
    }
}

struct Entry { let id: String? }
struct Book { let id: String; var name: String { id } }
struct UIViewController { let view = 0 }
enum BearyRepeatedCopy { static let operationFailedRetry = "retry" }
enum BearyToast {
    static var undo: (() -> Void)?
    static var message = ""
    static func show(in view: Int, message: String, actionTitle: String? = nil, action: (() -> Void)? = nil) {
        self.message = message
        undo = action
    }
}
enum BearyWidgetSnapshotWriter { static func refresh() {} }
enum BearyHaptics { static func press() {}; static func selection() {}; static func rejectionWarning() {} }
enum BearyConfirmSheet {
    struct Action { let title: String; let handler: () -> Void; let iconName: String }
    static func showGrouped(from: UIViewController, title: String, message: String?, groups: [[Action]],
                            onDismissWithoutAction: () -> Void) { groups[1][1].handler() }
}
enum BearyBookSync { static let shared = Sync(); struct Sync { func noteLocalChange(accountId: Int) {} } }
enum BearyDiaryBookStore {
    struct State {
        var books = [Book(id: "old"), Book(id: "new")]
        var assignments = ["a":"old", "c":"old"]
        var assignmentUpdatedAt: [String:Int64] = [:]
    }
    static var disk = State(), writes = 0, reject = Set<Int>()
    static func bookId(forEntryId id: String, accountId: Int) -> String? { disk.assignments[id] }
    static func loadBooks(accountId: Int) -> [Book] { disk.books }
    static func loadStateStrict(accountId: Int) -> State? { disk }
    static func saveState(accountId: Int, state: State) -> Bool {
        writes += 1
        if reject.contains(writes) { return false }
        disk = state
        return true
    }
''' + source("BearyDiaryBookStore", "    static func assign(accountId:", "    private static func strictInboxCatalog") + r'''
}
enum Batch {
    static let accountId = -1
    static func countMessage(_ key: String, _ count: Int) -> String { key }
    final class BatchRowExit {
        let isCurrent = true
        var permitsUndoPresentation = true
        func restore(animated: Bool) {}
    }
''' + source(batch, "    private static func finish(", "    private static func countMessage(") + source(
    batch, "    private static func pickBook(", "    // MARK: - 标签"
) + r'''
    static func test(reject: Set<Int>, expected: [String:String], allow: Bool = true) {
        typealias Store = BearyDiaryBookStore
        Store.disk = Store.State(); Store.reject = reject; Store.writes = 0
        let exit = BatchRowExit()
        var reloads = 0
        pickBook(entries: ["a","b","c"].map { Entry(id:$0) }, host: UIViewController(),
                 reload: { reloads += 1 }, done: { precondition($0) }, exit: exit)
        precondition(Store.disk.assignments == ["a":"new","b":"new","c":"new"])
        exit.permitsUndoPresentation = allow
        BearyToast.undo!()
        check(Store.disk.assignments == expected && reloads == (allow ? 2 : 1)
              && (BearyToast.message == "retry") == !reject.isEmpty,
              "undo: rejected writes \(reject), current \(allow)")
    }
}
@main struct Tests {
    @MainActor static func main() async {
        let domain = "kAFAssistantErrorDomain"
        let silent = NSError(domain: domain, code: 1110)
        let mixed = await transcribe([.success("A"), .failure(silent), .success("C")])
        check(mixed.state == .done && mixed.transcriptText == "AC", "speech with silent middle segment")
        let empty = await transcribe([.failure(silent), .success(""), .failure(silent)])
        let emptyRow = Row(empty)
        emptyRow.beginTranscription()
        check(empty.transcriptText == nil && emptyRow.retried, "whole empty recording stays retryable")
        let interrupted = NSError(domain: domain, code: 1101)
        let first = await transcribe([.success("A"), .success("B"), .failure(interrupted)])
        let row = Row(first)
        row.beginTranscription()
        check(row.title == "transcript.failed_retry" && row.retried, "retry by tapping a failed first attempt")
        for (name, code) in [(domain, 1107), (domain, 1700), ("other", 1110), ("kLSRErrorDomain", 301)] {
            let error = NSError(domain: name, code: code)
            let stopped = await transcribe([.success("A"), .failure(error), .success("C")],
                                            from: Record(transcriptText: "prior"))
            check(stopped.state == .failed && stopped.transcriptText == "prior"
                  && stopped.segmentTexts == ["A",nil,nil], "keep old text after \(name) \(code)")
            let prior = Row(stopped)
            prior.beginTranscription()
            check(prior.expanded && !prior.retried && prior.title != "transcript.done_view",
                  "prior text opens without claiming completion")
            if stopped.state == .failed {
                prior.didTapRefine()
                precondition(prior.retried)
            }
            let retry = await transcribe([.success("B"), .success("C")], from: stopped)
            check(retry.state == .done && retry.transcriptText == "ABC"
                  && retry.idempotencyKey == stopped.idempotencyKey, "retry only unfinished segments")
        }
        Batch.test(reject: [], expected: ["a":"old","c":"old"])
        Batch.test(reject: [5], expected: ["a":"old","b":"new","c":"old"])
        Batch.test(reject: [4,5,6], expected: ["a":"new","b":"new","c":"new"])
        Batch.test(reject: [], expected: ["a":"new","b":"new","c":"new"], allow: false)
        if failed { exit(1) }
    }
}
'''

with TemporaryDirectory() as tmp:
    swift, executable = Path(tmp) / "Fixture.swift", Path(tmp) / "fixture"
    swift.write_text(harness, encoding="utf-8")
    run(["swiftc", "-parse-as-library", "-O", str(APP / "BearyAsyncBridge.swift"), str(swift),
         "-o", str(executable)], check=True)
    run([str(executable)], cwd=tmp, check=True, timeout=20)
