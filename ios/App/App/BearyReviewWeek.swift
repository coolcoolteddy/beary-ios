import UIKit

/// Presentation only. Retain row identities, never an alternate copy of diary bodies.
struct BearyReviewWeek {
    struct Day {
        let date: Date
        let ids: [String]
        let photos: [BearyProfilePhotoID]
        let calendar: Calendar
        var number: Int { calendar.component(.day, from: date) }
        var ink: String { String(format: "%02d.%02d", calendar.component(.month, from: date), number) }
        var label: String {
            BearyLocalizedDate.yearMonthDayString(from: date, timeZone: calendar.timeZone)
        }
        var count: String {
            NSString.localizedStringWithFormat(
                NSLocalizedString("profile.heatmap.day_count_format", comment: "") as NSString, ids.count) as String
        }
    }

    let days: [Day]
    let scope: BearyPeopleStore.ExposureScope
    let generation: Int
    private let offsets: [String: Int]

    func resolve(_ id: String, in proof: BearyPeopleStore.Exposure) -> Entry? {
        guard proof.sourceVerified, proof.scope == scope, let offset = offsets[id],
              proof.entries.indices.contains(offset) else { return nil }
        let row = proof.entries[offset]
        guard row.id == id, row.isContentExposable else { return nil }
        return row
    }

    /// Only proven, unambiguous rows from the existing local exposure may become a reading target.
    /// A lock can count in heatmap statistics but cannot create a preview or a day-list row.
    init?(exposure: BearyPeopleStore.Exposure, generation: Int, rows: [Entry],
          proof: BearyProfilePhotoProof, now: Date) {
        guard exposure.sourceVerified, exposure.scope.isCurrent() else { return nil }
        let readable = BearyProfilePersonalLogic.visibleEntries(exposure.entries, isOwn: true)
        guard readable.count > 1 else { return nil }
        let calendar = BearyProfilePersonalLogic.reviewCalendar(entries: readable)
        let today = calendar.startOfDay(for: now)
        let dates = (-6...0).compactMap { calendar.date(byAdding: .day, value: $0, to: today) }
        guard dates.count == 7, let first = dates.first else { return nil }
        var byDate: [Date: [Entry]] = [:]
        for entry in readable {
            guard let day = BearyProfilePersonalLogic.entryDayStart(entry, calendar: calendar),
                  day >= first, day <= today else { continue }
            byDate[day, default: []].append(entry)
        }
        guard !byDate.isEmpty else { return nil }
        let leads = Set(byDate.values.compactMap { Self.newest($0).first?.id })
        let candidates = rows.filter { $0.id.map(leads.contains) == true }
        let photos = BearyProfilePhotoItem.items(in: candidates.compactMap(proof.entry), checking: candidates)
        let idsInWeek = Set(byDate.values.flatMap { $0.compactMap(\.id) })
        var offsets: [String: Int] = [:]
        for (offset, row) in exposure.entries.enumerated() {
            guard let id = row.id, idsInWeek.contains(id) else { continue }
            guard offsets.updateValue(offset, forKey: id) == nil else { return nil }
        }
        self.offsets = offsets
        self.days = dates.map { date in
            let ordered = Self.newest(byDate[date] ?? [])
            let ids = ordered.compactMap(\.id)
            let images = photos.lazy.filter { $0.id.entryId == ids.first }.prefix(3).map(\.id)
            return Day(date: date, ids: ids, photos: Array(images), calendar: calendar)
        }
        self.scope = exposure.scope
        self.generation = generation
    }

    static func newest(_ rows: [Entry]) -> [Entry] {
        rows.sorted {
            let lhs = $0.createdAt ?? 0
            let rhs = $1.createdAt ?? 0
            return lhs == rhs ? ($0.id ?? "") < ($1.id ?? "") : lhs > rhs
        }
    }

    func selection(retaining previous: Date?) -> Int {
        days.firstIndex(where: { $0.date == previous && !$0.ids.isEmpty }) ?? days.lastIndex(where: { !$0.ids.isEmpty }) ?? 6
    }
}

final class BearyReviewWeekRail: UIView {
    private let targets = (0..<7).map { _ in UIButton(type: .custom) }
    weak var flight: WeekInkFlight? { didSet { setNeedsDisplay() } }
    func landing(_ source: BearyCalendarDay, week: BearyReviewWeek) -> (Int, CGPoint, CGFloat)? {
        guard days.count == 7 else { return nil }
        for (i, day) in days.enumerated() where i == selected {
            guard week.days.indices.contains(i), week.days[i].date == day.date,
                  week.days[i].calendar == day.calendar, week.days[i].ids.first == day.ids.first else { return nil }
            let parts = day.calendar.dateComponents([.year, .month, .day], from: day.date)
            if parts.year == source.year && parts.month == source.month && parts.day == source.day {
                return (i, dateCenter(i), digitHeight)
            }
        }
        return nil
    }
    func nodeCenter(_ slot: Int) -> CGPoint {
        CGPoint(x: (CGFloat(slot) + 0.5) * bounds.width / 7, y: 14 + BearyReviewInk.lift[slot])
    }
    func dateCenter(_ slot: Int) -> CGPoint {
        let c = nodeCenter(slot)
        return CGPoint(x: c.x, y: c.y + 25 + digitHeight / 2)
    }
    static func stamp(for day: BearyReviewWeek.Day) -> UIImage? {
        guard !day.ids.isEmpty else { return nil }
        let name = day.photos.isEmpty ? "icon_diary" : "icon_photos"
        return BearyIconImages.image(named: name, pointSize: 21)?
            .withTintColor(.black, renderingMode: .alwaysOriginal)
    }
    private var days: [BearyReviewWeek.Day] = []
    private var selected = 0
    private var initialSlot: Int?
    var onPick: ((Int) -> Void)?
    var onOpenSelected: (() -> Void)?
    private var digitHeight: CGFloat { min(29, BearyDynamicType.secondaryFont().lineHeight) }
    override var intrinsicContentSize: CGSize { CGSize(width: 308, height: 82 + digitHeight) }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        for (slot, target) in targets.enumerated() {
            target.tag = slot
            target.addTarget(self, action: #selector(tapped(_:)), for: .touchUpInside)
            addSubview(target)
        }
        let pan = UIPanGestureRecognizer(target: self, action: #selector(scrub(_:)))
        pan.maximumNumberOfTouches = 1
        addGestureRecognizer(pan)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitUserInterfaceStyle.self]) {
            (rail: BearyReviewWeekRail, _: UITraitCollection) in
            rail.invalidateIntrinsicContentSize()
            rail.setNeedsDisplay()
        }
    }
    required init?(coder: NSCoder) { nil }

    func set(_ days: [BearyReviewWeek.Day], selected: Int) {
        self.days = days
        flight?.releaseInk()
        self.selected = selected
        for (slot, target) in targets.enumerated() {
            target.isHidden = !days.indices.contains(slot)
            target.accessibilityLabel = nil
            target.accessibilityValue = nil
            guard days.indices.contains(slot) else { continue }
            let day = days[slot]
            target.isEnabled = !day.ids.isEmpty
            target.accessibilityLabel = day.label
            target.accessibilityValue = day.photos.isEmpty ? day.count :
                [day.count, NSLocalizedString("profile.photos.title", comment: "")].joined(separator: ", ")
            target.accessibilityTraits = slot == selected ? [.button, .selected] : .button
        }
        if days.isEmpty {
            initialSlot = nil
            targets.forEach { $0.cancelTracking(with: nil) }
        }
        setNeedsDisplay()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let step = bounds.width / 7
        for (slot, target) in targets.enumerated() {
            target.frame = CGRect(x: CGFloat(slot) * step, y: 0, width: step, height: bounds.height)
        }
    }

    @objc private func tapped(_ button: UIButton) {
        guard days.indices.contains(button.tag), !days[button.tag].ids.isEmpty else { return }
        if selected == button.tag { onOpenSelected?() }
        else { onPick?(button.tag) }
    }

    override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard let pan = gesture as? UIPanGestureRecognizer else { return true }
        let v = pan.velocity(in: self)
        return abs(v.x) > abs(v.y) && !UIAccessibility.isVoiceOverRunning
    }

    @objc private func scrub(_ pan: UIPanGestureRecognizer) {
        guard days.count == 7, bounds.width > 0 else { return }
        if pan.state == .began { initialSlot = selected }
        defer { if pan.state == .ended || pan.state == .cancelled || pan.state == .failed { initialSlot = nil } }
        guard let initialSlot else { return }
        let x = pan.location(in: self).x / bounds.width
        let slot = pan.state == .cancelled || pan.state == .failed ? initialSlot : min(6, max(0, Int(x * 7)))
        if slot != selected && !days[slot].ids.isEmpty { onPick?(slot) }
    }

    override func draw(_ rect: CGRect) {
        guard days.count == 7, let context = UIGraphicsGetCurrentContext() else { return }
        context.saveGState()
        context.translateBy(x: 0, y: 14)
        BearyReviewInk.path(days.map { $0.ids.count }, width: bounds.width, in: context)
        for (i, day) in days.enumerated() {
            let ringInFlight = flight?.slot == i
            let active = i == selected
            let c = CGPoint(x: (CGFloat(i) + 0.5) * bounds.width / 7, y: BearyReviewInk.lift[i])
            if ringInFlight {
                // The flying orange circle and mark own these pixels. The
                // date stays in the real page's normal crossfade.
            } else if day.ids.isEmpty {
                // The preview's gray seed distinguishes a blank day from missing UI.
                context.setFillColor(BearyColors.gray.withAlphaComponent(0.44).cgColor)
                context.fillEllipse(in: CGRect(x: c.x - 3.5, y: c.y - 3.5, width: 7, height: 7))
            } else {
                let sizes: [CGFloat] = [0, 7, 10.5, 14, 17]
                if active {
                    context.setFillColor(BearyColors.orange.cgColor)
                    context.fillEllipse(in: CGRect(x: c.x - 19.5, y: c.y - 19.5, width: 39, height: 39))
                    if let stamp = Self.stamp(for: day), stamp.size.width > 0, stamp.size.height > 0 {
                        let scale = min(21 / stamp.size.width, 21 / stamp.size.height)
                        let size = CGSize(width: stamp.size.width * scale, height: stamp.size.height * scale)
                        stamp.draw(in: CGRect(x: c.x - size.width / 2, y: c.y - size.height / 2,
                                              width: size.width, height: size.height))
                    }
                } else {
                    BearyReviewInk.drop(at: c, size: sizes[min(4, day.ids.count)], hollow: false, in: context)
                }
            }
            if flight?.movingSlots.contains(i) == true { continue }
            let pos = CGPoint(x: c.x, y: c.y + 25 + digitHeight / 2)
            BearyReviewInk.digits(String(day.number), center: pos, height: digitHeight,
                                  angle: BearyReviewInk.angle[i], color: active ? BearyColors.ink :
                                    (day.ids.isEmpty ? BearyColors.gray : BearyColors.ink), in: context)
        }
        context.restoreGState()
    }
}
