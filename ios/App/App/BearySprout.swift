import UIKit
import CryptoKit

typealias SproutTicket = BearyLocalClearDurableState.LocalMutationTicket

struct SproutReceipt {
    let epoch = SessionManager.shared.currentAuthEpoch
    let session = SessionManager.shared.currentSessionGeneration
    let fence = BearyLocalClearDurableState.captureLocalMutation()
    let generation = BearyPeoplePublicationFence.shared.rowOwnerGeneration
    static var commits = SproutCommits<SproutTicket>()

    func commit(_ id: String, time: Int, owner: Int, ticket: SproutTicket?,
                revision: Int = BearyPeoplePublicationFence.shared.committedRevisionFloor) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard let ticket, !id.isEmpty, time > 0, Date(millisecondsSince1970: time) <= Date(),
              owner == (SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId),
              epoch == SessionManager.shared.currentAuthEpoch,
              session == SessionManager.shared.currentSessionGeneration,
              generation == BearyPeoplePublicationFence.shared.rowOwnerGeneration,
              ticket == fence, BearyLocalClearDurableState.acceptsLocalMutation(ticket) else { return }
        let authority = SproutAuthority(owner: owner, generation: generation, epoch: epoch, session: session)
        Self.commits.add(id, event: .init(authority: authority, ticket: ticket, revision: revision, timestamp: time))
    }
}

enum SproutLocal {
    static let prefix = "beary.sprout.v1."
    static func key(_ owner: Int) -> String { prefix + String(owner) }

    static func clear(owner: Int? = nil) -> Bool {
        let defaults = UserDefaults.standard
        let keys = owner.map { [key($0)] } ?? defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix(prefix) }
        keys.forEach { defaults.removeObject(forKey: $0) }
        return keys.allSatisfy { defaults.object(forKey: $0) == nil }
    }
}

final class BearySprout: NSObject {
    struct Projection {
        let scope: BearyPeopleStore.ExposureScope
        let ticket: SproutTicket
        let growth: SproutGrowth
        let today: [String: Int]
        let count: Int
        let now: Int
        let proofs: [Int: Data]
        let next: Date
    }

    static func project(_ source: BearyPeopleStore.Exposure, now: Date) -> Projection? {
        guard source.sourceVerified, source.scope.isCurrent(),
              let ticket = BearyLocalClearDurableState.captureLocalMutation() else { return nil }
        let rows = BearyProfilePersonalLogic.visibleEntries(source.entries, isOwn: true)
        let valid = rows.filter { row in
            guard let time = row.createdAt, time > 0 else { return false }
            return Date(millisecondsSince1970: time) <= now
        }
        let calendar = BearyProfilePersonalLogic.reviewCalendar(entries: valid)
        guard let today = SproutDay.ordinal(now, in: calendar),
              var next = BearyReviewMidnight.next(after: now, in: calendar) else { return nil }
        for row in rows {
            if let time = row.createdAt {
                let date = Date(millisecondsSince1970: time)
                if date > now { next = min(next, date) }
            }
        }
        var dates = [Int]()
        var latest = [String: Int]()
        var first = [Int: (Int, String)]()
        for row in valid {
            guard let date = BearyProfilePersonalLogic.entryDayStart(row, calendar: calendar),
                  let ordinal = SproutDay.ordinal(date, in: calendar) else { continue }
            guard ordinal <= today, let id = row.id, let time = row.createdAt else { continue }
            dates.append(ordinal)
            if ordinal == today { latest[id] = time }
            if let prior = first[ordinal], prior <= (time, id) { continue }
            first[ordinal] = (time, id)
        }
        let growth = SproutGrowth(dates, today: today)
        // Bind a pending stage to its first eligible day representatives, never store dates or IDs.
        var hash = SHA256()
        var proofs = [Int: Data]()
        for (index, day) in first.keys.sorted().prefix(100).enumerated() {
            guard let (_, id) = first[day] else { continue }
            hash.update(data: Data("\(day):\(id.utf8.count):\(id)".utf8))
            if SproutGrowth.milestones.contains(index + 1) {
                let copy = hash
                proofs[index + 1] = Data(copy.finalize())
            }
        }
        guard source.scope.isCurrent() else { return nil }
        return Projection(scope: source.scope, ticket: ticket, growth: growth,
                          today: latest, count: first.count, now: Int(now.timeIntervalSince1970 * 1000), proofs: proofs, next: next)
    }

    let button = BearyGlassButton.navCircle(type: .custom)
    private let dot = UIView(frame: CGRect(x: 35, y: 2, width: 7, height: 7))
    private weak var host: BearyProfileViewController?
    private var projection: Projection?
    private var presentation: SproutPresentation?
    private var memory = SproutMemory()
    private var sheet: SproutPanel?
    private var timer: Timer?

    override init() {
        super.init()
        button.isHidden = true
        button.setImage(Self.glyph(), for: .normal)
        button.tintColor = BearyColors.ink
        button.accessibilityLabel = NSLocalizedString("review.sprout.open", comment: "")
        button.addTarget(self, action: #selector(open), for: .touchUpInside)
        dot.backgroundColor = BearyColors.blue
        dot.layer.cornerRadius = dot.bounds.height / 2
        dot.layer.borderWidth = 1
        dot.layer.borderColor = BearyColors.bg.cgColor
        dot.isUserInteractionEnabled = false
        button.addSubview(dot)
    }

    private static func glyph() -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24)).image { renderer in
            let c = renderer.cgContext
            c.setLineWidth(1.75)
            c.setLineCap(.round)
            c.setLineJoin(.round)
            // Exact line path in the approved Garden iframe, using the
            // existing template tint rather than an independent artwork.
            c.move(to: CGPoint(x: 12, y: 12))
            c.addQuadCurve(to: CGPoint(x: 10, y: 6.6), control: CGPoint(x: 12.6, y: 8))
            c.addQuadCurve(to: CGPoint(x: 4.1, y: 5.2), control: CGPoint(x: 8, y: 5))
            c.addQuadCurve(to: CGPoint(x: 11.5, y: 9.2), control: CGPoint(x: 5.5, y: 10))
            c.move(to: CGPoint(x: 12, y: 9))
            c.addCurve(to: CGPoint(x: 20, y: 2.8), control1: CGPoint(x: 12.2, y: 4), control2: CGPoint(x: 16.4, y: 2.9))
            c.addQuadCurve(to: CGPoint(x: 12.6, y: 8.4), control: CGPoint(x: 19.1, y: 8))
            c.move(to: CGPoint(x: 4.7, y: 12.2))
            c.addQuadCurve(to: CGPoint(x: 19.2, y: 12), control: CGPoint(x: 11, y: 11.7))
            c.addLine(to: CGPoint(x: 19, y: 14.9))
            c.addQuadCurve(to: CGPoint(x: 4.9, y: 15), control: CGPoint(x: 12, y: 15.3))
            c.closePath()
            c.move(to: CGPoint(x: 6.4, y: 15.3))
            c.addLine(to: CGPoint(x: 7.6, y: 20))
            c.addQuadCurve(to: CGPoint(x: 15.6, y: 21), control: CGPoint(x: 8, y: 21.6))
            c.addQuadCurve(to: CGPoint(x: 17.6, y: 15.1), control: CGPoint(x: 16.6, y: 21))
            c.strokePath()
        }.withRenderingMode(.alwaysTemplate)
    }

    deinit { timer?.invalidate() }

    func dismiss() {
        let retiring = sheet
        sheet = nil
        retiring?.retire()
        button.alpha = 1
        button.isUserInteractionEnabled = true
        button.accessibilityElementsHidden = false
    }

    func withdraw() {
        timer?.invalidate()
        timer = nil
        button.isHidden = true
        button.accessibilityValue = nil
        dismiss()
        presentation = nil
        projection = nil
        memory = SproutMemory()
    }

    func apply(_ value: Projection?, to host: BearyProfileViewController) {
        guard host.yearReviewPageActive, let value, value.scope.isCurrentInProcess(),
              BearyLocalClearDurableState.acceptsLocalMutation(value.ticket) else { withdraw(); return }
        if projection?.scope != value.scope || projection?.ticket != value.ticket { withdraw() }
        let next = presentation?.replacing(with: value.growth) ?? SproutPresentation(value.growth)
        let changed = presentation !== next
        presentation = next
        if changed { dismiss() }
        self.host = host
        projection = value
        let data = UserDefaults.standard.data(forKey: SproutLocal.key(value.scope.accountId))
        memory = data.flatMap { try? JSONDecoder().decode(SproutMemory.self, from: $0) } ?? SproutMemory()
        let old = memory
        let scope = value.scope
        let authority = SproutAuthority(owner: scope.accountId, generation: scope.ownerGeneration,
                                         epoch: scope.authEpoch, session: scope.sessionGeneration)
        let published = SproutReceipt.commits.take(today: value.today, authority: authority, ticket: value.ticket,
                                                   revision: scope.publicationGeneration, now: value.now)
        let stage = value.growth.stage
        memory.observe(value.count, published: published, proof: value.proofs[stage])
        if old != memory { persist() }
        button.isHidden = false
        updateDot()
        timer?.invalidate()
        if let day = host.reviewWeek?.days.last,
           let midnight = BearyReviewMidnight.next(after: day.date, in: day.calendar),
           midnight == value.next { return }
        let timer = Timer(fire: value.next, interval: 0, repeats: false) { [weak self, weak host] timer in
            guard let self, self.timer === timer, let host, host.yearReviewPageActive else { return }
            host.refreshReviewWeek()
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func updateDot() {
        dot.layer.borderColor = BearyColors.bg.resolvedColor(with: button.traitCollection).cgColor
        dot.isHidden = memory.pending == nil
        button.accessibilityValue = dot.isHidden ? nil : NSLocalizedString("review.sprout.new", comment: "")
    }

    private func persist() {
        guard let projection, projection.scope.isCurrentInProcess(),
              let data = try? JSONEncoder().encode(memory) else { return }
        _ = BearyLocalClearDurableState.withLocalMutation(projection.ticket) {
            guard projection.scope.isCurrentInProcess() else { return }
            UserDefaults.standard.set(data, forKey: SproutLocal.key(projection.scope.accountId))
        }
    }

    @objc private func open() {
        guard let host, host.yearReviewPageActive, let projection, host.reviewExposure()?.scope == projection.scope,
              let opened = presentation, Date() < projection.next, button.window != nil, sheet == nil else { return }
        let panel = SproutPanel(growth: projection.growth, memory: memory)
        sheet = panel
        panel.valid = { [weak self, weak panel] in
            guard let self, let panel, self.sheet === panel, self.presentation === opened,
                  self.host?.yearReviewPageActive == true,
                  self.host?.viewIfLoaded?.isHidden == false, self.button.window != nil,
                  UIApplication.shared.applicationState == .active, projection.scope.isCurrentInProcess(),
                  BearyLocalClearDurableState.acceptsLocalMutation(projection.ticket) else { return false }
            return true
        }
        panel.close = { [weak self, weak panel] in
            guard let panel, self?.sheet === panel else { return }
            let announce = panel.valid()
            self?.dismiss()
            if announce { UIAccessibility.post(notification: .screenChanged, argument: self?.button) }
        }
        panel.turn = { [weak self, weak panel] direction in
            guard let self, panel?.valid() == true, let current = self.projection,
                  let day = self.presentation?.bendDay(for: opened, now: Date(), deadline: current.next) else { return }
            self.memory.bend(after: day, direction: direction)
            self.persist()
        }
        panel.present(in: host.view, from: button) { [weak self, weak panel] in
            guard let self, let panel, self.sheet === panel, panel.window != nil, panel.valid(),
                  let current = self.projection, Date() < current.next else { return }
            self.memory.read()
            self.persist()
            self.updateDot()
        }
    }
}
