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
    static let stickers = NSLocalizedString("pdf.r62.stickers", comment: "PDF Studio")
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
        if factor.isFinite, factor > 0 {
            pdf.minScaleFactor = factor
            pdf.maxScaleFactor = factor*5
            pdf.scaleFactor = factor
            pdf.autoScales = true
        }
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
    @State private var rendering = false
    @State private var renderRequest = UUID()
    #if DEBUG && targetEnvironment(simulator)
    @State private var nativePDFProof = ""
    @State private var nativeShareProof = ""
    #endif

    private let titles = [Copy62.poster,Copy62.collage,Copy62.margin,Copy62.reading]
    private let captions = [Copy62.poster_hint,Copy62.collage_hint,Copy62.margin_hint,Copy62.reading_hint]
    // The four original R6.2 synthetic paper thumbnails, not user media.
    private static let layoutThumbnails: [UIImage] = [
        "iVBORw0KGgoAAAANSUhEUgAAAEsAAABqCAIAAAB73DsuAAAdY0lEQVR4nO17eZBlV3nf951z97f263153T2jWTQzGiEhGDFgLIQCKLaxjQUirtimXAnZKl7AQKqwi1QlcexyknLyBxUKkthUwBhStrFsgwzIWkASI0bDSDMjzd7d0/vb37v3vrudc778cbvf9HT3LHI0Yw/RV9XV75177jnn951v+Z3lIRHBj7Swv+sB3HT50UeoXe0BKQWpASMiY9uUM0TcoiAiIoWMX1GiFCAAXeWVmyy4vR8SAeKGrwrSkfU+bCub3tq+5Jot3ATZZg6JCBEbx5+rPPs4N+2Rd/9sbuc+ICIgRNY589LK049xwx564Cdz0/sA1jCQlMh53KjWjj419t4PpQ0BoorCxb/+qnv+pFEcGHvfo874jm1g30zZrE5SChHnH/vi8c/8ctJu+pfOHf34I9UjTwAiIlv4xpePfvLDwcp889QPznz2M0oka2MlQs7DyuLRT3zo3Bd+WwbdtLW4VfvBxz4w/9gXmW52zp144dd+tvXKi4BISt0yhEAbRSkiCuurTz5ysHrkibRs7k/+xzO/cFgp5c6eeeKndlee/1ZannSaRIpIkRSk5PLf/NnTj977g4898vy/eDhqVNI6J373V1/4tZ/pNX/6s//26CceJSIlJd0qYVeiVQBQf+FJe2hi4NC706GXf/oXgZQ38+r81/9g8PB7B9/2nrSylisCIAAC44Cs8dILOz/yqbs+/VkZ+EquTZE1OL77o58BABULIug/9GDcqgPAxtB1s+VKPyQAAPfCqczUHiAFAIgcNJ6Z2FV74Slv9szOf/wr7dMvuTNnclM7C3unIOlCEgJFIKP9H/0g6Lx75gmQIax+B3AAErHrkUMg2lB9EtHE4vjKd76WKe+G1BduFchtIk3itrRcCZABIokuYqA5unf2Oek3zn7+d6RXM4uZC5Vmad8dBz76CEMCIgAEpUjXUTSJlIrqkHCIBcQNACAlsZhb+tofV559/P7P/jXArQw02+ZDpoFwIbkE9dMgXMgwFE0ZRnG7Wdgxcedv/IrZlw9rzaO//blLjz8//ehPkOsjY8AUcg25DgBADAABFAAQKSyWFr7x9OkvPf6m3/r9zOQuILqVCWObnvT8gKifgc5zEMyCaEMSq0RyU9dzmf0f+RmzlFW+a5UHpv/h2yvHX4WgAyoAGYCMgASAAkBgOugFMEfI3oHlh2b/8tiZP3rs3n/3hcG3/zQpdY0ZTGPD64vwyjlEAIBseXrp1Peg8ADgMlBIMu5WG5MPv89deDxJHA37wMgQFfS+SaBTkD2AzACFABppNiV1YF+ivndScReAhpzN/ekfnv/KV+773S/3HTyk4gj5VVkUAOBNMN9NCBEASve+49z//B1voZudfjMALD/5WOLHI+//5PL3T84/e2Hvv/yFdBSrx7/iTB8UfK+MIrOvmOpHH+xH3TQGJ5EbAFB/8enZP/6vb//cXznlXQDADLPXVRRFSZJomkZEjDEAkFJGUcQ5NwzDsqybghCRgVL22NTY+z704qc+OPVz/yRuNxb+8kt3/uv/wE171y9/6oe/+Usy8IoHD9WPPtM49vThz3+nefwZEXijD/2ce+GV6vPfijvNqLJ08Yv/yRoeH3vPB8994T+apeHai99N/ubPAUjGEdP06Q/9cy1baDYazVbLsiwppeM4uq63Wq3V1dVMJtPX1zc9Pf16IdzCSwkIFADOf/1/VZ77lmY5E+//pYFDD5KSyHjnwsmZ//37Yb1iD0/c8ZFPZMp3AFBq3NXvf3v2q58zCn3cySZui0Sy/+P/ufr9b1e/9zgwRKahpiEyLVfY889+S88ViehqNnmNR68Hwqv0CYg3RKz//sk2fi+lYIzJRBApxjlDdlmlSgEAMkZKpkz18mtEKSXqCSJbV98VSrxibXXzZfMcEtGxo0d0XeeaDkCOkymXp5dXFpM4EkKWy1O247y+VnSzZRsr9X1PCmmYJmMsSeJMJiOEVEqSIk3XGWMb4W1Emza18esmRaQlt1hBV/VDpRS7OnVUSqUD3VonLY+i0DStjSWv14hfq1zhh0QKkR058vyluTml1OjY2KFD91uW3Xs+f+nSxZmL/f0DjLE4juM4ajabMzMXPvCBDx058txdBw5WqpW9e++sVCrHjv1g585dhw697dSpE4uLiwDQ3z8wODDw1NNPjo+NCykPHLirXJ68BeA350MiGh4eXV5erlYrw2okjpMgCBGh0WhEUfjKqZPtTnt2dqZcLreazZnZGdMwnYxz/vzZ06dfHR4aWV5euv/+w3/x2NedTObM6VejMBRSXjh/bnRsnGvNU6dOnHj5pYWFec7Zvn37biqw7RECACLqujY0NESk5uZm7777HqUkETlOxrZtv9slRX7oJXHCOQ/DwNCNpcWlgYGhfXfuHxkdrdWriGg7zo7pnVzXRJK0Ws1MJlMulxcW5gv5IgCUSiXLsl53/nmjCAFgcHCoWq34nnf33feUSqVeuRCClBoeGfF9n4juOvimbtAtFIoL8/OO7WSymWaz6Xne8vJSPl+4ND+Xzxc6nXYumxsdG5+a2nHm9KvvetdD3cC/++57PM998ejR6emdt8BKrxppXNfNZDKMsR7fJ6IwijKOo5SKk4RzHnS7+Xw+ThIiMg1DEZFSioghrqyuKKUcxyn1lRAxSRK/6xcLxW4QOLYdRmG32+0r9q0RotcRzxZ9bY/w9sp415arzmEvuTW7wfdmL2GvcA05ASAQIcO1feP10rX/hAAECAiYTlSqNUUEgAQEkD5cX6FiSom3V25KGa/4sE6IqVdBga7xd+2ctnRto2lcdbWWpmYACJL49MoiIsKG967Es1Exa896fcOVhqghGpwRkCIAAEWUKFqrTIAIlsYkQSzV5UbWWtjQ0Lqe1+AREAIR2br+Y9PlTaCutR5NRWc4bHFkuD5tqZrXYK7/bUZyWVPpjKXUHUBD1DlLx8cQEkkpmMsIOZMEsUJcnyda1xXC2pbQ5e4IeiRJkTI1zraM4foIOVJOU6nlIKLGEIGlw1WKFJFUhFf2CuuACDZyOkAAQiAl0soEoCHo6yyQ1gxHciANL/N4zjnC5XXM2n9aB93TJCidK7ap+DoIU00DZLnijBEQQ+SIDBERCYgIhFKKaN3jgIhww3SmnrWhU1r7tMHTGAOlCIAQMIpjIaVlmjnHGi7mOGdtL6y02xvdnzHQGGMMeUqREYBAEkmFnLGt8fH6c2hyHLJZKBTDtTGvBycEAPvySoiutFNiqSCu+TCQIlBEUsr1OAZSyiBIsrYJAJwzLxadINgxPrBjfDRlvOUBqDWdmaWltM00aqXNgYJeGmMASKSh2uoo10RIAAjztda5+eV37JloBRFLDQkIL8fDjXU3vS3WBkPIGFIaXBBII4YsjISp67ptRoZmW7qmcQSMLG0V1Fh/CYElQqYxa6CvGAduu93ijANQ2jusRXtknDFkjHNSirHUoG8YYerBbhj/+z/77q+/980ffMsuL06UAk1LrYPBmh0CKUrPMDYG0XWchACMc6UotWEAQKZyOuecMSQ0mFLCdX1EzNpafqyPaxqRWvN1JEWUz9jkNxjH9dBDvbyBKAGBc1QgMB3Ra5hDAADQNU4Ev/fNo8vNzscfOmjqrBsnioAjXm6P9SYS1gLuRl0SEChkvVlGIoUIAAoIlJCMsVAEnDMHDADOOV9LvOvR0wBV0BQyXNMRXtEbEJCSiHQ5u94wwjVj4AxN3fjD587O192Pvn33geG8qfEgkRxxPRtBz3h6JZdBryfrHt61sKTWvAoRx/rzKo6VkJS4FLqY7QORACBwnUhCp6oLARzSs4aUqCARkFo7X0ktbquNXg8h9UASUcnWnzm/+uzFyp7B3G+8c8/hHQPdIEEAZEgba/eUQz0trx1u9B4RrO9rKUIEKfy4WdcKBTBtkFIunuMjOyFTREQVB2p1FtwmY5wJkfp0b6IUUCLXWyYCrRe6L4/l+laqECXjDNFlmmMyBDpVdX/168c+8+597z9YhiRJT+pJSSQgJCIQhATQi714JQ0jImSpF6FCxkzTC6PWC8em33lYaQYnBYGvLr6kzCxyrkU+ykQC96WIFABQJKEtqJMARxixcMJGBIgJgBQp2KjJG0WYEXE+cGPNfLO/8HJmKECeS4Km4XzsiTOnWvE7904VmCyo2EJFpEApm0OOAyCLL6tyg2fSeixC4IQ6R0DSNZ64ofCjyGFuIIhpWQPNbjeWST2iiyHOdmVLQKIIEaWCSK1Zt87gziwcysGYoQAUEG5lktc8RQAAgDKEv4mXOiz7Frv1WC4bGM6PmfT9dnu+Ez72ZO3SS6edySk+OJzRNdQ00DWbwYSuDhndnYYAxJQOKACClKMTIuhACNRVbDnBdhIl+RJbqZ795rcf//FHYz8Azi2NZzlECtsxJYo4A50hAgqhhFIMQBGFifSieKYOL2ase/v0SV0NWWJi06HvdbIFAAKcU/Zvt/uHi/nHB+/Mxd7OvsIr5ck73NV9Xv0DnU4uaUa19sqZTt7WRN9QO4bYdKq6/dU9B/eZfL8W9TNhIpic9MutQpu0H4b6ycioRmqokN0/UO4y69DFV+w9i8nQBEuibiK8GHTOTI1ZALFUTS9oBVEQJ0ISAChSci2/QtMLVjxnuOD0Z4yPKsxeuVN9fSsNEvVyQ7Bmky7UFaCkZU6v6KZh6Npg0cqZxVFH7/ejCdPMtLzxrj9hsf4H3vnZ2YWLmdyJUi6ncwuUIWObRA5JZ+AqdklobeIGEsjkwT3jZOpnpcyo5N5Xnv0Sf9hvtWNFDNHQmM65UKobizAWAGkG6Tk5QHqaJ2Q17nQ8TwyWtq4Fr4+QIXFFTOOoIUrFNQTgSiZSJPOerxQdJ1KajosRMLQNO8+UU3ul4/mcY19ffrBUmCyPjU+XHceSioQkRNKJHIREqiHb2Dc1fGSpoxiLdXN6/szExJtmJvfnk0ABA1IEqCE4uEZAr0hCgAiEAAp5NvFDIYWdlX+LjJ8w462T5hCTM4EjHMMPiQAlIAJoCIggAdcXuaCIJICQKp/NEVEYiLmFWrXpz622hkaHRifG+vvzBCAIBYAfi4fuGCKNAdc00xIEqOT7l1/+q3e8WySCIVhMKUAilADrixOUigiIA2gMOQIDEIx7lWWLsz4mOedr2G8IISIADJUyDzywox1m7s33h4ag3GRXYjdRjsEzHBJJnlrTKq23nCqcAegaAwAhZJwITgpBpuzMYBhLWe7LH54sgcZ0TYM4cmTcMjIjMyeHXn7u5K779K7vMpCARKgIOAODIQFJAgDkABoIz/VRM7KWcanamhztEyhleg1kQ2q+fsbnUeOFs81Cv9Vhoqga48S8/FS3UtH7S/Nd0jjnoBIFgKghUXo012s/Ao6ICDrnDBgRhFGiMSSEQNDiwuofPOHlHXO51W2X765O7e+goWlsqU3u4nKx4KBUkUIiYEgRsXCdi3IkqZIEDBklQa2SlAqh3z53YsEM2sGhh4uO89oyPjG+uLA8t9KyDX1yYjQh9+QF76DT3j0QzzajiUH7uJ83VCR13ZcMCBhDADSQIgIG4GgYE3YVSEUSgBQhYwika3xxsTJzwitkLR3AKIytMo0B6ci6SoRx4gexRjJQTOMoFBgovDASVn68W02E5xv2UpNzb0kGzdolFXSjTrv70O4he8u51vVXT90INFOTElTiLc7PGV2qLV88ihrEYkzHkyuxGtlRKFgy7izE/X6jMjgy5EZSKmAIDNEF4AykJEBgyBBAEgFQhGD1l6Jcrkkqq2FHqW6iOACQJNMwNK3lxwlhThODBp9xpe+2LZQHrYXlRiiGx/YmJzrzlVda2cNDONdoZfJ5lsGZUPoKi68B4br4IfU7MlF63afJQafP6CxG+rdOzNi54qgtKTpL5SlTha3EQJGwyAOyup2WQk0zTCK1tqeWOieCVJAoAgRQIWMMEaRAjiQVakwBMpWITjdUXI86Hcwb5yq1rsr06UnDFUcbYWWlctASZ2r1QPCdRbGq9L7BkhsGrVDLRqGhbSbf10foh1QA6mcqsjIrbX++mezoZ8NJUA95jlUN3XYyjHtz9TaOOpVVX4scnZuUY0ktIkQWC6lxpjOMJEVSMQQE0DjjiJIIFOgMUUKsSAIwBF9SmEg9DvpsXl9Z2pEbWAzCaqXq63K4YCeRHzTr7aXWgssWVuUdo9K2DJPTbEXlbGqHUm65E3gjc0j1BC1mXKpFSOh3E2OAM4AANGYY1S4bMULhus2uM4auS068EgjL8iSL+aBkGpIKpfIVKUWcITJMNzISubZhZ3MsGOAK0hkTSkkJbqjuLaERd35Yb54Ft2RDMQza7WS3DcOY1DNs0MCZBLJZIyTe6cSdttKJA8V7xnZYG6573ChCRWp2tb1Q50BABA0PHMSTcyKT1XeP84UVUcmyu8rZqBt9e9V7x77kyJnKSlOWxxzgq6v6ZM6xNM7SW2FCKkkEgBpDU2OhUIlQnOEFpRSBqTEisjlWmm7f6iUIIr3VetMdpUDLzq/EtU77uZpmoWwJ7S/OkAaqGaAfcc+NDR0SgZEQYbwQJ8lrQJguesYG+n/9H314bQWEQIoMHR88TJqGhQzLCFWTMDmUPTPnK5T37Mo9eEicXQgzWU0J6ca6kS9plglEQq1RLanI1LjOsJtITPeTFCgiQDA0LgLfrTd2FveM5/D5ufjhQ2U3jEbGWn0ZzdLAC8XkyEij49XaXiIZEEkCpYAASClD103d7I18DcXWXf1NJbf7AcaN3TYBAID0UAk2ZNNrn4QDXLnqv2a5VIpfvamt992uNuitjWy2UiI6e/Y0Mua7HjJWLBZzuVyz2dQ1XSrZ9X3Tssrlybm5GaXUvn0HFhbmV5aXucY1TQNAhuBkMkmcdINuqdRfLBar1arnupZldYMu51xKOTU1bTvO4sKCpmlJEnc6nfHxiZGR0WeeeSqTyfQV+xrNRqnUDwCNeh0ADNO4447dmUyGaP2MZ4023ZB5bUaolFpZWQbATqdtWXYSx57nLS0t5vP5iYlytVoJozCfy6+urna7/u7de+v12tlzZ0aGR/yur2s6Y6zU36/rxtLSUhiGURgtLs63Ws1sNtdqt4SQg4ODpVJ/GEadTpsxFsfR4uIiAo6MjPq+H0cRKYqTuFJZNU2z0Wy0261isW98vGzbDgClhAkvjzYtuZa8Biu9eXJda+9JoKDajv0gMTmWhxw9PfAgILoq1M0IpRTHj/9QJIlp2YVCAQDm5mY55wMDg8ViX6NRSxLR39/vdjqNZqNYKJqmaVnW7NzsnXfuHxwcvLGj1XQ3dG0Xb+udG9gS3iTBUydXvvfsD5uvvojdWqPLgIgPTH/453/ifYd3r7+4/Q20rdkCpZBRHPtdPwh823J0Xa9UVhGRc+b7ftfvWpYVJXEYhG1sp1dqkiSu12vFYlHX9W062dJFbyjbHYZeLkkdzg2S//b1o+2n/+i+vDu9Nz88kPVW2t1O5/TxJ//ky52XWh8I2v7DB0buPzi1LcjNCDnnbz10/9aON6o2jmPDMGBDiGOMAaS/Zbiqzfcmrdckru/tXq0OATDAP//uif4j//09/Q1mj4yWxzKjWT2XXfrOAo3tkXe9Y1hn81H4r/7Ltz7/b37yvn1jWz1zm4y/rZltLEzhpYUbyvG6Tn9lO7ilZEsdIgBotLqXPOvA3gOGnTt+bC7pturDd5+c/Hm54yB0kzeVix/5B/srzeBrT716376xrdlpm2xRq9XCMEji2LQsTdMGBgYvXZpTUkVxZFmWZVm+7+eyuTAKpZQTE2XTNM+dO5vJZHzfQ0THznS7PjJM4iSby6VXgJMkmZgoCyHOnzubyWQTkURxVJ6YzOfztVoNAIiUlLKvr2TbdrVaQWT1em1qeqdlGgd3jDz+1n/aneibtsNoRIRoBU4/EOgkVldmL1Q69+wdGx7IV2suwDapdtOtLyKi8+fPVquVOIruuuvubC63vLz06isn/W63Wq0ODg6Oj0/UarU4jjTOkyQJw3DPnr3nz59DhCAIhBC27aysLE9MTKyurqbHSwCo67qmaYVC8aWXjuu6hojVWvWtb31buTw5NzcrRJLN5qrVytTU9PTUdKvV7HQ6bqczNTUNANNDuXvyyx3LmpPmWJFN27Ld9S60eT6jFTNaEsZ1N/zebPtTP7UftmMC22cLKWWq+J5BpurpnVr3YmAUhbpuMMakXNsFUkqlqHpaSw3vcgUp8cpzvvSY82pB2PeCT//py+HIWBiJRNJYjo1mwY3BFUwFvv/SmSVXPHRP+WOP3r9tJN8m4586dQIRDcPUdb3b9aWUSpFlWUopTdO6XV9KZdu257lCiH37DvT1WceOHbVsmyG6rjc8PIyIKysrnDPHccIw8j0vEcng4JBpGJVqJZ/Px1Fk2bYQstGojY+XS6VSf//AkSPPR1Hk2M6uXbtrtWqj0bhz3758vpDJ2uNZ/aJMHMuou9GFWuTFxnCOOba+4BpGNvvJ9+x44C139DLQdRASURzFgNTtdgcHh7LZ3MzMRSDKZnNCCqVUvV6zLVvk87qu12u1xcX5XC7neV4cx/V6nXPOEAzT7HY9pVS1WimV+pMk5pz7ngfZrGM77Var3WlnMtkkSRr1OhEkSdzXV2q3WlEUeq6byWZdtzN3aXZyajqfLwDAfXuHTrxc3b+zlDeNhRa/1E5yJls5NYdu+OlfvH9quHANcnMtTtOzq2vI63J76pq32gEQ4jj5vf9z9JSHhoZRKBip/XcM3Juhd907nc051+Zu2yAUIjl37uz58+cKhWIul+v63cmpqYGBQSlFJpMFuHyZaNu0uS1Z6d0O3vj62ghu8IoxUaXu+rEwGJZylp2x1s82r3OZfhsr1TR9aGgkCALHcTRN55ybpmXb9sZqV1N5r3xThd51nGu8vu0rG78PDeQvjzOl3Xh9A9p+BXw1TnNd2URKetfQthnxa5cNY3gNjf29WFvcVNnGStvtVhzHnU6HMRaGYa1WHRgYYIzl84V2q9Vo1J1MxjRNROa6HcaYEKJU6uecdzrte++9r9NpLyws+L5n23Ymk6lWK5zrROruu++5Irv+XSEEAMa4pmmMMdd1O+1WtVrJZrO5XH5+/pJtO0qp1dVVy7IQsd1umYbJNS2OY13XoyhKac3szEVkbGxszLLsOE6kCHTDqNdrIyOjt37X51pWqpRkV/l9S8rvesvWlANdJi7rAW5jvlFKXRteGmPTZono6rs8sCks9wLH9gHs/zs/VEpVKqsMmSIlhADAJIkHB4dM09R13e10oihyPTedLsMwiCgKQ2TMtixEpumalDLdtorjOKWglmlJKQYGBhljjUY9DEPDMDzPy2ZzhqF7nqdpWpKIkZERz3Pr9dru3Xs9z1tdWTZMU0qpaZphGETQ9T1kTNO0iYlyu93qdDojI6PNZsN1Xc55sVAs9vVtTQSbEQohfvDCEdM0ATGOoyRJgiC48879hXx+esfOpeWlaqUyv3DJMs1uEBQKRc5Yx+00m43yxKRhmn3FYiKEUqrVbCpSQKCUHBgcKhSKtu0AwLFjR5MkKeQLs3MzQ4PDwyMjc7OzumG4nfaPP/DghQvnT7/6ytjYxOrqyjcf/8aO6R2NRkPXNcMwhFRB15dS6rr+yAc/vLy8fPbs6cOH33Hy5MsXL140DOOuAwfffN9btiLcxkqjKEr3JtLtCSFEkiSca47jAICUUkqplEq1q2kaIgoh0keOYwOg53m6rgshOGOapqX+QUS6YQRBQES6rqeuq2malDKOY8uy0s9JkqRdd4OubdlKKc55FIVCSMMw0r50XeecCyHS9UAYhkpJXTdMc/OhxTYIpZSzMzNKySAMgGB8otzf33/jRv//In8Linsjr2zjh3OXZgEoDELLtgkgk8mkutlEIFPZQmJwSwXYGBI3xsBNFHQToV3/QFunYWtNuDrNuQ5rU0rB2kbT7So/+tniNp6cG5Q3EN7+8gbC21/eQHj7yxsIb395A+HtL28gvP3lDYS3v7yB8PaXW40w3ZW7lXKrEUZRdIv3Td7Yp7n95f8CpR+51vlm0HYAAAAASUVORK5CYII=",
        "iVBORw0KGgoAAAANSUhEUgAAAEsAAABqCAIAAAB73DsuAAAWKklEQVR4nO17aYxdx3XmOVV19/u2flvvFFdxE2lSli2ZkjUeKbbkDMabEGRHkGTsATwDJ554MDFmnJn8cBDHwWCcySBAjCA/nIyDGII9kO1IkRV4gRKJi2Rxk7l3s5u9vO63v3e3qjrz47KpVi+kJFq02+gPBMG+vLeqvjr7qWokIviZBvtJL+Bth1j9SN8pqSIAIr7ts/zMa+lKGSZKH5uaVlojINx0f4kAAdK3KP1x+fsEa3y+9BABlCbfMt8xPPh2i/E1hunsUquXJi/GUt1sYrzxFwCAyRkDBKBEk9QEAJyhYBhJTQAMAQgJKN2I6xMhSKmq2ezB4cE3xY+I3uyOvMYw/Y4hjLlMa+AMOWMAoInUkmkiULpEeL1qIwJDJEJaokBEYDHBWSIVIiIwAEJEZMgAEFmiZN4Vb1Z8N+gtp3pz2iu1lCOMuawbxowxznT6PdHrGCEiRwREACICTdc3QCrFGDM4r7c6Wd/dt23cMsRCs3N1vgZACMgYcsYQAUAnUnlCpQMmSZJOZBgGYqrwCABaa8ZYHMeIiIhC8DCMbNtOn6fEoiiyLOsmm7JMS4kQsd0Pf3jh8vv3jfZipTQJzq5L9zrN60xTK0VErQkBNBFjHNFIOeSYVS6X8xlfSzlWLXHZ73aajHFI3RoCZxwMMA0i0gDs9OmTZ06fJqL3HHlw69ZtqTzCMDx//tzMzHSpVDYNY2pqChFrtflDh+69dOliqVyuVgaVks8//4Ndd+8+fPhe07TWlOQa0eJLTx+dWVj43Uf2G4J3IwWwJK3XeV1KpXlDuIwBopZKd4N41DMt31FKk9bARMHmbqSQIQEBpSpNQAqFTIVTHCg5rttoLM7MzGQyWaVkp9OOovilE8cBodVqFfKFf3nhn/O5/MDAwLlzPzJNs91pHzx46Aff/26xVL42PV0ul3fs2JXK9hYMGaJr8L/+wdmJ+eYTB8cf2V6WmhK9pOiIsDxLeM1hXhexQHA5yH5XN2ahuhWEqaOe2Z63dIJIiAhIWulYAWjJmJ1+7Hru0ODQ4kKtUCjkcjmt1cBAMQrDZ5992rbtOIrGxsYrlYrWul6v+5nMyMjozOy1drtlmhYXolKp9PsBrBNdVzLUAF3izDKfuVD7+tnZ3zi85bPv25MRCHEIWgERAMaEOo3XgLAkGCCyXbs1Ncu67czdO6F2FbpNMG3daTaCqKeZIupIDBQNOWzcBlCJQiuNSMViyTvkF0ulnTt3AQCAAQAA+NgHPlgqlVutZqlcHhgo5nK5drvt+75lWbl8Xmu9f/89Fy6cU0p5rruaW4plEZ8IEON2849+/5N+r3mxMJwx+KutcKxSemDXFi+fNTgjzrfwZJ+dsFR8iDqVPJDS0OTWwnzTOPnSxJEP9BNVMJGSZDLQcwmPFCjSiaZYkVbqQI4/kNOl3IB3+EOIrN/vJ0lMmvKFQrvdIqI4jnO5vGma6637jWNlPAwIT7a075RdhX4p/5DdUa1r/R/O96TM5DIC+YmhLS8NDr3LVT5JS0c2KQCYkMaLfR7YYmdmdPjEl8/mdpzPD7Mo4MIQDOM4bPWDfiQJSBPFUp25xp/1rSPbC79BgAgvvXT87JnT5UqlXKq8ePRfBOeZTPbRRz8wPDxMt8rsrjsvxPVeW6mlMeFzc7rZW2BAWk2aQniOYTHM6TBrtMaE5sPxyejSSDm/fXRwZLCctYRG6BLv6Pixu0YLJJmSh1/952PvekJoZFIzhjGhshzbvp4oZBEZYBR0p/oynbTf6xmGUa0Ozs7OLNRqnu/1+33TMpExuFWIv2UCsCoeCvHRd5aisNh2c6EypAYDdahBIVcEEwRcy6pPCuDyQrtrOIMjQ37GZVoXC+J9B7efPnuJOD8wdfrRdz96Zt9hN+opYITIEQlIEVqoSWnGeau1OFrI0JJPrg4OObZj2/Y9Bw46jlssFs+cOf3ww+W3kMTcgqHJFCu4Gad0oOJ2/dFYamFZUmMgtcGAIV63PwQgDUrKJOk0WoTokX7u6KtTM4uw68g5gTOzzYYzmxjQk8AQGDINyFUcgSE7DQZJvb5o5T39np/jDB566GHbtrvd7vadO03DRMQ4jrudDgAydrtZ66p4SPrU+aut3qXm1vxieHJvJV/JZmZEHm17PhZKamYYWpPBkSEmmhCZJkLOrnX7Z16dzDumGr/3uvvp9gLOXYGB1GHQG9CBZcpms351uu1DZ77dL9+1PSUwOXlZK+37fhzHtuOUy9UoCqSMr1y+UKkOu657O5JcZYcKHWTcoiuznYxIvl+rD2Udp5AtDw/1eobgJveyzVaPmxYRMYZpaZGSZIV8B0krJRASgqgtmUoyRtxq9SzO6rXZYlbK5jSPbS9rMaZb6rofz2ZzcRRxzjPZLGOMMeY4LmmyHcc0Dbi9MnJ19URxJCNFjVhtGcesLXuqx2SycLVrqyQSOd0rxMpOkhwDpQml1gyQMdCaDIYFAaEmTdiM9bgZTE1fxSyfm+nsyZMV9GvdeKJtZTyIm8liM96z1Ujj4eDg8IplOI7rOOuGuNtiKBjUQtENEoPDlRr2IlEuiNqiLmSh0VXVQuPsj+YzhWzbGHH9DBEopTSBaQildU/phlTCFAZQt9lAY9YPunu2lhdruhVHrmP3+y7nUSfAdld1A2x09Gs57xKWVwxwe9K7PuCKGl+TrjWaWmkgrQkY5wZHhiAVKWS+zcMwASBFiMIgTdyyAQBlTACEjDte3GoYrqeS2FABIbctoxvGnCEgF4hhnAAAARIRZ6wykL9FoX3beFNdjDXq9mRmAoCMobsAAOLg0l99oTd5Dk17+69+ytlx4Me40LeMVb02IgDoTl449+XPX/qbL8WdZroFV5/6youffuLYZ36hceY4EWkpAaBz+dXv//vHJp75GhFprX74hU/HSu34nS+UH/nYyf/9B3GnSaSJNK2PO86QCBD6U5dO//GnzGxBdlsn//AToHXthe9c+/b/3f+fvrjnP37erYwAEOO8c/HMuf/zB0P/+sOq10FEHYV2sbr7k3/oVEaqD33QzA1E89OIDJdSqjVxBxjC8h3VUhLRub/8/OWv/nn65OQf/87Mc984/cXfa549sew9RUThwmy4MNu5dPbl//7bRKSVujFC49TRo59+QoV90reQ4R3A631pWlzPTxff+TBpBYDVhx6/9vTfc8dtnjo68bW/RMa2PPHx7K4DQGQVqwCQdJqkFBAhY6QVch7V589+6bO7PvE5ZjmkNeJPuOm8YnoEANIaGSLjyJhdGpJhr3XmxOLx74188JeK73rfmf/1+8HcFACkxISXIdIqiSDtL3WaL3/uN8c/8pvFww+Skriq4k6R7u7bzS3F62VIBACGl4mb9dQmURhAYJWq93z2z4xMAQD6Exdqzz89/pHfShsZ3LSBQEchN20iOvs///PIB35h5LFfBADka7RIUtwhCwSAlTJEAABneEtv4hwgAmDSbljFqlms9q5eXPoCtUxkv5uu1MgNAGnV7wLA5JNfjtuNgUMPLh7/3vTTf1d/+XkAiOO41+uFYRgEQRiGcRyHYdhqtZrNZhRFt7HyZSpA9NqfVVixzQgApfsfPf0nvzv8+C+aueLEk1+uPvxvrELlR3/233b81n+JGrXF49/f93tfbPzw+fID75/73jdnvvNkf2by5f/x8dGf/xXueKT1+b/6AhOCWTa3XQBoNZuNZkOItDEBaSdibm6Oc57P53fs2PFW5bnsq5sXkCvsgUgjsqmnvjLznSeZaXlj23d94nPMMOd+8O25f/o6M50tT/y7zPZ96cvdiXPRwpw7vAUYN/yM8LJaJmyJzNKAhIj0+gYuQNqJXKM1dksQaR1HlITMchGZVknSWkgtggnTyJVuwTAdAxCj+ryOQmdo/MaTFS+sOXn6nLQG0oBsPU/zVkEAGDVmo/lJZrk6joAUMMPwc6QVacUsxymPr1jbGgyJCEgj4+laEREQ0+CRaj8yfl0OAER66RxjJWcEAFxj/FSYNyR5Q7y0Kv++8eR2PNPGPF27yZpX7cUaDr3VanLOAUApZZqmaVpKKa11EPQ544DgeX6/39da53K5MAyjKETGGDKtNQAwhkop0mTZtuPYYRQlccwYlzJBZIwxy7I4Z/1+YBgGIvb7Pdf1TNNsNBpCCCklETmOg4hhGKYHeL7v8+Wx582IdCVDpdSxY0eJdK1WMw1zcHCwWCpfuXIpk8kWi6WrVydN09y9e89LJ44HQfChD3/01KlXXnnl5WKxHIUB49yxnYFiUSlVm58fGh4aGChduXyp2Wp6nlev1xljvu/v3bvf87xLly4yxrrd7tzc7N69++69975vfONJ13VHRkZrtflCYUAIMT01FQT9fKFw5Mh7i8WS0prhaxqridgbSG5X+1Jqt1qA0A8C13EQmVJKSck5d1xXKSUEtyy7H/S1Ur6f6XQ6zWbDddwkSbjgpMmyLSGMXq+LgI7jBGEQRREXgrSWUnLOK5WqEKLZbHLOOWfdbhcRK5XqwkINET3PB4Ag6AsuEinDMBDCyOXylrV2d1hf9wjrMl2LYbsNAIZhWJaVJMni4oLvZ2zb5pxFYaS1NgwjkUkYho7jmKZlmma32/V9/+Z7eZvoRPqFs7NXzl+ozc3VusC12rZz20d+7uBg3lpa+drKu5KhlPKZZ/4hDAOtdD6fdz1/bnamVpsbGR0bHR1bWFgI+v3BoaFetztfm3dshwthWda16amD7zi0e/dezvnyzcRb+dLVb6aGt+yogRhj33zp2rNPfcuZeaWq5kZy2GlEGunMVA/v/djP/8qHDIT7tpYs01jzZH2NFbRarfSYkkgLITgXvV6Xc2FZltYqDCPTNBljUiYIqEkDgGGYWivX9VIXtSbWCwnrIc3NGeJ3T048/Xdfua/z/NbhwS3vPexV872phavPH5s6f/7rWz9e2XXPhXPXMEz+/DOPD+Q8WtV3/KmOFqkv+dO//afMd/7kvj2lgLIY9dGIm0bp2BT2dj0wN7D/Uwfzw6XMr//Rtx67f9unnrhPaeKvbyKv9KVEFPT7UinDEERARJ7ndbtdAFBKGYaRVrRCGFEUCSFc1009PgBKmXDOGeNJkqSn0GypxFdK+b5PRL1eTwihtVJKua4nhIijKNUtpbRt2+nBdRoqHNdjgo8NVv5iy8ebdzljObw2vRhGqj92oHOoJJmIL1y41jIP3j38yKHRMxfnAIDdMh4S0ekzp+bn53u9zt1373Ecx3P94yeOBv3+7Nzs4ODQli13zc/NaSIE6HY7777/Pdu2bf/mU/8vk822250kifP5/LXp6VK53Gw0PN9P4yTn/MGH3mtb9t9/7auu4yktW632u991/+jY2MSVK5q0bVmL9frWrdu2bdt+4cK5IAiuTU8/8uj7DeHtH83t3zV0OjM+xeTwfmEbotuJo67Mu9RkvNtPAOBkPTmydzQVO7+llrbbrTAMtdau62azOQCoLdRUkqTvmYaptVZamZbFEOM4HhgohkEQhAFjjDEexxEA+L7fbrUBgYg455xzx3Edx1mo1ZRWnPMoisrlim3bnU4nSZJUO0zDtB0nCPphGHmua1oWACwstD7/D6dpZLQfKGS4Pa8yJkx2RERcN+arjVZgWBeutf7iP7zPd+30xsfNGKbRAhEMw4jjJI5jIrJt2zRNIs2QSaVkknAh4ijigudyebieBon03oTneZzzXq8LAECADJVSSirDNBBRKW2aplIyNYEkiR3HsW2HMdZqNaVSDFk+n0+SJAj6rusJwwCt/+tXj09ly4lmQRibAkdy3DVAMdGJaPK7L+6tZj/9S/dXBjJrBoxVOY2UL7zwPAIaplkslpI4npufDcMwm80mScK5qC8u2Lbjel4Yhs1m4/Dhe/fs2ffcc896nh/0+1LKwaEhzvn09JTgwrQsztjC4oLWulodzGaz8/PznPNOu10YGIiiaGpqcueOXUNDw3v37f/Wt57q93u+nzl06N7p6akrVy4//vgHq4PDyNj+8XyrE20Z8qdazlw7mu3qvRU+t9C9cn72k//28OPv3Arr36pZQ0vTbDBOYtO0LMuKokiTTntKURRFYciFcBzHdd16fREA8rl8GEVaq163JwxhGIZhGHEcSykBwLIspZRhmFImnAtEiOMk9UlLToVZlpXL5RqNOhEppRCZaZphGGQyWdd1AWCm3vnM356ggawleL2n651o15Bbqc/9qwNb3v/ADk0Aa/mYdRkS0NzsbLfbRQDTtoBgoDBg2baU0rbtNUd5W5HG8ctXa0cvN4JEG6SG8vZd4+WtleyN/70J1rBDALh44fyJE8fL5bLnZ1qt5s4dO8fGx7XWYln9/loWsipxQbxZfbP2OtbPfm5CQ2u65RHquhFfSpk2GpSSwjAEF7Aq1VqxlDVr2dXLfWsgIr1sVHaTXHvFvD/NOc2PBWtUwKm5B0GAiForpbQhhCbtul4URXEUCcPgnCmlpJTpbTXTshAxjqNsNqeU6vV6SkpEZJzFcSyEIYR4u4uP9bBGTjM7OxPHUb1eD8Oo2axfnZzcsXOX53lSSinl7MwMIPieLwxjcXHBMEwAGhgoImJ9cfFDH/5ovb547OiLrXZzcHB4dHTs1KlXiMg0jPsfOFIuV+48w3W1NI7jMAyUVFEcOY7jOG6/3zNNCxHSNFVr0lrduCZpWZZl2YZhMMbmZmf8TDa9Jplelk2SRAiRyWTegPHc0jv+mBjeeawXsm/zkzUYxnEkhJH2alObFOK6MiulAIAxppTUmkzTTJIk7U2kSLM8ROQ87ThS2kHq93uO4y7v/0opGWNaa8YZW3Y+FcexaZpa6zR+pAUNACRJkh45EpEQIvUC6d3ZJImJIF3AaoYr7VDK5LnnnrUsS2sdhZFUqt/r7tt/Ty6XHxsbn5y8sri4eOnSRcs0ozhOS95WqxkEwWB1kICGh0aiKGKMLdYXpFREJJOkOjiY8TN3bd2GCMeOvdjr9nL5/MTElZGR0Wp18Nz5V23T6Qe9B4+899Lli6++evaXf/nXpqen/vEfnx4ZGel02pblGIYBRO1OWylpW86HP/KxixcvnD9/7oEHjpw69crVyQnLsnbv2XvPPQdXS3UlQ0TcvXsvaZ1eaVYykUo5tmOZllIqm8khMNu2OeNRHDmOa1lWmqx7nscY8zwfAbr9bqlUSqREAMMwDNNMb/0IYQxWh3AIHccdKAyYlun7mQP3HIyiGAE83x8bG3ddL46iXC538OA7yuVKHEdKaSJCAKmk4EIpFQT9SqVqWabrujt27CwUCkRUKpbfqJZGUcQQozjWWmUy2Tt5EvZ2YNWdqDh+5plvI2AQBo7jbBm/6+7du4UwbtgArNVsf0MWvzLdWekz0/HT1lP6j2Vj0g1hLF0AoPTC+43D1vUuBqzZiWoqpYggDeuZTPbHcpP1J4WfomjxNmHtrG35jxvdDn/2Zfiz//uHmww3PjYZbnxsMtz42GS48bHJcONjk+HGxybDjY9Nhhsfmww3PjYZbnxsMtz42GS48bHJcONjk+HGxybDjY9Nhhsfmww3PjYZbnzcaYbpryjcSdxphlEU3eH7LZv3aTY+/j8eTBVklLlgTgAAAABJRU5ErkJggg==",
        "iVBORw0KGgoAAAANSUhEUgAAAEsAAABhCAIAAAARG8vtAAATSUlEQVR4nO1b2W9dx3n/vpk5690v950UqcWWJUV2nD2ptyBo6wRp4rYPfShQtHkJGvSpfclLH/pH9K1ACrRFiwYJki5BEtdxvGTzIjORLMqSKEq695J3v2efM/P14VCLSUokZScOA/6eiDlz53y/mW8/QyQi+J0G+6AF+LXjd5+huO9TAkC4W40RNx/cGkQEALzzg206j4h3TUYijYgAm4Nbnj4wjfsAd7DDbOQe71NxwC13+zgR7V3EfU1+j9jpDLN3E8lB1yiUo42acPPe1bejZm348SeBIwDUajXf9xBxcnLScVwAQEStted5mfSe5+VyuY2N9enp6cFgYFt2qlLXdVdXV+fnF0zTrNdrpKlcKSulPM9DZPl8PpfL/doZklLNnz3PbZdUygyrcvqjrZ//nzU8Xjx2WnrduL3uTEwDwPp6/dVXXxGcP/PZz42MjGqtoyhsNptvvvG6MMT09MzbFy4gw2Zz4/HHP3pp5eL0zOzx4ycuXDi/vPzW6tUr8/MLL/zo+WKhODwyurJysd1uGcL44he/tHT0GJFGfD+9w11rEQFAtH5d5IqkVeOF7+gkSjobY098QeRLAKjC0Bmd0jIBgMnJqdOnTjuOE4ZhGAa+7/u+X7t5o9VqNjfWW81mEHj1Wo1z3mo15+bnTdOsVCphGB49eszN5RqNuuBifGIyjiPf87RShmFkevu+B6+tZ8hsl1Qq3IJRqqIw+itv5Y881LvwerR+QydR1KxZI2MAkMvlTct2XPfIkSOmaWW/bbWas3NznPHq0FClWq3X6zJJSqXy+PjE+nrjZq1WqVRv3ryRy+VSpeYWjszMzL3zzsoTTz3dajanpqZX3rm0sLhEAPo9sGTbzPvdnoYIANpvvCwH3eLxM8HN1fLDj5JSOo6MYgU5B4A0HAinkE3XWjPGbq9ARIyxux9tl0CGgdZk7WhvpOF91c8MO/nS+4C0inzuFGAP/jBb+e2NVi+MOGfZEOMCEZRSWmtEREStKVsGGSPSQAAABAB0x53T3REJAPDW0LtlZwwfGRuzBL97/lYtVUrVGhvIGBExxFw+3+10Op2O7dhzs7OOZd5ec1d3n004d+PaartlcrGpe3iX6HRL3LulRLQ4y2jGKREQARgMGWKiaGdmmztCphBLQ1VL8LsfbWWIAHbc0UkEjHHDoqgl+t1KKpnP45uJPXd8v1FszEbMc1NwBsAQCSBVGoDo1kFgZhy4KScCAgAiICABIyIC4IiKtNaAyDSRYOxOyEZAAATURIJzsU2+7Qx1sVBAVgJESlMCKI5MIBeUJpQZyT4pjjlMB0oI5LiZwWi+1TIQMSOPAERaZ8+JlNJccEToe+FIKb84NWEZotbqrne6mYIIxjhHhgyAlCJkJJC2yLiNITfM4entgt6VmO2DntZw9WZtqco0aJlqzhEA8S5NIwJEQASGCMiAMkCqSXBOhIZhCI5tSmYnhqvVMqVpaWbcgSjwA8aQSG8qAmOMI0PNdj1DgJ1C0t2WvWfPRADI4J9ffGsqJ7/++Y9YXPhSbSoWEZEmICAEpDsGeVeKyhgyhmEUxJE8UnWcfE4lkkihMIfzViT7yPhtU87UFhnje2K4owvJxpBg+y7dGwjgmuJfXl0eBMlffGzp7GSJABOlb0UtvGVFt3bkzu4QKCAiixvaAog8CvtUHgMSOpXC6xQhBQSGyIBSrVNJCBqZwM0DuLPY/WuLbSAgvb9wHAATudwPrrS+t7L+7EMT//D0QzlbQCyBFBAQgASmaYddJSJh2f0rl/K2YQ6PwI2L4PfAtKC3kfqDmJgmCjVECkoGlgxINSlmbFexfTIExJ3i+H3wUNo3BmtJcagtxCtvrvxVx3vusWPj5byDQEBFTnMstJEUIAEQbPobEwmIJGC31kpBtexRGcbl3pqSybWQVmMeaCSgSEGkwEL94TI7m9c5I0HS75Eh7T1DyE6lHPkLFrfyojIxWoR49fr15ks3152i61jaLabCKk2OPVbECUyETjkRQwDA64q/5jG/wCZYsfT9b/63tZgQCgRElmpIlfKi2I8lkFaagiT96Ro7WnUfGc59/hF0bzmwB2O4DyPMXvOfG+KHb6ui2zXOdR2TV00oW6IcrY2YqkrqyHj1O83g3w3n1HhppJCrWszScqDwhjaafvL7J6Z55A81b8ysvPG9iZPC9wzD4AyCOI1kuvkWAI6IQBebXjvFZxRtKV73yRBp7xSzsLBUNbxhiFw3kKAIBgDdkCQb0hIZQ1EDceMa53jesWfmp2eOzFVHJyxTgNKTw+wzJ6ZfunIRtf7UhZevnfmUb88YWhIgIDJEQNAaGAIHQsbjfidvsO3J8H7PcB/ILOr0IyO5yuND1bIqTTYTtAQjAKk0IjIivRnuAYmkTAUSJbHSKkrViXLZS3Q/hcbUUo7R8OrF5tGzXKlIIyBwxogACARDPwwQyfND4HEqY4B3pfX79aW4D09KBIhvX6m/cOHyo3MjdrkLaE2OFDxyIrAIKFaIiBxRA5oMEDHU2BtECICI//XyL195ednkqM4+R9yIlFQbzdRgGpgmSmSSY8ySvRspa6+3bdls9aMxpvFzX9oixb49zT7mIgBAnOq427wIcamxttEDNTcaobCmZkzTWe/QUMltxpoBccG1JkDkiIoIAbRp9ZLUZqg0iTQBw5SBBE1DphxEWoaeDtpRjpW8S9drZDvIk7RtlJJtnmL/0WLPziabyVOYrdiN2Bgp0sKoXNlYHy1boqd8bdkJcHvWlLonDcY4ImkA0oQIiAhEtiGY0kpTCjgIgzymwaCjDd1c785XzcZ6yzbDDU9bBifTjoLI2p53P1C0UPv6wbW299PLbUkBSioISrhxpeGPhL2Bz0YLyfLVy1KYqjAjjbLJQarNaMQYSqUNhjYQMSTCIAyOY+3GzfWHFvLtWljphQWBl9q4HjBi3LzZ8aN0fgoZ8i0C7NeXIhPWHudm0eKPnnzm5OIJ2zIFI5lSIccc1JZrdwZ6pESJ1L1ACcOMzaplW0prIiAAR/A41Yp0qoEhCKR00J4yFiLNl+Yqb1wZWIYWwnwCeKvnE6HSoLUW3LAMM5Pzjsi7RvAtE+7u4d6eslne3epiZAVCVuD8xvqi98I+uxgfBJTWWQGyuVW4WT7DTn6Pb4uHuzO8dOkiEXieJwTXWk9NTRuG2Wo1c7ncYDAIwxARZ2dnoyi6cP5XHzr7WLFYfOutN4nAMAyttSZtCGEIQ2sKAp8LMTk5CQD1Wk0YBgJEUUREjuvmcrlcLj8Y9JMkIU1Kq06nfezY8UqlelsjNs30VrW1vbO2Hfezw2zdWq2GiI1GHQhY1m5L0yuX35lfOFIslvr9npRyZGSk3W6vXludmp5xHefixYtxFLq5fBj4yFixUCgUS67j+L7v+X4Uhpyzy1cuO47jDQZRHGmlS+Xy5OTU3Nx8s9kMw4AxrtL0/Pll13VLpfLthhXi9g8lmyXYvbBvLU1TmZ3P/bdGKQUAiMg5T9OUc57JlqYpY8gYJyIpk0xYpRRjTHDOhbhtw4io0lRpbRjGZusGYN1T9Wa30Y0g1RMjxUfmStkbdfaTB2O43mjESWyaplKKtC5XqnEceZ6HgFmPEBnjnBuGYZpmEie9fs+2bcu2XcdNksT3vXK5EoVhqtI4jvP5AmNIREEQlMsV27a3bM29PNOLFzZ++PxP6ud+UvauRimLYx3y3PRHnvraV54t5CxbbA0Se2KYve+73/n21dWrS0tLju3U6/XJySml0pWVi6Zpua7DheCcJ0mSxPHo2Dhp3el0er3u8PDw7PxC4Ps3rq/NzS8opTxv0O10bNtxXAcI+oP+zMzs2bOPmaYJ93C5mw0pgH97ceXVb37jY3L54bOLMyem0n7Yu9aov/7Kt4KH0s99NfG8Wdv4mz/9qG2btK2Yvp8dZm994omnUpVyzh3HTZJYJtJy7FOnz2QNPM4ZaWKcS5kIIQQXjPN+v2+apmmanPNjx44zxkzTZIwlidSkOWNak21bcRzfi9smQyCGuNpJlr/7jT+zf6Kro9RLBo1moujt2uCyOBE+/eenx8qnTg7/3T++6LrW1/74I9u1YPeIn8vnb//tOK7jAABY1fvFfde9U6M52Q92Qj5fuCc3utM7LQp9xVj8n1zx0yeH1tb77TeuxSML1x/+g05+SsWhSMNPfOjM154L/vUH5//6uccZwy0N8t0Z0i1kn9AKhSIABIFvGAbnQmutVIqIhmHe9iVCCCJKktgwzCSOTcsiIs651jpVKUMmhLj9zSNLIZIkFsK4/bWDc36LJ1ZzxumzJ3/Ohxs2Hz2estO2p00vVEUmm753oxMAQF+xaiWPiPvT0gzLy+e8wWB1dfX4iROGYZZKJQA8d+51Irq+tjY+PnH8+InLV94RXERxxBA10bPPfsHzvJde+rHrup438Abe2PhYo9EQwmAMSWvDNEmTZVu+7//eZ54cGh7+9re+aduO5w0YZ0rpp556BgAuXDh/5syjlUp5JsfqaZBivhXzKREft/0ridGTfLxkpGvRS8tr//HK5a8/dxZ28lW7x8NKpYqAc/MLrpsbGhrO5/O+742OjiGi6+byubxpWYuLRz1vAAC2bUdRXK83qtXq3Nx8HEeVajVNpGEahmEWi8U0VWEYaK0Z46ZpjAyPJlJqrU889HAcJ1EUImIYhvl8QaZyemqacQYAk6PV+nLfHTe63XB9gJNFo2yjo5Q2S293rr7+Ty/+5ecf/eTJKSJg25qdByBrA4Daeu/vn788tTDa9nRjIFOljw6bgsP5y51FFv3tH56slPPb9TPD7md45cqVNJW9Xnd2dm50dGxt7VoQBK1WU3AehGG1UlVaVSqVZrPpe55pmowLwxCWZfu+H8eRYZq+5xnCiONoaenowpHF5eVzjUZjdHQ0iqLBoH/kyJKUstGoG8KQqXQcp9frKaU45+VyeXZ2bnh4ZGKkeMRlP/vVjcnRolB4fd3X0h73Nh4m+uqXPlwp55Umfo9W9S52SERRFCRJEkVRr9stlysAkCQx57xUriRShlGYpmmhUJyamr50aSVNU6Y1Y+gNBgNvoLVCAM5Ydai6srKyvrE+PTObpiljrNvtSimV0t1uBwE9b2AaZpIknPMgCIrFos6SWq0BgBC/8unFkZ9ebYZyCtJPTuL8XOHU9Mzk0OaXzHvRg4OipfeCJkDY5UPt7lr6zjuX+v1+mkohDASQqYziqFyqDA0NTUxMvvXWm5430JqmpqaLxWKr1Wo1N86cOeu4bpIky8vnEEATua6rNdm2PTc33+/3isXSrpntFrmJNpNPuBUt2WZtsUt5sXu06PW67XY7SWKtqVqtNpvNTqc9OTEZhuHExGS/31+7tqo1pVKWyuVer7e6enVx6aiby5mmaVnWyspKsVAgIs8bFIslAKhUqnv8fvzuEeC3B/dTVe9VSzPjyap4rXVmHkKI7KIQIkoptda2bWfmwxm/vd/ZH1LKrMLY0iX4dTcB9trF+MCbEQ+MvZ5hEPhCGEQERGEUARDnIp/Pe54XRaHr5tI0lTJhjGlNjDEheC6XJ9JKacuyiCgMQ86573vZgpxzrUnKZHh4ZMd7Ke8XdrfDRqMeRVGn05FSdrvdRv0mIi4uLQEwKRPOWb1e11pblmUYBhCkKu20O6VyqVqphlHYaDS+/OU/4Zz/6IXnNela7eZTT3220+mc/9VypVLVWn/8E5+sVofgN3o38d3IinopkzhO+v1eln8PD4+YptnpdEqlMue83W5KmXLOtVIAkEhpWVaSJI5jm6aZzxcLhcLVq1eVSnM513FyiBBFsdYKAEzTLJcrWar9wTB8X7CX65Z7lGSnduadRzsMvheGv8lrog+M3e3wtdd+niSJ4AIQBoNBVvscPXrMcZxSqXz9+loYBhsbG1EYer6XzxcKhUKzuaGVkmk6PDTCOCsWS/1+t1gsRVFEpMMwklImSbK0tBQE4eLiouvmfvnLZSmTKIq01p1O+5GTpzzfu3nzxujoWKNRP3XqjFLqxy++8PGPf2rhyJHvf/9/szw7iZNypZKVkd1ue3p65syZs1v2ffecJvD9MAoL+aLSSmsdx3EUxfV6zXXdXC4vpUzipN/vAwACaKWAyDRNAJSDfppK1Mw0jeGh4USmcRwHQWAaBiIUi0Up02KxGEWxEEbWJnUchzEmExknMWnijAdBSASmaRERF8IPPKWUUioIgpHhkcAPZJIEYZCmqZRyx67iXrX0vSvkvVbY8Rbjva42PoAku/fafvGLn/X7/SeffLrb7Vy6tDI7O0dEb7z+WrlS8TyvWq3alt3pdjLneerU6Xy+cPve4Z2lgLZs8H0EvbvDfZ8EaI9X4He3w+bGRq1+0/M8KeXa2rXx8XHDMFvtliZqt5pJHDEuVJoiguvmarXawoIjxPbrctvzzHvXO7ce3f/bzh5Pck9amiWi2+UGACDQpLNklTGWJMnt+8y/JXiQaLFTafPbGzYOdgW8F/zu/1fQIcODj0OGBx+HDA8+DhkefBwyPPg4ZHjwccjw4OOQ4cHHIcODj0OGBx+HDA8+DhkefBwyPPg4ZHjwccjw4OOQ4cHHIcODj999hv8Pe7scB4RUrZkAAAAASUVORK5CYII=",
        "iVBORw0KGgoAAAANSUhEUgAAAEsAAABhCAIAAAARG8vtAAAS+0lEQVR4nO1bWXNlV3Vea+995nvOHSTd1qwe1G27PbQNhgAOVHACFTMUVBFeIMVDUpUfkB+Qt1R+QB5TqQpPeSC8UIGEqoCN45C2AYOx6bbdLbsHDVdXV3c+4x5WHo4kqyW5MbixI1vfg+qefc9Zd39rPntvIRHBBxrs/Z7AHxzi8FBpVUQ8MHJg8LgAP/BeetCGRDQej4mIc17+BYAkSYhICBFFEWPHzLEPMtRadzodpZRt20QUBIExZnV1FREdx/E8rxw/5K6EyIho76vyw/8Hr/7weSkAvPDC5Xg8nptfuHDhvnIkSeL19XVhCSBQSrVaG1NTTa217/tBUMmy9NbNG49/7I82N1ut1ka9Vndcd2Xleq1WW14+H4bRUTZ/73CQoTGaMfbGGytFUUxOTmptkmS82dp8+eWXKpVKrd549eoVQ+b88oVevzvRmLx06bFXXv71YNBPkoQxtvLG9bNnz9248ebPfvbChQv3LS2dfj9I3YE70gYRIbLp6ZlqrVapVKKoGkXRzMysNjrLs8Fw4Ni253mBH7S3NpeXL0RRJFVh2/a5c+cd143j+MKF+xnjp5rTFx94cHn5Qrvdfr+I7eGIODTGrK+v1euNIAjKkX6/D0BaG8sSWZZZwsqyrBKGWZpywYloY2NDWFaj3oiiqNfrRdVIKUWGRuPR3Nw8AAG8R17KDoXDhzLTwKG25i5aKK1zo9t7cW3DtQQRABAgAu3Y7agUg7vPEQDSrvidawSEfb+7c0l3PnVYGhCB4OwzZ0/7lrXfZ45meCD13SUTlnlymCWvtVZ92zY7ujjglnde4r4BAgRwBdvxLqRMGk0ACETgCgZEuSZE2HG3Q2RxVw4BWVx8cmkeLGv/DI9m+M5Ryg8EW6wI1+JEwHBv/miIaHcueIf6d60EhIAMEXc/awv3ps0ZEpEyxhgCQM7ZnpAdRdKeogAALM7FIWO8W4YlbEY1rhzOEUEwZIwBgSFSRhu6w2KAtEv2UPpBACLGGJEhAgKSUnPOoopXC7y0kN3RuPQnIuAMOUPGGGdYClNkOADHffq7hwwDAXM+U2QQiWhXtQgo4KBTAjBExsqGDstY08aQoTII0yxzbFH2wxuD0Zml2QtL82UzvNXr31jfwB1NASIiaKAdyQTEGEc8mDLeLUNDxBF/vrLa2bj91KPnt8cpAjLGSr8sf5qAgMw+JzWICASMsR1mjBBRKXJdmzzB+Y4CfKjMTzYYMik1Ik7VazIZJKMhcr7rAgQEyBjnDJEhID80w3dtQyIA2B6mf/dvz3LArz22VGhTaMMY7tmNDBEYgMMZx9DOKAAg2ohMAREQbfXiimfNV33HcbQxjCEQacKqK9zcICtz9Y4UAIPIAAiAs0M58d54qWNxAvj77//89lb3Wx8/dyp0C6W1obfq7/6EAHd+3v+VASJi3Fpo+KAV5DHKFJ06KQmcg9EiGTLSOxWkjEgiILOTqJjAQ8n83jAkIoEQ2OJfLl/73ks3v/DA7N/+8bIreC4NMjT7yikCsDvr2p4OCMoizFQxpn5PNCYIUa9eo5kz4IUgc+zcskZdxjkouZNuiQBIGVKEAAaYALrXcViiAByC8AiFbXck/ePPbq700n/43IMTno0qR62ATHmnJqZ2WTHYqXuwLx3Zvj/M9fCVq/OfeQIQoYjh5ivALVBFmstNxfsFGaBcQ6eA3MCkg5ciVreIDClm3XuG5VwfK7pfz29/VOvLXjPmdiSKX7yWfKM9+NzFM5NT9cgRDDlnMG3BAyKLmDaEBGjudFUHiQhGad7Vlnxz9TezGyuVplGm7gqXsk6mbmbUk2QAabd4GkOpVD/dpE9NWA/6OhTKuucMS3kdsvICOkvnF4EWZiYnI/fzG7e3OxsTr671rgVDzkW1MeLODRS/nJ9/vCbOs8wBbSHwsrwTSMCXCuulVIwMXzo9f6rTHf33/1z+9Ne9PFF9xRlDxgQCgI6zfJTmudJEoIwplFYGXt12zjaC05H1FxorZSew6/33huGrKf+nW1AZdS0wXPQZw8hmM77TqLiNeDCNcWM4OjUazF9c/o+t4PKWc7EZTtgiYMbV0ielCFa11TIiK+THz02fadY3gT+2euX51TdeYwEUGePcFtwYGucyLdRe17S3TBLH8W/SrJfXvnKog743cciMrqIMqUiVMbnWBG2CVQPGGMM5IEfMXeZVttratADMc2FlenrqvgfPTzanXN9DhhxIADlSP3FhcTM3he2KXnrpxkvrn/2GW2SEULKqIcJOi7ejYGTAAckYlvTB8sy9j0NEAJidm/jmn84JezYO3BGEhQGO6HOSBgoqixcSkSbiiIjAiDSZwTgDMZi0hOd5hDSU9PGlqalmo90aBEZyMp+6+WJn/Cevzd/vFQkgGmDaAGeAQJoACByOJAvkIsuLRHuLNUccKvnvPtMQAERW1nKqZ06fWaBRY2bxZuEwIBIWA5BaG2AW0l5/yhDLnoUBodaFVKPR2OWYFXqwRT+9om91RoOp5e7EXMH4xs2NntVQAgsD0hBniLizLsGMUihkmspk4HlOf7uj1vPRpU9X/fBeMix9oj9MXvr16+sbw8WparXb3hp7Tyw5BVQyyxmZgIEaGGE0Mc4tBElgMxAMCgNEqIEIkCEyoH+/fOVZwMAWfOHSr1BwhrmSxSDmgaUMcM6zXGuZEReNfGRYsZ3C9tbQL9q50r3+GKuOe2g19913bQAAkhggyCxe3UjUCK5tKOxPLNSjzVzVTp8LbGrFkcjHXrXajgvOGBc7Lx8IKBgaIG0IEdnExNAYJcAYUtoIAOPYQLDWLyzQTVf1ElaMB3Mw2s7y2rR/uvvizTW7EQqlMldYfXIzOkjx3mSaPKfA6LnQeb2rpiIx36Bb3UFnNFiYdEYdTq6v4m1gNlQqQiajwjDbJWMswYwBbQxDNLu9jmCoy0xCJBFzk2ulTJ7VHHOrm42GWeiKa1nWa7XuS+HNdXRdkzDhev7tVs64AjD3mGHppakk5KKXU5rqXkKPnILJBFJiiaaJor3Wts6E6UYeEcVSUYETHC3SSkqU2uxGJhgCAnAYTloQaxAMMg3bqXq4pm+11jZUNhWKdH0QVujzDflDU5iMd3MRMC7Hhc4BjYqCwBY23Nnh3xsbSqleujmoD1heKE6ss2VaMT60aLW21bk5pyi85zvj++bz556/4YWuFdT79nzFdxHRGFLGaAKOaHHMlAGiG2WjyxkHGA36M92NjZu9B5asCa++IuP1fnaZaADe+no+jM045zKXAiEttNRdpdWBub3btbZynWZlde3yK684tkNEAOWOBUQugjLo2llqcqXOznqt7VwTMDCptq2gAoAEwBAMkcUZR8yUAQBDZAwJzsDodNhfDE1cUCUKfQdXWnHki0LpWiVKsnQQFwioTenUhIhf+OQnKr6334bvlOGBlfn3d6H+d8LbbpUZsxOyeyuLRVHkeU5ExpgDbJVSeZ4rpaRS2pjy8TRL99S390EqqY0xRGmWlf1HIaVUCgAMkVRKG9LG5EVRfiuVkkqWEohIa22M0Vq/JRkgy/NCSkO0N+f9OBiHaZo+99yzjUbjzTffqFQqjuPed9/9/X6/09laXj6/trY6HAxq9cbCwsL166+32+0vf/mrWZb98D9/EIahZVn9Qb9Rb8RJMjMzI4tia2srqlYXF5e63e5We1NYlm1Z6xsbURhywc+eXQ7D6I03rruuOxgMELHV2vjqV7+mlPrOd/610Zhs1BvjeByGoRBCFnJl5dpUs6m15owHlcpoOKxWqxOTk9euXbNtK8uyJ5749OTk1AH/OshQCFGr1Xw/qNcbURhWwiiOYyLSSjHG5ucXOo5brVYdx52YmOJcjMdjIXgYhkGl4jouIFq2PVOt+b7vTUzatpPnuTGGc14JQ6UUADQaDSF4vd7wPN+yrImJCQDw/aAo8jRJxuNxEPhnz5xzPb9er08jjEYj23aCoDIcDSYnphjnAGQJSwiBgEVRnD9/fjAYdrc7R0bch29V3xizunpba7W2unr67LnxaCRlMRqNwjCqVCpKqU5nq9k8de7cchmNB/LN4e0AxDuUuHf5dlsGe1vIh2/ek3ZA5n5pv52hUrLT6ZSBsb62ypBpozudTr/fj6Ioy1LG+NZWe2Zm1vO8w3KP3A64+x7BkZPbG9z/7X5p7zyTH+Gle0qSUiKAZdsAUIYQEVmWZYwxxgghDpxCeYcOf+TNbzfju8g87ClHK+u3Tuu9KX1/uF85fNrEpGlGREpJIpJSTU1NFUXR7W4HlYqSUnBhiJSSlUpFSgVAnAvP85IkyfNcCCGLwrItzoUxZfUytm2XrSJjzBgTBEGWZaPR0LZtow0ytCw7CAKtdZ7npTU455ZlMcbiOAagLMsZQ8uyS1dSSlqW5bpuuUantRGCS6lc1y23A+7GUEr5wvP/q7V5883rn/3sn43juCjyfq/3/AuXAz9YW1u9ePHBer2xtrZqjHE9b3X19qVLjz7++MdWVq5dv/a6sCxjTL/fn5mZffXqlWbzlJSFMaYShnmea61rtdpTT32x3d788Y//y7GdPM/H8fj06dOPPPJoHMedzhZjzLbszfbmgw8+tLR0+tatm0rKrc7WeDxyHdfzA8sSzWZzY2N9bW3NcRzf86WUQVDp97sPP/Lo2bPnDrjDEV66vr5mjMnzvFqthmHEOU+S5NatG2EY5Xnuui4iMoZpmoWVsJCFVmp6esYQjYbDJE0cx0HEsssJwzCO46IoHMeRsmDIHNc9dWraGNNub0opkWESx1FUnZ2di+OxkooLbtv2aDTy/SCoBOPROEliy7Idxx4OBozxLMuiauR5fq/bZZwBQJnVkzhpnmoePvpxBEOpJGe89DAyxvU82Je+jTHlThARpWni+wEADIcDxjgi2rZFRLKQjusKIfZu1lrv+U+aJIBgWbYQR9SqoijKDgGAiqIIw6h0SyEs+L3w1m+U1Le3O08//aN6vd7r9RzH0Vp/6Utf6Xa7P/j+986cPRePx0WRB5XKqeb0+vpa2XlWa7VBf5Akse8HkxMTrud1trYc1221NmrVmuf7r169Mjc/53vBpUc/Uq/Xvvvd7yBDrdQnPvmElPJXv3yxXq//+VNfZIx1u91nnv5RtVbTSk5ONbvd7eXl8wsLi3GcVKvVt8yytyV8J95RLo3j8draGuc8rISj8ShO4qXF05YlWq2WMWY4HERRFQBc11VKlb24Y9tcWErJIAiUUp7rZXkmOG9vtX0/cByn1+uVpaXZPNVsNl977aqUymgdVSPGeBzHCHD/AxdLa9+6dTNNE9t2ECHLsunp2Vqt9vtZ72iGHzzcm3f8A7h7cdt7+drvbHdv4t4NDtpQa93v95RS3W4XgKSU7c3NWr2OyCqVwHW9TqczHo8457VaDRF7vR7nPEniZnPa97ztbtdz3YcfudTpbN2+fTtNYgKamZnt9/vd7e16oyGEdenSo+/lC/QRNiwXbG3bjuPxeDzu9XvIcHZmLs/zfr9fluOtdns8HjFkSikiStMUAS3LKpQ0RhdFoZVub7a01lG1KoRVCcL19bXxeMwY6/W69XrjvaEHd4/D8pWZMXZY5bSLcrxsVspmFXZrw16F0Fpx/pYqy8u7x//ht4q73wxvHxofvkxTvgHatoOIWmsppTE6DEPLsj3PA4ButwsAWZaWuaJM8Wmacs45Y4Bo23bZGBhjGONaayIDAFrrMAzH4/Hc3LyUMsuyoiiM0VJKznm5GqC18jxPKTU5OdXv9Ubj0eLikjFmfX09rFRG4xHjzLGcQhaMsXKGQDA7NyeV3Gy1pqaajuO8LcOd81vDwU9+8nQQBFIqpSRD3O5unzlzLgzD+++/6Pve+vpat7t99eqVKIo6na3FhSUi6vW6hZSWZVUqlcnJKddxAUEr1WptAGBR5LbtcMHPn78ABI3GRL/fe/bZZzzP8zy/vdkCgI989GOvvXrVcd1+v49ITz75+V/8/IVr117/5l9+y3Gcb3/7nx966OHt7e2dg9laM86TJM6yXCv1V3/9N0rJZ5750ZNPfm52du63dG1SFqPRuBwkMkIIrTUAcC5c13VddzDoG0N5njmOk2WZbdsA4Hl+miZEwDkvi7tt22mSMM6kUkhg2ZZl2VIWtmVrY2zb3t7uCCEsy1JSGTKWZQvBCym1Uo7jRlGUJMl4PAr8wPW81uZG4FeMMYyh1lpJSQDlEa88z8Mw8n2vbGUP2/Bt4zBNk/LkUflMnmdkCAD83UOnxwUH47AoinZ7c2Xl+pXfvDw51VRSVms1zvjmZmthYZGAnnjiM6Xd7oK7JMB3cqITfsdcunf/O8qlxhilZK/X29pqIzJjtO8HWmsgEpbFOfc8r9k8dYzWvD981aIEvbUnfRDHxXR7+ODb8Jj9E9PvgROGxx8nDI8/Thgef5wwPP44YXj8ccLw+OOE4fHHCcPjjxOGxx8nDI8/Thgef5wwPP44YXj8ccLw+OOE4fHHCcPjj/8Dn/KbVH1WTdIAAAAASUVORK5CYII="
    ].map { Data(base64Encoded:$0).flatMap { UIImage(data:$0) } ?? UIImage() }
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
                    let shown = result?.options ?? options
                    Text(verbatim:"\(titles[shown.layout.rawValue]) · \(shown.letter ? "Letter" : "A4") · \(count)")
                        .font(.caption).foregroundStyle(gray).lineLimit(1)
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
    @ViewBuilder
    private func thumbnailButtons(document: PDFDocument, result: BearyPDFOutput) -> some View {
        ForEach(0..<document.pageCount,id:\.self) { n in
            Button { go(n) } label: {
                VStack(spacing:0) {
                    Thumb62(bytes:result.bytes,number:n)
                    Text(verbatim:String(n+1)).font(.system(size:10)).foregroundStyle(gray)
                }.padding(BearySpace.xs / 2).frame(minWidth:44,minHeight:54)
                    .overlay(RoundedRectangle(cornerRadius: BearyCorners.small / 2).stroke(
                        n == index ? Color(uiColor:BearyColors.orange) : .clear,lineWidth:1.5))
            }.id(n).accessibilityLabel(Text(String(format:Copy62.page,n+1,count)))
                .accessibilityAddTraits(n == index ? .isSelected : [])
        }
    }
    private func thumbnails(document: PDFDocument, result: BearyPDFOutput, wide: Bool) -> some View {
        ScrollViewReader { reader in
            ScrollView(wide ? .horizontal : .vertical) {
                if wide {
                    LazyHStack(spacing:BearySpace.tightGap) {
                        thumbnailButtons(document:document,result:result)
                    }
                } else {
                    LazyVStack(spacing:BearySpace.tightGap) {
                        thumbnailButtons(document:document,result:result)
                    }
                }
            }.scrollIndicators(.hidden).id(ObjectIdentifier(document))
                .accessibilityLabel(Text(Copy62.pages))
                .onChange(of:index) { _,n in reader.scrollTo(n,anchor:.center) }
        }
    }
    private func paperViewer(_ document: PDFDocument) -> some View {
        Viewer62(document:document,command:command,index:$index,magnified:$zoom)
            .overlay(alignment:.bottomTrailing) {
                if zoom {
                    Button(Copy62.reset) { go(index) }.padding(.horizontal,BearySpace.md)
                        .frame(minHeight:44).background(paper,in:Capsule())
                }
            }
    }
    private func preview(wide: Bool) -> some View {
        VStack(spacing:BearySpace.xs) {
            header
            if let document, let result {
                if wide {
                    thumbnails(document:document,result:result,wide:true).frame(height:76)
                    paperViewer(document).frame(maxWidth:.infinity,maxHeight:.infinity)
                } else {
                    HStack(spacing: BearySpace.sm) {
                        thumbnails(document:document,result:result,wide:false).frame(width:55)
                        paperViewer(document).frame(maxWidth:.infinity,maxHeight:.infinity)
                    }
                }
            } else if let failure {
                VStack {
                    Text(failure)
                    Button(Copy62.retry) { retry = UUID() }.frame(minHeight:44)
                }.frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                ProgressView().frame(maxWidth:.infinity,maxHeight:.infinity)
            }
        }.padding(.horizontal,wide ? BearySpace.xxl : BearySpace.sm).padding(.vertical,BearySpace.xs)
            .overlay {
                if rendering && document != nil {
                    ProgressView().padding(BearySpace.lg).background(.regularMaterial,in:RoundedRectangle(cornerRadius: BearyCorners.groupedCard))
                        .allowsHitTesting(false)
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
                        Image(uiImage:Self.layoutThumbnails[n]).resizable().scaledToFit()
                            .frame(width:29,height:42).clipShape(RoundedRectangle(cornerRadius: BearyCorners.single / 4))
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
                    segments([Copy62.single,source.map { "\(Copy62.collection) · \($0.rows.count)" } ?? Copy62.collection],value:Binding(
                        get:{ options.collection ? 1 : 0 },
                        set:{ n in
                            guard (n == 1) != options.collection else { return }
                            options.collection = n == 1
                            options.layout = n == 1 ? .collage : .poster
                            index = 0
                            zoom = false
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
                            Divider()
                            Toggle(Copy62.stickers,isOn:$options.stickers).frame(minHeight:48)
                        }.padding(.horizontal,BearySpace.cardInset).background(card,in:RoundedRectangle(cornerRadius:BearyCorners.groupedCard))
                    }.padding(.top,BearySpace.md)
                } label: {
                    Text(Copy62.advanced).frame(minHeight:44)
                }.padding(.horizontal,BearySpace.md).font(.subheadline)
                    .background(card,in:RoundedRectangle(cornerRadius:BearyCorners.groupedCard))
                Text(Copy62.notice).font(.caption).foregroundStyle(gray)
            }.padding(.vertical,BearySpace.tightGap)
        }.scrollIndicators(.hidden)
    }
    private var panel: some View {
        VStack(spacing:BearySpace.tightGap) {
            HStack {
                Button(Copy62.cancel) { cancel() }.frame(minHeight:44)
                Spacer()
                Text(Copy62.title).font(.headline)
                Spacer()
                Text(Copy62.cancel).hidden().accessibilityHidden(true)
            }.font(.subheadline)
            settings
            // One fixed export CTA matching R6.2; delivery still uses the
            // existing gated native file/share leases, never a second PDF render.
            Menu {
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
                    }.disabled(document == nil || result?.options != options || fileExportPresented || share != nil)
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
                    }.disabled(document == nil || result?.options != options || fileExportPresented || share != nil)
            } label: {
                Text(Copy62.title).font(.headline).foregroundStyle(paper)
                    .frame(maxWidth:.infinity,minHeight:50)
                    .background(ink,in:Capsule())
            }.disabled(rendering || document == nil || result?.options != options || fileExportPresented || share != nil)
                .padding(.bottom,BearySpace.sm)
        }.padding(.horizontal,BearySpace.lg)
            .background(paper,in:UnevenRoundedRectangle(topLeadingRadius:28,topTrailingRadius:28))
    }

    var body: some View {
        GeometryReader { geo in
            if geo.size.width >= 760 {
                HStack(spacing:0) {
                    panel.frame(width:345)
                    preview(wide:true).frame(maxWidth:.infinity,maxHeight:.infinity)
                }
            } else {
                VStack(spacing:0) {
                    preview(wide:false)
                        .frame(height:min(405,geo.size.height*0.45))
                    panel.frame(maxHeight:.infinity)
                }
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
        .onChange(of:options) { previous,next in
            if previous.metadata != next.metadata || previous.stickers != next.stickers {
                // Do not retain a paper or proof containing a now-deselected
                // class of private content. Re-open only the requested scope.
                source = nil
                document = nil
                result = nil
            }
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
        let renderID = UUID()
        renderRequest = renderID
        rendering = true
        defer { if renderRequest == renderID { rendering = false } }
        // Keep the last admitted paper fixed while its replacement is
        // typeset. Delivery is disabled until the current options match.
        failure = nil
        #if DEBUG && targetEnvironment(simulator)
        nativePDFProof = ""
        #endif
        let requested = options
        let previousIndex = index
        let existing = source.flatMap {
            $0.includesMetadata == requested.metadata && $0.includesStickers == requested.stickers ? $0 : nil
        }
        let work = Task.detached(priority:.userInitiated) { [account,gate] in
            try await Task.sleep(for:.milliseconds(120))
            #if DEBUG && targetEnvironment(simulator)
            if BearyScreenshotSeed.isPDFNativeProbe {
                gate.setNativeWorkerStage("source-open")
            }
            #endif
            let store = try existing ?? BearyEntrySyncStore.PDFSource.open(account:account,
                includeMetadata:requested.metadata,includeStickers:requested.stickers,valid:gate.check)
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
            go(min(previousIndex,pdf.pageCount-1))
        } catch {
            guard !Task.isCancelled, renderRequest == renderID else { return }
            document = nil
            result = nil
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
