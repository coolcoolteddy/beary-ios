import Foundation

/// Formatting only. The reader supplies already-authorized civil components.
/// The same implementation is compiled into App and the hostless Core tests.
final class AnnualCopy {
    enum Key: String, CaseIterable {
        case report = "annual_report.cover_title"
        case photos = "profile.photos.title"
        case photo = "capture.mode.photo"
        case moods = "annual_report.plus_locked_more_moods"
        case replay = "annual_report.replay"
        case back = "year_review.back"
        case spring = "annual_report.season_spring"
        case summer = "annual_report.season_summer"
        case autumn = "annual_report.season_autumn"
        case winterName = "annual_report.season_winter"
        case dayOne = "year_review.fancy.unit_days.one"
        case dayMany = "year_review.fancy.unit_days"
        case charOne = "annual_report.unit_chars.one"
        case charMany = "annual_report.unit_chars"
        case dawn = "annual_report.night_prefix"
        case morning = "annual_report.period_morning"
        case afternoon = "annual_report.period_afternoon"
        case evening = "annual_report.period_evening"
        case full = "annual_report.album.full"
        case first = "annual_report.album.first"
        case written = "annual_report.album.written"
        case calendar = "annual_report.album.calendar"
        case seasons = "annual_report.album.seasons"
        case run = "annual_report.album.run"
        case returning = "annual_report.album.returning"
        case weekday = "annual_report.album.weekday"
        case hour = "annual_report.album.hour"
        case night = "annual_report.album.night"
        case words = "annual_report.album.words"
        case length = "annual_report.album.length"
        case places = "annual_report.album.places"
        case edges = "annual_report.album.edges"
        case keepsake = "annual_report.album.keepsake"
        case contents = "annual_report.album.contents"
        case close = "annual_report.album.close"
        case previous = "annual_report.album.previous"
        case next = "annual_report.album.next"
        case start = "annual_report.album.start"
        case read = "annual_report.album.read"
        case readEntry = "annual_report.album.read_entry"
        case cover = "annual_report.album.cover"
        case firstEntry = "annual_report.album.first_entry"
        case firstLine = "annual_report.album.first_line"
        case inYear = "annual_report.album.in_year"
        case wrote = "annual_report.album.wrote"
        case monthsPeak = "annual_report.album.months_peak"
        case monthPeak = "annual_report.album.month_peak"
        case calSummary = "annual_report.album.cal_summary"
        case legend = "annual_report.album.legend"
        case monthAX = "annual_report.album.month_a_x"
        case monthTotals = "annual_report.album.month_totals"
        case runUnit = "annual_report.album.run_unit"
        case dayCount = "annual_report.album.day_count"
        case firstLastFour = "annual_report.album.first_last_four"
        case oneDay = "annual_report.album.one_day"
        case everyDay = "annual_report.album.every_day"
        case pause = "annual_report.album.pause"
        case gap = "annual_report.album.gap"
        case again = "annual_report.album.again"
        case dayWeek = "annual_report.album.day_week"
        case week = "annual_report.album.week"
        case bestDay = "annual_report.album.best_day"
        case tiedDay = "annual_report.album.tied_day"
        case hourIntro = "annual_report.album.hour_intro"
        case charIntro = "annual_report.album.char_intro"
        case longest = "annual_report.album.longest"
        case longestOne = "annual_report.album.longest_one"
        case scope = "annual_report.album.scope"
        case photoIntro = "annual_report.album.photo_intro"
        case morePhotos = "annual_report.album.more_photos"
        case photoTotal = "annual_report.album.photo_total"
        case photoTotalOne = "annual_report.album.photo_total_one"
        case photoNumber = "annual_report.album.photo_number"
        case selected = "annual_report.album.selected"
        case city = "annual_report.album.city"
        case cityOne = "annual_report.album.city_one"
        case lastMood = "annual_report.album.last_mood"
        case moodYear = "annual_report.album.mood_year"
        case times = "annual_report.album.times"
        case timesOne = "annual_report.album.times_one"
        case moodAX = "annual_report.album.mood_a_x"
        case moodRule = "annual_report.album.mood_rule"
        case firstLabel = "annual_report.album.first_label"
        case apart = "annual_report.album.apart"
        case annual = "annual_report.album.annual"
        case annualOne = "annual_report.album.annual_one"
        case stats = "annual_report.album.stats"
        case save = "annual_report.album.save"
        case moreDays = "annual_report.album.more_days"
        case slow = "annual_report.album.slow"
        case plus = "annual_report.album.plus"
        case plusDetails = "annual_report.album.plus_details"
        case monthly = "annual_report.album.monthly"
        case range = "annual_report.album.range"
        case seasonPeak = "annual_report.album.season_peak"
        case seasonTie = "annual_report.album.season_tie"
        case leaf = "annual_report.album.leaf"
        case leafValue = "annual_report.album.leaf_value"
        case december = "annual_report.album.december"
        case winter = "annual_report.album.winter"
        case noon = "annual_report.album.noon"
        case peakTime = "annual_report.album.peak_time"
        case peak = "annual_report.album.peak"
        case peakTie = "annual_report.album.peak_tie"
        case interval = "annual_report.album.interval"
        case once = "annual_report.album.once"
        case late = "annual_report.album.late"
        case hourAX = "annual_report.album.hour_a_x"
        case nightDate = "annual_report.album.night_date"
        case wordLead = "annual_report.album.word_lead"
        case wordUnit = "annual_report.album.word_unit"
        case wordUnitOne = "annual_report.album.word_unit_one"
        case seeAll = "annual_report.album.see_all"
        case seeAllOne = "annual_report.album.see_all_one"
        case seeRelated = "annual_report.album.see_related"
        case also = "annual_report.album.also"
        case otherWord = "annual_report.album.other_word"
        case missing = "annual_report.album.missing"
        case page = "annual_report.album.page"
        case separator = "annual_report.album.separator"
        case monthDays = "annual_report.album.month_days"
        case calAX = "annual_report.album.cal_a_x"
        case seasonAX = "annual_report.album.season_a_x"
        case labelCount = "annual_report.album.label_count"
        case monthHeader = "annual_report.album.month_header"
        case dateCount = "annual_report.album.date_count"
        case retry = "annual_report.album.retry"
        case photoIndex = "annual_report.album.photo_index"
        case exportInfo = "annual_report.album.export_info"
        case card = "annual_report.album.card"
        case exportTotals = "annual_report.album.export_totals"
        case entries = "annual_report.album.entries"
        case entriesOne = "annual_report.album.entries_one"
        case days = "annual_report.album.days"
        case daysOne = "annual_report.album.days_one"
        case month = "annual_report.album.month"
        case date = "annual_report.album.date"
        case detailDate = "annual_report.album.detail_date"
        case shortDate = "annual_report.album.short_date"
        case menuRow = "annual_report.album.menu_row"
        case weekShort = "annual_report.album.week_short"
        case weekFull = "annual_report.album.week_full"
        case wordAX = "annual_report.album.word_a_x"
        case monthList = "annual_report.album.month_list"
        case dateSpan = "annual_report.album.date_span"
        case lastTitle = "annual_report.album.last_title"
        case moodList = "annual_report.album.mood_list"
    }
    private static let cache = NSCache<NSString, AnnualCopy>()
    static var current: AnnualCopy {
        let choice = BearyLanguageResolver.currentSelection
        let id = choice.locale.identifier as NSString
        if let copy = cache.object(forKey: id) { return copy }
        let copy = AnnualCopy(choice) { key in
            NSLocalizedString(key, comment: "Annual report")
        }
        cache.setObject(copy, forKey: id)
        return copy
    }

    let locale: Locale
    let chinese: Bool
    private let labels: [Key: String]
    private let calendar: Calendar
    private let englishDate: DateFormatter
    private let englishLongDate: DateFormatter
    private let clock: DateFormatter
    private let dayFirst: Bool

    init(_ selection: BearyLanguageResolver.Selection, lookup: (String) -> String) {
        let locale = selection.locale
        self.locale = locale
        chinese = selection.isChinese
        labels = Dictionary(uniqueKeysWithValues: Key.allCases.map { ($0, lookup($0.rawValue)) })
        var civil = Calendar(identifier: .gregorian)
        civil.locale = locale
        // This is a container for a local wall date, never a conversion of an entry instant.
        civil.timeZone = TimeZone(secondsFromGMT: 0)!
        calendar = civil
        func formatter(_ pattern: String) -> DateFormatter {
            let f = DateFormatter()
            f.locale = locale
            f.calendar = civil
            f.timeZone = civil.timeZone
            f.setLocalizedDateFormatFromTemplate(pattern)
            return f
        }
        englishDate = formatter("MMMd")
        englishLongDate = formatter("yMMMd")
        clock = formatter("jm")
        let pattern = DateFormatter.dateFormat(fromTemplate: "Md", options: 0, locale: locale) ?? "Md"
        dayFirst = pattern.firstIndex(of: "d").map { $0 < (pattern.firstIndex(of: "M") ?? pattern.endIndex) } ?? false
    }

    func callAsFunction(_ key: Key, _ values: String...) -> String {
        let pattern = labels[key] ?? key.rawValue
        return values.isEmpty ? pattern : String(format: pattern, locale: locale, arguments: values.map { $0 as CVarArg })
    }
    func number(_ n: Int, grouped: Bool = false) -> String {
        if chinese && !grouped { return String(n) }
        return n.formatted(.number.locale(locale))
    }
    func index(_ n: Int) -> String { n.formatted(.number.locale(locale).grouping(.never)) }
    func twoDigits(_ value: Int) -> String {
        value.formatted(.number.locale(locale).grouping(.never).precision(.integerLength(2)))
    }
    func pageIndex(_ page: Int, _ count: Int) -> String { twoDigits(page)+" / "+index(count) }
    func count(_ n: Int, _ one: Key, _ many: Key) -> String { self(n == 1 ? one : many, number(n)) }
    func entries(_ n: Int) -> String { count(n,.entriesOne,.entries) }
    func days(_ n: Int) -> String { count(n,.daysOne,.days) }
    func times(_ n: Int) -> String { count(n,.timesOne,.times) }
    func total(_ n: Int) -> String { self(n == 1 ? .annualOne : .annual,number(n,grouped:true)) }
    func longest(_ n: Int) -> String { count(n,.longestOne,.longest) }
    func cover(_ n: Int,_ days: Int) -> String {
        self(.cover,chinese ? number(n) : entries(n),self.days(days))
    }
    func month(_ m: Int, short: Bool = false) -> String {
        if chinese { return self(.month,index(m)) }
        return (short ? calendar.shortMonthSymbols : calendar.monthSymbols)[m-1]
    }
    func weekday(_ mondayIndex: Int, full: Bool = false, axis: Bool = false) -> String {
        let i = (mondayIndex+1)%7
        if chinese {
            let glyph = calendar.veryShortWeekdaySymbols[i]
            return axis ? glyph : self(full ? .weekFull : .weekShort,glyph)
        }
        return (full ? calendar.weekdaySymbols : calendar.shortWeekdaySymbols)[i]
    }
    func date(_ m: Int, _ d: Int, year: Int? = nil) -> String {
        if chinese { return self(.date,index(m),index(d)) }
        // Leap day must survive even when the year is not printed.
        let date = calendar.date(from: DateComponents(year:year ?? 2000,month:m,day:d,hour:12))!
        return (year == nil ? englishDate : englishLongDate).string(from:date)
    }
    func detail(year: Int, month: Int, day: Int, time: String) -> String {
        let stamp = date(month,day,year:year)
        return chinese ? self(.detailDate,index(year),stamp,time) : self(.shortDate,stamp,time)
    }
    func stamp(_ m: Int, _ d: Int) -> String {
        // The approved handwritten renderer supports decimal digits and the original dot.
        let dayBeforeMonth = !chinese && dayFirst
        return String(format:"%02d.%02d",dayBeforeMonth ? d : m,dayBeforeMonth ? m : d)
    }
    func time(_ h: Int, _ minute: Int = 0) -> String {
        if chinese { return String(format:"%02d:%02d",h,minute) }
        let local = calendar.date(from:DateComponents(year:2000,month:1,day:1,hour:h%24,minute:minute))!
        return clock.string(from:local)
    }
    func peakCaption(_ h: Int) -> String {
        guard chinese else { return time(h) }
        let period: Key = h<5 ? .dawn : h<11 ? .morning : h<14 ? .noon : h<18 ? .afternoon : .evening
        return self(.peakTime,self(period),index(h))
    }
    func interval(_ h: Int, _ n: Int) -> String {
        self(.interval,chinese ? index(h) : time(h),chinese ? index(h+1) : time(h+1),entries(n))
    }
    func range(_ start: Date, _ end: Date, _ cal: Calendar) -> String {
        func part(_ day: Date) -> String { date(cal.component(.month,from:day),cal.component(.day,from:day)) }
        return self(.range,part(start),part(end))
    }
    var seasons: [String] { [Key.spring,.summer,.autumn,.winterName].map { self($0) } }
    var titles: [String] {
        let keys: [Key] = [.full,.report,.first,.written,.calendar,.seasons,.run,.returning,.weekday,.hour,.night,.words,.length,.photos,.places,.moods,.edges,.keepsake]
        return keys.map { self($0) }
    }
}
