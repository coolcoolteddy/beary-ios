#!/usr/bin/env python3
"""Run the shipping 30-morning selection against the profile's original daily lookup.
Requires swiftc. Synthetic data only; no disk store, system scheduling or Apple SDK.
"""
from pathlib import Path
import subprocess
import tempfile

app = Path(__file__).resolve().parents[1] / "ios/App/App"
notifications = (app / "BearyLocalNotifications.swift").read_text()
models = (app / "BearyAPIModels.swift").read_text().split("struct Entry: Codable {", 1)[1]
profile = (app / "BearyProfilePersonalModules.swift").read_text()


def between(source, start, end):
    left = source.index(start)
    return source[left:source.index(end, left)]


fields = ["var id:", "var createdAt:", "var tzName:", "var diaryCalendar:",
          "var archived:", "var isArchived:", "var faceLocked:", "var isFaceLocked:",
          "static let sampleEntryIds:", "var isSample:", "var isPlaceholder:",
          "var isContentVisible:", "var isContentExposable:", "var placeholder:"]
source = (app / "BearyBeijingDay.swift").read_text() + """
enum BearyDevPreviewState { static let fakeDay: (year: Int, month: Int, day: Int)? = nil }
struct Entry {
"""
for field in fields:
    source += next(line for line in models.splitlines() if line.strip().startswith(field)) + "\n"
source += """
}
enum BearyProfilePersonalLogic {
""" + between(profile, "    struct ThisDayHistory {", "    // MARK: - 记忆回访") + """
}
enum Probe {
    enum Kind: String { case pastDay }
""" + between(notifications, "    private struct DesiredRequest {", "    /// 第 25 轮 60：通知点按落点")
source += between(notifications, "    private static func nextOccurrence(", "    private static func dateOf(")
for name in ["pastDayIdentifier", "morningHour"]:
    source += next(line for line in notifications.splitlines()
                   if line.strip().startswith(f"private static let {name} =")) + "\n"
source += """
    static func check(_ entries: [Entry], now: Date, localCalendar: Calendar, on: Bool = true) {
        let enabled: [Kind: Bool] = [.pastDay: on]
        let accountId = -1
        var desired: [DesiredRequest] = []
""" + between(notifications, "        if enabled[.pastDay] == true {", "        // 3. 回收站到期提醒") + """
        let first = nextOccurrence(hour: morningHour, after: now, calendar: localCalendar)
        let visible = entries.filter { $0.isContentVisible && !$0.isSample && !$0.isPlaceholder }
        let expected = (0..<30).compactMap { offset -> Date? in
            guard on, let day = localCalendar.date(byAdding: .day, value: offset, to: first),
                  BearyProfilePersonalLogic.thisDayInHistory(entries: visible, today: day,
                                                            calendar: localCalendar) != nil else { return nil }
            return day
        }
        precondition(desired.map { $0.fireDate } == expected)
        for request in desired {
            let key = BearyBeijingDay.dayKey(for: request.fireDate, calendar: localCalendar)!
            precondition(request.identifier == pastDayIdentifier + "-" + key)
            precondition(request.userInfo["dayKey"] as? String == key)
            precondition(request.userInfo["accountId"] as? Int == accountId)
            precondition(request.body == NSLocalizedString("local_notifications.past_day.body", comment: ""))
        }
    }
}
let cal = BearyBeijingDay.calendar(tzName: "America/New_York")
func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 8) -> Date {
    cal.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
}
func row(_ date: Date, zone: String? = "America/New_York") -> Entry {
    Entry(id: "fixture", createdAt: Int(date.timeIntervalSince1970) * 1000, tzName: zone)
}
let now = date(2027, 2, 20)
var hidden = (21...24).map { row(date(2024, 2, $0)) }
hidden[0].faceLocked = 1
hidden[1].archived = 1
hidden[2].placeholder = true
hidden[3].id = "sample-1"
Probe.check(hidden, now: now, localCalendar: cal)
let entries = hidden + [row(date(2024, 2, 29)), row(date(2024, 2, 20)),
                        row(date(2024, 3, 1, 23), zone: "Pacific/Kiritimati"),
                        row(date(2024, 3, 4, 23), zone: nil), row(date(2027, 1, 1)),
                        row(date(2027, 12, 31)), row(date(2027, 2, 20)), Entry()]
for start in [now, date(2027, 2, 20, 9), date(2028, 2, 18), date(2027, 12, 22)] {
    Probe.check(entries, now: start, localCalendar: cal)
}
Probe.check(entries, now: now, localCalendar: cal, on: false)
print("past-day projection matches per-morning lookup")
"""
with tempfile.TemporaryDirectory() as directory:
    main = Path(directory) / "main.swift"
    binary = Path(directory) / "check"
    main.write_text(source)
    subprocess.run(["swiftc", "-O", "-module-cache-path", directory, str(main), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
