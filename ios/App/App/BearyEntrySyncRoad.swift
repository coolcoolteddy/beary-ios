import BackgroundTasks
import Foundation
import UIKit

// O-2 拆分：LAN 选路与取数（自 BearyEntrySync.swift 纯搬移，零行为变化）

extension BearyEntrySync {

    func roadKind(for accountId: Int) -> BearySyncTransportKind {
        roadKindLock.lock()
        defer { roadKindLock.unlock() }
        return roadKindByAccount[accountId] ?? .local
    }

    // MARK: - LAN routing helpers (piece 2)

    /// Resolves the road for one round (kick) or one single-entry fetch.
    /// Test override wins; otherwise BearySyncRouter.selectTransportKind
    /// 定路：iCloud（1.0 默认路）> LAN（须配对对端已连且首轮同步已确认）
    /// > 本地路。.cloud 永不返回（服务器同步已停）。
    func resolveRoad(accountId: Int, preferLAN: Bool = false) -> (kind: BearySyncTransportKind, transport: BearySyncTransport?) {
        if let override = testTransportOverride {
            return (override.transportKind, override)
        }
        let iCloudTransport = BearySyncRouter.iCloudTransport(for: accountId)
        let iCloudAvailable = iCloudTransport?.isAvailable ?? false
        let lanTransport = BearySyncRouter.lanTransport(for: accountId)
        // LAN 路须同时满足“对端已连”与“首轮同步已确认”：两个条件合成
        // 一个 bool 传给 selectTransportKind 的两处入参（纯函数的两处
        // 入参在单测里是独立的，生产里 LAN 的两项须同时成立）。
        let lanReady: Bool = {
            guard let lan = lanTransport, lan.isAvailable,
                  let peerId = lan.connectedPeerDeviceId else { return false }
            return BearyLANPairingManager.shared.isFirstSyncConfirmed(peerDeviceId: peerId)
        }()
        let kind = BearySyncRouter.selectTransportKind(
            iCloudAvailable: iCloudAvailable,
            lanAvailable: lanReady,
            firstSyncConfirmed: lanReady,
            preferLAN: preferLAN)
        switch kind {
        case .iCloud: return (.iCloud, iCloudTransport)
        case .lan: return (.lan, lanTransport)
        default: return (.local, nil)
        }
    }

    /// Run-identity check for fetch/finish guards. Each road compares
    /// against its own epoch (LAN -> lanEpoch, iCloud -> iCloudEpoch,
    /// cloud -> authEpoch) — one road's logout must never kill another
    /// road's round.
    func identityMatches(_ identity: BearySyncTaskIdentity, kind: BearySyncTransportKind) -> Bool {
        let expectedEpoch = BearySyncRouter.epoch(for: kind)
        return identity.epoch == expectedEpoch
    }

    /// One diary page on the run's road. A transport road calls the
    /// same-shaped transport method and rewrites already-reconciled lan ids
    /// before the caller merges (so a peer's stale lan copy merges onto the
    /// cloud id). No transport means the local road: fail closed, never
    /// fall back to BearyAPI (server sync is out; the local road sends no
    /// server request). Rounds on the local road never reach here (see
    /// kickIfNeeded) — this is the guard, not a path.
    func fetchDiaryPageEntries(run: DiarySyncRun, completion: @escaping (Result<EntryList, APIError>) -> Void) {
        if let transport = run.transport {
            transport.fetchEntries(scope: .timeline, limit: BearySyncTransportDefaults.pageLimit, before: run.before, beforeId: run.beforeId) { result in
                completion(result.map { list in
                    var resolved = list
                    resolved.entries = BearyLANIdMap.resolvedEntries(list.entries ?? [], accountId: run.accountId)
                    return resolved
                })
            }
        } else {
            completion(.failure(.network(NSError(domain: "BearyEntrySync", code: 0,
                                                 userInfo: [NSLocalizedDescriptionKey: "no transport for local road"]))))
        }
    }

    /// One trash page on the run's road (same split as the diary page).
    func fetchTrashPageEntries(run: TrashSyncRun, completion: @escaping (Result<TrashPage, APIError>) -> Void) {
        if let transport = run.transport {
            transport.fetchTrash(before: run.before, beforeId: run.beforeId) { result in
                completion(result.map { page in
                    var resolved = page
                    resolved.items = BearyLANIdMap.resolvedTrashItems(page.items, accountId: run.accountId)
                    return resolved
                })
            }
        } else {
            completion(.failure(.network(NSError(domain: "BearyEntrySync", code: 0,
                                                 userInfo: [NSLocalizedDescriptionKey: "no transport for local road"]))))
        }
    }

    /// Single-entry fetch on the current road (no run involved: the road is
    /// resolved per call). A lan id only exists on the peer, so it goes LAN
    /// whenever a transport exists for the account — even when the
    /// round-level gate would pick cloud (this is a single read of an entry
    /// the peer already holds, not a full sync). Other ids resolve the road
    /// normally; a LAN fetch failure falls through to the pending-refetch
    /// queue exactly like a cloud failure.
    /// 注意：下面 BearyAPI.shared 的回补是刻意保留的，不在本地路守卫之列——
    /// 它是发布后单篇补拉（upsertPublished）：云端路发布的篇靠它把 store
    /// 副本落盘；拦掉它，云端路发布的篇永不到本地 store（时间线仍能从服务
    /// 端直读，但离线 store 副本就丢了）。本地路守卫只管两条同步腿的页拉
    /// 取（见 fetchDiaryPageEntries／fetchTrashPageEntries），不管这条
    /// 发布补拉路。
    func fetchEntryOnRoad(id: String, accountId: Int, completion: @escaping (Result<Entry, APIError>) -> Void) {
        if BearyLANIdMap.isLanId(id),
           let lan = testTransportOverride ?? BearySyncRouter.lanTransport(for: accountId),
           lan.isAvailable {
            lan.fetchEntry(id: id) { result in
                completion(result.map { BearyLANIdMap.resolvedEntry($0, accountId: accountId) })
            }
            return
        }
        let road = resolveRoad(accountId: accountId)
        if let transport = road.transport {
            transport.fetchEntry(id: id) { result in
                completion(result.map { BearyLANIdMap.resolvedEntry($0, accountId: accountId) })
            }
        } else {
            BearyAPI.shared.fetchEntry(id: id, completion: completion)
        }
    }

    /// Re-inserts LAN-only entries a cloud finish dropped from the day
    /// files. Skips any entry whose lan id already maps to a cloud id that
    /// the round fetched (stale lan copy — the cloud copy is the one to
    /// keep), and skips any entry whose cloud id is already on disk. The
    /// insert goes through saveDay, so the completion marker count moves
    /// with the day count and stays consistent.
    /// Only called on the sync queue, after the finish (success or fail).
    func reinsertPreservedLanEntries(_ preserved: [Entry], accountId: Int, fetchedIds: Set<String>) {
        var byDay: [String: [Entry]] = [:]
        for entry in preserved {
            guard let id = entry.id, BearyLANIdMap.isLanId(id),
                  let createdAt = entry.createdAt,
                  let dayKey = BearyBeijingDay.dayKey(ofMs: createdAt, tzName: entry.tzName) else {
                continue
            }
            // A lan id that already reconciled to a cloud id the round
            // fetched is a stale copy: the cloud copy is the one to keep.
            if let cloudId = BearyLANIdMap.cloudId(forLanId: id, accountId: accountId),
               fetchedIds.contains(cloudId) {
                continue
            }
            byDay[dayKey, default: []].append(entry)
        }
        for (dayKey, entries) in byDay {
            guard var dayEntries = BearyEntrySyncStore.loadDay(accountId: accountId, dayKey: dayKey) else { continue }
            let existingIds = Set(dayEntries.compactMap { $0.id })
            for entry in entries where entry.id.map({ !existingIds.contains($0) }) == true {
                dayEntries.append(entry)
            }
            dayEntries.sort { (a, b) in
                if a.createdAt != b.createdAt { return (a.createdAt ?? 0) > (b.createdAt ?? 0) }
                return (a.id ?? "") > (b.id ?? "")
            }
            _ = BearyEntrySyncStore.saveDay(accountId: accountId, dayKey: dayKey, entries: dayEntries)
        }
    }

    /// Re-inserts LAN-only trash items a cloud finish dropped from the
    /// trash bucket (same rules as the diary leg: a stale lan copy whose
    /// cloud id was fetched is not revived).
    /// Only called on the sync queue, after the finish (success or fail).
    func reinsertPreservedLanTrashItems(_ preserved: [TrashItem], accountId: Int, fetchedIds: Set<String>) {
        guard var items = BearyTrashSyncStore.loadAll(accountId: accountId) else { return }
        let existingIds = Set(items.map { $0.id })
        var changed = false
        for item in preserved {
            if let cloudId = BearyLANIdMap.cloudId(forLanId: item.id, accountId: accountId),
               fetchedIds.contains(cloudId) {
                continue
            }
            guard !existingIds.contains(item.id) else { continue }
            items.append(item)
            changed = true
        }
        if changed {
            _ = BearyTrashSyncStore.saveAll(accountId: accountId, items: items)
        }
    }
}
