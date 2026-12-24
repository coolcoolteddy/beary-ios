#!/usr/bin/env python3
"""Watch date projection uses only current diary date authority; no devices."""
from pathlib import Path
root = Path(__file__).resolve().parents[1] / "ios/App/App"
bridge = (root / "BearyWatchBridge.swift").read_text()
day = (root / "BearyBeijingDay.swift").read_text()
phone = (root / "BearyNativeText.swift").read_text()
snapshot = bridge.split("private func buildSnapshot()", 1)[1].split("private static func currentPrivacy", 1)[0]
assert "publishAt" not in snapshot and "entry.createdAt" in snapshot
assert "guard let ms = entry.createdAt else { return nil }" in snapshot
assert "entry.diaryCalendar" in snapshot and "entry.diaryTimeZone" in snapshot
assert "BearyProfilePersonalLogic.thisDayInHistory(entries: visible" in snapshot
assert "BearyBeijingDay.weekDayKeys(" in snapshot and "BearyBeijingDay.localeFirstWeekday" in snapshot
assert "entry.isCountable" in snapshot and "entry.isContentExposable" not in snapshot.replace("entries.filter { $0.isContentExposable }", "")
assert "entries.filter { $0.isContentExposable }" in snapshot
assert "weekKeys.contains(key)" in snapshot and "(0..<7)" in day
assert "BearyBeijingDay.localizedFormatter(" in phone and "BearyBeijingDay.localizedFormatter(" in snapshot
assert "BearyAppLanguage.didChangeNotification" in bridge
assert "lastAckDraftId: lastAckDraftId, lastDeletedDraftId: lastDeletedDraftId" in snapshot
print("watch date projection contract passed")
