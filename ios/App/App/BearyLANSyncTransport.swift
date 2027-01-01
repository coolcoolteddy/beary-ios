import CryptoKit
import Foundation
import Network
import Security
import UIKit

// O-2 拆分：BearySyncTransport 协议实现（自 BearyLANSync.swift 纯搬移，零行为变化）

// MARK: - BearySyncTransport 协议实现

extension BearyLANSync {

    /// Closes the current peer connection, if any (unpair revocation: the
    /// revoked peer must not keep a live socket).
    func disconnectCurrentPeer() {
        Self.queue.async { [weak self] in
            self?.closeCurrentConnection(reason: "peer unpaired")
        }
    }

    func fetchEntries(
        scope: BearyAPI.Scope, limit: Int, before: Int?, beforeId: String?,
        since: Int?, sinceId: String?, vis: String?, forceRefresh: Bool,
        completion: @escaping (Result<EntryList, APIError>) -> Void
    ) {
        // LAN serves the local store: the cloud-only knobs (since/vis/
        // forceRefresh) have no LAN meaning and are ignored here; the sync
        // loop pages with before/beforeId exactly as against the cloud.
        // 推前先拉墓碑（2026-12-20 严重2）：首拉前先全集
        // 交换 purge 墓碑并删本地副本，离线编辑遇墓碑不推
        // 回；交换失败整轮失败，不带病拉取。旧对端不认
        // 旧对端不认 syncPurges（unknown-op）时不堵日记
        // 同步：本机墓碑过滤照常拦复活，对端升级后全集
        // 交换自然恢复（混版本期不能整轮同步全挂）。
        if before == nil && beforeId == nil {
            let owner = BearyTransportCommitIdentity(accountId: accountId, transport: self)
            let peer = liveConnection()
            exchangePurgesFirst { [weak self] result in
                switch result {
                case .success: break
                case .failure(.http(400, let code)) where code == "unknown-op": break
                case .failure(let error):
                    completion(.failure(error))
                    return
                }
                guard let self, let peer, self.liveConnection() === peer, owner.isCurrent(transport: self) else {
                    completion(.failure(.network(URLError(.cancelled))))
                    return
                }
                self.fetchEntriesAfterPurgeExchange(
                    scope: scope, limit: limit, before: before,
                    beforeId: beforeId, completion: completion)
            }
            return
        }
        fetchEntriesAfterPurgeExchange(
            scope: scope, limit: limit, before: before,
            beforeId: beforeId, completion: completion)
    }

    private func fetchEntriesAfterPurgeExchange(
        scope: BearyAPI.Scope, limit: Int, before: Int?, beforeId: String?,
        completion: @escaping (Result<EntryList, APIError>) -> Void
    ) {
        var payload: [String: Any] = ["scope": scope.rawValue, "limit": limit]
        if let before { payload["before"] = before }
        if let beforeId { payload["beforeId"] = beforeId }
        let identity = BearyTransportCommitIdentity(accountId: accountId, transport: self)
        let session = SessionManager.shared.currentSessionGeneration
        let ticket = BearyLocalClearDurableState.captureLocalMutation()
        guard let bound = liveConnection(), identity.isCurrent(transport: self) else {
            completion(.failure(.network(URLError(.cancelled))))
            return
        }
        sendRequest(op: Self.opFetchEntries, expectedConnection: bound, payload: payload) { result in
            switch result {
            case .success(let reply):
                guard var list = reply.decodePayload(EntryList.self) else {
                    completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN fetchEntries reply does not decode")))))
                    return
                }
                guard self.liveConnection() === bound, identity.isCurrent(transport: self),
                      session == SessionManager.shared.currentSessionGeneration,
                      BearyLocalClearDurableState.acceptsLocalMutation(ticket) else {
                    completion(.failure(.network(URLError(.cancelled))))
                    return
                }
                do {
                    list.entries = try list.entries?.map {
                        try BearyEntrySyncStore.admittedReplica(
                            BearyEntrySyncStore.referenceOnlyLiveReplica($0), account: self.accountId)
                    }
                    completion(.success(list))
                } catch { completion(.failure(.network(error))) }
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    func fetchEntry(id: String, completion: @escaping (Result<Entry, APIError>) -> Void) {
        let identity = BearyTransportCommitIdentity(accountId: accountId, transport: self)
        let session = SessionManager.shared.currentSessionGeneration
        let ticket = BearyLocalClearDurableState.captureLocalMutation()
        guard let bound = liveConnection(), identity.isCurrent(transport: self) else {
            completion(.failure(.network(URLError(.cancelled))))
            return
        }
        sendRequest(op: Self.opFetchEntry, expectedConnection: bound, payload: ["id": id]) { result in
            switch result {
            case .success(let reply):
                guard var entry = reply.decodePayload(Entry.self) else {
                    completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN fetchEntry reply does not decode")))))
                    return
                }
                guard self.liveConnection() === bound, identity.isCurrent(transport: self),
                      session == SessionManager.shared.currentSessionGeneration,
                      BearyLocalClearDurableState.acceptsLocalMutation(ticket) else {
                    completion(.failure(.network(URLError(.cancelled))))
                    return
                }
                do {
                    guard entry.id == id else { throw URLError(.badServerResponse) }
                    entry = try BearyEntrySyncStore.admittedReplica(
                        BearyEntrySyncStore.referenceOnlyLiveReplica(entry), account: self.accountId)
                    completion(.success(entry))
                } catch { completion(.failure(.network(error))) }
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    func fetchTrash(before: String?, beforeId: String?, completion: @escaping (Result<TrashPage, APIError>) -> Void) {
        var payload: [String: Any] = [:]
        if let before { payload["before"] = before }
        if let beforeId { payload["beforeId"] = beforeId }
        let identity = BearyTransportCommitIdentity(accountId: accountId, transport: self)
        let session = SessionManager.shared.currentSessionGeneration
        let ticket = BearyLocalClearDurableState.captureLocalMutation()
        guard let bound = liveConnection(), identity.isCurrent(transport: self) else {
            completion(.failure(.network(URLError(.cancelled))))
            return
        }
        sendRequest(op: Self.opFetchTrash, expectedConnection: bound, payload: payload) { result in
            switch result {
            case .success(let reply):
                guard var page = reply.decodePayload(TrashPage.self) else {
                    completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN fetchTrash reply does not decode")))))
                    return
                }
                guard self.liveConnection() === bound, identity.isCurrent(transport: self),
                      session == SessionManager.shared.currentSessionGeneration,
                      BearyLocalClearDurableState.acceptsLocalMutation(ticket) else {
                    completion(.failure(.network(URLError(.cancelled))))
                    return
                }
                do {
                    guard let locals = BearyTrashSyncStore.rawPurgeItems(accountId: self.accountId) else {
                        throw URLError(.cancelled)
                    }
                    let localByID = Dictionary(locals.map { ($0.id, BearyClockClamp.trashItem($0)) },
                                               uniquingKeysWith: { first, _ in first })
                    let quoteProof = BearyEntrySync.diaryAdmission(accountId: self.accountId)
                    var usedQuoteEchoProof = false
                    page.items = try page.items.map { incoming -> TrashItem in
                        var row = try BearyEntrySyncStore.admittedTrash(incoming, account: self.accountId)
                        if let local = localByID[incoming.id],
                           local.entrySnapshot?.quote != nil || local.entrySnapshot?.quoteId != nil,
                           incoming.entrySnapshot?.quote == nil {
                            guard let quoteProof, quoteProof.current else { throw URLError(.cancelled) }
                            usedQuoteEchoProof = true
                            // Same exact local-only echo rule as CloudKit.
                            if BearyCloudKitRecord.isTrashProjectionEcho(BearyClockClamp.trashItem(incoming),
                                                                        local: local, proof: quoteProof) {
                                row.projectedLegacySnapshot = true
                            }
                        }
                        return row
                    }
                    guard self.liveConnection() === bound, identity.isCurrent(transport: self),
                          session == SessionManager.shared.currentSessionGeneration,
                          BearyLocalClearDurableState.acceptsLocalMutation(ticket),
                          !usedQuoteEchoProof || quoteProof?.current == true else { throw URLError(.cancelled) }
                    completion(.success(page))
                } catch { completion(.failure(.network(error))) }
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    func publishEntry(
        content: String, images: [String], weather: String?, quoteId: String?,
        published: Int?, mentionedUserId: Int?, title: String?, clientReq: String,
        locationName: String?, locationDistrict: String?,
        locationLatitude: Double?, locationLongitude: Double?,
        locationCountry: String?, locationRegion: String?, locationCity: String?,
        locationStreet: String?, temperature: Int?,
        liveVideos: [String: String]?, imgDims: [String: [Int]]?, visibility: String?, tags: [String]?,
        date: String?, timeZoneName: String?, video: EntryVideo?, publishQuote: Bool,
        uploadProgress: ((Int64, Int64) -> Void)?,
        completion: @escaping (Result<BearyPublishResult, APIError>) -> Void
    ) {
        guard let connection = liveConnection() else { completion(.failure(.cancelled)); return }
        let ticket = exportSubmission(on: connection, rows: true)
        let body = BearyLANPublishBody.publish(
            content: content, images: images, weather: weather, quoteId: quoteId,
            published: published, mentionedUserId: mentionedUserId, title: title,
            clientReq: clientReq, locationName: locationName,
            locationDistrict: locationDistrict, locationLatitude: locationLatitude,
            locationLongitude: locationLongitude, locationCountry: locationCountry,
            locationRegion: locationRegion, locationCity: locationCity,
            locationStreet: locationStreet, temperature: temperature,
            liveVideos: liveVideos, imgDims: imgDims, visibility: visibility, tags: tags,
            date: date, timeZoneName: timeZoneName, video: video, publishQuote: publishQuote
        )
        sendRequest(op: Self.opPublishEntry, submission: ticket, payload: body) { result in
            switch result {
            case .success(let reply):
                guard let response = reply.decodePayload(BearyPublishResult.self) else {
                    completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN publishEntry reply does not decode")))))
                    return
                }
                completion(.success(response))
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    func updateEntry(
        id: String, content: String, images: [String], weather: String?,
        quoteId: String?, title: String?, mentionedUserId: Int?,
        clearMentioned: Bool, locationName: String?, locationDistrict: String?,
        clearLocationName: Bool, clearLocationDistrict: Bool,
        locationLatitude: Double?, locationLongitude: Double?,
        clearLocationCoords: Bool, locationCountry: String?, locationRegion: String?,
        locationCity: String?, locationStreet: String?, clearLocationDetail: Bool,
        temperature: Int?, liveVideos: [String: String]?, tags: [String]?,
        baselineUpdatedAt: Int?, force: Bool, silentImageSwap: Bool,
        video: EntryVideo?, clearVideo: Bool,
        completion: @escaping (Result<Void, APIError>) -> Void
    ) {
        guard let connection = liveConnection() else { completion(.failure(.cancelled)); return }
        let ticket = exportSubmission(on: connection, rows: true)
        let body = BearyLANPublishBody.update(
            id: id, content: content, images: images, weather: weather,
            quoteId: quoteId, title: title, mentionedUserId: mentionedUserId,
            clearMentioned: clearMentioned, locationName: locationName,
            locationDistrict: locationDistrict, clearLocationName: clearLocationName,
            clearLocationDistrict: clearLocationDistrict,
            locationLatitude: locationLatitude, locationLongitude: locationLongitude,
            clearLocationCoords: clearLocationCoords,
            locationCountry: locationCountry, locationRegion: locationRegion,
            locationCity: locationCity, locationStreet: locationStreet,
            clearLocationDetail: clearLocationDetail, temperature: temperature,
            liveVideos: liveVideos, tags: tags,
            baselineUpdatedAt: baselineUpdatedAt, force: force,
            silentImageSwap: silentImageSwap, video: video, clearVideo: clearVideo
        )
        sendRequest(op: Self.opUpdateEntry, submission: ticket, payload: body) { result in
            switch result {
            case .success: completion(.success(()))
            case .failure(let error): completion(.failure(error))
            }
        }
    }

    func deleteEntry(id: String, completion: @escaping (Result<Void, APIError>) -> Void) {
        sendRequest(op: Self.opDeleteEntry, payload: ["id": id]) { result in
            switch result {
            case .success: completion(.success(()))
            case .failure(let error): completion(.failure(error))
            }
        }
    }

    func purgeTrash(id: String, completion: @escaping (Result<Void, APIError>) -> Void) {
        sendRequest(op: Self.opPurgeTrash, payload: ["id": id]) { result in
            switch result {
            case .success: completion(.success(()))
            case .failure(let error): completion(.failure(error))
            }
        }
    }

    /// Only remove this peer's replica, never send deleteEntry/purgeTrash
    /// as a fallback to an older peer; that would create a global tombstone.
    func revokeReplica(id: String, completion: @escaping (Result<Void, APIError>) -> Void) {
        sendRequest(op: Self.opRevokeReplica, payload: ["id": id]) { result in
            switch result {
            case .success: completion(.success(()))
            case .failure(let error): completion(.failure(error))
            }
        }
    }

    func restoreTrash(id: String, completion: @escaping (Result<Void, APIError>) -> Void) {
        sendRequest(op: Self.opRestoreTrash, payload: ["id": id]) { result in
            switch result {
            case .success: completion(.success(()))
            case .failure(let error): completion(.failure(error))
            }
        }
    }


    func syncPurges(_ local: [BearyPurgeSyncRecord], completion: @escaping (Result<[BearyPurgeSyncRecord], APIError>) -> Void) {
        guard let dicts = BearyLANJSON.array(from: local) else {
            completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN syncPurges local records do not encode")))))
            return
        }
        sendRequest(op: Self.opSyncPurges, payload: ["purges": dicts]) { result in
            switch result {
            case .success(let reply):
                guard let list = reply.decodePayload(BearyPurgeSyncList.self) else {
                    completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN syncPurges reply does not decode")))))
                    return
                }
                completion(.success(list.purges))
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    /// 首拉前墓碑全集交换：本机全集发对端，合并集落本机
    /// （记墓碑删本地副本）后才放行日记拉取。
    private func exchangePurgesFirst(
        completion: @escaping (Result<Void, APIError>) -> Void
    ) {
        let admission = BearyTombstonePropagation.CleanupAdmission.capture(accountId, scope: .transport)
        let identity = BearyTransportCommitIdentity(accountId: accountId, transport: self)
        let local = BearyTombstoneStore.purgeRecords(accountId: accountId)
        syncPurges(local) { [weak self] result in
            guard let self else {
                completion(.failure(.network(URLError(.cancelled))))
                return
            }
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let merged):
                BearyEntrySync.shared.runLANPurgeExchange(accountId: self.accountId, onRetired: {
                    completion(.failure(.network(URLError(.cannotWriteToFile))))
                }) { invalidate in
                    guard BearyTombstonePropagation.applyRemotePurgesConfirmed(
                        merged, accountId: self.accountId, admission: admission,
                        willInvalidateDiary: invalidate, current: { identity.isCurrent(transport: self) }) != nil else {
                        completion(.failure(.network(URLError(.cannotWriteToFile))))
                        return
                    }
                    completion(.success(()))
                }
            }
        }
    }

    /// 附件交换（2026-12-20 严重3）：negotiate 算 want/
    /// offer，字节走媒体会话按哈希推/拉（大附件分块，
    /// 不进 JSON 帧），commit 合并 meta。整轮在附件腿
    /// 在途期间组合态停同步中，同步条即进度。
    func syncAttachments(_ inventory: BearyDiaryAttachmentStore.TransportInventory,
                         completion: @escaping (Result<[BearyAttachmentSyncRecord], APIError>) -> Void) {
        exchangeAttachments(inventory, peer: nil,completion: completion)
    }

    private func exchangeAttachments(_ inventory: BearyDiaryAttachmentStore.TransportInventory, peer: BearyLANConnection?,
                                     completion: @escaping (Result<[BearyAttachmentSyncRecord],APIError>) -> Void) {
        let scope = MediaAdmission(self)
        guard scope.allows(self), inventory.account == accountId, inventory.current else { completion(.failure(.cancelled)); return }
        let format = peer == nil ? "" : BearyDiaryAttachmentStore.shelfFormat
        let original = BearyDiaryAttachmentStore.transportRows(inventory.records, format: format)
        guard let bound = liveConnection(), scope.connection === bound, peer == nil || peer === bound else { completion(.failure(.cancelled)); return }
        let ticket = scope.bind(exportSubmission(on: bound, rows: true).binding(inventory), on: self)
        if !original.isEmpty {
            guard let proof = BearyEntrySync.diaryAdmission(accountId: accountId),
                  original.allSatisfy({ proof.permits(.attachment, $0.entryId) }), proof.current
            else { completion(.failure(.cancelled)); return }
        }
        // 发送前现算排除集：kick 快照后改只留本机的篇
        // 不进 negotiate；算不出失败关闭整腿。
        guard let excluded = BearyEntrySync
            .syncExcludedEntryIds(accountId: accountId) else {
            completion(.failure(.network(NSError(domain: "BearyLANSync", code: 6, userInfo: [NSLocalizedDescriptionKey: "attachment exclusion set is unreadable"]))))
            return
        }
        let local = original.filter { !excluded.contains($0.entryId) }
        guard let dicts = BearyLANJSON.array(from: local) else {
            completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN syncAttachments local records do not encode")))))
            return
        }
        // 同一字节多条记录引用时哈希只报一份。
        let present = Array(Set(local.filter { $0.deleted == 0 }
            .filter {
                BearyDiaryAttachmentStore.attachmentFileURL(
                    $0, accountId: accountId) != nil
            }
            .map { $0.contentHash })).sorted()
        let gate = BearyPaths.restoreAdmission
        guard gate.beginAttachmentRead(matching: inventory.revision) != nil else {
            completion(.failure(.cancelled))
            return
        }
        defer { gate.endAttachmentRead() }
        guard inventory.current else { completion(.failure(.cancelled)); return }
        sendRequest(op: Self.opSyncAttachments, submission: ticket, expectedConnection: bound, payload: [
            "attachments": dicts, "phase": "negotiate",
            "shelfAccount": accountId, "shelfProbe": DiaryStamp.enabled && peer == nil, "shelfFormat": format,
            "presentHashes": present,
        ]) { [weak self] result in
            guard let self, scope.allows(self) else { return completion(.failure(.cancelled)) }
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let reply):
                let echo = reply.payload?["shelfFormat"] as? String
                if peer == nil, DiaryStamp.enabled, echo == BearyDiaryAttachmentStore.shelfFormat,
                   self.liveConnection() === bound, reply.payload?["shelfAccount"] as? Int == self.accountId {
                    self.exchangeAttachments(inventory, peer: bound,completion: completion)
                    return
                }
                guard self.liveConnection() === bound, peer == nil || echo == format else {
                    completion(.failure(.network(URLError(.cannotParseResponse))))
                    return
                }
                guard let want = reply.payload?["wantHashes"] as? [String],
                      let offer = reply.payload?["offerHashes"] as? [String]
                else {
                    completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN syncAttachments negotiate reply does not decode")))))
                    return
                }
                let byHash = Dictionary(
                    local.filter { $0.deleted == 0 }
                        .map { ($0.contentHash, $0) },
                    uniquingKeysWith: { first, _ in first })
                // 推字节前再现算排除集：negotiate 飞行期改
                // 只留本机的篇字节不推；算不出失败关闭。
                guard let excludedNow = BearyEntrySync
                    .syncExcludedEntryIds(
                        accountId: self.accountId) else {
                    completion(.failure(.network(NSError(domain: "BearyLANSync", code: 6, userInfo: [NSLocalizedDescriptionKey: "attachment exclusion set is unreadable"]))))
                    return
                }
                self.pushAttachmentBytes(scope: scope, ticket: ticket, inventory: inventory,
                    records: want.compactMap { byHash[$0] }
                        .filter { !excludedNow.contains($0.entryId) },
                    index: 0
                ) { pushResult in
                    switch pushResult {
                    case .failure(let error):
                        completion(.failure(error))
                    case .success:
                        self.pullAttachmentBytes(scope: scope, ticket: ticket, hashes: offer, index: 0, peer: peer) {
                            self.commitAttachments(scope: scope, ticket: ticket, inventory: inventory,
                                local: local, dicts: dicts, peer: peer,
                                completion: completion)
                        }
                    }
                }
            }
        }
    }

    private func commitAttachments(
        scope: MediaAdmission,
        ticket: BearyLANMessage.Submission, inventory: BearyDiaryAttachmentStore.TransportInventory,
        local: [BearyAttachmentSyncRecord], dicts: [[String: Any]], peer: BearyLANConnection?,
        completion: @escaping (Result<[BearyAttachmentSyncRecord], APIError>) -> Void
    ) {
        guard scope.allows(self) else { return completion(.failure(.cancelled)) }
        if !local.isEmpty {
            guard let proof = BearyEntrySync.diaryAdmission(accountId: accountId),
                  local.allSatisfy({ proof.permits(.attachment, $0.entryId) }), proof.current
            else { completion(.failure(.cancelled)); return }
        }
        // commit 前最后现算排除集：字节飞行期改只留本机
        // 的篇不进 commit 集；算不出失败关闭不提交。
        guard let excluded = BearyEntrySync
            .syncExcludedEntryIds(accountId: accountId) else {
            completion(.failure(.network(NSError(domain: "BearyLANSync", code: 6, userInfo: [NSLocalizedDescriptionKey: "attachment exclusion set is unreadable"]))))
            return
        }
        let local = local.filter { !excluded.contains($0.entryId) }
        guard let dicts = BearyLANJSON.array(from: local) else {
            completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN syncAttachments local records do not encode")))))
            return
        }
        let gate = BearyPaths.restoreAdmission
        guard gate.beginAttachmentRead(matching: inventory.revision) != nil else {
            completion(.failure(.cancelled))
            return
        }
        defer { gate.endAttachmentRead() }
        guard inventory.current else { completion(.failure(.cancelled)); return }
        sendRequest(op: Self.opSyncAttachments, submission: ticket, expectedConnection: peer, payload: [
            "attachments": dicts, "phase": "commit", "shelfAccount": accountId,
            "shelfFormat": peer == nil ? "" : BearyDiaryAttachmentStore.shelfFormat,
        ]) { [weak self] result in
            guard let self, scope.allows(self) else { return completion(.failure(.cancelled)) }
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let reply):
                let gate = BearyPaths.restoreAdmission
                guard gate.beginAttachmentRead(matching: inventory.revision) != nil else {
                    completion(.failure(.cancelled))
                    return
                }
                defer { gate.endAttachmentRead() }
                guard inventory.current else { completion(.failure(.cancelled)); return }
                guard peer == nil || reply.payload?["shelfFormat"] as? String == BearyDiaryAttachmentStore.shelfFormat,
                      let list = reply.decodePayload(BearyAttachmentSyncList.self),
                      peer != nil || BearyDiaryAttachmentStore.transportRows(list.attachments,format: nil) == list.attachments else {
                    completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN syncAttachments commit reply does not decode")))))
                    return
                }
                // 拉回的字节在媒体缓存，装入附件目录。
                for record in BearyDiaryAttachmentStore.missingByteRecords(
                    list.attachments, accountId: accountId) {
                    if let cached = BearyCloudKitSync.localMediaFileURL(
                        forKey: record.contentHash) {
                        _ = BearyDiaryAttachmentStore.installAttachmentFile(
                            from: cached, record: record,
                            accountId: accountId)
                    }
                }
                // 假成功堵漏（09 主要5）：字节没拉到/装不上此前
                // 照常 success，调用方记本启动已同步。commit 已在
                // 对端落盘不回滚，但本腿报失败，下轮 kick 重拉
                // 字节；已装好的字节保留不删。
                let stillMissing = BearyDiaryAttachmentStore
                    .missingByteRecords(list.attachments.filter {
                        !excluded.contains($0.entryId)
                    }, accountId: accountId)
                guard stillMissing.isEmpty else {
                    completion(.failure(.network(NSError(domain: "BearyLANSync", code: 7, userInfo: [NSLocalizedDescriptionKey: "attachment bytes still missing after commit"]))))
                    return
                }
                guard inventory.current else { completion(.failure(.cancelled)); return }
                completion(.success(list.attachments))
            }
        }
    }

    /// 逐份推附件字节：媒体会话分块读文件，大附件不进内存。
    private func pushAttachmentBytes(scope: MediaAdmission, ticket: BearyLANMessage.Submission, inventory: BearyDiaryAttachmentStore.TransportInventory,
        records: [BearyAttachmentSyncRecord], index: Int,
        completion: @escaping (Result<Void, APIError>) -> Void
    ) {
        guard scope.allows(self) else { return completion(.failure(.cancelled)) }
        guard index < records.count else {
            completion(.success(()))
            return
        }
        let record = records[index]
        let peer = scope.owner
        guard peer.isCurrentLANPeer() else { completion(.failure(.cancelled)); return }
        guard let proof = BearyEntrySync.diaryAdmission(accountId: accountId),
              proof.permits(.attachment, record.entryId) else { completion(.failure(.cancelled)); return }
        guard let stage = inventory.stage(record, authorized: { scope.allows(self) && peer.isCurrentLANPeer() }),
              scope.allows(self), let url = stage.temporary, let handle = try? FileHandle(forReadingFrom: url),
              stage.isUnchanged(), inventory.current, peer.isCurrentLANPeer() else {
            completion(.failure(.cancelled))
            return
        }
        runMediaSession(submission: ticket.binding(inventory, file: stage), admission: scope,
            totalSize: Int(record.size),
            mimeType: record.mimeType ?? "application/octet-stream",
            width: 0, height: 0,
            fingerprint: record.contentHash, previewData: nil,
            readChunk: { offset, length in
                do {
                    guard peer.isCurrentLANPeer(), proof.current, inventory.current, stage.isUnchanged() else { return nil }
                    try handle.seek(toOffset: UInt64(offset))
                    let bytes = try handle.read(upToCount: length)
                    guard inventory.current, peer.isCurrentLANPeer(), proof.current, stage.isUnchanged() else { return nil }
                    return bytes
                } catch {
                    return nil
                }
            },
            resume: BearyMediaResumeState(), progress: nil,
            onResumeState: nil, isCancelled: { !inventory.current || !peer.isCurrentLANPeer() }
        ) { [weak self] result in
            try? handle.close()
            guard let self, scope.allows(self) else { return completion(.failure(.cancelled)) }
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let uploaded):
                guard inventory.current, peer.isCurrentLANPeer(), stage.isUnchanged(), uploaded.key == record.contentHash else {
                    completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN attachment media key mismatch")))))
                    return
                }
                self.pushAttachmentBytes(scope: scope, ticket: ticket, inventory: inventory,
                    records: records, index: index + 1,
                    completion: completion)
            }
        }
    }

    /// 逐份拉附件字节：请对端走媒体会话推回，单份失败先
    /// 继续拉其余份；commit 后复算缺字节，仍缺整腿报失败
    /// （09 主要5），不记本启动已同步。
    private func pullAttachmentBytes(scope: MediaAdmission, ticket: BearyLANMessage.Submission,
        hashes: [String], index: Int, peer: BearyLANConnection?, completion: @escaping () -> Void
    ) {
        guard scope.allows(self) else { return completion() }
        guard index < hashes.count else {
            completion()
            return
        }
        sendRequest(op: Self.opFetchAttachmentBytes, submission: ticket, expectedConnection: peer,
                    payload: ["hash": hashes[index],"shelfAccount": accountId,"shelfFormat": peer == nil ? "" : BearyDiaryAttachmentStore.shelfFormat]) { [weak self] _ in
            guard let self else {
                completion()
                return
            }
            self.pullAttachmentBytes(scope: scope, ticket: ticket,
                hashes: hashes, index: index + 1, peer: peer, completion: completion)
        }
    }

    func syncBookmarks(_ local: [BearyBookmarkSyncRecord], completion: @escaping (Result<[BearyBookmarkSyncRecord], APIError>) -> Void) {
        guard let connection = liveConnection() else { completion(.failure(.cancelled)); return }
        let ticket = exportSubmission(on: connection, rows: true)
        if !local.isEmpty {
            guard let proof = BearyEntrySync.diaryAdmission(accountId: accountId),
                  local.allSatisfy({ proof.permits(.bookmark, $0.entryId) }), proof.current
            else { completion(.failure(.cancelled)); return }
        }
        guard let dicts = BearyLANJSON.array(from: local) else {
            completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN syncBookmarks local records do not encode")))))
            return
        }
        sendRequest(op: Self.opSyncBookmarks, submission: ticket, payload: ["bookmarks": dicts]) { result in
            switch result {
            case .success(let reply):
                guard let list = reply.decodePayload(BearyBookmarkSyncList.self) else {
                    completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN syncBookmarks reply does not decode")))))
                    return
                }
                completion(.success(list.bookmarks))
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    func syncDrafts(_ local: [BearyDraftSyncRecord], completion: @escaping (Result<[BearyDraftSyncRecord], APIError>) -> Void) {
        syncDrafts(local, scope: MediaAdmission(self), completion: completion)
    }

    func syncDrafts(_ local: [BearyDraftSyncRecord], scope: MediaAdmission,
                    completion: @escaping (Result<[BearyDraftSyncRecord], APIError>) -> Void) {
        guard scope.allows(self), let connection = scope.connection else { return completion(.failure(.cancelled)) }
        let ticket = scope.bind(exportSubmission(on: connection, rows: false), on: self)
        guard let dicts = BearyLANJSON.array(from: local) else {
            completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN syncDrafts local records do not encode")))))
            return
        }
        // 两阶段（草稿媒体字节，摆设审计第 4 条）：negotiate
        // 算 want/offer，字节补齐（推走媒体会话、拉逐份 fetch）
        // 后 commit 正式合并。旧对端忽略 phase 直接合并、回包
        // 无 want/offer，按旧路收尾（字节下轮新版对端再补）。
        let present = Array(Set(local.filter { $0.deleted == 0 }
            .flatMap { BearyDraftSync.mediaHashes(inPayload: $0.payload) }
            .filter { BearyCloudKitSync.localMediaFileURL(forKey: $0) != nil }
        )).sorted()
        sendRequest(op: Self.opSyncDrafts, submission: ticket, payload: [
            "drafts": dicts, "phase": "negotiate",
            "presentHashes": present,
        ]) { [weak self] result in
            guard let self, scope.allows(self) else { return completion(.failure(.cancelled)) }
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let reply):
                guard let list = reply.decodePayload(BearyDraftSyncList.self) else {
                    completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN syncDrafts reply does not decode")))))
                    return
                }
                guard let want = reply.payload?["wantHashes"] as? [String],
                      let offer = reply.payload?["offerHashes"] as? [String]
                else {
                    completion(.success(list.drafts))
                    return
                }
                // Older peers may request referenced hashes absent from our inventory.
                let advertised = Set(present)
                self.pushDraftMediaBytes(scope: scope, ticket: ticket, hashes: want.filter { advertised.contains($0) }, index: 0) { pushResult in
                    switch pushResult {
                    case .failure(let error):
                        completion(.failure(error))
                    case .success:
                        self.pullDraftMediaBytes(scope: scope, ticket: ticket, hashes: offer, index: 0) {
                            self.commitDrafts(scope: scope, ticket: ticket,
                                local: local, dicts: dicts,
                                completion: completion)
                        }
                    }
                }
            }
        }
    }

    private func commitDrafts(
        scope: MediaAdmission, ticket: BearyLANMessage.Submission,
        local: [BearyDraftSyncRecord], dicts: [[String: Any]],
        completion: @escaping (Result<[BearyDraftSyncRecord], APIError>) -> Void
    ) {
        guard scope.allows(self) else { return completion(.failure(.cancelled)) }
        sendRequest(op: Self.opSyncDrafts, submission: ticket, payload: [
            "drafts": dicts, "phase": "commit",
        ]) { [weak self] result in
            guard let self, scope.allows(self) else { return completion(.failure(.cancelled)) }
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let reply):
                guard let list = reply.decodePayload(BearyDraftSyncList.self) else {
                    completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN syncDrafts commit reply does not decode")))))
                    return
                }
                // 假成功堵漏（同附件腿）：合并集引用的字节仍缺
                // （本机引用且对端 offer 过的）整腿报失败下轮
                // 重拉，不记已同步；已装字节保留。只查 offer
                // 范围外的缺失不算本腿失败（对端也没有字节，
                // 等有字节设备补齐）。
                let missing = Set(list.drafts.filter { $0.deleted == 0 }
                    .flatMap { BearyDraftSync.mediaHashes(inPayload: $0.payload) })
                    .filter { BearyCloudKitSync.localMediaFileURL(forKey: $0) == nil }
                let localHashes = Set(local.filter { $0.deleted == 0 }
                    .flatMap { BearyDraftSync.mediaHashes(inPayload: $0.payload) })
                guard missing.subtracting(localHashes).isEmpty else {
                    completion(.failure(.network(NSError(domain: "BearyLANSync", code: 8, userInfo: [NSLocalizedDescriptionKey: "draft media bytes still missing after commit"]))))
                    return
                }
                completion(.success(list.drafts))
            }
        }
    }

    /// 逐份推草稿媒体字节：媒体会话分块读媒体缓存文件。
    private func pushDraftMediaBytes(
        scope: MediaAdmission, ticket: BearyLANMessage.Submission,
        hashes: [String], index: Int,
        completion: @escaping (Result<Void, APIError>) -> Void
    ) {
        guard scope.allows(self) else { return completion(.failure(.cancelled)) }
        guard index < hashes.count else {
            completion(.success(()))
            return
        }
        let hash = hashes[index]
        guard let fileURL = BearyCloudKitSync.localMediaFileURL(forKey: hash),
              scope.allows(self),
              let handle = try? FileHandle(forReadingFrom: fileURL),
              let size = try? FileManager.default.attributesOfItem(
                atPath: fileURL.path)[.size] as? NSNumber
        else {
            pushDraftMediaBytes(scope: scope, ticket: ticket, hashes: hashes, index: index + 1,
                                completion: completion)
            return
        }
        runMediaSession(submission: ticket, admission: scope,
            totalSize: size.intValue,
            mimeType: "application/octet-stream",
            width: 0, height: 0,
            fingerprint: hash, previewData: nil,
            readChunk: { offset, length in
                do {
                    try handle.seek(toOffset: UInt64(offset))
                    return try handle.read(upToCount: length)
                } catch {
                    return nil
                }
            },
            resume: BearyMediaResumeState(), progress: nil,
            onResumeState: nil, isCancelled: { false }
        ) { [weak self] result in
            try? handle.close()
            guard let self, scope.allows(self) else { return completion(.failure(.cancelled)) }
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let uploaded):
                guard uploaded.key == hash else {
                    completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN draft media key mismatch")))))
                    return
                }
                self.pushDraftMediaBytes(scope: scope, ticket: ticket,
                    hashes: hashes, index: index + 1,
                    completion: completion)
            }
        }
    }

    /// 逐份拉草稿媒体字节：请对端走媒体会话推回；单份失败
    /// 继续拉其余份，commit 后复算缺字节整腿报失败。
    private func pullDraftMediaBytes(
        scope: MediaAdmission, ticket: BearyLANMessage.Submission,
        hashes: [String], index: Int, completion: @escaping () -> Void
    ) {
        guard scope.allows(self) else { return completion() }
        guard index < hashes.count else {
            completion()
            return
        }
        sendRequest(op: Self.opFetchMediaBytes, submission: ticket,
                    payload: ["hash": hashes[index]]) { [weak self] _ in
            guard let self else {
                completion()
                return
            }
            self.pullDraftMediaBytes(scope: scope, ticket: ticket,
                hashes: hashes, index: index + 1, completion: completion)
        }
    }

    func syncTemplates(_ local: [BearyTemplateSyncRecord], completion: @escaping (Result<BearyTemplateSyncExchange, APIError>) -> Void) {
        guard let dicts = BearyLANJSON.array(from: local) else {
            completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN syncTemplates local records do not encode")))))
            return
        }
        // 旧对端不识 opSyncTemplates 回 unknown-op 失败，本腿
        // 记失败重试，绝不凭空集清本地模板。
        sendRequest(op: Self.opSyncTemplates, payload: ["templates": dicts]) { result in
            switch result {
            case .success(let reply):
                guard let list = reply.decodePayload(BearyTemplateSyncList.self) else {
                    completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN syncTemplates reply does not decode")))))
                    return
                }
                completion(.success(BearyTemplateSyncExchange(records: list.templates, isComplete: true)))
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    func syncBooks(_ local: BearyBookSyncSet, completion: @escaping (Result<BearyBookSyncSet, APIError>) -> Void) {
        syncBooks(local, scope: nil, completion: completion)
    }

    func syncBooks(_ local: BearyBookSyncSet, scope: MediaAdmission?,
                   completion: @escaping (Result<BearyBookSyncSet, APIError>) -> Void) {
        guard let connection = liveConnection(),
              scope.map({ $0.allows(self) && $0.connection === connection }) != false
        else { completion(.failure(.cancelled)); return }
        let submission = exportSubmission(on: connection, rows: true)
        let ticket = scope?.bind(submission, on: self) ?? submission
        if !local.assignments.isEmpty {
            guard let proof = BearyEntrySync.diaryAdmission(accountId: accountId),
                  local.assignments.allSatisfy({ proof.permits(.assignment, $0.entryId) }), proof.current
            else { completion(.failure(.cancelled)); return }
        }
        guard let dict = BearyLANJSON.dictionary(from: local) else {
            completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN syncBooks local set does not encode")))))
            return
        }
        sendRequest(op: Self.opSyncBooks, submission: ticket, payload: ["books": dict]) { [weak self] result in
            if let scope {
                guard let self, scope.allows(self) else { completion(.failure(.cancelled)); return }
            }
            switch result {
            case .success(let reply):
                guard let payload = reply.payload,
                      let setDict = payload["books"] as? [String: Any],
                      let merged = BearyLANJSON.decode(BearyBookSyncSet.self, from: setDict) else {
                    completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN syncBooks reply does not decode")))))
                    return
                }
                completion(.success(merged))
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    func syncProfileAssets(_ local: BearyProfileAssetsSet, completion: @escaping (Result<BearyProfileAssetsSet, APIError>) -> Void) {
        let scope = MediaAdmission(self, profile: true)
        guard scope.allows(self), let connection = scope.connection else { return completion(.failure(.cancelled)) }
        let ticket = scope.bind(exportSubmission(on: connection, rows: true, profile: true), on: self)
        if !local.comments.isEmpty {
            guard let proof = BearyEntrySync.diaryAdmission(accountId: accountId),
                  local.comments.allSatisfy({ proof.permits(.comment, $0.entryId) }), proof.current
            else { completion(.failure(.cancelled)); return }
        }
        guard let dict = BearyLANJSON.dictionary(from: local.diaryOnly) else {
            completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN syncProfileAssets local set does not encode")))))
            return
        }
        // 两阶段（评论图字节）：先 negotiate 算合并预览与
        // want/offer 清单，字节补齐（推走媒体会话、拉逐份 fetch，
        // 都先落盘验哈希）后再 commit 正式合并。
        // 旧对端忽略
        // phase 直接合并、回包无 want/offer，按旧路收尾。
        // present 清单字段名沿用 presentEmojiHashes（旧对端兼容，
        // 内容只剩评论图哈希）。
        let present = local.liveCommentImageHashes
            .filter { BearyProfileAssetsStore.hasCommentAssetData(forHash: $0) }
        let negotiatePayload: [String: Any] = [
            "profileAssets": dict,
            "phase": "negotiate",
            "presentEmojiHashes": present,
        ]
        sendRequest(op: Self.opSyncProfileAssets, submission: ticket, payload: negotiatePayload) { [weak self] result in
            guard let self, scope.allows(self) else { return completion(.failure(.cancelled)) }
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let reply):
                guard let replyPayload = reply.payload,
                      let setDict = replyPayload["profileAssets"] as? [String: Any],
                      let remote = BearyLANJSON.decode(BearyProfileAssetsSet.self, from: setDict) else {
                    completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN syncProfileAssets reply does not decode")))))
                    return
                }
                guard let want = replyPayload["wantHashes"] as? [String],
                      let offer = replyPayload["offerHashes"] as? [String] else {
                    guard scope.admitsProfileReply(on: self) else { return completion(.failure(.cancelled)) }
                    completion(.success(remote.diaryOnly))
                    return
                }
                self.pushProfileAssetBytes(scope: scope, ticket: ticket, hashes: want, index: 0) { pushResult in
                    switch pushResult {
                    case .failure(let error):
                        completion(.failure(error))
                    case .success:
                        self.pullProfileAssetBytes(scope: scope, ticket: ticket, hashes: offer.filter(Set(remote.liveCommentImageHashes).contains), index: 0) {
                            self.commitProfileAssets(scope: scope, ticket: ticket, local: local, dict: dict, completion: completion)
                        }
                    }
                }
            }
        }
    }

    /// Only comment references cross the commit boundary.
    private func commitProfileAssets(
        scope: MediaAdmission,
        ticket: BearyLANMessage.Submission,
        local: BearyProfileAssetsSet, dict: [String: Any],
        completion: @escaping (Result<BearyProfileAssetsSet, APIError>) -> Void
    ) {
        guard scope.allows(self) else { return completion(.failure(.cancelled)) }
        if !local.comments.isEmpty {
            guard let proof = BearyEntrySync.diaryAdmission(accountId: accountId),
                  local.comments.allSatisfy({ proof.permits(.comment, $0.entryId) }), proof.current
            else { completion(.failure(.cancelled)); return }
        }
        let payload: [String: Any] = ["profileAssets": dict, "phase": "commit"]
        guard scope.allows(self) else { return completion(.failure(.cancelled)) }
        sendRequest(op: Self.opSyncProfileAssets, submission: ticket, payload: payload) { [weak self] result in
            guard let self, scope.allows(self) else { return completion(.failure(.cancelled)) }
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let reply):
                guard let replyPayload = reply.payload,
                      let setDict = replyPayload["profileAssets"] as? [String: Any],
                      let remote = BearyLANJSON.decode(BearyProfileAssetsSet.self, from: setDict) else {
                    completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN syncProfileAssets commit reply does not decode")))))
                    return
                }
                guard scope.admitsProfileReply(on: self) else { return completion(.failure(.cancelled)) }
                completion(.success(remote.diaryOnly))
            }
        }
    }

    /// 逐份推表情／评论图字节给对端：走日记媒体同款分块媒体会话
    /// （init 带 profileAssetHash，对端 complete 验总哈希后落
    /// 小资产持久目录）。串行推，任一份失败整腿失败、下轮重试
    /// （记录尚未 commit，不会留下指向空气的记录）。
    private func pushProfileAssetBytes(scope: MediaAdmission, ticket: BearyLANMessage.Submission,
        hashes: [String], index: Int,
        completion: @escaping (Result<Void, APIError>) -> Void
    ) {
        guard scope.allows(self) else { return completion(.failure(.cancelled)) }
        guard index < hashes.count else {
            completion(.success(()))
            return
        }
        let hash = hashes[index]
        let peer = scope.owner
        guard peer.isCurrentLANPeer() else { completion(.failure(.cancelled)); return }
        guard let proof = BearyEntrySync.diaryAdmission(accountId: accountId),
              BearyProfileAssetsStore.syncSet(accountId: accountId).liveCommentImageHashes.contains(hash)
        else { completion(.failure(.cancelled)); return }
        guard let data = scope.profileData(for: hash, on: self) else {
            pushProfileAssetBytes(scope: scope, ticket: ticket, hashes: hashes, index: index + 1, completion: completion)
            return
        }
        let isGIF = data.count >= 4 && data[0] == 0x47 && data[1] == 0x49
            && data[2] == 0x46 && data[3] == 0x38
        runMediaSession(submission: ticket, admission: scope,
            totalSize: data.count, mimeType: isGIF ? "image/gif" : "image/jpeg",
            width: 0, height: 0,
            fingerprint: nil, previewData: nil,
            profileAssetHash: hash,
            readChunk: { offset, length in
                guard peer.isCurrentLANPeer(), proof.current else { return nil }
                guard offset >= 0, length > 0, offset < data.count else { return nil }
                let end = min(offset + length, data.count)
                return data.subdata(in: offset..<end)
            },
            resume: BearyMediaResumeState(), progress: nil, onResumeState: nil,
            isCancelled: { false }
        ) { [weak self] result in
            guard let self, scope.allows(self) else { return completion(.failure(.cancelled)) }
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let uploaded):
                guard uploaded.key == hash else {
                    completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN profile-asset media key mismatch")))))
                    return
                }
                self.pushProfileAssetBytes(scope: scope, ticket: ticket, hashes: hashes, index: index + 1, completion: completion)
            }
        }
    }

    /// 逐份拉对端表情／评论图字节：单份 fetch、验哈希落持久目录；
    /// 单份失败静默继续（记录照常 commit、显示占位，下轮再补）。
    private func pullProfileAssetBytes(scope: MediaAdmission, ticket: BearyLANMessage.Submission,
        hashes: [String], index: Int, completion: @escaping () -> Void
    ) {
        guard scope.allows(self) else { return completion() }
        guard index < hashes.count else {
            completion()
            return
        }
        let hash = hashes[index]
        sendRequest(op: Self.opFetchProfileAsset, submission: ticket, payload: ["hash": hash]) { [weak self] result in
            guard let self, scope.allows(self) else { return completion() }
            if case .success(let reply) = result,
               let base64 = reply.payload?["dataBase64"] as? String,
               let data = Data(base64Encoded: base64) {
                guard scope.withProfileAsset(on: self, {
                    _ = BearyProfileAssetsStore.storeCommentAssetData(data, expectedHash: hash, clearTicket: scope.clear)
                }) else { return completion() }
            }
            self.pullProfileAssetBytes(scope: scope, ticket: ticket, hashes: hashes, index: index + 1, completion: completion)
        }
    }

    @discardableResult
    func uploadImage(
        dataUrl: String, width: Int, height: Int, thumbDataUrl: String?,
        videoDataUrl: String?, fingerprint: String?,
        uploadProgress: ((Int64, Int64) -> Void)?,
        completion: @escaping (Result<BearyUploadResult, APIError>) -> Void
    ) -> URLSessionDataTask? {
        // Cloud contract is base64 dataUrls; LAN decodes them back to bytes
        // and streams raw. A malformed dataUrl is a caller bug, not a
        // network failure, so it fails fast with .decoding.
        guard let data = Self.dataFromDataURL(dataUrl) else {
            completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "uploadImage dataUrl is not a base64 data URL")))))
            return nil
        }
        let thumbData = thumbDataUrl.flatMap(Self.dataFromDataURL)
        let liveVideoData = videoDataUrl.flatMap(Self.dataFromDataURL)
        uploadMedia(
            data: data, mimeType: Self.mimeTypeFromDataURL(dataUrl) ?? "image/jpeg",
            width: width, height: height, thumbData: thumbData,
            liveVideoData: liveVideoData, fingerprint: fingerprint,
            progress: uploadProgress, completion: completion
        )
        return nil
    }

    func uploadMedia(
        data: Data, mimeType: String, width: Int, height: Int,
        thumbData: Data?, liveVideoData: Data?, fingerprint: String?,
        progress: ((Int64, Int64) -> Void)?,
        completion: @escaping (Result<BearyUploadResult, APIError>) -> Void
    ) {
        let scope = MediaAdmission(self)
        let resume = BearyMediaResumeState()
        runMediaSession(admission: scope,
            totalSize: data.count, mimeType: mimeType, width: width, height: height,
            fingerprint: fingerprint, previewData: thumbData,
            readChunk: { offset, length in
                guard offset >= 0, length > 0, offset < data.count else { return nil }
                let end = min(offset + length, data.count)
                return data.subdata(in: offset..<end)
            },
            resume: resume, progress: progress, onResumeState: nil,
            isCancelled: { false }
        ) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let main):
                guard let liveVideoData else {
                    guard let response = BearyLANJSON.decode(BearyUploadResult.self, from: ["key": main.key]) else {
                        completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN upload reply does not decode")))))
                        return
                    }
                    completion(.success(response))
                    return
                }
                // Live video rides a second session; its key is the liveKey.
                self.runMediaSession(admission: scope,
                    totalSize: liveVideoData.count, mimeType: "video/mp4", width: width, height: height,
                    fingerprint: nil, previewData: nil,
                    readChunk: { offset, length in
                        guard offset >= 0, length > 0, offset < liveVideoData.count else { return nil }
                        let end = min(offset + length, liveVideoData.count)
                        return liveVideoData.subdata(in: offset..<end)
                    },
                    resume: BearyMediaResumeState(), progress: nil, onResumeState: nil,
                    isCancelled: { false }
                ) { liveResult in
                    switch liveResult {
                    case .failure(let error):
                        completion(.failure(error))
                    case .success(let live):
                        guard let response = BearyLANJSON.decode(BearyUploadResult.self, from: ["key": main.key, "live_key": live.key]) else {
                            completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN live upload reply does not decode")))))
                            return
                        }
                        completion(.success(response))
                    }
                }
            }
        }
    }

    func uploadMediaFile(
        fileURL: URL, mimeType: String, duration: Int, width: Int, height: Int,
        fileSize: Int, posterData: Data, resume: BearyMediaResumeState,
        progress: @escaping (_ sentBytes: Int64, _ totalBytes: Int64) -> Void,
        onResumeState: @escaping (_ state: BearyMediaResumeState) -> Void,
        isCancelled: @escaping () -> Bool,
        completion: @escaping (Result<BearyMediaUploadSuccess, APIError>) -> Void
    ) {
        let scope = MediaAdmission(self)
        guard scope.current, !isCancelled() else { return completion(.failure(.cancelled)) }
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else {
            completion(.failure(.network(URLError(.fileDoesNotExist))))
            return
        }
        runMediaSession(admission: scope,
            totalSize: fileSize, mimeType: mimeType, width: width, height: height,
            fingerprint: nil, previewData: posterData,
            readChunk: { offset, length in
                do {
                    try handle.seek(toOffset: UInt64(offset))
                    return try handle.read(upToCount: length)
                } catch {
                    return nil
                }
            },
            resume: resume, progress: progress, onResumeState: onResumeState,
            isCancelled: isCancelled
        ) { result in
            try? handle.close()
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let uploaded):
                completion(.success(BearyMediaUploadSuccess(key: uploaded.key, posterKey: uploaded.previewKey)))
            }
        }
    }
}

extension BearyLANMessage.Submission {
    func binding(_ inventory: BearyDiaryAttachmentStore.TransportInventory,
                 file: BearyEditorPreparedFile? = nil) -> Self {
        Self { send, busy in
            let gate = BearyPaths.restoreAdmission
            guard gate.beginAttachmentRead(matching: inventory.revision) != nil else { return false }
            defer { gate.endAttachmentRead() }
            guard inventory.current, file?.isUnchanged() != false else { return false }
            return self.attempt(send, busy)
        }
    }
}
