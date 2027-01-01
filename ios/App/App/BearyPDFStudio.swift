import SwiftUI
import UIKit
import Combine
import PDFKit
import UniformTypeIdentifiers
#if DEBUG && targetEnvironment(simulator)
import CryptoKit
import Darwin
#endif

private enum Copy62 {
    static let title = NSLocalizedString("pdf.r62.title", comment: "PDF Studio")
    static let preview = NSLocalizedString("pdf.r62.preview", comment: "PDF Studio")
    static let content = NSLocalizedString("pdf.r62.content", comment: "PDF Studio")
    static let single = NSLocalizedString("pdf.r62.single", comment: "PDF Studio")
    static let collection = NSLocalizedString("pdf.r62.collection", comment: "PDF Studio")
    static let style = NSLocalizedString("pdf.r62.style", comment: "PDF Studio")
    static let poster = NSLocalizedString("pdf.r62.poster", comment: "PDF Studio")
    static let collage = NSLocalizedString("pdf.r62.collage", comment: "PDF Studio")
    static let margin = NSLocalizedString("pdf.r62.margin", comment: "PDF Studio")
    static let reading = NSLocalizedString("pdf.r62.reading", comment: "PDF Studio")
    static let poster_hint = NSLocalizedString("pdf.r62.poster_hint", comment: "PDF Studio")
    static let collage_hint = NSLocalizedString("pdf.r62.collage_hint", comment: "PDF Studio")
    static let margin_hint = NSLocalizedString("pdf.r62.margin_hint", comment: "PDF Studio")
    static let reading_hint = NSLocalizedString("pdf.r62.reading_hint", comment: "PDF Studio")
    static let advanced = NSLocalizedString("pdf.r62.advanced", comment: "PDF Studio")
    static let paper = NSLocalizedString("pdf.r62.paper", comment: "PDF Studio")
    static let type = NSLocalizedString("pdf.r62.type", comment: "PDF Studio")
    static let small = NSLocalizedString("pdf.r62.small", comment: "PDF Studio")
    static let normal = NSLocalizedString("pdf.r62.normal", comment: "PDF Studio")
    static let large = NSLocalizedString("pdf.r62.large", comment: "PDF Studio")
    static let photos = NSLocalizedString("pdf.r62.photos", comment: "PDF Studio")
    static let full = NSLocalizedString("pdf.r62.full", comment: "PDF Studio")
    static let compact = NSLocalizedString("pdf.r62.compact", comment: "PDF Studio")
    static let cover = NSLocalizedString("pdf.r62.cover", comment: "PDF Studio")
    static let metadata = NSLocalizedString("pdf.r62.metadata", comment: "PDF Studio")
    static let numbers = NSLocalizedString("pdf.r62.numbers", comment: "PDF Studio")
    static let notice = NSLocalizedString("pdf.r62.notice", comment: "PDF Studio")
    static let previous = NSLocalizedString("pdf.r62.previous", comment: "PDF Studio")
    static let next = NSLocalizedString("pdf.r62.next", comment: "PDF Studio")
    static let reset = NSLocalizedString("pdf.r62.reset", comment: "PDF Studio")
    static let failure = NSLocalizedString("pdf.r62.failure", comment: "PDF Studio")
    static let retry = NSLocalizedString("pdf.r62.retry", comment: "PDF Studio")
    static let cancel = NSLocalizedString("pdf.r62.cancel", comment: "PDF Studio")
    static let page = NSLocalizedString("pdf.r62.page", comment: "PDF Studio")
    static let hint = NSLocalizedString("pdf.r62.hint", comment: "PDF Studio")
    static let zoom = NSLocalizedString("pdf.r62.zoom", comment: "PDF Studio")
    static let save = NSLocalizedString("pdf.r62.save", comment: "PDF Studio")
    static let share = NSLocalizedString("pdf.r62.share", comment: "PDF Studio")
    static let deliveryFailure = NSLocalizedString("pdf.r62.deliveryFailure", comment: "PDF Studio")
    static let pages = NSLocalizedString("pdf.r62.pages", comment: "PDF Studio")
}


@MainActor
enum BearyPDFStudio {
    // The native test can still see the stage on the original Settings host
    // when Studio fails closed and dismisses. Never include any diary bytes,
    // IDs, account values, paths, or error descriptions.
    static func nativeTrace(_ host: UIViewController?, _ stage: String) {
        #if DEBUG && targetEnvironment(simulator)
        guard BearyScreenshotSeed.isPDFNativeProbe else { return }
        host?.viewIfLoaded?.accessibilityIdentifier = "pdf62.native.trace." + stage
        NSLog("[PDFNative] %@", stage)
        #endif
    }

    private static func check(_ condition: Bool, host: UIViewController?, failure: String) -> Bool {
        if !condition { nativeTrace(host, failure) }
        return condition
    }

    private static func checked<T>(_ value: T?, host: UIViewController?, failure: String) -> T? {
        if value == nil { nativeTrace(host, failure) }
        return value
    }

    static func present(from host: UIViewController, account: Int, isCurrent: @escaping @MainActor () -> Bool) {
        let ticket = BearyProfilePhotoSource()
        let owner = BearyAppLockOwner(id:account,generation:ticket.owner.sessionGeneration)
        nativeTrace(host, "present-enter")
        guard let window = checked(host.viewIfLoaded?.window, host:host, failure:"present-no-window"),
              check(ticket.isCurrent, host:host, failure:"present-ticket-stale"),
              check(ticket.owner.accountId == account, host:host, failure:"present-owner-mismatch"),
              check(SessionManager.shared.handoffLocalOwner() == account, host:host, failure:"present-handoff-denied"),
              let permit = checked(BearyAppLockManager.shared.capturePrivateRead(on:window,owner:owner),
                                   host:host, failure:"present-permit-denied"),
              let initial = checked(BearyPeoplePublicationFence.shared.voiceClaim(), host:host, failure:"present-claim-denied"),
              let clear = checked(BearyLocalClearDurableState.captureLocalMutation(), host:host, failure:"present-clear-denied") else {
            let alert = UIAlertController(title:Copy62.failure,message:nil,preferredStyle:.alert)
            alert.addAction(UIAlertAction(title:Copy62.cancel,style:.cancel))
            host.present(alert,animated:true)
            return
        }
        let gate = PDFGate(ticket:ticket,permit:permit)
        gate.window = window
        #if DEBUG && targetEnvironment(simulator)
        gate.nativeTrace = { [weak host] stage in BearyPDFStudio.nativeTrace(host, stage) }
        #endif
        let studio = UIHostingController(rootView:Studio62(account:account,gate:gate))
        studio.modalPresentationStyle = .overFullScreen
        gate.valid = { [weak host, weak studio, weak window] in
            guard let host, let studio, let window else { nativeTrace(host, "gate-host-lost"); return false }
            guard check(isCurrent(), host:host, failure:"gate-transfer-scope"),
                  check(!host.isBeingDismissed, host:host, failure:"gate-host-dismissing"),
                  check(SessionManager.shared.handoffLocalOwner() == account, host:host, failure:"gate-handoff"),
                  check(permit.isCurrent, host:host, failure:"gate-permit"),
                  check(ticket.isCurrent, host:host, failure:"gate-ticket"),
                  check(window.windowScene?.activationState == .foregroundActive, host:host, failure:"gate-scene"),
                  check(BearyAppLockManager.shared.capturePrivateRead(on:window,owner:owner) != nil,
                        host:host, failure:"gate-permit-live"),
                  check(initial == BearyPeoplePublicationFence.shared.voiceClaim(), host:host, failure:"gate-claim"),
                  check(BearyLocalClearDurableState.acceptsLocalMutation(clear), host:host, failure:"gate-clear"),
                  check(!host.isMovingFromParent, host:host, failure:"gate-host-moving"),
                  check(host.viewIfLoaded?.window === window, host:host, failure:"gate-host-window"),
                  check(!studio.isBeingDismissed, host:host, failure:"gate-studio-dismissing"),
                  check(studio.presentingViewController != nil, host:host, failure:"gate-studio-not-presented"),
                  check(UIApplication.shared.applicationState == .active, host:host, failure:"gate-application") else { return false }
            var node: UIViewController? = host
            while let current = node {
                guard check(!current.isBeingDismissed, host:host, failure:"gate-ancestor-dismissing"),
                      check(!current.isMovingFromParent, host:host, failure:"gate-ancestor-moving") else { return false }
                if let nav = current.navigationController, nav.topViewController !== current,
                   current.parent === nav { nativeTrace(host, "gate-nav"); return false }
                if let tabs = current.parent as? UITabBarController, tabs.selectedViewController !== current {
                    nativeTrace(host, "gate-tab")
                    return false
                }
                node = current.parent
            }
            return true
        }
        gate.close = { [weak studio] in
            studio?.viewIfLoaded?.isHidden = true
            studio?.presentingViewController?.dismiss(animated:false)
        }
        nativeTrace(host, "present-request")
        host.present(studio,animated:true)
    }
}

private final class PDFGate: @unchecked Sendable {
    @MainActor var valid: @MainActor () -> Bool = { false }
    @MainActor var close: @MainActor () -> Void = {}
    private let ticket: BearyProfilePhotoSource
    private let permit: BearyAppLockReadAuthority.Permit
    private let lock = NSLock()
    private var retired = false
    @MainActor weak var window: UIWindow?
    @MainActor weak var active: PDFLease?
    @MainActor weak var activeFile: PDFSaveLease?
    #if DEBUG && targetEnvironment(simulator)
    @MainActor var nativeTrace: @MainActor (String) -> Void = { _ in }
    private let nativeStageLock = NSLock()
    private var nativeStage = ""
    func setNativeWorkerStage(_ stage: String) {
        nativeStageLock.withLock { nativeStage = stage }
    }
    func getNativeWorkerStage() -> String { nativeStageLock.withLock { nativeStage } }
    @MainActor var probeRetired = false
    @MainActor var probeID = UUID()
    @MainActor var probeStage = ""
    @MainActor var probeShape = ""
    @MainActor var probeCallbacks: [String] = []
    @MainActor var probePending: (before: Int, digest: SHA256.Digest, size: Int,
                                  operation: UUID, deadline: ContinuousClock.Instant, pinned: Int?)?

    @MainActor func invalidateProbe() {
        probeID = UUID()
        probeShape = ""
        probeCallbacks = []
        probePending = nil
        probeRetired = false
        probeStage = ""
    }

    @MainActor func probeReadCopy() {
        guard var pending = probePending else { return }
        probePending = nil
        guard pending.operation == probeID, probeRetired, check(), valid() else { return }
        guard ContinuousClock.now < pending.deadline else {
            probeStage = "copy-publication-timeout"
            return
        }
        let operation = pending.operation
        let board = UIPasteboard.general
        let revision = board.changeCount
        if let pinned = pending.pinned, pinned != revision {
            probeStage = "copy-replaced"
            return
        }
        guard revision != pending.before else {
            probePending = pending
            return
        }
        let digest = pending.digest
        let expectedSize = pending.size
        let count = board.numberOfItems
        let providers = board.itemProviders
        let groups = providers.map { $0.registeredTypeIdentifiers }
        // Never include payloads, names, paths or free-form strings in AX.
        let kinds = groups.prefix(8).map { group in
            group.prefix(8).map { type in
                type.count <= 96 && type.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || ".-".contains($0)) })
                    ? type : "unknown"
            }.joined(separator: ",")
        }.joined(separator: ";")
        probeShape = " items=\(count) providers=\(providers.count) types=\(kinds)"
        guard board.changeCount == revision else { probeStage = "copy-replaced"; return }
        // Removal also changes changeCount. Only an empty board may precede publication.
        if count == 0 && providers.isEmpty && pending.pinned == nil {
            probeStage = "awaiting-copy-items"
            probePending = pending
            return
        }
        guard count > 0, count == providers.count else { probeStage = "item-count-mismatch"; return }
        let pdf = UTType.pdf.identifier
        let raw = UTType.data.identifier
        let metadata = [UTType.plainText.identifier, UTType.utf8PlainText.identifier,
                        "public.utf16-plain-text", "com.apple.linkpresentation.metadata"]
        var candidates: [(Int, String)] = []
        for (index, types) in groups.enumerated() {
            guard !types.isEmpty else { probeStage = "untyped-item"; return }
            for type in Set(types) {
                if type == pdf || type == raw || UTType(type)?.conforms(to: .pdf) == true {
                    candidates.append((index, type))
                } else if !metadata.contains(type) {
                    probeStage = "unsupported-copy-type"
                    return
                }
            }
        }
        guard !candidates.isEmpty else { probeStage = "no-pdf-candidate"; return }
        // Require the same nonempty revision on the next existing Studio timer tick.
        if pending.pinned == nil {
            pending.pinned = revision
            probeStage = "confirming-copy-revision"
            probePending = pending
            return
        }
        probeStage = "checking-copy"
        Task { @MainActor [weak self] in
            guard let self else { return }
            for (index, type) in candidates {
                guard self.probeID == operation, self.probeRetired, self.check(), self.valid() else { return }
                guard board.changeCount == revision else { self.probeStage = "copy-replaced"; return }
                let provider = providers[index]
                self.probeStage = type == raw ? "loading-data" : "loading-pdf"
                let bytes: Data? = await withCheckedContinuation { continuation in
                    if type == raw {
                        provider.loadDataRepresentation(forTypeIdentifier: type) { data, error in
                            continuation.resume(returning: error == nil ? data : nil)
                        }
                    } else {
                        provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
                            guard error == nil, let url else { continuation.resume(returning: nil); return }
                            continuation.resume(returning: PDFGate.readProviderFile(url, expectedSize: expectedSize))
                        }
                    }
                }
                guard self.verifyCopy(bytes, operation: operation, revision: revision,
                                      digest: digest, expectedSize: expectedSize) else { return }
            }
            guard self.probeID == operation, self.probeRetired, self.check(), self.valid() else { return }
            guard board.changeCount == revision else { self.probeStage = "copy-replaced"; return }
            self.probeStage = "delivered"
        }
    }

    fileprivate nonisolated static func readProviderFile(_ url: URL, expectedSize: Int) -> Data? {
        guard url.isFileURL, (url.host ?? "").isEmpty, expectedSize > 0 else { return nil }
        let path = url.path
        var entry = stat()
        guard path.hasPrefix("/"), !path.utf8.contains(0),
              Darwin.lstat(path, &entry) == 0,
              entry.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              entry.st_size == Int64(expectedSize) else { return nil }
        let fd = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? input.close() }
        var info = stat()
        guard Darwin.fstat(fd, &info) == 0,
              info.st_dev == entry.st_dev, info.st_ino == entry.st_ino,
              info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              info.st_size == entry.st_size else { return nil }
        var bytes = Data()
        do {
            while bytes.count < expectedSize {
                let limit = min(64 * 1024, expectedSize - bytes.count)
                guard let chunk = try input.read(upToCount: limit), !chunk.isEmpty else { return nil }
                bytes.append(chunk)
            }
            guard Darwin.fstat(fd, &info) == 0, info.st_size == entry.st_size else { return nil }
            return bytes
        } catch { return nil }
    }

    @MainActor private func verifyCopy(_ bytes: Data?, operation: UUID, revision: Int,
                                       digest: SHA256.Digest, expectedSize: Int) -> Bool {
        guard probeID == operation, probeRetired, check(), valid() else { return false }
        guard UIPasteboard.general.changeCount == revision else { probeStage = "copy-replaced"; return false }
        guard let bytes else { probeStage = "provider-read-failed"; return false }
        guard bytes.count == expectedSize, SHA256.hash(data: bytes) == digest else {
            probeStage = "digest-mismatch"
            return false
        }
        guard let document = PDFDocument(data: bytes), document.pageCount > 2,
              let text = document.string,
              text.contains("PDFNATIVEFIRST"), text.contains("PDFNATIVESECOND") else {
            probeStage = "pdfkit-failed"
            return false
        }
        return true
    }
    #endif


    init(ticket: BearyProfilePhotoSource, permit: BearyAppLockReadAuthority.Permit) {
        self.ticket = ticket
        self.permit = permit
    }

    // Only the originally captured read ticket crosses into the worker.
    // UIKit and credential binding are always rechecked directly on main.
    func check() -> Bool {
        permit.isCurrent && ticket.isCurrent && lock.withLock { !retired } && permit.isCurrent
    }

    @MainActor func retire() {
        lock.withLock { retired = true }
        active?.finish()
        activeFile?.finish()
        #if DEBUG && targetEnvironment(simulator)
        invalidateProbe()
        #endif
        valid = { false }
    }
}

private final class PDFDelivery: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: Data?
    init(_ bytes: Data) { pending = bytes }
    func revoke() { lock.withLock { pending = nil } }
    func take() -> Data? {
        lock.withLock {
            defer { pending = nil }
            return pending
        }
    }
}

// An explicit Save PDF tap authorizes handing this one document to the
// system file exporter, not to an arbitrary share-sheet provider. The OS
// owns its staging and final destination; Beary creates no temporary path.
private final class PDFSaveLease: @unchecked Sendable {
    let filename = "Beary-\(UUID().uuidString.prefix(8)).pdf"
    private let lock = NSLock()
    private var pending: Data?
    private var retired = false
    private let gate: PDFGate
    private let sourceCurrent: () -> Bool
    #if DEBUG && targetEnvironment(simulator)
    private let expectedDigest: SHA256.Digest?
    private let expectedSize: Int?
    #endif
    init(bytes: Data, gate: PDFGate, sourceCurrent: @escaping () -> Bool) {
        #if DEBUG && targetEnvironment(simulator)
        expectedDigest = BearyScreenshotSeed.isPDFNativeProbe ? SHA256.hash(data: bytes) : nil
        expectedSize = BearyScreenshotSeed.isPDFNativeProbe ? bytes.count : nil
        #endif
        pending = bytes
        self.gate = gate
        self.sourceCurrent = sourceCurrent
    }
    func finish() { lock.withLock { retired = true; pending = nil } }
    private func active() -> Bool { lock.withLock { !retired } }
    private func snapshot() -> Data? {
        lock.withLock {
            guard !retired else { return nil }
            // The already-authorized system file exporter may ask for the
            // same immutable snapshot more than once in this presentation.
            return pending
        }
    }
    func wrapper() throws -> FileWrapper {
        guard active(), gate.check(), sourceCurrent(), let bytes = snapshot(),
              active(), gate.check(), sourceCurrent() else { throw CocoaError(.fileWriteNoPermission) }
        let wrapper = FileWrapper(regularFileWithContents: bytes)
        guard active(), gate.check(), sourceCurrent() else { throw CocoaError(.fileWriteNoPermission) }
        return wrapper
    }
    #if DEBUG && targetEnvironment(simulator)
    // Only the dedicated synthetic fixture reads the final URL returned by
    // the actual OS save completion. No comparison to in-memory source bytes.
    func readSavedFixture(_ url: URL) -> PDFDocument? {
        guard BearyScreenshotSeed.isPDFNativeProbe, !active(), gate.check(), sourceCurrent(),
              let expectedDigest, let expectedSize, url.isFileURL, url.lastPathComponent == filename,
              !url.pathComponents.contains("Mobile Documents"), !url.pathComponents.contains("CloudStorage") else { return nil }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard (try? url.resourceValues(forKeys: [.isUbiquitousItemKey]).isUbiquitousItem) != true,
              let bytes = PDFGate.readProviderFile(url, expectedSize: expectedSize),
              bytes.count == expectedSize, SHA256.hash(data: bytes) == expectedDigest,
              gate.check(), sourceCurrent() else { return nil }
        return PDFDocument(data: bytes)
    }
    #endif
}

private struct PDFSaveDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.pdf] }
    static var writableContentTypes: [UTType] { [.pdf] }
    let lease: PDFSaveLease
    init(lease: PDFSaveLease) { self.lease = lease }
    init(configuration: ReadConfiguration) throws { throw CocoaError(.fileReadUnknown) }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        guard configuration.contentType == .pdf else { throw CocoaError(.fileWriteUnknown) }
        return try lease.wrapper()
    }
}

// UIKit asks for placeholders before a destination is selected. Never create
// an independently reusable provider. The selected activity gets one value
// synchronously on main; after that the destination owns its copy.
@MainActor
private final class PDFLease: NSObject, UIActivityItemSource, Identifiable {
    nonisolated let delivery: PDFDelivery
    private weak var gate: PDFGate?
    private weak var sheet: UIActivityViewController?
    private var allowed: (@MainActor () -> Bool)?
    nonisolated private let filename = "Beary-\(UUID().uuidString.prefix(8)).pdf"

    init(bytes: Data, gate: PDFGate, allowed: @escaping @MainActor () -> Bool) {
        delivery = PDFDelivery(bytes)
        self.gate = gate
        self.allowed = allowed
        super.init()
        gate.active?.finish()
        gate.active = self
        #if DEBUG && targetEnvironment(simulator)
        if BearyScreenshotSeed.isPDFNativeProbe {
            gate.probeID = probeID
            gate.probeShape = ""
            gate.probeCallbacks = []
            gate.probePending = nil
            gate.probeRetired = false
            gate.probeStage = "opened"
        }
        #endif
    }

    func bind(_ activity: UIActivityViewController) {
        guard sheet == nil, gate?.active === self else { finish(); return }
        sheet = activity
    }

    // The sheet may be gone before UIKit completes. A receipt can outlive
    // the presentation, but permission to change Studio UI cannot.
    var canReportFailure: Bool {
        guard let gate, gate.active === self, gate.check(), gate.valid(),
              allowed?() == true else { return false }
        return gate.active === self && gate.check()
    }

    func finish() {
        delivery.revoke()
        if gate?.active === self { gate?.active = nil }
        allowed = nil
        sheet = nil
    }

    #if DEBUG && targetEnvironment(simulator)
    private let probeID = UUID()
    private var probeReturnedDigest: SHA256.Digest?
    private var probeReturnedSize: Int?
    private var probePasteboardBefore: Int?
    private var probingRetirement = false
    private func recordCallback(_ step: String) {
        guard BearyScreenshotSeed.isPDFNativeProbe, let gate, gate.probeID == probeID else { return }
        if gate.probeCallbacks.count < 24 { gate.probeCallbacks.append(step) }
    }
    func probeFinished(_ activity: UIActivityViewController?, completed: Bool? = nil,
                       destination: UIActivity.ActivityType? = nil) {
        guard BearyScreenshotSeed.isPDFNativeProbe, let gate, gate.probeID == probeID else { return }
        // Dismantling proves denial only. UIKit alone reports the destination.
        if let activity {
            probingRetirement = true
            defer { probingRetirement = false }
            guard self.activityViewController(activity, itemForActivityType: .mail) == nil else {
                gate.probeStage = "denial-failed"
                return
            }
            gate.probeRetired = true
        } else if !gate.probeRetired {
            // Only a prior denial on this exact lease can replace a live recheck.
            gate.probeStage = "missing-retirement-evidence"
            return
        }
        guard let completed else { return }
        recordCallback(completed && destination == .copyToPasteboard ? "copy-complete" : "other-completion")
        guard completed else { gate.probeStage = "cancel-or-error"; return }
        guard destination == .copyToPasteboard else { gate.probeStage = "other-destination"; return }
        guard let digest = probeReturnedDigest, let size = probeReturnedSize, let before = probePasteboardBefore else {
            gate.probeStage = "no-copy-bytes"
            return
        }
        gate.probeStage = "pasteboard-unchanged"
        gate.probePending = (before, digest, size, operation: probeID,
                             deadline: ContinuousClock.now + .seconds(5), pinned: nil)
        gate.probeReadCopy()
    }
    #endif

    nonisolated func activityViewControllerPlaceholderItem(_ activityViewController: UIActivityViewController) -> Any {
        // UIKit uses the placeholder to determine which destination accepts
        // the data. Zero-length NSData can be treated as an empty item by the
        // system service. This fixed, blank, 72pt one-page PDF is only type
        // metadata: it contains no diary bytes, text or personal metadata,
        // and cannot satisfy the selected-delivery SHA/PDFKit receipt.
        let placeholder = "JVBERi0xLjQKMSAwIG9iago8PCAvVHlwZSAvQ2F0YWxvZyAvUGFnZXMgMiAwIFIgPj4KZW5kb2JqCjIgMCBvYmoKPDwgL1R5cGUgL1BhZ2VzIC9LaWRzIFszIDAgUl0gL0NvdW50IDEgPj4KZW5kb2JqCjMgMCBvYmoKPDwgL1R5cGUgL1BhZ2UgL1BhcmVudCAyIDAgUiAvTWVkaWFCb3ggWzAgMCA3MiA3Ml0gL0NvbnRlbnRzIDQgMCBSID4+CmVuZG9iago0IDAgb2JqCjw8IC9MZW5ndGggMCA+PgpzdHJlYW0KCmVuZHN0cmVhbQplbmRvYmoKeHJlZgowIDUKMDAwMDAwMDAwMCA2NTUzNSBmIAowMDAwMDAwMDA5IDAwMDAwIG4gCjAwMDAwMDAwNTggMDAwMDAgbiAKMDAwMDAwMDExNSAwMDAwMCBuIAowMDAwMDAwMjAwIDAwMDAwIG4gCnRyYWlsZXIKPDwgL1NpemUgNSAvUm9vdCAxIDAgUiA+PgpzdGFydHhyZWYKMjQ5CiUlRU9GCg=="
        return (Data(base64Encoded: placeholder) ?? Data()) as NSData
    }

    nonisolated func activityViewController(_ activityViewController: UIActivityViewController,
                                            dataTypeIdentifierForActivityType activityType: UIActivity.ActivityType?) -> String {
        UTType.pdf.identifier
    }

    nonisolated func activityViewController(_ activityViewController: UIActivityViewController,
                                            subjectForActivityType activityType: UIActivity.ActivityType?) -> String {
        filename
    }

    nonisolated func activityViewController(_ activityViewController: UIActivityViewController,
                                            itemForActivityType activityType: UIActivity.ActivityType?) -> Any? {
        guard activityType != nil, activityType != .copyToPasteboard, Thread.isMainThread else { return nil }
        let data = MainActor.assumeIsolated { () -> Data? in
            #if DEBUG && targetEnvironment(simulator)
            let label = self.probingRetirement ? "retire-check" : (activityType == .copyToPasteboard ? "copy-request" : "other-request")
            self.recordCallback(label)
            var returned = false
            defer { self.recordCallback(label + (returned ? "-returned" : "-denied")) }
            #endif
            guard self.sheet === activityViewController, let gate = self.gate,
                  gate.active === self, let scene = gate.window?.windowScene,
                  activityViewController.viewIfLoaded?.window?.windowScene === scene else { return nil }
            var root: UIViewController = activityViewController
            while let parent = root.parent {
                guard !root.isBeingDismissed, !root.isMovingFromParent else { return nil }
                root = parent
            }
            guard !root.isBeingDismissed, root.presentingViewController?.presentedViewController === root,
                  gate.valid(), self.allowed?() == true, gate.check(),
                  let bytes = self.delivery.take(), gate.active === self,
                  gate.valid(), self.allowed?() == true, gate.check() else { return nil }
            #if DEBUG && targetEnvironment(simulator)
            returned = true
            if BearyScreenshotSeed.isPDFNativeProbe, activityType == .copyToPasteboard {
                self.probePasteboardBefore = UIPasteboard.general.changeCount
                self.probeReturnedDigest = SHA256.hash(data: bytes)
                self.probeReturnedSize = bytes.count
                gate.probeStage = "copy-bytes-returned"
            }
            #endif
            return bytes
        }
        return data.map { $0 as NSData }
    }
}

private struct Activity62: UIViewControllerRepresentable {
    let lease: PDFLease
    let failed: () -> Void

    func makeCoordinator() -> PDFLease { lease }
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let activity = UIActivityViewController(activityItems:[lease],applicationActivities:nil)
        // iOS 26 actual Copy returns success but produces no pasteboard data;
        // Save PDF is independent and other native destinations stay available.
        activity.excludedActivityTypes = [.copyToPasteboard]
        lease.bind(activity)
        activity.completionWithItemsHandler = { [lease, weak activity, failed] destination,completed,_,error in
            lease.delivery.revoke()
            Task { @MainActor [activity] in
                if let error, (error as? CocoaError)?.code != .userCancelled, lease.canReportFailure {
                    failed()
                }
                lease.finish()
                #if DEBUG && targetEnvironment(simulator)
                lease.probeFinished(activity, completed: completed && error == nil, destination: destination)
                #endif
            }
        }
        return activity
    }
    static func dismantleUIViewController(_ controller: UIActivityViewController, coordinator: PDFLease) {
        coordinator.finish()
        #if DEBUG && targetEnvironment(simulator)
        coordinator.probeFinished(controller)
        #endif
        // UIKit may report completion after SwiftUI dismantles the wrapper.
        // Keep the completion installed. finish() already revoked all bytes.
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

// Leave paging, pinch and pan to PDFKit. Only the single tap is ours.
// Commands and observations are separate so a pinch never forces a new page layout.
@MainActor
struct Viewer62: UIViewRepresentable {
    struct Command: Equatable {
        let index: Int
        var toggleZoom = false
        let id = UUID()
    }
    let document: PDFDocument
    let command: Command
    @Binding var index: Int
    @Binding var magnified: Bool

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: Viewer62
        weak var pdf: PDFView?
        var last: UUID?
        init(_ value: Viewer62) { parent = value }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            other is UITapGestureRecognizer
        }

        @objc func tapped(_ tap: UITapGestureRecognizer) {
            guard tap.state == .ended, let pdf, pdf.document === parent.document else { return }
            toggle(at: tap.location(in: pdf))
        }

        func toggle(at point: CGPoint) {
            guard let pdf, let page = pdf.currentPage, pdf.document === parent.document,
                  pdf.page(for: point, nearest: false) === page else { return }
            let fit = pdf.scaleFactorForSizeToFit
            guard fit.isFinite, fit > 0 else { return }
            if pdf.scaleFactor > fit.nextUp {
                pdf.scaleFactor = fit
                pdf.autoScales = true
                return
            }
            let anchor = pdf.convert(point, to: page)
            pdf.autoScales = false
            pdf.maxScaleFactor = max(pdf.maxScaleFactor, fit * 5)
            pdf.scaleFactor = fit * 2.6
            pdf.layoutIfNeeded()
            // Preserve the page point under the finger, clamped at the paper edges.
            let after = pdf.convert(point, to: page)
            let visible = pdf.convert(pdf.bounds, to: page)
            let target = visible.offsetBy(dx: anchor.x - after.x, dy: anchor.y - after.y)
                .intersection(page.bounds(for: pdf.displayBox))
            if !target.isEmpty { pdf.go(to: target, on: page) }
        }

        @objc func changed(_ note: Notification) {
            let commandID = parent.command.id
            DispatchQueue.main.async { [weak self] in
                guard let self, self.parent.command.id == commandID, let pdf = self.pdf, pdf.window != nil,
                      let doc = pdf.document, doc === self.parent.document,
                      let page = pdf.currentPage else { return }
                let value = doc.index(for: page)
                guard value >= 0, value < doc.pageCount else { return }
                self.parent.index = value
                self.parent.magnified = pdf.scaleFactor > pdf.scaleFactorForSizeToFit.nextUp
            }
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> PDFView {
        let pdf = PDFView()
        pdf.displayMode = .singlePage
        pdf.displayDirection = .horizontal
        pdf.displaysAsBook = false
        pdf.backgroundColor = .clear
        pdf.usePageViewController(true, withViewOptions: nil)
        pdf.autoScales = true
        pdf.accessibilityIdentifier = "pdf62.paper"
        let observer = context.coordinator
        observer.pdf = pdf
        let tap = UITapGestureRecognizer(target: observer, action: #selector(Coordinator.tapped(_:)))
        tap.numberOfTapsRequired = 1
        tap.numberOfTouchesRequired = 1
        tap.cancelsTouchesInView = false
        tap.delegate = observer
        pdf.addGestureRecognizer(tap)
        for event in [Notification.Name.PDFViewPageChanged, .PDFViewScaleChanged] {
            NotificationCenter.default.addObserver(observer, selector: #selector(Coordinator.changed(_:)),
                                                  name: event, object: pdf)
        }
        return pdf
    }
    func updateUIView(_ pdf: PDFView, context: Context) {
        let observer = context.coordinator
        observer.parent = self
        let replaced = pdf.document !== document
        if replaced { pdf.document = document }
        guard replaced || observer.last != command.id else { return }
        observer.last = command.id
        if !replaced && command.toggleZoom {
            observer.toggle(at: CGPoint(x: pdf.bounds.midX, y: pdf.bounds.midY))
            return
        }
        if let page = document.page(at: min(command.index,document.pageCount-1)) {
            pdf.go(to: page)
        }
        pdf.autoScales = true
        let factor = pdf.scaleFactorForSizeToFit
        if factor > 0 { pdf.scaleFactor = factor; pdf.autoScales = true }
    }
    static func dismantleUIView(_ pdf: PDFView, coordinator: Coordinator) {
        NotificationCenter.default.removeObserver(coordinator)
        coordinator.pdf = nil
        pdf.document = nil
    }
}

@MainActor
private struct Studio62: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    let account: Int
    fileprivate let gate: PDFGate
    init(account: Int, gate: PDFGate) {
        self.account = account
        self.gate = gate
    }
    @State private var source: BearyEntrySyncStore.PDFSource?
    @State private var options = BearyPDFOptions()
    @State private var result: BearyPDFOutput?
    @State private var document: PDFDocument?
    @State private var failure: String?
    @State private var retry = UUID()
    @State private var share: PDFLease?
    @State private var fileDocument: PDFSaveDocument?
    @State private var fileExportPresented = false
    @State private var expanded = false
    @State private var command = Viewer62.Command(index:0)
    @State private var index = 0
    @State private var zoom = false
    @State private var deliveryFailed = false
    #if DEBUG && targetEnvironment(simulator)
    @State private var nativePDFProof = ""
    @State private var nativeShareProof = ""
    #endif

    private let titles = [Copy62.poster,Copy62.collage,Copy62.margin,Copy62.reading]
    private let captions = [Copy62.poster_hint,Copy62.collage_hint,Copy62.margin_hint,Copy62.reading_hint]
    private let layoutRowInset: CGFloat = 13
    private let paper = Color(uiColor: BearyColors.sheetBackground)
    private let card = Color(uiColor: BearyColors.sheetCard)
    private let ink = Color(uiColor: BearyColors.ink)
    private let gray = Color(uiColor: BearyColors.gray)
    private var count: Int { document?.pageCount ?? 0 }
    private func cancel() {
        gate.retire()
        share = nil
        fileDocument?.lease.finish()
        fileExportPresented = false
        fileDocument = nil
        document = nil
        result = nil
        source = nil
        gate.close()
    }
    private func go(_ page: Int) {
        guard (0..<count).contains(page) else { return }
        index = page
        zoom = false
        command = Viewer62.Command(index:page)
    }
    private func close() {
        if zoom { go(index) } else { cancel() }
    }
    private func arrow(_ advance: Bool) -> some View {
        Button { go(index+(advance ? 1 : -1)) } label: {
            Image(advance ? "icon_arrow_right" : "icon_arrow_left")
                .renderingMode(.template).resizable().frame(width:17,height:17)
                .frame(width:44,height:44).background(paper,in:Circle())
        }
        .accessibilityLabel(Text(advance ? Copy62.next : Copy62.previous))
        .disabled(count == 0 || (advance ? index+1>=count : index<=0))
    }
    #if DEBUG && targetEnvironment(simulator)
    // Observe actual PDFKit output only for the explicit offline fixture.
    private func nativeProbe(document: PDFDocument, source: BearyEntrySyncStore.PDFSource,
                             options: BearyPDFOptions) -> String {
        guard BearyScreenshotSeed.isPDFNativeProbe else { return "" }
        let pages = (0..<document.pageCount).compactMap { document.page(at: $0) }
        let text = pages.compactMap { $0.selection(for: $0.bounds(for: .mediaBox))?.string }.joined(separator: " ")
        let first = text.contains("PDFNATIVEFIRST")
        let second = text.contains("PDFNATIVESECOND")
        let excluded = !["PDFSECRETLOCKED", "PDFSECRETVAULT", "PDFSECRETDEVICE", "PDFSECRETFOREIGN"]
            .contains(where: { text.contains($0) })
        let red = pages.contains { page in
            let thumbnail = page.thumbnail(of: CGSize(width: 96, height: 136), for: .mediaBox)
            guard let image = thumbnail.cgImage else { return false }
            var pixels = [UInt8](repeating: 0, count: 96*136*4)
            return pixels.withUnsafeMutableBytes { buffer in
                guard let context = CGContext(data: buffer.baseAddress, width: 96, height: 136,
                                              bitsPerComponent: 8, bytesPerRow: 96*4,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue)
                else { return false }
                context.draw(image, in: CGRect(x: 0, y: 0, width: 96, height: 136))
                let bytes = buffer.bindMemory(to: UInt8.self)
                return stride(from: 0, to: bytes.count, by: 4).filter {
                    bytes[$0] > 180 && bytes[$0+1] < 60 && bytes[$0+2] < 60
                }.count > 100
            }
        }
        gate.nativeTrace("pdfkit-rows-\(source.rows.count)-skipped-\(source.skipped)-pages-\(pages.count)-first-\(first)-second-\(second)-excluded-\(excluded)-red-\(red)")
        guard source.rows.count == 2, source.skipped >= 4, excluded, second, red else { return "pdf62.native.failed" }
        if options.collection { return first && pages.count > 2 ? "pdf62.native.collection" : "pdf62.native.failed" }
        return !first && pages.count > 1 ? "pdf62.native.single" : "pdf62.native.failed"
    }
    #endif

    private var header: some View {
        HStack(spacing:BearySpace.xs) {
            if !typeSize.isAccessibilitySize {
                VStack(alignment:.leading,spacing:1) { // beary-lint: allow fixed paired preview title and paper-size caption baseline gap from R6.2
                    Text(Copy62.preview).font(.headline)
                    Text(((result?.options.letter ?? options.letter) ? "Letter" : "A4")).font(.caption).foregroundStyle(gray)
                }
            }
            Spacer(minLength:0)
            arrow(false)
            Text(verbatim: "\(count == 0 ? 0 : index+1) / \(count)").font(.caption.monospacedDigit())
                .accessibilityLabel(Text(String(format:Copy62.page,count == 0 ? 0 : index+1,count)))
                .accessibilityValue(Text(result?.summaries.indices.contains(index) == true ? result?.summaries[index] ?? "" : ""))
                .accessibilityHint(Text(Copy62.hint))
                .accessibilityIdentifier("pdf62.page")
                #if DEBUG && targetEnvironment(simulator)
                .accessibilityValue(Text(verbatim: BearyScreenshotSeed.isPDFNativeProbe ? nativePDFProof + "|" + nativeShareProof :
                    (result?.summaries.indices.contains(index) == true ? result?.summaries[index] ?? "" : "")))
                #endif

                .accessibilityAction(named: Text(zoom ? Copy62.reset : Copy62.zoom)) {
                    guard count > 0 else { return }
                    command = Viewer62.Command(index: index, toggleZoom: true)
                }
            arrow(true)
        }.padding(.horizontal,BearySpace.md)
    }
    private var preview: some View {
        VStack(spacing:BearySpace.xs) {
            header
            if let document, let result {
                HStack(spacing:BearySpace.xs) {
                    ScrollViewReader { reader in
                        ScrollView {
                            LazyVStack(spacing:BearySpace.tightGap) {
                                ForEach(0..<document.pageCount,id:\.self) { n in
                                    Button { go(n) } label: {
                                        Thumb62(bytes:result.bytes,number:n)
                                            .padding(BearySpace.xs / 2).frame(minWidth:44,minHeight:54)
                                            .overlay(RoundedRectangle(cornerRadius:4).stroke( // beary-lint: allow 4pt thumbnail selection outline at miniature PDF page scale
                                                n == index ? Color(uiColor:BearyColors.orange) : .clear,lineWidth:1.5))
                                    }.id(n).accessibilityLabel(Text(String(format:Copy62.page,n+1,count)))
                                        .accessibilityAddTraits(n == index ? .isSelected : [])
                                }
                            }.padding(BearySpace.xs / 2)
                        }.id(ObjectIdentifier(document)).frame(width:52).accessibilityLabel(Text(Copy62.pages))
                            .onChange(of:index) { _,n in reader.scrollTo(n,anchor:.center) }
                    }
                    Viewer62(document:document,command:command,index:$index,magnified:$zoom)
                        .overlay(alignment:.bottomTrailing) {
                            if zoom {
                                Button(Copy62.reset) { go(index) }.padding(.horizontal,BearySpace.md)
                                    .frame(minHeight:44).background(paper,in:Capsule())
                            }
                        }
                }.padding(.horizontal,BearySpace.compactInset).padding(.bottom,BearySpace.sm)
            } else if let failure {
                VStack {
                    Text(failure)
                    Button(Copy62.retry) { retry = UUID() }.frame(minHeight:44)
                }.frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                ProgressView().frame(maxWidth:.infinity,maxHeight:.infinity)
            }
        }
    }
    private func group<Content:View>(_ name:String,@ViewBuilder content:()->Content) -> some View {
        VStack(alignment:.leading,spacing:7) { // beary-lint: allow fixed R6.2 caption-to-group optical gap
            Text(name).font(.footnote).foregroundStyle(gray).accessibilityAddTraits(.isHeader)
            content().background(card,in:RoundedRectangle(cornerRadius:BearyCorners.groupedCard))
        }
    }
    private func segments(_ values:[String], value:Binding<Int>) -> some View {
        let row = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing:BearySpace.xs)) : AnyLayout(HStackLayout(spacing:BearySpace.xs))
        return row {
            ForEach(values.indices,id:\.self) { n in
                Button { value.wrappedValue = n } label: {
                    Text(values[n]).font(.subheadline).fontWeight(value.wrappedValue == n ? .semibold : .regular)
                        .fixedSize(horizontal:false,vertical:true)
                        .frame(maxWidth:.infinity,minHeight:44)
                        .background(value.wrappedValue == n ? paper : .clear,in:RoundedRectangle(cornerRadius:BearyCorners.single))
                }.accessibilityAddTraits(value.wrappedValue == n ? .isSelected : [])
            }
        }.padding(BearySpace.xs)
    }
    private func integer(_ flag:Binding<Bool>) -> Binding<Int> {
        Binding(get:{ flag.wrappedValue ? 1 : 0 },set:{ flag.wrappedValue = $0 == 1 })
    }
    private var layouts: some View {
        VStack(spacing:0) {
            ForEach(BearyPDFOptions.Layout.allCases,id:\.rawValue) { layout in
                let n = layout.rawValue
                Button { options.layout = layout } label: {
                    HStack(spacing:11) { // beary-lint: allow fixed R6.2 layout icon-to-description optical alignment
                        Image(systemName:["photo","square.grid.2x2","sidebar.left","text.alignleft"][n]).frame(width:29,height:42)
                        VStack(alignment:.leading,spacing:2) { // beary-lint: allow paired layout title and caption optical gap in approved R6.2
                            Text(titles[n]).font(.subheadline)
                            Text(captions[n]).font(.caption).foregroundStyle(gray)
                        }.multilineTextAlignment(.leading).fixedSize(horizontal:false,vertical:true)
                        Spacer()
                        if options.layout == layout {
                            Image("icon_check").renderingMode(.template).resizable()
                                .frame(width:15,height:15).accessibilityHidden(true)
                        }
                    }.padding(.horizontal,layoutRowInset).padding(.vertical,BearySpace.sm).frame(minHeight:61).contentShape(Rectangle())
                }.accessibilityAddTraits(options.layout == layout ? .isSelected : [])
                if n<3 { Divider().padding(.leading,layoutRowInset + 29 + 11) }
            }
        }
    }
    private var settings: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:20) { // beary-lint: allow approved R6.2 studio internal section rhythm, not page inset
                group(Copy62.content) {
                    segments([Copy62.single,Copy62.collection],value:Binding(
                        get:{ options.collection ? 1 : 0 },
                        set:{ n in
                            guard (n == 1) != options.collection else { return }
                            options.collection = n == 1
                            options.layout = n == 1 ? .collage : .poster
                        }))
                    if let source, !options.collection {
                        Picker(Copy62.single,selection:$options.selected) {
                            ForEach(Array(source.rows.enumerated()),id:\.element.id) { offset,row in
                                Text("\(offset+1) · \(row.date)").tag(Optional(row.id))
                            }
                        }.pickerStyle(.menu)
                    }
                    if let source {
                        Text(String(format:NSLocalizedString("pdf.r62.scope",comment:"PDF"),
                                    source.rows.count,source.skipped)).font(.caption)
                    }
                }
                group(Copy62.style) { layouts }
                DisclosureGroup(isExpanded:$expanded) {
                    VStack(spacing:BearySpace.lg) {
                        group(Copy62.paper) { segments(["A4","Letter"],value:integer($options.letter)) }
                        group(Copy62.type) { segments([Copy62.small,Copy62.normal,Copy62.large],value:$options.size) }
                        group(Copy62.photos) { segments([Copy62.full,Copy62.compact],value:integer($options.compact)) }
                        VStack(spacing:0) {
                            Toggle(Copy62.cover,isOn:$options.cover).disabled(!options.collection).frame(minHeight:48)
                            Divider()
                            Toggle(Copy62.metadata,isOn:$options.metadata).frame(minHeight:48)
                            Divider()
                            Toggle(Copy62.numbers,isOn:$options.numbers).frame(minHeight:48)
                        }.padding(.horizontal,BearySpace.cardInset).background(card,in:RoundedRectangle(cornerRadius:BearyCorners.groupedCard))
                    }.padding(.top,BearySpace.md)
                } label: {
                    Text(Copy62.advanced).frame(minHeight:44)
                }.padding(.horizontal,BearySpace.xs).font(.subheadline)
                Text(Copy62.notice).font(.caption).foregroundStyle(gray)
            }.padding(.vertical,BearySpace.tightGap)
        }.scrollIndicators(.hidden)
    }
    var body: some View {
        GeometryReader { geo in
            VStack(spacing:0) {
                preview.frame(height:geo.size.height*(geo.size.height<470 ? 0.38 : 0.45))
                VStack(spacing:BearySpace.tightGap) {
                    HStack {
                        Button(Copy62.cancel) { cancel() }.frame(minHeight:44)
                        Spacer()
                        Text(Copy62.title).font(.headline)
                        Spacer()
                        #if DEBUG && targetEnvironment(simulator)
                        if BearyScreenshotSeed.isPDFNativeProbe {
                            Text(Copy62.cancel).hidden().accessibilityHidden(true)
                        } else {
                            Text(Copy62.cancel).hidden().accessibilityHidden(true)
                        }
                        #else
                        Text(Copy62.cancel).hidden().accessibilityHidden(true)
                        #endif
                    }.font(.subheadline)
                    settings
                    HStack(spacing: BearySpace.sm) {
                    Button(Copy62.save) {
                        guard gate.valid(), gate.check(), let source, source.current(), let result,
                              result.options == options, document != nil, share == nil,
                              !fileExportPresented else { return }
                        fileDocument?.lease.finish()
                        deliveryFailed = false
                        #if DEBUG && targetEnvironment(simulator)
                        if BearyScreenshotSeed.isPDFNativeProbe { gate.invalidateProbe() }
                        #endif
                        let lease = PDFSaveLease(bytes: result.bytes, gate: gate, sourceCurrent: source.current)
                        gate.activeFile = lease
                        fileDocument = PDFSaveDocument(lease: lease)
                        fileExportPresented = true
                    }.buttonStyle(.borderedProminent).disabled(document == nil || result?.options != options || fileExportPresented || share != nil)
                    Button(Copy62.share) {
                        guard gate.valid(), let source, source.current(), let result, result.options == options,
                              document != nil, !fileExportPresented else { cancel(); return }
                        let requested = result.options
                        #if DEBUG && targetEnvironment(simulator)
                        if BearyScreenshotSeed.isPDFNativeProbe {
                            nativeShareProof = ""
                        }
                        #endif
                        deliveryFailed = false
                        share = PDFLease(bytes:result.bytes,gate:gate) {
                            options == requested && document != nil && source.current()
                        }
                    }.buttonStyle(.bordered).disabled(document == nil || result?.options != options || fileExportPresented || share != nil)
                    }.padding(.bottom,BearySpace.sm)
                }.padding(.horizontal,BearySpace.lg).background(paper,in:UnevenRoundedRectangle(topLeadingRadius:28,topTrailingRadius:28))
            }
        }
        .foregroundStyle(ink).tint(ink).buttonStyle(.plain)
        .background(Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? BearyColors.bg.resolvedColor(with:traits)
                : UIColor(red:235/255,green:233/255,blue:227/255,alpha:1)
        }).ignoresSafeArea())
        .transaction { if reduceMotion { $0.disablesAnimations = true } }
        .accessibilityAction(.escape) { close() }
        .sheet(item:Binding(get:{ share },set:{ next in
            if next == nil { share?.finish() }
            share = next
        })) { lease in
            Activity62(lease:lease,failed:{
                guard share === lease else { return }
                deliveryFailed = true
            })
                .presentationDragIndicator(.hidden)
                .onDisappear { lease.finish() }
        }
        .fileExporter(isPresented: $fileExportPresented, document: fileDocument,
                      contentType: .pdf, defaultFilename: fileDocument?.lease.filename ?? "Beary.pdf") { [lease = fileDocument?.lease] result in
            guard let lease, gate.activeFile === lease, fileDocument?.lease === lease else { return }
            lease.finish()
            #if DEBUG && targetEnvironment(simulator)
            if BearyScreenshotSeed.isPDFNativeProbe {
                gate.probeRetired = (try? lease.wrapper()) == nil
                if case .success(let url) = result, gate.probeRetired, gate.valid(), gate.check(),
                   let source, source.current(), let saved = lease.readSavedFixture(url),
                   saved.pageCount == document?.pageCount,
                   nativeProbe(document: saved, source: source, options: options) == "pdf62.native.collection" {
                    gate.probeStage = "file-saved"
                } else { gate.probeStage = "file-save-unverified" }
            }
            #endif
            gate.activeFile = nil
            fileDocument = nil
            if case .failure(let error) = result, (error as? CocoaError)?.code != .userCancelled,
               gate.check(), gate.valid() { deliveryFailed = true }
        }
        .onChange(of:fileExportPresented) { _, visible in
            if !visible { fileDocument?.lease.finish() }
        }
        .onChange(of:options) { _,_ in
            #if DEBUG && targetEnvironment(simulator)
            gate.invalidateProbe()
            #endif
            share?.finish()
            share = nil
            fileDocument?.lease.finish()
            fileExportPresented = false
            fileDocument = nil
        }
        .onReceive(NotificationCenter.default.publisher(for:BearyAppLockManager.privateReadsRetired,
                                                         object:BearyAppLockManager.shared)) { _ in
            #if DEBUG && targetEnvironment(simulator)
            gate.nativeTrace("notification-private-reads-retired")
            #endif
            cancel()
        }
        .onDisappear {
            if (share == nil && !fileExportPresented) || !gate.valid() { gate.retire() }
        }
        .alert(Copy62.deliveryFailure,isPresented:$deliveryFailed) {}
        .onReceive(NotificationCenter.default.publisher(for:UIApplication.willResignActiveNotification)) { _ in
            #if DEBUG && targetEnvironment(simulator)
            gate.nativeTrace("notification-resign-active")
            #endif
            cancel()
        }
        .onReceive(Timer.publish(every:0.25,on:.main,in:.common).autoconnect()) { _ in
            if !gate.valid() { cancel() }
            else if !gate.check() {
                #if DEBUG && targetEnvironment(simulator)
                gate.nativeTrace("timer-read-ticket")
                #endif
                cancel()
            } else if source?.current() == false {
                #if DEBUG && targetEnvironment(simulator)
                gate.nativeTrace("timer-source-stale")
                #endif
                cancel()
            }
            #if DEBUG && targetEnvironment(simulator)
            if BearyScreenshotSeed.isPDFNativeProbe {
                gate.probeReadCopy()
                nativeShareProof = (gate.probeRetired ? "retired|" : "") + gate.probeStage + gate.probeShape
                    + " callbacks=" + gate.probeCallbacks.joined(separator: ",")
            }
            #endif
        }
        .task(id:Request(options:options,retry:retry)) {
            await render()
        }
    }

    private struct Request: Equatable {
        let options: BearyPDFOptions
        let retry: UUID
    }

    private func render() async {
        guard gate.valid() else { cancel(); return }
        guard gate.check() else {
            #if DEBUG && targetEnvironment(simulator)
            gate.nativeTrace("render-read-ticket")
            #endif
            cancel(); return
        }
        #if DEBUG && targetEnvironment(simulator)
        gate.nativeTrace("render-enter")
        #endif
        document = nil
        result = nil
        failure = nil
        #if DEBUG && targetEnvironment(simulator)
        nativePDFProof = ""
        #endif
        let requested = options
        let existing = source
        let work = Task.detached(priority:.userInitiated) { [account,gate] in
            try await Task.sleep(for:.milliseconds(120))
            #if DEBUG && targetEnvironment(simulator)
            if BearyScreenshotSeed.isPDFNativeProbe {
                gate.setNativeWorkerStage("source-open")
            }
            #endif
            let store = try existing ?? BearyEntrySyncStore.PDFSource.open(account:account,valid:gate.check)
            #if DEBUG && targetEnvironment(simulator)
            if BearyScreenshotSeed.isPDFNativeProbe {
                gate.setNativeWorkerStage("source-rows-\(store.rows.count)-skipped-\(store.skipped)")
            }
            #endif
            guard requested.selected != nil else { return (store,Optional<BearyPDFOutput>.none) }
            #if DEBUG && targetEnvironment(simulator)
            if BearyScreenshotSeed.isPDFNativeProbe {
                gate.setNativeWorkerStage("engine-render")
            }
            #endif
            return (store,Optional(try BearyPDFEngine.render(requested,source:store)))
        }
        do {
            let (store,built) = try await withTaskCancellationHandler(operation:{ try await work.value },
                                                                       onCancel:{ work.cancel() })
            guard !Task.isCancelled, gate.valid(), options == requested else { return }
            guard store.current() else {
                #if DEBUG && targetEnvironment(simulator)
                gate.nativeTrace("render-final-source-stale")
                #endif
                return
            }
            source = store
            #if DEBUG && targetEnvironment(simulator)
            gate.nativeTrace(gate.getNativeWorkerStage())
            #endif
            guard let built else {
                if let last = store.rows.last { options.selected = last.id }
                else { failure = NSLocalizedString("pdf.r62.empty",comment:"PDF") }
                return
            }
            #if DEBUG && targetEnvironment(simulator)
            gate.nativeTrace("engine-output")
            #endif
            guard let pdf = PDFDocument(data:built.bytes), pdf.pageCount > 0,
                  pdf.pageCount == built.summaries.count, gate.valid(), store.current() else { throw PDFIssue.unavailable }
            #if DEBUG && targetEnvironment(simulator)
            nativePDFProof = nativeProbe(document: pdf, source: store, options: requested)
            #endif
            document = pdf
            result = built
            go(0)
        } catch {
            guard !Task.isCancelled else { return }
            #if DEBUG && targetEnvironment(simulator)
            if BearyScreenshotSeed.isPDFNativeProbe {
                gate.nativeTrace("failure-" + gate.getNativeWorkerStage())
                switch error {
                case PDFIssue.photo: nativePDFProof = "pdf62.native.failure-photo"
                case PDFIssue.size: nativePDFProof = "pdf62.native.failure-size"
                default: nativePDFProof = "pdf62.native.failure-source-or-render"
                }
            }
            #endif
            switch error {
            case PDFIssue.photo: failure = NSLocalizedString("pdf.r62.missing",comment:"PDF")
            case PDFIssue.size: failure = NSLocalizedString("pdf.r62.largeFile",comment:"PDF")
            default: failure = Copy62.failure
            }
        }
    }
}


private struct Thumb62: View {
    let bytes: Data
    let number: Int
    @State private var image: UIImage?
    var body: some View {
        Image(uiImage:image ?? UIImage()).resizable().scaledToFit().frame(width:38,height:54)
            .accessibilityHidden(true).task {
                // Never share PDFKit objects between the UI and background threads.
                let source = bytes
                let pageNumber = number
                let work = Task.detached(priority:.utility) { () -> CGImage? in
                    guard !Task.isCancelled,
                          let provider = CGDataProvider(data:source as CFData),
                          let file = CGPDFDocument(provider), let page = file.page(at:pageNumber+1),
                          let ctx = CGContext(data:nil,width:96,height:136,bitsPerComponent:8,
                                              bytesPerRow:384,space:CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)
                    else { return nil }
                    let rect = CGRect(x:0,y:0,width:96,height:136)
                    ctx.setFillColor(CGColor(gray:1,alpha:1))
                    ctx.fill(rect)
                    ctx.concatenate(page.getDrawingTransform(.mediaBox,rect:rect,rotate:0,preserveAspectRatio:true))
                    ctx.drawPDFPage(page)
                    return ctx.makeImage()
                }
                let rendered = await withTaskCancellationHandler(operation:{ await work.value },
                                                                  onCancel:{ work.cancel() })
                if !Task.isCancelled, let rendered { image = UIImage(cgImage:rendered) }
            }
    }
}
