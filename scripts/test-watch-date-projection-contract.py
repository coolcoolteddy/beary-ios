#!/usr/bin/env python3
"""Watch date projection uses only current diary date authority; no devices."""
from pathlib import Path
root = Path(__file__).resolve().parents[1] / "ios/App/App"
bridge = (root / "BearyWatchBridge.swift").read_text()
day = (root / "BearyBeijingDay.swift").read_text()
phone = (root / "BearyNativeText.swift").read_text()
models = (root / "BearyAPIModels.swift").read_text()
store = (root / "BearyEntrySyncStore.swift").read_text()
shared = (root.parent / "BearyWatch" / "BearyWatchShared.swift").read_text()
snapshot = bridge.split("private func buildSnapshot(", 1)[1].split("private static func currentPrivacy", 1)[0]
assert "publishAt" not in snapshot and "entry.createdAt" in snapshot
assert "guard let ms = entry.createdAt else { return nil }" in snapshot
assert "entry.diaryCalendar" in snapshot and "entry.diaryTimeZone" in snapshot
assert "BearyProfilePersonalLogic.thisDayInHistory(entries: visible" in snapshot
assert "BearyBeijingDay.weekDayKeys(" in snapshot and "BearyBeijingDay.localeFirstWeekday" in snapshot
watch_count = models.split("static func watchWeekCount(", 1)[1].split("///", 1)[0]
assert "entry.isCountable" in watch_count and "entry.isWatchSummaryEligible" in watch_count
assert "Entry.watchWeekCount(in: visible, dayKeys: weekKeys)" in snapshot
assert "var isCountable: Bool { !isArchived && !isPlaceholder && !isSample }" in models
assert "var isWatchSummaryEligible: Bool { isContentExposable && isSyncable }" in models
assert "var isSyncable: Bool { !isDeviceOnly }" in models
eligible = bridge.split("private static func eligibleEntries(", 1)[1].split("func start()", 1)[0]
assert "strictPeopleProjectionEntries" in eligible
assert "strictPeopleTrashIds" in eligible and "strictPeopleBlockedIds" in eligible
assert "Entry.watchSummaryEntries(in: primary, blockedIds: trash.union(tombstones))" in eligible
assert "loadStrictLocalCompletionMarker(accountId: accountId)" in eligible
assert "marker.accountId == accountId" not in eligible
marker = store.split("static func strictLocalCompletionMarker(", 1)[1].split("static func loadStrictLocalCompletionMarker(", 1)[0]
assert "marker.accountId == localBucketAccountId" in marker
assert "!BearyStoreSchema.isNewerThanSupported(data)" in marker
marker_load = store.split("static func loadStrictLocalCompletionMarker(", 1)[1].split("///", 1)[0]
assert "completionMarkerURL(accountId: accountId)" in marker_load
assert "strictLocalCompletionMarker(from: bytes)" in marker_load
assert "legacyAccountDir(accountId: localBucketAccountId)" in store
assert "accountId: localBucketAccountId" in store.split("static func writeCompletion(", 1)[1].split("///", 1)[0]
assert "marker.entryCount" in eligible and "currentSnapshotSource() == source" in eligible
assert "loadAllEntries" not in bridge and "loadDay(" not in bridge
source = bridge.split("private static func currentSnapshotSource()", 1)[1].split("private static func eligibleEntries", 1)[0]
owner = bridge.split("private static func currentWatchOwner()", 1)[1].split("private func refreshDraftSession()", 1)[0]
for field in ("currentSessionGeneration", "currentAuthEpoch", "currentUser?.id"):
    assert field in owner
for field in ("archiveRevision", "currentWriteSequence", "currentPeopleExposureRevision"):
    assert field in source
assert source.count("BearyPeoplePublicationFence.shared.current()") == 2
assert "currentWatchOwner() == owner" in source
assert "BearyWatchSnapshotOwner.resolve(userId: userId," in owner
assert "isConfirmedLocalGuest: userId == nil && session.isConfirmedLocalGuest" in owner
assert "guard let owner = currentWatchOwner()" in source
assert "userId == nil, isConfirmedLocalGuest" in shared
assert "if let userId, userId > 0" in shared
assert "static let snapshotVersion = 2" in shared
refresh = bridge.split("private func performRefresh()", 1)[1].split("private func buildSnapshot(", 1)[0]
assert "self.buildSnapshot(visible: visible, privacy: privacy)" in refresh
assert "self.buildSnapshot(visible: [], privacy: .redacted)" in refresh
assert "latestSource == source ? latestPrivacy : .redacted" in refresh
assert refresh.index("latestSource = Self.currentSnapshotSource()") < refresh.index("updateApplicationContext")
for name in (".bearyUserDidChange", ".bearyLocalDataDidClear", ".bearyPeoplePrivacySourcesDidChange"):
    assert name in bridge
withdraw = bridge.split("private func withdrawAndRefresh()", 1)[1].split("private func performRefresh()", 1)[0]
assert "buildSnapshot(visible: [], privacy: .redacted)" in withdraw
assert withdraw.index("updateApplicationContext") < withdraw.index("self.refresh(immediate: true)")
assert "sorted = visible.compactMap" in snapshot and "wroteToday: sorted.contains" in snapshot
assert "sorted.prefix(BearyWatchShared.maxItems)" in snapshot
assert "let history = BearyProfilePersonalLogic.thisDayInHistory(entries: visible" in snapshot
assert "dayKeys.contains(key)" in watch_count and "(0..<7)" in day
assert "BearyBeijingDay.localizedFormatter(" in phone and "BearyBeijingDay.localizedFormatter(" in snapshot
assert "BearyAppLanguage.didChangeNotification" in bridge
assert "lastAckDraftId: lastAckDraftId, lastDeletedDraftId: lastDeletedDraftId" in snapshot
print("watch date projection contract passed")
