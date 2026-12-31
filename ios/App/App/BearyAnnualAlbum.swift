import Foundation
import NaturalLanguage

/// Value projection of a single, already proven, local year. No storage or session lookup.
struct AnnualAlbum {
    struct Photo: Hashable { let id: String; let key: String; let occurrence: Int }
    struct Record {
        let id: String
        let title: String
        let body: String
        let day: Date
        let month: Int
        let number: Int
        let hour: Int
        let minute: Int
        let weekday: Int
        let mood: String?
        let place: String?
        let keys: [String]
        let photo: Photo?
        var stamp: String { AnnualCopy.current.stamp(month,number) }
        var time: String { AnnualCopy.current.time(hour,minute) }
        var dateText: String { AnnualCopy.current.date(month,number) }
        var heading: String { title.isEmpty ? String(body.prefix(24)) : title }
    }
    struct Pause { let before: Record; let after: Record; let days: Int }
    struct Word { let text: String; let ids: [String] }
    let data: AnnualReportData
    let byID: [String: Record]
    let byDay: [Date: [Record]]
    let photos: [Photo]
    let places: [Record]
    let moodIDs: [String: [String]]
    let moods: [String]
    let lastMood: Record?
    let first: Record
    let last: Record
    let night: Record?
    let longest: Record?
    let pause: Pause?
    let run: AnnualReportFillLogic.LongestRun?
    let span: Int
    let dayGrid: [[Int]]
    let year: Int
    let peakHour: Int
    let peakWeekday: Int
    let jointCount: Int
    let words: [Word]
    let chapters: [Int]

    static func eligible(_ e: Entry, at now: Date) -> Bool {
        guard let id = e.id, !id.isEmpty, let ms = e.createdAt, ms > 0 else { return false }
        return e.isMine == true && e.isContentExposable && !e.isFaceLocked && e.isCountable
            && BearyReviewCutoff.includes(e, now: now)
    }

    init?(_ opening: [Entry], year: Int, now: Date, cancelled: () -> Bool) {
        let safe = opening.filter { Self.eligible($0, at: now) }
        let calendar = BearyProfilePersonalLogic.reviewCalendar(entries: safe)
        let rows = BearyProfilePersonalLogic.yearEntries(entries: safe, year: year, calendar: calendar)
        guard !rows.isEmpty, !cancelled() else { return nil }
        let stats = AnnualReportData(entries: rows, year: year)
        let cal = stats.reviewCalendar
        var entries = [Record](), images = [Photo](), ids = Set<String>()
        var cities = Set<String>(), points = [Record](), votes = [String: [String]]()
        var monthGrid = (1...12).map { m -> [Int] in
            guard let d = cal.date(from: DateComponents(year: year, month: m, day: 1)),
                  let length = cal.range(of: .day, in: .month, for: d)?.count else { return [] }
            return Array(repeating: 0, count: length)
        }
        for row in rows {
            guard !cancelled(), let id = row.id, ids.insert(id).inserted, let ms = row.createdAt,
                  let day = BearyProfilePersonalLogic.entryDayStart(row, calendar: cal) else { return nil }
            let p = row.diaryCalendar.dateComponents([.month, .day, .hour, .minute, .weekday], from: Date(millisecondsSince1970: ms))
            guard let m = p.month, let d = p.day, let h = p.hour, let minute = p.minute, let weekday = p.weekday,
                  monthGrid.indices.contains(m - 1), monthGrid[m - 1].indices.contains(d - 1) else { return nil }
            monthGrid[m - 1][d - 1] += 1
            let raw = row.content ?? ""
            let mood = BearyText.firstMoodKey(in: raw)
            if let mood { votes[mood, default: []].append(id) }
            let city = BearyLocationDisplay.normalizedCityName(city: row.locationCity, name: row.locationName)
            let keys = row.images ?? []
            let record = Record(id: id, title: row.title?.trimmed ?? "", body: BearyText.plainTextWithoutInlineTokens(raw),
                                day: day, month: m, number: d, hour: h, minute: minute, weekday: (weekday + 5) % 7,
                                mood: mood, place: city, keys: keys, photo: keys.firstIndex(where: { !$0.isEmpty }).map { Photo(id: id, key: keys[$0], occurrence: $0) })
            entries.append(record)
            if let city, !city.isEmpty, cities.insert(city).inserted, points.count < 3 { points.append(record) }
            for (i,key) in keys.enumerated() where !key.isEmpty {
                if images.count==6 { break }
                images.append(Photo(id: id, key: key, occurrence: i))
            }
        }
        guard let latest = entries.first, let earliest = entries.last, !cancelled() else { return nil }
        let map = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })
        let night = (stats.lateNight?.entry.id).flatMap { map[$0] }
        let longest = (stats.longestEntry?.entry.id).flatMap { map[$0] }
        let lastMood = entries.first { $0.mood != nil }
        var lineup = (lastMood?.mood).map { [$0] } ?? []
        let approvedOrder = ["happy", "thinking", "sleepy", "thanks"]
        for key in votes.keys.sorted(by: { a, b in
            let x = votes[a]?.count ?? 0, y = votes[b]?.count ?? 0
            if x != y { return x > y }
            let i = approvedOrder.firstIndex(of:a) ?? 4, j = approvedOrder.firstIndex(of:b) ?? 4
            return i == j ? a < b : i < j
        }) where !lineup.contains(key) && lineup.count < 4 { lineup.append(key) }
        let days = Dictionary(grouping: entries, by: \.day)
        let dates = days.keys.sorted()
        var gap: Pause?
        for (a, b) in zip(dates, dates.dropFirst()) {
            let missing = (cal.dateComponents([.day], from: a, to: b).day ?? 0) - 1
            if missing > (gap?.days ?? 0), let before = days[a]?.first, let after = days[b]?.last {
                gap = Pause(before: before, after: after, days: missing)
            }
        }
        guard !cancelled() else { return nil }
        // The existing wordprint tokenizer and stop list choose terms. Resolve actual document IDs
        // with the same token boundaries. Never use a substring match or a day as an ID.
        let fingerprint = BearyProfilePersonalLogic.wordprint(entries: rows, year: year, isOwn: true, limit: 15, calendar: cal)
        let terms = Set(fingerprint.items.map(\.word))
        var matches = [String: [String]]()
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.setLanguage(.simplifiedChinese)
        for row in entries.reversed() where !terms.isEmpty {
            if cancelled() { return nil }
            let text = row.body
            tokenizer.string = text
            var seen = Set<String>()
            tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
                let raw = String(text[range])
                let token = raw.allSatisfy { $0.isASCII } ? raw.lowercased() : raw
                if terms.contains(token), seen.insert(token).inserted { matches[token, default: []].append(row.id) }
                return true
            }
        }
        var words = fingerprint.items.compactMap { item -> Word? in
            guard let members = matches[item.word], members.count == item.docCount else { return nil }
            return Word(text: item.word, ids: members)
        }
        if let night, let i = words.firstIndex(where: { $0.ids.contains(night.id) && night.body.contains($0.text) && $0.text.count <= 8 }) {
            let featured = words.remove(at: i)
            words.insert(featured, at: 0)
        }
        let peak = stats.peakHour ?? latest.hour, weekday = stats.bestWeekday ?? latest.weekday
        self.year = year
        data = stats
        byID = map
        byDay = days
        photos = images
        places = points
        moodIDs = votes
        moods = lineup
        self.lastMood = lastMood
        first = earliest
        last = latest
        self.night = night
        self.longest = longest
        pause = gap
        run = AnnualReportFillLogic.longestRun(dayCounts: stats.dayCounts, calendar: cal)
        span = cal.dateComponents([.day], from: dates.first ?? earliest.day, to: dates.last ?? latest.day).day ?? 0
        let cutoff=cal.dateComponents([.year,.month,.day],from:now)
        if cutoff.year==year,let month=cutoff.month,let day=cutoff.day {
            for i in monthGrid.indices {
                let visible=i+1<month ? monthGrid[i].count : i+1==month ? day : 0
                let recorded=(monthGrid[i].lastIndex(where:{ $0>0 }) ?? -1)+1
                monthGrid[i]=Array(monthGrid[i].prefix(max(visible,recorded)))
            }
        }
        dayGrid = monthGrid
        peakHour = peak
        peakWeekday = weekday
        jointCount = entries.filter { $0.hour == peak && $0.weekday == weekday }.count
        self.words = Array(words.prefix(3))
        var pages = [1, 2, 3, 4, 5, 6]
        if gap != nil { pages.append(7) }
        pages += [8, 9]
        if night != nil { pages.append(10) }
        if !words.isEmpty { pages.append(11) }
        if longest != nil { pages.append(12) }
        if !images.isEmpty { pages.append(13) }
        if !points.isEmpty { pages.append(14) }
        if lastMood != nil { pages.append(15) }
        if entries.count > 1 { pages.append(16) }
        chapters = pages + [17]
    }
}
