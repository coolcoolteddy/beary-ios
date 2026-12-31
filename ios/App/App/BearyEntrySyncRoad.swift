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
        #if DEBUG
        if let roads = testRoads {
            roads.resolved()
            return chooseRoad(accountId:accountId, cloud: roads.cloud, lan: roads.lan, peer: roads.peer,
                              pairing: roads.pairing, preferLAN: preferLAN)
        }
        #endif
        let iCloudTransport = BearySyncRouter.iCloudTransport(for: accountId)
        let lanTransport = BearySyncRouter.lanTransport(for: accountId)
        return chooseRoad(accountId:accountId, cloud: iCloudTransport, lan: lanTransport, peer: lanTransport?.connectedPeerDeviceId,
                          pairing: .shared, preferLAN: preferLAN)
    }

    private func chooseRoad(accountId:Int, cloud iCloudTransport: BearySyncTransport?, lan lanTransport: BearySyncTransport?,
                            peer: @autoclosure () -> String?, pairing: @autoclosure () -> BearyLANPairingManager, preferLAN: Bool)
        -> (kind: BearySyncTransportKind, transport: BearySyncTransport?) {
        let iCloudAvailable = iCloudTransport?.isAvailable ?? false
        // LAN 路须同时满足“对端已连”与“首轮同步已确认”：两个条件合成
        // 一个 bool 传给 selectTransportKind 的两处入参（纯函数的两处
        // 入参在单测里是独立的，生产里 LAN 的两项须同时成立）。
        let lanReady: Bool = {
            guard let lan = lanTransport, lan.isAvailable,
                  let peerId = peer() else { return false }
            return pairing().isFirstSyncConfirmed(peerDeviceId: peerId)
        }()
        // DAV remains an explicitly initiated settings operation until native/NAS validation.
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
    func identityMatches(_ identity: BearySyncTaskIdentity, kind: BearySyncTransportKind,
                         transport: BearySyncTransport? = nil) -> Bool {
        let expectedEpoch = BearySyncRouter.epoch(for: kind)
        return identity.epoch == expectedEpoch && (transport?.isLifecycleActive ?? true)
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
                    resolved.entries = BearyWebDAVIdMap.resolvedEntries(resolved.entries ?? [], accountId: run.accountId)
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
                    resolved.items = BearyWebDAVIdMap.resolvedTrashItems(resolved.items, accountId: run.accountId)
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
    /// 本地路（无 transport）不回退 Beary 服务器（本地化第四批）：
    /// 发布已本地落盘，单篇回补直接读本地桶；本地也没有就本地失败
    /// （补拉待办触顶后保留并暂停自动重试），不向服务器发请求。
    struct RefetchRoad {
        let transport: BearySyncTransport?
        let dedicatedLAN: Bool
        let identity: BearyTransportCommitIdentity?
        let connection: BearyLANConnection?
        let peer: String?

        init(accountId: Int, transport: BearySyncTransport?, dedicatedLAN: Bool = false) {
            self.transport = transport
            self.dedicatedLAN = dedicatedLAN
            identity = transport.map { BearyTransportCommitIdentity(accountId: accountId, transport: $0) }
            if let lan = transport as? BearyLANSync {
                lan.lock.lock()
                connection = lan.currentConnection
                peer = lan.currentPeer?.peerDeviceId
                lan.lock.unlock()
            } else {
                connection = nil
                peer = nil
            }
        }

        // A peer-only placeholder cannot be confirmed by a local echo or cloud fallback.
        static func permitsPending(_ original: Entry, kind: BearySyncTransportKind) -> Bool {
            // No historical road is encoded in a pending row. Offline fallback
            // is evidence only for an explicitly device-only primary.
            let peerOnly = BearyLANIdMap.isLanId(original.id)
            if kind == .local { return original.isDeviceOnly && !peerOnly }
            if original.isDeviceOnly { return false }
            if peerOnly { return kind == .lan }
            return kind == .lan || kind == .iCloud
        }

        func current() -> Bool {
            guard let transport else { return identity == nil }
            guard transport.isAvailable, identity?.isCurrent(transport: transport) == true else { return false }
            return withSameConnection { true }
        }

        func withSameConnection(_ body: () -> Bool) -> Bool {
            guard let lan = transport as? BearyLANSync else { return body() }
            guard let connection, let peer, lan.lock.try() else { return false }
            defer { lan.lock.unlock() }
            guard lan.currentConnection === connection, lan.currentPeer?.peerDeviceId == peer else { return false }
            return body()
        }
    }

    func refetchRoad(id: String, accountId: Int) -> RefetchRoad {
        if BearyLANIdMap.isLanId(id),
           let lan = testTransportOverride ?? BearySyncRouter.lanTransport(for: accountId),
           lan.isAvailable {
            return RefetchRoad(accountId: accountId, transport: lan, dedicatedLAN: true)
        }
        return RefetchRoad(accountId: accountId, transport: resolveRoad(accountId: accountId).transport)
    }

    func fetchEntryOnRoad(id: String, accountId: Int, road: RefetchRoad,
                          completion: @escaping (Result<Entry, APIError>) -> Void) {
        if let transport = road.transport {
            if road.dedicatedLAN {
                transport.fetchEntry(id: id) { result in
                    completion(result.map { BearyLANIdMap.resolvedEntry($0, accountId: accountId) })
                }
                return
            }
            transport.fetchEntry(id: id) { result in
                completion(result.map {
                    BearyWebDAVIdMap.resolvedEntry(BearyLANIdMap.resolvedEntry($0, accountId: accountId), accountId: accountId)
                })
            }
        } else {
            // 本地路：后台读本地桶按 id 取篇（发布已落盘，命中即成功；
            // 未命中本地失败，不回退服务器）。
            DispatchQueue.global(qos: .userInitiated).async {
                let bucketHit = BearyEntrySyncStore.loadReadableEntries(
                    accountId: accountId, byIds: [id])?.first
                let localHit = BearyEntrySyncStore.loadReadableEntries(
                    accountId: SessionManager.localAccountId, byIds: [id])?.first
                // 两桶同 id 取 updatedAt 较大者，不按桶优先级短路拿旧版。
                let found = [bucketHit, localHit].compactMap { $0 }
                    .max { ($0.updatedAt ?? 0) < ($1.updatedAt ?? 0) }
                if let found {
                    completion(.success(found))
                } else {
                    completion(.failure(.network(NSError(
                        domain: "BearyEntrySync", code: 0,
                        userInfo: [NSLocalizedDescriptionKey: "entry not in local store on local road"]))))
                }
            }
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
