import UIKit

typealias SproutTicket = BearyLocalClearDurableState.LocalMutationTicket

struct SproutReceipt {
    let epoch = SessionManager.shared.currentAuthEpoch
    let session = SessionManager.shared.currentSessionGeneration
    let fence = BearyLocalClearDurableState.captureLocalMutation()
    static var latest: (receipt: SproutReceipt, id: String)?

    func commit(_ id: String, owner: Int, ticket: SproutTicket?) {
        guard !id.isEmpty, owner == (SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId),
              epoch == SessionManager.shared.currentAuthEpoch,
              session == SessionManager.shared.currentSessionGeneration,
              ticket == fence, BearyLocalClearDurableState.acceptsLocalMutation(ticket) else { return }
        Self.latest = (self, id)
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
        let uniqueToday: String?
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
        guard let today = calendar.ordinality(of: .day, in: .era, for: now),
              var next = BearyReviewMidnight.next(after: now, in: calendar) else { return nil }
        for row in rows {
            if let time = row.createdAt {
                let date = Date(millisecondsSince1970: time)
                if date > now { next = min(next, date) }
            }
        }
        var dates = [Int]()
        var latest = [String]()
        for row in valid {
            guard let date = BearyProfilePersonalLogic.entryDayStart(row, calendar: calendar),
                  let ordinal = calendar.ordinality(of: .day, in: .era, for: date) else { continue }
            dates.append(ordinal)
            if ordinal == today, let id = row.id { latest.append(id) }
        }
        let growth = SproutGrowth(dates, today: today)
        guard source.scope.isCurrent() else { return nil }
        return Projection(scope: source.scope, ticket: ticket, growth: growth,
                          uniqueToday: latest.count == 1 ? latest.first : nil, next: next)
    }

    let button = BearyGlassButton.navCircle(type: .custom)
    private let dot = UIView(frame: CGRect(x: 32, y: 4, width: 8, height: 8))
    private weak var host: BearyProfileViewController?
    private var projection: Projection?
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
        dot.isUserInteractionEnabled = false
        button.addSubview(dot)
    }

    private static func glyph() -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24)).image { renderer in
            let c = renderer.cgContext
            c.setLineWidth(1.75)
            c.setLineCap(.round)
            c.setLineJoin(.round)
            c.move(to: CGPoint(x: 5, y: 13))
            c.addLine(to: CGPoint(x: 19, y: 13))
            c.addLine(to: CGPoint(x: 17, y: 20))
            c.addQuadCurve(to: CGPoint(x: 7, y: 20), control: CGPoint(x: 12, y: 22))
            c.closePath()
            c.move(to: CGPoint(x: 12, y: 13))
            c.addCurve(to: CGPoint(x: 20, y: 3), control1: CGPoint(x: 11, y: 7), control2: CGPoint(x: 15, y: 3))
            c.addQuadCurve(to: CGPoint(x: 12, y: 10), control: CGPoint(x: 19, y: 10))
            c.addQuadCurve(to: CGPoint(x: 4, y: 5), control: CGPoint(x: 11, y: 5))
            c.addQuadCurve(to: CGPoint(x: 12, y: 11), control: CGPoint(x: 5, y: 11))
            c.strokePath()
        }.withRenderingMode(.alwaysTemplate)
    }

    func dismiss() {
        sheet?.removeFromSuperview()
        sheet = nil
    }

    func withdraw() {
        timer?.invalidate()
        timer = nil
        button.isHidden = true
        button.accessibilityValue = nil
        dismiss()
        projection = nil
        memory = SproutMemory()
    }

    func apply(_ value: Projection?, to host: BearyProfileViewController) {
        guard let value, value.scope.isCurrentInProcess(),
              BearyLocalClearDurableState.acceptsLocalMutation(value.ticket) else { withdraw(); return }
        if projection?.scope != value.scope { withdraw() }
        self.host = host
        projection = value
        let data = UserDefaults.standard.data(forKey: SproutLocal.key(value.scope.accountId))
        memory = data.flatMap { try? JSONDecoder().decode(SproutMemory.self, from: $0) } ?? SproutMemory()
        let old = memory
        let event = SproutReceipt.latest
        let published = SproutGate.accepts(event?.id, eligible: value.uniqueToday,
                                           epoch: event?.receipt.epoch, currentEpoch: value.scope.authEpoch,
                                           session: event?.receipt.session, currentSession: value.scope.sessionGeneration,
                                           currentWrite: event?.receipt.fence == value.ticket)
        SproutReceipt.latest = nil
        memory.observe(value.growth.heightDay, published: published)
        if old != memory { persist() }
        button.isHidden = false
        updateDot()
        timer?.invalidate()
        if let day = host.reviewWeek?.days.last,
           let midnight = BearyReviewMidnight.next(after: day.date, in: day.calendar),
           midnight == value.next { return }
        let timer = Timer(fire: value.next, interval: 0, repeats: false) { [weak host] _ in
            DispatchQueue.main.async { [weak host] in host?.refreshReviewWeek() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func updateDot() {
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
        guard let host, let projection, host.reviewExposure()?.scope == projection.scope,
              button.window != nil, sheet == nil else { return }
        let panel = SproutPanel(growth: projection.growth, memory: memory)
        sheet = panel
        panel.valid = { [weak self, weak panel] in
            guard let self, let panel, self.sheet === panel, projection.scope.isCurrentInProcess(),
                  BearyLocalClearDurableState.acceptsLocalMutation(projection.ticket) else { return false }
            return true
        }
        panel.close = { [weak self, weak panel] in
            guard let panel, self?.sheet === panel else { return }
            self?.sheet?.removeFromSuperview()
            self?.sheet = nil
            UIAccessibility.post(notification: .screenChanged, argument: self?.button)
        }
        panel.turn = { [weak self, weak panel] direction in
            guard let self, panel?.valid() == true else { return }
            self.memory.bend(after: projection.growth.heightDay, direction: direction)
            self.persist()
        }
        panel.present(in: host.view) { [weak self, weak panel] in
            guard let self, let panel, self.sheet === panel, panel.window != nil, panel.valid() else { return }
            self.memory.read()
            self.persist()
            self.updateDot()
        }
    }
}
