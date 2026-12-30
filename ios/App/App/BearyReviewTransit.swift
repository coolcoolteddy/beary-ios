import UIKit
import LinkPresentation

/// Fills only the exposed margins of the review column. Never takes ownership of tab or timeline chrome.
@MainActor
final class BearyReviewGutter {
    private let surface = UIView()
    func update(in host: UIView, active: Bool, leftWidth: CGFloat, paper: UIColor) {
        guard active else {
            if surface.superview != nil { surface.removeFromSuperview() }
            return
        }
        if surface.superview !== host {
            surface.isUserInteractionEnabled = false
            surface.accessibilityElementsHidden = true
            surface.backgroundColor = paper
            host.insertSubview(surface, at: 0)
        }
        let bounds = host.bounds
        let target = CGRect(x: bounds.minX + leftWidth, y: bounds.minY,
                            width: max(0, bounds.width - leftWidth), height: bounds.height)
        if surface.frame != target { surface.frame = target }
    }
}

/// Equality of the complete ordered read, not just visible IDs or timestamps.
/// The caller computes this off-main and separately checks both original tickets.
enum BearyReviewLocalCorpusComparison {
    static func matches<Row: Encodable>(_ previous: [Row], _ fresh: [Row]) -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let before = try? encoder.encode(previous), let after = try? encoder.encode(fresh) else { return false }
        return before == after
    }
}

struct BearyReviewPrintState<ID: Hashable> {
    private(set) var shown: Set<ID> = []
    private(set) var generation = 0
    mutating func reset() {
        generation &+= 1
        shown.removeAll()
    }
    mutating func accept(_ id: ID, request: Int, current: Bool, loaded: Bool) -> Bool {
        guard current, loaded, generation == request else { return false }
        return shown.insert(id).inserted
    }
}

/// Own only the loader's per-subscriber proxies. Cache hits have no handle.
final class BearyReviewPrintSubscriptions {
    private var pending: [Int: URLSessionDataTask] = [:]

    func track(_ task: URLSessionDataTask?, slot: Int) {
        pending[slot] = task
    }

    func finish(slot: Int) {
        pending[slot] = nil
    }

    func cancelAll() {
        let tasks = pending.values
        pending.removeAll()
        for task in tasks { task.cancel() }
    }

    deinit { cancelAll() }
}

enum BearyReviewMidnight {
    static func next(after date: Date, in calendar: Calendar) -> Date? {
        calendar.dateInterval(of: .day, for: date)?.end
    }
    static func changed(from day: Date, to date: Date, calendar: Calendar) -> Bool {
        !calendar.isDate(day, inSameDayAs: date)
    }
}

struct BearyReviewLeafCursor<Owner: Equatable> {
    private var owner: Owner?
    private var civilDay: String?
    var year: Int?
    var entryID: String?

    @discardableResult
    mutating func move(to owner: Owner, day: String) -> Bool {
        guard owner != self.owner || civilDay != day else { return false }
        self.owner = owner
        civilDay = day
        year = nil
        entryID = nil
        return true
    }

    func resolve<Row>(in current: [Row], id: (Row) -> String?) -> Row? {
        guard let entryID else { return nil }
        return current.first { id($0) == entryID }
    }
}

enum BearyReviewHandoff {
    static func deliver<T>(_ item: T, allowed: () -> Bool, to consumer: (T) -> Void) {
        guard allowed() else { return }
        consumer(item)
    }

    @MainActor
    static func neutralize(_ view: UIView, cancel: (UIView) -> Void) {
        view.layer.removeAllAnimations()
        view.accessibilityElementsHidden = true
        view.isUserInteractionEnabled = false
        view.accessibilityLabel = nil
        view.accessibilityValue = nil
        cancel(view)
        if let image = view as? UIImageView { image.stopAnimating(); image.image = nil }
        if let label = view as? UILabel { label.attributedText = nil; label.text = nil }
        for child in view.subviews { neutralize(child, cancel: cancel) }
    }
}

/// One share attempt. UIKit may retain this object and request the item well after presentation.
/// Only the selected destination can borrow the payload. Discovery never sees the report.
@MainActor
final class BearyReviewReportItem: NSObject, UIActivityItemSource {
    enum Payload: Sendable {
        case image(UIImage)
        case text(String)
    }

    private nonisolated let imagePlaceholder: Bool
    private var payload: Payload?
    private let allowed: @MainActor (UIActivityViewController) -> Bool
    private weak var sheet: UIActivityViewController?

    init(_ payload: Payload, allowed: @escaping @MainActor (UIActivityViewController) -> Bool) {
        self.payload = payload
        if case .image = payload { imagePlaceholder = true } else { imagePlaceholder = false }
        self.allowed = allowed
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(retire),
                                               name: UIApplication.didEnterBackgroundNotification, object: nil)
    }

    func bind(_ activity: UIActivityViewController) {
        guard payload != nil, sheet == nil else { return }
        sheet = activity
    }

    func finish() {
        payload = nil
        sheet = nil
        NotificationCenter.default.removeObserver(self)
    }

    @objc func retire() {
        let activity = sheet
        finish()
        if let activity, activity.presentingViewController != nil, !activity.isBeingDismissed {
            activity.dismiss(animated: false)
        }
    }

    nonisolated func activityViewControllerPlaceholderItem(_ activityViewController: UIActivityViewController) -> Any {
        if imagePlaceholder { return UIImage() }
        return ""
    }

    nonisolated func activityViewControllerLinkMetadata(_ activityViewController: UIActivityViewController) -> LPLinkMetadata? {
        nil
    }

    nonisolated func activityViewController(_ activityViewController: UIActivityViewController,
                                            itemForActivityType activityType: UIActivity.ActivityType?) -> Any? {
        guard activityType != nil, Thread.isMainThread else { return nil }
        let admitted = MainActor.assumeIsolated { () -> Payload? in
            guard self.sheet === activityViewController, self.payload != nil else { return nil }
            guard self.allowed(activityViewController) else {
                self.retire()
                return nil
            }
            return self.payload
        }
        switch admitted {
        case .image(let image): return image
        case .text(let summary): return summary
        case nil: return nil
        }
    }
}

/// A delayed accessibility action carries the original session, placement and civil day.
struct BearyReviewDateIntent {
    let generation: Int
    let id: BearyProfilePhotoID
    let day: DateComponents?

    static func civil(_ entry: Entry) -> DateComponents? {
        guard let ms = entry.createdAt, ms > 0 else { return nil }
        return entry.diaryCalendar.dateComponents([.era, .year, .month, .day, .timeZone],
                                                   from: Date(timeIntervalSince1970: Double(ms) / 1000))
    }

    func accepts(sameSource: Bool, current: Int, occurrence: BearyProfilePhotoID?, row: Entry) -> Bool {
        sameSource && current == generation && occurrence == id && row.id == id.entryId &&
            day != nil && Self.civil(row) == day && row.isContentExposable
    }
}

enum BearyReviewViewerPolicy {
    enum Turn: Equatable { case none, page(Int), more }
    static func turn(index: Int, count: Int, forward: Bool, more: Bool) -> Turn {
        guard (0..<count).contains(index) else { return .none }
        if forward, index == count - 1, more { return .more }
        guard count > 1 else { return .none }
        return .page((index + (forward ? 1 : -1) + count) % count)
    }

    static func bright(paper: Bool, fallback: Bool) -> Bool { !paper && fallback }

    /// Only ink sits over a print. The opaque canvas is behind every player/zoom layer.
    @MainActor
    static func clearOverlay(_ region: UIView) {
        region.backgroundColor = .clear
        region.isOpaque = false
        region.isUserInteractionEnabled = false
    }
}

/// Notifications may conceal the old model but never own the next request's visibility.
struct BearyReviewHeatAdmission {
    private(set) var requested: Int?
    mutating func begin(generation: Int, visible: Bool) { requested = visible ? generation : nil }
    mutating func retire() { requested = nil }
    func mayShow(generation: Int, current: Bool, nonempty: Bool) -> Bool {
        requested == generation && current && nonempty
    }
    static func reverse(from: CGRect, to: CGRect, viewport: CGRect, current: Bool, motion: Bool) -> CGAffineTransform? {
        guard motion, current, !from.isEmpty, !to.isEmpty,
              viewport.intersects(from), viewport.intersects(to) else { return nil }
        let scale = to.width / from.width
        return CGAffineTransform(translationX: to.midX - from.midX, y: to.midY - from.midY)
            .scaledBy(x: scale, y: scale)
    }
}

struct BearyReviewScanRevision: Equatable {
    let generation: Int
    let revision: Int
    func accepts(_ generation: Int, _ revision: Int) -> Bool {
        self.generation == generation && self.revision == revision
    }
}

struct BearyReviewPeoplePages {
    struct Ordinals {
        private var nextByRef: [BearyFacePhotoRef: Int] = [:]
        mutating func next(_ ref: BearyFacePhotoRef) -> BearyProfilePhotoID {
            let ordinal = nextByRef[ref, default: 0]
            nextByRef[ref] = ordinal + 1
            return BearyProfilePhotoID(entryId: ref.entryId, imageKey: ref.imageKey, occurrence: ordinal)
        }
    }

    let revision: Int
    let pages: BearyProfilePhotoPages
    let links: Set<BearyFacePhotoRef>

    init(revision: Int, items: [BearyProfilePhotoItem], permitted: [BearyFacePhotoRef]) {
        self.revision = revision
        let refs = Set(permitted)
        links = refs
        pages = BearyProfilePhotoPages(items.filter {
            refs.contains(BearyFacePhotoRef(entryId: $0.id.entryId, imageKey: $0.id.imageKey))
        })
    }
}

@MainActor
final class BearyReviewMediaRetirement {
    private var action: (() -> Void)?
    func register(_ callback: @escaping () -> Void) {
        withdraw()
        action = callback
    }
    func withdraw() {
        let stop = action
        action = nil
        stop?()
    }
}

struct BearyReviewMapVeto {
    private let revision: Int?
    private let denied: Set<String>
    init(revision: Int? = nil, denied: Set<String> = []) {
        self.revision = revision
        self.denied = denied
    }
    func value(for current: Int) -> Set<String>? { current == revision ? denied : nil }
}
