#!/usr/bin/env python3
"""Source wiring and bounded date proof; no notification or real diary data."""
from pathlib import Path
base = Path(__file__).resolve().parents[1] / 'ios/App'
scheduler = (base/'App/BearyLocalNotifications.swift').read_text()
chrome = (base/'App/BearyChromeTopBar.swift').read_text()
helper = (base/'App/BearyDailyReminderProjection.swift').read_text()
project = (base/'App.xcodeproj/project.pbxproj').read_text()
assert 'let localCalendar = Calendar.current' in scheduler
assert 'BearyDailyReminderProjection.writtenDayKey($0, calendar: localCalendar)' in scheduler
assert 'BearyDailyReminderProjection.dayKey(dayDate, calendar: localCalendar)' in scheduler
assert 'guard !entry.isArchived, !entry.isSample, let createdAt = entry.createdAt' in helper
assert 'isFaceLocked' not in helper
assert '[0, -1, 1, -2, 2]' in helper
assert 'decodeArrayForCompleteExport' in helper and 'Data(contentsOf: url)' in helper
assert 'case .unreadable: return false' in helper
assert 'backupDir' not in helper and 'quarantineBadItems' not in helper and 'writeAtomically' not in helper
route = chrome.split('private func openDailyReminder(',1)[1].split('/// 那年今日通知落点',1)[0]
assert 'let calendar = Calendar.current' in route
assert 'readPrimaryDay(at:' in route and 'dayFileURL(accountId: owner.accountId, dayKey: key)' in route
assert 'loadAllEntries' not in route and 'loadDay(' not in route
assert route.index('pendingDeepLinkRoutes.reserve(owner: owner)') < route.index('DispatchQueue.global(qos: .userInitiated).async') < route.index('readPrimaryDay(at:') < route.index('DispatchQueue.main.async {')
assert 'rootViewController === self' in route
assert 'let resolution = pendingDeepLinkRoutes.resolve(ticket, owner: owner, route: route, dayProof: proof)' in route
assert 'guard resolution != .ignored else { return }' in route
assert route.index('pendingDeepLinkRoutes.resolve') < route.index('guard resolution != .ignored else { return }')
assert 'flushPendingDeepLink()' in route.split('guard resolution != .ignored else { return }', 1)[1]
assert 'positive ? .timeline : .editor' in route
assert route.count('BearyDailyReminderProjection.routeProofTimeout') == 1
assert 'finishDailyReminder(ticket, written: false, capturedDay: capturedDay)' in route
assert 'finishDailyReminder(ticket, written: written, capturedDay: capturedDay)' in route
assert 'let tapEpoch = SessionManager.shared.currentAuthEpoch' in scheduler
assert 'guard owner.accountId == accountId, owner.authEpoch == tapEpoch else { return }' in scheduler
assert 'expectedReminderOwner: owner' in scheduler
flush = chrome.split('func flushPendingDeepLink()',1)[1].split('/// 第 25 轮 60',1)[0]
assert '!pendingDeepLinkRoutes.firstIsPending' in flush
assert 'openRouteWhenReady(route, fromQueue: true)' in flush
assert 'pendingDeepLinkRetryScheduled = true' in flush and 'pendingDeepLinkRetryScheduled = false' in flush
assert 'private let capacity = 5' in helper and 'items[index] = .ready(route, ticket.owner, dayProof)' in helper
assert '.discardedStale : .ignored' in helper
assert 'popReady(owner: owner, today: today)' in flush
assert 'proof.scope == today else { return proof.fallback }' in helper
assert 'ticket.owner == owner' in helper and 'items.removeFirst()' in helper
assert project.count('BearyDailyReminderProjection.swift in Sources') == 4
print('daily reminder projection source contract passed')
