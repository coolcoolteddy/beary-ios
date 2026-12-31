import Foundation
import XCTest

/// The CI scheme is hostless. Exercise the very same formatter and seasonal logic as App,
/// resolving the real source catalog on disk just like BearyI18nCatalogTests.
final class BearyAnnualCopyTests: XCTestCase {
    private func make(_ language: String, _ region: String) throws -> AnnualCopy {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("App/Localizable.xcstrings")
        let parsed = try JSONSerialization.jsonObject(with: Data(contentsOf: file))
        let root = try XCTUnwrap(parsed as? [String: Any])
        let all = try XCTUnwrap(root["strings"] as? [String: Any])
        let selection = BearyLanguageResolver.selection(modeRawValue: language,preferredLanguages: [language],regionCode: region)
        let declared = Set(AnnualCopy.Key.allCases.map(\.rawValue))
        XCTAssertEqual(declared.filter { $0.hasPrefix("annual_report.album.") },
                       Set(all.keys.filter { $0.hasPrefix("annual_report.album.") }))
        let format = try NSRegularExpression(pattern: #"%(?:([1-9])\$)?@"#)
        var dictionary = [String: String]()
        for key in declared {
            let row = try XCTUnwrap(all[key] as? [String: Any],key)
            let localizations = try XCTUnwrap(row["localizations"] as? [String: Any],key)
            var order = [[Int]]()
            for code in ["zh-Hans", "en"] {
                let localized = try XCTUnwrap(localizations[code] as? [String: Any],key)
                let unit = try XCTUnwrap(localized["stringUnit"] as? [String: String],key)
                let value = try XCTUnwrap(unit["value"], key)
                XCTAssertEqual(unit["state"],"translated",key)
                XCTAssertFalse(value.isEmpty,key)
                if code == "en" { XCTAssertNil(value.range(of:#"\p{Han}"#,options:.regularExpression),key) }
                let matches = format.matches(in:value,range:NSRange(value.startIndex...,in:value))
                order.append(matches.enumerated().map { i,match in
                    let group = match.range(at:1)
                    return group.location == NSNotFound ? i+1 : Int((value as NSString).substring(with:group)) ?? 0
                }.sorted())
                XCTAssertEqual(matches.count,value.filter { $0=="%" }.count,key)
                if code == selection.languageIdentifier { dictionary[key] = value }
            }
            XCTAssertEqual(order.first,order.last,key)
        }
        return AnnualCopy(selection) { dictionary[$0] ?? $0 }
    }

    func testAllLocalizationsAndNumbers() throws {
        let en = try make("en","US"), zh = try make("zh-Hans","GB")
        XCTAssertEqual(en.titles.count,18)
        XCTAssertEqual(en.titles[1],"Annual Report")
        XCTAssertEqual(en(.page,"17","17",en.titles[17]),"Page 17 of 17. Year in review")
        XCTAssertEqual(en.pageIndex(1,17),"01 / 17")
        XCTAssertEqual(en.entries(0),"0 entries")
        XCTAssertEqual(en.entries(1),"1 entry")
        XCTAssertEqual(en.cover(1,1),"1 entry    ·    1 day")
        XCTAssertEqual(en.cover(194,160),"194 entries    ·    160 days")
        XCTAssertEqual(en.days(2),"2 days")
        XCTAssertEqual(en.times(1),"1 time")
        XCTAssertEqual(en.times(26),"26 times")
        XCTAssertEqual(en.longest(1),"Longest · 1 character")
        XCTAssertEqual(en.longest(28),"Longest · 28 characters")
        XCTAssertEqual(en.total(4551),"4,551 characters in all")
        XCTAssertEqual(zh.total(4551),"\u{5168}\u{5E74}\u{5199}\u{4E86} 4,551 \u{5B57}")
        XCTAssertEqual(zh.date(1,2),"1 \u{6708} 2 \u{65E5}")
        XCTAssertEqual(zh.time(2,20),"02:20")
        XCTAssertEqual(zh.weekday(0,axis:true),"\u{4E00}")
        XCTAssertEqual(en.weekday(0),"Mon")
        XCTAssertEqual(en.weekday(6,full:true),"Sunday")
        for (one,many) in [(AnnualCopy.Key.entriesOne,AnnualCopy.Key.entries),(.daysOne,.days),(.timesOne,.times),
                           (.annualOne,.annual),(.longestOne,.longest),(.cityOne,.city),(.seeAllOne,.seeAll),(.photoTotalOne,.photoTotal)] {
            for n in [0,1,2,10001] {
                let result = en.count(n,one,many)
                XCTAssertEqual(result,en(n==1 ? one : many,en.number(n)))
                XCTAssertTrue(result.contains(en.number(n)))
            }
        }
        for key in AnnualCopy.Key.allCases {
            for formatter in [en,zh] {
                let rendered=formatter(key,"29","1","3")
                XCTAssertFalse(rendered.contains("%"),key.rawValue)
                XCTAssertNotEqual(rendered,key.rawValue)
            }
        }
    }

    func testEnglishRegionsAndCivilComponents() throws {
        let us = try make("en","US"), gb = try make("en","GB")
        XCTAssertEqual(us.stamp(2,29),"02.29")
        XCTAssertEqual(gb.stamp(2,29),"29.02")
        XCTAssertEqual(us.date(2,29),"Feb 29")
        XCTAssertEqual(gb.date(2,29),"29 Feb")
        XCTAssertTrue(gb.detail(year:2024,month:2,day:29,time:gb.time(23,59)).contains("29 Feb 2024"))
        XCTAssertTrue(us.detail(year:2027,month:1,day:1,time:us.time(0,1)).contains("Jan 1, 2027"))
        XCTAssertTrue(us.time(2,20).contains("2:20"))
        XCTAssertEqual(us.time(24),us.time(0))
        XCTAssertTrue(us.interval(23,1).hasSuffix("1 entry"))
        XCTAssertTrue(us.interval(8,138).hasSuffix("138 entries"))
        XCTAssertEqual(us(.wordAX,"Feb 29","08:00","100% %@"),"Feb 29, 08:00, 100% %@")
    }

    func testBeijingMidnightAndSeparateDeviceCalendar() throws {
        let beijing=BearyBeijingDay.calendar(timeZone:try XCTUnwrap(TimeZone(identifier:"Asia/Shanghai")))
        let west=BearyBeijingDay.calendar(timeZone:try XCTUnwrap(TimeZone(identifier:"America/Los_Angeles")))
        let formatter=ISO8601DateFormatter()
        let before=try XCTUnwrap(formatter.date(from:"2026-12-31T15:59:00Z"))
        let after=try XCTUnwrap(formatter.date(from:"2026-12-31T16:01:00Z"))
        XCTAssertEqual(after.timeIntervalSince(before),120)
        XCTAssertEqual(beijing.component(.year,from:before),2026)
        XCTAssertEqual(beijing.component(.year,from:after),2027)
        XCTAssertEqual(west.component(.year,from:after),2026)
        for instant in [before,after] {
            for outer in [beijing,west] {
                let entrance=AnnualReportFillLogic.seasonalEntrance(now:instant,calendar:outer,isOwn:true) { $0==2026 ? 194 : 0 }
                XCTAssertEqual(entrance?.year,2026)
                XCTAssertEqual(entrance?.count,194)
                for device in [beijing,west] {
                    XCTAssertEqual(AnnualReportFillLogic.seasonYear(now:instant,calendar:device),entrance?.year)
                }
                XCTAssertNil(AnnualReportFillLogic.seasonalEntrance(now:instant,calendar:outer,isOwn:false) { _ in 194 })
                XCTAssertNil(AnnualReportFillLogic.seasonalEntrance(now:instant,calendar:outer,isOwn:true) { _ in 0 })
            }
        }
        let feb=try XCTUnwrap(formatter.date(from:"2027-01-31T16:01:00Z"))
        XCTAssertNil(AnnualReportFillLogic.seasonYear(now:feb,calendar:beijing))
        XCTAssertEqual(AnnualReportFillLogic.seasonYear(now:feb,calendar:west),2026)
    }
    func testVisibleCivilYearAndFutureCutoffUseExistingPredicates() throws {
        let at = try XCTUnwrap(ISO8601DateFormatter().date(from:"2026-12-31T16:01:00Z"))
        let ms = Int(at.timeIntervalSince1970*1000)
        func row(_ id:String,_ offset:Int,_ zone:String) -> Entry {
            var e=Entry(); e.id=id; e.isMine=true; e.createdAt=ms+offset; e.tzName=zone
            return e
        }
        let west=row("west",0,"America/Los_Angeles")
        let east=row("east",0,"Asia/Shanghai")
        var locked=west;locked.id="locked";locked.faceLocked=1
        var hidden=west;hidden.id="hidden";hidden.archived=1
        let future=row("future",1,"UTC")
        let rows=BearyReviewCutoff.entries([west,east,locked,hidden,future],now:at)
        XCTAssertEqual(rows.count,4)
        XCTAssertTrue(locked.isCountable)
        XCTAssertFalse(locked.isContentExposable)
        XCTAssertFalse(hidden.isCountable)
        let visible=rows.filter { $0.isContentExposable && $0.isCountable }
        XCTAssertEqual(visible.compactMap(\.id),["west","east"])
        XCTAssertEqual(visible.map { $0.diaryCalendar.component(.year,from:at) },[2026,2027])
        let days=[west.diaryCalendar.startOfDay(for:at):2]
        let run=try XCTUnwrap(AnnualReportFillLogic.longestRun(dayCounts:days,calendar:west.diaryCalendar))
        XCTAssertEqual(run.entries,2)
        XCTAssertEqual(run.length,1)
    }
}
