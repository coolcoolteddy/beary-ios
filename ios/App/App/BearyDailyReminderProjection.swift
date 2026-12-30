import Foundation

/// The reminder's date is the device's current calendar day, not the
/// diary's original time-zone bucket. Scheduling and a delivered reminder's
/// tap share this eligibility rule; no diary content leaves the store.
enum BearyDailyReminderProjection {
    // A notification tap must not stall all later routes if disk never replies.
    // A timeout has the same conservative writing destination as a read failure.
    static let routeProofTimeout: TimeInterval = 2

    struct DayScope: Equatable {
        let dayKey: String?
        let timeZoneIdentifier: String
        let calendarIdentifier: Calendar.Identifier

        init(now: Date, calendar: Calendar) {
            dayKey = BearyDailyReminderProjection.dayKey(now, calendar: calendar)
            timeZoneIdentifier = calendar.timeZone.identifier
            calendarIdentifier = calendar.identifier
        }
    }

    static func dayKey(_ date: Date, calendar: Calendar) -> String? {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = parts.year, let month = parts.month, let day = parts.day else { return nil }
        return BearyBeijingDay.dayKey(year: year, month: month, day: day)
    }

    static func writtenDayKey(_ entry: Entry, calendar: Calendar) -> String? {
        // Keep the scheduler's established semantics: samples and archived
        // diaries do not suppress a reminder; locked diaries count without
        // exposing their content. Current local table reads normalize the
        // old server viewer-relative placeholder flag, not locked state.
        guard !entry.isArchived, !entry.isSample, let createdAt = entry.createdAt else { return nil }
        return dayKey(Date(millisecondsSince1970: createdAt), calendar: calendar)
    }

    /// The diary's saved IANA zone can differ from the viewer's by up to 26
    /// hours, so a viewer day can appear two Gregorian bucket dates away.
    /// The candidate set stays bounded even around a DST-short/long day.
    static func candidateArchiveDayKeys(now: Date, calendar: Calendar) -> [String] {
        let archiveCalendar = BearyBeijingDay.calendar(timeZone: calendar.timeZone)
        return [0, -1, 1, -2, 2].compactMap { offset in
            archiveCalendar.date(byAdding: .day, value: offset, to: now)
                .flatMap { dayKey($0, calendar: archiveCalendar) }
        }
    }

    enum PrimaryDay {
        case missing, unreadable, entries([Entry])
    }

    /// A tap can only use a current primary file as positive evidence. The
    /// display cache or .bak may contain a diary since moved, locked or removed.
    /// Strict decode does not restore, quarantine or mutate anything.
    static func readPrimaryDay(at url: URL?) -> PrimaryDay {
        guard let url else { return .unreadable }
        do {
            let data = try Data(contentsOf: url)
            guard let rows = BearyStoreSchema.decodeArrayForCompleteExport(
                Entry.self, from: data, decoder: BearyJSON.decoder) else { return .unreadable }
            return .entries(rows)
        } catch let error as NSError where error.domain == NSCocoaErrorDomain
            && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
            return .missing
        } catch {
            return .unreadable
        }
    }

    /// Only an unambiguous, currently readable qualifying row routes to the
    /// timeline. No full archive scan and no positive claim from missing data.
    static func hasWrittenToday(now: Date, calendar: Calendar,
                                readDay: (String) -> PrimaryDay) -> Bool {
        guard let today = dayKey(now, calendar: calendar) else { return false }
        let keys = candidateArchiveDayKeys(now: now, calendar: calendar)
        guard !keys.isEmpty else { return false }
        // The current snapshot may retain both source and destination rows
        // briefly while a diary changes dates. Within the bounded candidate
        // set, take the newest row, rejecting equal-version contradictions.
        var newest: [String: Entry] = [:]
        var ambiguous: Set<String> = []
        var unidentified: [Entry] = []
        for key in keys {
            switch readDay(key) {
            case .missing: continue
            case .unreadable: return false
            case .entries(let entries):
                for entry in entries {
                    guard let id = entry.id, !id.isEmpty else {
                        unidentified.append(entry)
                        continue
                    }
                    if let previous = newest[id] {
                        let oldVersion = previous.updatedAt ?? 0
                        let newVersion = entry.updatedAt ?? 0
                        if newVersion < oldVersion { continue }
                        if newVersion == oldVersion {
                            if writtenDayKey(previous, calendar: calendar) != writtenDayKey(entry, calendar: calendar) {
                                ambiguous.insert(id)
                            }
                            continue
                        }
                        ambiguous.remove(id)
                    }
                    newest[id] = entry
                }
            }
        }
        return unidentified.contains { writtenDayKey($0, calendar: calendar) == today }
            || newest.contains { id, entry in
                !ambiguous.contains(id) && writtenDayKey(entry, calendar: calendar) == today
            }
    }
}

/// An asynchronous reminder proof must keep its original place in the
/// existing five-slot route FIFO. A ready ordinary route may not overtake a
/// pending reminder, and a stale/duplicate receipt cannot create a route.
struct BearyReminderRouteQueue<Route> {
    struct Owner: Equatable {
        let accountId: Int
        let sessionGeneration: Int
        let authEpoch: Int
    }

    struct Ticket: Equatable {
        let generation: UUID
        let owner: Owner
    }

    struct DayProof {
        let scope: BearyDailyReminderProjection.DayScope
        let fallback: Route
    }

    enum Resolution: Equatable {
        case resolved, discardedStale, ignored
    }

    private enum Item {
        case pending(Ticket)
        case ready(Route, Owner?, DayProof?)
    }

    private var items: [Item] = []
    private let capacity = 5
    var isEmpty: Bool { items.isEmpty }
    var firstReadyRoute: Route? {
        guard let first = items.first, case .ready(let route, _, _) = first else { return nil }
        return route
    }
    var firstIsPending: Bool {
        guard let first = items.first else { return false }
        if case .pending = first { return true }
        return false
    }

    /// The ordinary routes retain the existing account/lock routing semantics.
    @discardableResult
    mutating func append(_ route: Route, owner: Owner? = nil) -> Bool {
        guard items.count < capacity else { return false }
        items.append(.ready(route, owner, nil))
        return true
    }

    @discardableResult
    mutating func discardStaleReminderRoutes(owner: Owner) -> Bool {
        let before = items.count
        items.removeAll { item in
            switch item {
            case .pending(let ticket): return ticket.owner != owner
            case .ready(_, let captured, _): return captured.map { $0 != owner } ?? false
            }
        }
        return before != items.count
    }

    mutating func reserve(owner: Owner) -> Ticket? {
        discardStaleReminderRoutes(owner: owner)
        guard items.count < capacity else { return nil }
        let ticket = Ticket(generation: UUID(), owner: owner)
        items.append(.pending(ticket))
        return ticket
    }

    @discardableResult
    mutating func resolve(_ ticket: Ticket, owner: Owner, route: Route,
                          dayProof: DayProof? = nil) -> Resolution {
        let removedStale = discardStaleReminderRoutes(owner: owner)
        guard ticket.owner == owner,
              let index = items.firstIndex(where: {
                  if case .pending(let found) = $0 { return found == ticket }
                  return false
              }) else {
            // A rejected old ticket may have unblocked an unrelated ready
            // route. True duplicate receipts, however, must do nothing.
            return removedStale ? .discardedStale : .ignored
        }
        items[index] = .ready(route, ticket.owner, dayProof)
        return .resolved
    }

    mutating func popReady(owner: Owner, today: BearyDailyReminderProjection.DayScope? = nil) -> Route? {
        discardStaleReminderRoutes(owner: owner)
        guard let first = items.first, case .ready(let route, _, let proof) = first else { return nil }
        items.removeFirst()
        // A positive proof can wait behind app lock or a modal. Its day and
        // viewer zone/calendar must still match at actual route consumption.
        if let proof {
            guard let today, proof.scope.dayKey != nil, proof.scope == today else { return proof.fallback }
        }
        return route
    }
}

/// Run on the notification commit queue after the asynchronous pending read.
enum BearyReminderPendingDiff {
    static func removeStale(pending: Set<String>, desired: Set<String>,
                            current: () -> Bool, remove: ([String]) -> Void) -> Bool {
        let stale = pending.subtracting(desired)
        guard current() else { return false }
        if !stale.isEmpty { remove(Array(stale)) }
        return true
    }
}
