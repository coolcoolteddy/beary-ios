import CryptoKit
import Foundation
import Network
import Security
import UIKit

// O-2 拆分：本地库对端服务器（自 BearyLANSync.swift 纯搬移，零行为变化）

/// Local-store-backed peer server. Reads come straight from
/// BearyEntrySyncStore / BearyTrashSyncStore; writes apply through the same
/// upsert/merge entry points the sync loop uses, so a peer's data lands in
/// the same files the cloud path would have written.
final class BearyLANLocalStoreServer: BearyLANPeerServing {

    let accountId: Int

    /// 回收站 daysLeft 快照（R2 G-18）：与本机删帖同口径走动态
    /// 保留期（免费 30／Plus 90），不再写死 30。本文件编进单测
    /// target、BearyPlusGate 不在该 target 里，门控值经既有
    /// trashRetentionDaysProvider 注入（SceneDelegate 已注 PlusGate
    /// 口径）；游客桶 30，当前账号对不上／未注入按未知态 fail-safe
    /// 取 90，只晚不清、快照不误报短。实际过期清理走动态
    /// retentionDays，本值只是进桶快照。
    private var trashRetentionDays: Int {
        if accountId == SessionManager.localAccountId {
            return BearyPlusGateLogic.freeTrashRetentionDays
        }
        guard SessionManager.shared.currentUser?.id == accountId,
              let provider = BearyTombstonePropagation.trashRetentionDaysProvider
        else { return BearyPlusGateLogic.plusTrashRetentionDays }
        return provider()
    }

    init(accountId: Int) {
        self.accountId = accountId
    }

    func serveFetchEntries(
        scope: BearyAPI.Scope, limit: Int, before: Int?, beforeId: String?,
        completion: @escaping (Result<EntryList, APIError>) -> Void
    ) {
        // Local-first: everything stored locally is mine, so the scope does
        // not filter here; the sync loop pages with the same cursor it uses
        // against the cloud (created_at DESC, id DESC).
        // 失败闭口：loadAllEntries 回 nil 是存档读不出（无标记／损坏／
        // 总数对不上），不是「本地无日记」——真空是标记总数 0 时的空
        // 数组。回空成功会被请求方当成对端已清空，收尾清掉它已有的
        // 篇；回错误则请求方中止本轮、不清盘，下次 kick 重试。
        guard var entries = BearyEntrySyncStore.loadAllEntries(accountId: accountId) else {
            completion(.failure(.network(NSError(domain: "BearyLANSync", code: 2, userInfo: [NSLocalizedDescriptionKey: "local diary archive is unreadable"]))))
            return
        }
        entries.sort {
            if $0.createdAt != $1.createdAt { return ($0.createdAt ?? 0) > ($1.createdAt ?? 0) }
            return ($0.id ?? "") > ($1.id ?? "")
        }
        // 只留本机不下发（2026-12-09 暗格）：这篇不上云也不走局域网；
        // 已归档的要正常下发（带 archived=1 过去，对方才藏得起来）。
        entries = entries.filter { $0.isSyncable && !$0.isSample }
        // purge 墓碑恒胜：已彻底删除的篇不下发（本机副本应已
        // 随墓碑删掉，这里是纵深防御，防旧副本被对端拉回复活）。
        let purgedIds = BearyTombstoneStore.ids(.purge, accountId: accountId)
        if !purgedIds.isEmpty {
            entries = entries.filter { entry in
                guard let id = entry.id else { return true }
                return !purgedIds.contains(id)
            }
        }
        if let before {
            entries = entries.filter { entry in
                guard let created = entry.createdAt else { return false }
                if created != before { return created < before }
                return (entry.id ?? "") < (beforeId ?? "")
            }
        }
        let page = Array(entries.prefix(max(limit, 1)))
        guard let dicts = BearyLANJSON.array(from: page),
              let list = BearyLANJSON.decode(EntryList.self, from: ["entries": dicts]) else {
            completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "local entries do not re-decode")))))
            return
        }
        completion(.success(list))
    }

    func serveFetchEntry(id: String, completion: @escaping (Result<Entry, APIError>) -> Void) {
        guard let found = BearyEntrySyncStore.loadEntries(accountId: accountId, byIds: Set([id]))?.first else {
            completion(.failure(.notFound))
            return
        }
        // 只留本机不下发（2026-12-09 暗格）：单篇直取同样挡一道。
        guard found.isSyncable, !found.isSample else {
            completion(.failure(.notFound))
            return
        }
        completion(.success(found))
    }

    func serveFetchTrash(
        before: String?, beforeId: String?,
        completion: @escaping (Result<TrashPage, APIError>) -> Void
    ) {
        // 失败闭口（同 serveFetchEntries）：loadAll 回 nil 是回收站桶
        // 缺失／损坏，真空是空数组文件。回空成功会被请求方当成回收站
        // 已空、收尾清空它自己的桶；回错误则中止本轮、不清桶。
        guard var items = BearyTrashSyncStore.loadAll(accountId: accountId) else {
            completion(.failure(.network(NSError(domain: "BearyLANSync", code: 3, userInfo: [NSLocalizedDescriptionKey: "local trash archive is unreadable"]))))
            return
        }
        // 只留本机条目不下发：整条过滤，连存在与日期都不露（正文更不
        // 能经回收站同步出境）。
        items = items.filter { $0.isSyncable && !Entry.sampleEntryIds.contains($0.id) }
        items.sort {
            if $0.deletedAt != $1.deletedAt { return ($0.deletedAt ?? 0) > ($1.deletedAt ?? 0) }
            return $0.id > $1.id
        }
        if let before, let beforeMs = Int(before) {
            items = items.filter { item in
                guard let deleted = item.deletedAt else { return false }
                if deleted != beforeMs { return deleted < beforeMs }
                return item.id < (beforeId ?? "")
            }
        }
        let pageItems = Array(items.prefix(BearySyncTransportDefaults.pageLimit)).map { item -> TrashItem in
            // 暗格／上锁遮罩：条目下发前把标题／正文／图 keys 置空，
            // 只留 id／日期／剩余天数供对方对账；标记随编解码往返，
            // 对方行同样只显示占位（只留本机条目已整条过滤）。
            var masked = item
            // 完整 Entry 快照随下发（摆设审计第 6 条：对端恢复
            // 靠它还原全字段；配对对端是本人设备，暗格／上锁篇
            // 本就随日记腿同步，行展示仍靠 isVaulted／
            // isFaceLocked 占位、标题正文图 keys 照旧遮罩）。
            // 快照纯本地标记剥掉，与 iCloud 腿同口径。
            if var snapshot = masked.entrySnapshot,
               snapshot.id == item.id {
                snapshot.deviceOnly = nil
                snapshot.localOrigin = nil
                snapshot.serverBaselineFingerprint = nil
                snapshot.visibility = nil
                snapshot.isPublic = nil
                snapshot.mentionedUserId = nil
                snapshot.mentionedName = nil
                snapshot.authorId = nil
                snapshot.authorName = nil
                snapshot.authorAvatar = nil
                snapshot.authorHandle = nil
                snapshot.snippet = nil
                snapshot.authorCover = nil
                snapshot.videoUrl = nil
                snapshot.videoPosterUrl = nil
                snapshot.publishedAt = nil
                masked.entrySnapshot = snapshot
            } else {
                masked.entrySnapshot = nil
            }
            if !item.isContentVisible {
                masked.title = nil
                masked.content = nil
                masked.imageKeys = []
            }
            return masked
        }
        let hasMore = items.count > pageItems.count
        guard let dicts = BearyLANJSON.array(from: pageItems),
              let page = BearyLANJSON.decode(TrashPage.self, from: ["items": dicts, "has_more": hasMore]) else {
            completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "local trash does not re-decode")))))
            return
        }
        completion(.success(page))
    }

    func servePublishEntry(body: [String: Any], completion: @escaping (Result<BearyPublishResult, APIError>) -> Void) {
        var dict = body
        // 只留本机是纯本地标记（2026-12-09 暗格）：远端发来的 publish 绝不能
        // 给本机种上这个标记——对方的只留本机篇本就不该发过来，万一发了
        // 也在这里摘掉（落盘时 saveDay 的 nil 沿用旧值兜底）。
        dict.removeValue(forKey: "device_only")
        // 本地独有标记同理（片5）：对端的 localOrigin 不种到本机，
        // 本机旧值由 saveDay 的 nil 沿用兜底。
        dict.removeValue(forKey: "local_origin")
        // Piece 2: the lan id is deterministic in the client_req (see the
        // BearyLANIdMap header for the full rule). A retried publish of the
        // same entry therefore gets the same lan id and upserts instead of
        // duplicating; the receiver records lanId -> clientReq so the entry
        // can later reconcile to its cloud id.
        let clientReq = body["client_req"] as? String
        let entryId = BearyLANIdMap.lanId(forClientReq: clientReq)
        // purge 恒胜：墓碑在册的 id 不接受对端 publish 复活。
        guard !BearyTombstoneStore.ids(.purge, accountId: accountId).contains(entryId) else {
            completion(.failure(.notFound))
            return
        }
        // D24：对端日期在未来一年时钳到本机＋容差，响应回
        // 钳后值（原始值记侧表），不生成未来篇。
        let createdAtMs = Int(BearyClockClamp.clampMs(
            Int64(Self.createdAtMs(for: body)), kind: "entry",
            id: entryId, field: "createdAt"))
        dict["id"] = entryId
        dict["created_at"] = createdAtMs
        dict["publish_at"] = createdAtMs
        dict.removeValue(forKey: "client_req")
        dict.removeValue(forKey: "date")
        dict.removeValue(forKey: "publish_quote")
        guard let entry = BearyLANJSON.decode(Entry.self, from: dict),
              BearyEntrySyncStore.upsertEntry(accountId: accountId, entry: entry),
              let response = BearyLANJSON.decode(BearyPublishResult.self, from: ["id": entryId, "publish_at": createdAtMs]) else {
            completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN publish could not be stored")))))
            return
        }
        BearyLANIdMap.notePublished(accountId: accountId, lanId: entryId, clientReq: clientReq)
        completion(.success(response))
    }

    func serveUpdateEntry(id: String, body: [String: Any], completion: @escaping (Result<Void, APIError>) -> Void) {
        // purge 恒胜：离线编辑遇墓碑不落盘、不推回。
        guard !BearyTombstoneStore.ids(.purge, accountId: accountId).contains(id) else {
            completion(.failure(.notFound))
            return
        }
        guard let existing = BearyEntrySyncStore.loadEntries(accountId: accountId, byIds: Set([id]))?.first,
              var dict = BearyLANJSON.dictionary(from: existing) else {
            completion(.failure(.notFound))
            return
        }
        // Overlay the caller's fields; explicit nulls clear (mirror the
        // cloud update body: a null value means "remove this field").
        for (key, value) in body {
            if value is NSNull {
                dict.removeValue(forKey: key)
            } else {
                dict[key] = value
            }
        }
        if let video = body["video"] as? [String: Any] {
            dict["video_key"] = video["key"]
            dict["video_poster_key"] = video["poster_key"]
            dict["video_duration"] = video["duration"]
        }
        if let liveVideos = body["live_videos"] as? [String: String] {
            dict["live_videos"] = liveVideos
        }
        // 只留本机是纯本地标记（2026-12-09 暗格）：远端 update 绝不能给本机
        // 种上这个标记（本机旧值由 saveDay 的 nil 沿用旧值兜底，不丢）。
        dict.removeValue(forKey: "device_only")
        dict.removeValue(forKey: "local_origin")
        dict["updated_at"] = Date.nowMs
        guard let entry = BearyLANJSON.decode(Entry.self, from: dict),
              BearyEntrySyncStore.upsertEntry(accountId: accountId, entry: entry) else {
            completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN update could not be stored")))))
            return
        }
        completion(.success(()))
    }

    func serveDeleteEntry(id: String, completion: @escaping (Result<Void, APIError>) -> Void) {
        BearyEntrySync.shared.runDiaryDiskWriteResult(accountId: accountId, work: { [self] () -> Result<Void, APIError> in
            guard let entries = BearyEntrySyncStore.loadEntries(accountId: accountId, byIds: [id]) else {
                return .failure(.network(URLError(.cannotOpenFile)))
            }
            guard let entry = entries.first(where: { $0.id == id }) else {
                // A committed previous delete is idempotent; unknown state is not success.
                guard let trash = BearyTrashSyncStore.completeExportItems(accountId: accountId) else {
                    return .failure(.network(URLError(.cannotOpenFile)))
                }
                if let item = trash.first(where: { $0.id == id }), item.isSyncable { return .success(()) }
                return .failure(.notFound)
            }
            guard entry.isSyncable else { return .failure(.notFound) }
            guard BearyTombstonePropagation.writeDeleteTombstone(
                accountId: accountId, entry: entry, retentionDays: trashRetentionDays) else {
                return .failure(.network(URLError(.cannotWriteToFile)))
            }
            return .success(())
        }, completion: { completion($0 ?? .failure(.network(URLError(.cancelled)))) })
    }

    func servePurgeTrash(id: String, commitIfAuthorized: @escaping BearyLANPurgeCommitGate,
                         completion: @escaping (Result<Void, APIError>) -> Void) {
        guard BearyDiaryAttachmentStore.isValidSyncId(id) else {
            completion(.failure(.notFound))
            return
        }
        // The incoming transport has already checked its live authenticated
        // connection. Keep its auth/route generation when entering the disk
        // queue; a revoked peer must not leave a queued destructive write.
        let authority = BearyTransportCommitIdentity.captureLANPeer(accountId: accountId)
        let admission = BearyTombstonePropagation.CleanupAdmission.capture(accountId, scope: .transport)
        BearyEntrySync.shared.runDiaryDiskWriteResult(accountId: accountId, work: { [self] () -> Result<Void, APIError> in
            guard let admission else { return .failure(.network(URLError(.cancelled))) }
            let ticket = admission.ticket
            func authorized() -> Bool {
                authority.isCurrentLANPeer() && admission.valid(self.accountId)
            }
            return BearyLocalClearDurableState.withLocalMutation(ticket) { () -> Result<Void, APIError> in
                guard authorized() else { return .failure(.network(URLError(.cancelled))) }
                // Check live ownership even when the target also exists in trash;
                // a partially moved private replica must never be deleted by a peer.
                guard let owners = BearyEntrySyncStore.strictPurgeOwners(accountId: accountId, matching: [id]) else {
                    return .failure(.network(URLError(.cannotOpenFile)))
                }
                guard owners.rows.isEmpty else { return .failure(.notFound) }
                // Unreadable evidence or orphan media must remain retryable.
                guard let trash = BearyTrashSyncStore.rawPurgeItems(accountId: accountId),
                      let media = BearyDiaryAttachmentStore.purgeMedia(account: accountId),
                      let pending = BearyTombstoneStore.pendingCleanup(accountId) else {
                    return .failure(.network(URLError(.cannotOpenFile)))
                }
                if media.ordinary.contains(id), !media.foreign.contains(id),
                   !trash.contains(where: { $0.id == id }), !pending.contains(id) {
                    return .failure(.network(URLError(.cannotOpenFile)))
                }
                guard BearyTombstonePropagation.protectedReplicas(owners.rows, trash, [id], account: accountId, media: media).isEmpty else {
                    return .failure(.notFound)
                }
                let owner = commitIfAuthorized {
                    guard authorized() else { return .failure(.network(URLError(.cancelled))) }
                    switch BearyTrashSyncStore.purgePeerItem(accountId: accountId, entryId: id, authorized: authorized) {
                    case .protected:
                        return .failure(.notFound)
                    case .failed:
                        return .failure(.network(URLError(.cannotWriteToFile)))
                    case .committed:
                        return .success(())
                    }
                }
                guard let owner else { return .failure(.network(URLError(.cancelled))) }
                if case .failure = owner { return owner }
                // Keep trash as owner evidence across interrupted media cleanup.
                return commitIfAuthorized {
                    guard authorized() else { return .failure(.network(URLError(.cancelled))) }
                    func stillProven() -> Bool {
                        authorized() && BearyTombstoneStore.pendingCleanup(accountId)?.contains(id) == true && authorized()
                    }
                    guard let raw = BearyTrashSyncStore.rawPurgeItems(accountId: accountId),
                          BearyTombstoneStore.pendingCleanup(accountId)?.contains(id) == true,
                          raw.allSatisfy({ $0.id != id || BearyTrashSyncStore.ownsPurgeItem($0, account: accountId, peer: true) }),
                          BearyDiaryAttachmentStore.deleteEntryAttachmentsForVerifiedPurge(
                            entryId: id, accountId: accountId, mayRemove: stillProven),
                          authorized(),
                          BearyTrashSyncStore.removeItem(accountId: accountId, entryId: id, purgePeer: true, authorized: stillProven),
                          BearyTrashSyncStore.rawPurgeItems(accountId: accountId)?.contains(where: { $0.id == id }) == false,
                          authorized(), BearyTombstoneStore.acknowledgeCleanup(id, account: accountId, authorized: authorized) else {
                        return .failure(.network(URLError(.cannotWriteToFile)))
                    }
                    guard authorized() else { return .failure(.network(URLError(.cancelled))) }
                    return .success(())
                } ?? .failure(.network(URLError(.cancelled)))
            } ?? .failure(.network(URLError(.cancelled)))
        }, completion: { completion($0 ?? .failure(.network(URLError(.cancelled)))) })
    }

    /// Only withdraw local replicas; do not create diary or attachment
    /// tombstones. This is retryable and idempotent even if a preceding
    /// attempt removed only part of the replica.
    func serveRevokeReplica(id: String, completion: @escaping (Result<Void, APIError>) -> Void) {
        guard BearyDiaryAttachmentStore.isValidSyncId(id) else {
            completion(.failure(.http(400, nil)))
            return
        }
        let authority = BearyTransportCommitIdentity.captureLANPeer(accountId: accountId)
        BearyEntrySync.shared.runDiaryDiskWrite(accountId: accountId) {
            let accountId = self.accountId
            guard authority.isCurrentLANPeer(), let owners = BearyEntrySyncStore.strictPurgeOwners(accountId: accountId, matching: [id]),
                  let trash = BearyTrashSyncStore.rawPurgeItems(accountId: accountId),
                  let media = BearyDiaryAttachmentStore.purgeMedia(account: accountId) else {
                completion(.failure(.network(URLError(.cannotOpenFile))))
                return
            }
            // A device-exclusive diary or trash snapshot belongs to this
            // device. Never delete it or its attachments on a peer request.
            guard !BearyTombstonePropagation.protectedReplicas(owners.rows, trash, [id], account: accountId, media: media).contains(id) else {
                completion(.failure(.notFound))
                return
            }
            guard owners.removeSyncable([id], current: authority.isCurrentLANPeer), authority.isCurrentLANPeer(),
                  BearyDiaryAttachmentStore.revokeEntryAttachmentReplica(entryId: id, accountId: accountId),
                  authority.isCurrentLANPeer(), BearyTrashSyncStore.removeItem(accountId: accountId, entryId: id, purgePeer: true, authorized: authority.isCurrentLANPeer) else {
                completion(.failure(.network(URLError(.cannotWriteToFile))))
                return
            }
            completion(.success(()))
        }
    }

    func serveRestoreTrash(id: String, completion: @escaping (Result<Void, APIError>) -> Void) {
        BearyEntrySync.shared.runDiaryDiskWriteResult(accountId: accountId, work: { [self] () -> Result<Void, APIError> in
            guard let trash = BearyTrashSyncStore.completeExportItems(accountId: accountId),
                  let entries = BearyEntrySyncStore.loadEntries(accountId: accountId, byIds: [id])
            else { return .failure(.network(URLError(.cannotOpenFile))) }
            let item = trash.first(where: { $0.id == id })
            if let item, !item.isSyncable { return .failure(.notFound) }
            if let live = entries.first(where: { $0.id == id }) {
                guard live.isSyncable else { return .failure(.notFound) }
                guard item == nil || BearyTombstonePropagation.writeRestore(accountId: accountId, entry: live)
                else { return .failure(.network(URLError(.cannotWriteToFile))) }
                return .success(())
            }
            guard let item else { return .failure(.notFound) }
            guard var entry = item.entrySnapshot ?? BearyEntrySyncStore.entryFromTrashItem(item) else {
                return .failure(.network(URLError(.cannotDecodeContentData)))
            }
            if item.isVaulted { entry.archived = 1 }
            if item.isFaceLocked { entry.faceLocked = 1 }
            if item.isLocalOrigin { entry.localOrigin = true }
            entry.updatedAt = Date.nowMs
            guard BearyTombstonePropagation.writeRestore(accountId: accountId, entry: entry) else {
                return .failure(.network(URLError(.cannotWriteToFile)))
            }
            return .success(())
        }, completion: { completion($0 ?? .failure(.network(URLError(.cancelled)))) })
    }

    /// 无快照回收站条目拼 Entry（字段以 TrashItem 为限）。
    func serveSyncBookmarks(_ records: [BearyBookmarkSyncRecord], admission: UUID,
                            commitIfAuthorized: @escaping BearyBookmarkSyncStore.RemoteCommitGate,
                            completion: @escaping (Result<[BearyBookmarkSyncRecord], APIError>) -> Void) {
        // 对端发来的已由对端过滤（只留本机不发出），本机照单合并；
        // 回去的是本机全集（syncRecords 自带只留本机过滤）。
        let outcome = BearyBookmarkSyncStore.mergeRemote(
            records, accountId: accountId, admission: admission, commitIfAuthorized: { commit in
                commitIfAuthorized {
                    guard (SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId) == self.accountId
                    else { return .stale }
                    return commit()
                }
            })
        guard outcome == .changed || outcome == .unchanged else {
            completion(.failure(.network(URLError(outcome == .stale ? .cancelled : .cannotWriteToFile))))
            return
        }
        guard let merged = BearyBookmarkSyncStore.syncRecordsIfReadable(accountId: accountId) else {
            completion(.failure(.network(URLError(.cannotDecodeContentData))))
            return
        }
        guard BearyBookmarkSyncStore.remoteAdmissionIsCurrent(admission) else {
            completion(.failure(.network(URLError(.cancelled))))
            return
        }
        completion(.success(merged))
    }

    func serveSyncSettings(_ entries: [BearySettingsSyncEntry], completion: @escaping (Result<[BearySettingsSyncEntry], APIError>) -> Void) {
        guard let merged = BearySettingsSyncExchangeHook.handler?(entries, accountId) else {
            completion(.failure(.network(NSError(domain: "BearyLANSync", code: 0, userInfo: [NSLocalizedDescriptionKey: "settings bucket owner mismatch"]))))
            return
        }
        completion(.success(merged))
    }

    func serveSyncDrafts(_ records: [BearyDraftSyncRecord], phase: String, presentHashes: [String],
                         owner: BearyDraftExchangeOwner, completion: @escaping (Result<(merged: [BearyDraftSyncRecord], wantHashes: [String], offerHashes: [String]), APIError>) -> Void) {
        if phase == "negotiate" {
            guard let outcome = BearyDraftSync.shared.serveNegotiate(
                remote: records, presentHashes: presentHashes,
                accountId: accountId, owner: owner) else {
                completion(.failure(.network(NSError(domain: "BearyLANSync", code: 0, userInfo: [NSLocalizedDescriptionKey: "draft store unavailable"]))))
                return
            }
            completion(.success(outcome))
            return
        }
        guard let merged = BearyDraftSync.shared.serveExchange(remote: records, accountId: accountId, owner: owner) else {
            completion(.failure(.network(NSError(domain: "BearyLANSync", code: 0, userInfo: [NSLocalizedDescriptionKey: "draft store unavailable"]))))
            return
        }
        completion(.success((merged: merged, wantHashes: [], offerHashes: [])))
    }

    func serveSyncTemplates(_ records: [BearyTemplateSyncRecord], completion: @escaping (Result<[BearyTemplateSyncRecord], APIError>) -> Void) {
        guard let merged = BearyTemplateSync.shared.serveExchange(remote: records, accountId: accountId) else {
            completion(.failure(.network(NSError(domain: "BearyLANSync", code: 0, userInfo: [NSLocalizedDescriptionKey: "template store unavailable"]))))
            return
        }
        completion(.success(merged))
    }

    func serveSyncBooks(_ set: BearyBookSyncSet, completion: @escaping (Result<BearyBookSyncSet, APIError>) -> Void) {
        guard let merged = BearyBookSync.shared.serveExchange(remote: set, accountId: accountId) else {
            completion(.failure(.network(NSError(domain: "BearyLANSync", code: 0, userInfo: [NSLocalizedDescriptionKey: "book store unavailable"]))))
            return
        }
        completion(.success(merged))
    }

    func serveSyncPurges(_ records: [BearyPurgeSyncRecord], completion: @escaping (Result<[BearyPurgeSyncRecord], APIError>) -> Void) {
        // 全集交换：对端墓碑并入本机（记墓碑＋删本地活篇/
        // 回收站/附件，purge 恒胜），回本机合并后全集；
        // 只留本机墓碑不外发（purgeRecords 已过滤）。
        let admission = BearyTombstonePropagation.CleanupAdmission.capture(accountId, scope: .transport)
        let authority = BearyTransportCommitIdentity.captureLANPeer(accountId: accountId)
        BearyEntrySync.shared.runLANPurgeExchange(accountId: accountId, onRetired: {
            completion(.failure(.network(URLError(.cannotWriteToFile))))
        }) { invalidate in
            guard BearyTombstonePropagation.applyRemotePurgesConfirmed(
                records, accountId: self.accountId, admission: admission,
                willInvalidateDiary: invalidate, current: authority.isCurrentLANPeer) != nil else {
                completion(.failure(.network(URLError(.cannotWriteToFile))))
                return
            }
            completion(.success(
                BearyTombstoneStore.purgeRecords(accountId: self.accountId)))
        }
    }

    func serveSyncAttachments(_ records: [BearyAttachmentSyncRecord], phase: String, presentHashes: [String], completion: @escaping (Result<(merged: [BearyAttachmentSyncRecord], wantHashes: [String], offerHashes: [String]), APIError>) -> Void) {
        // 排除集现算（negotiate/commit 各算一次，飞行期
        // 改只留本机在 commit 前生效）；算不出失败关闭。
        guard let proof = BearyEntrySync
            .diaryAdmission(accountId: accountId) else {
            completion(.failure(.network(NSError(domain: "BearyLANSync", code: 4, userInfo: [NSLocalizedDescriptionKey: "attachment exclusion set is unreadable"]))))
            return
        }
        let excluded = proof.excluded
        let format = DiaryStamp.enabled && ["negotiate.shelf1","commit.shelf1"].contains(phase)
            ? BearyDiaryAttachmentStore.shelfFormat : nil
        let admission = BearyPaths.restoreAdmission
        guard let inventory = BearyDiaryAttachmentStore.transportInventory(accountId: accountId, proof: proof),
              admission.beginAttachmentRead(matching: inventory.revision) != nil else {
            completion(.failure(.cancelled))
            return
        }
        defer { admission.endAttachmentRead() }
        guard inventory.current else { completion(.failure(.cancelled)); return }
        let local = BearyDiaryAttachmentStore.transportRows(inventory.records, format: format)
        // D24：预合并与落盘同口径先钳未来时间戳。
        let records = records.map { BearyClockClamp.attachment($0) }
        var merged = BearyAttachmentSyncRecord.merge(
            local: local,
            remote: records.filter { !excluded.contains($0.entryId) })
        if phase == "negotiate" || phase == "negotiate.shelf1" {
            // negotiate 合并结果先落本机库（excluded 口径
            // 同 commit）：只合并返回不落库，远端记录只活
            // 在响应里、主机本地永不收敛。meta 先行、字节
            // 后补同 applyRemoteAttachments 既有口径；落盘
            // 失败整轮失败，不拿没落盘的合并集算 want/offer。
            guard let applied = BearyDiaryAttachmentStore
                .applyRemoteAttachments(
                    records, accountId: accountId,
                    excludedEntryIds: excluded, inventory: inventory) else {
                completion(.failure(.network(NSError(domain: "BearyLANSync", code: 5, userInfo: [NSLocalizedDescriptionKey: "attachment apply could not be stored"]))))
                return
            }
            merged = BearyDiaryAttachmentStore.transportRows(applied.filter { proof.permits(.attachment, $0.entryId) },format: format)
            let present = Set(presentHashes)
            let live = merged.filter { $0.deleted == 0 }
            let missingHere = Set(BearyDiaryAttachmentStore
                .missingByteRecords(live, accountId: accountId)
                .map { $0.contentHash })
            let want = live.map { $0.contentHash }.filter {
                missingHere.contains($0) && present.contains($0)
            }
            let offer = live.map { $0.contentHash }.filter {
                !present.contains($0) && !missingHere.contains($0)
            }
            // 同一字节被多条记录引用时哈希只下发一份；
            // 排序让清单顺序确定（Set 本身无序）。
            completion(.success((merged: merged,
                                 wantHashes: Array(Set(want)).sorted(),
                                 offerHashes: Array(Set(offer)).sorted())))
            return
        }
        // commit：字节已先行落媒体缓存，装入附件目录后合并 meta。
        for record in BearyDiaryAttachmentStore.missingByteRecords(
            merged, accountId: accountId) {
            if let cached = BearyCloudKitSync.localMediaFileURL(
                forKey: record.contentHash) {
                _ = BearyDiaryAttachmentStore.installAttachmentFile(
                    from: cached, record: record, accountId: accountId)
            }
        }
        guard let applied = BearyDiaryAttachmentStore
            .applyRemoteAttachments(
                records, accountId: accountId,
                excludedEntryIds: excluded, inventory: inventory) else {
            completion(.failure(.network(NSError(domain: "BearyLANSync", code: 5, userInfo: [NSLocalizedDescriptionKey: "attachment apply could not be stored"]))))
            return
        }
        completion(.success((merged: BearyDiaryAttachmentStore.transportRows(applied.filter { proof.permits(.attachment, $0.entryId) },format: format), wantHashes: [],
                             offerHashes: [])))
    }

    func serveSyncProfileAssets(_ set: BearyProfileAssetsSet, avatarData: Data?, completion: @escaping (Result<(set: BearyProfileAssetsSet, avatarData: Data?), APIError>) -> Void) {
        // 先落字节再合并记录：字节哈希与对端记录对不上即丢弃字节
        // （记录照常合并，显示走首字母占位，等下一轮补齐）。
        if let avatarData, let hash = set.avatar.hash {
            _ = BearyProfileAssetsStore.storeAssetData(avatarData, expectedHash: hash)
        }
        _ = BearyProfileAssetsStore.adoptGuestAvatarIfNeeded(accountId: accountId)
        _ = BearyProfileAssetsStore.adoptGuestCommentsIfNeeded(accountId: accountId)
        _ = BearyProfileAssetsStore.applyRemote(set, accountId: accountId)
        // 回去的是合并后外发集（只留本机篇评论滤掉，与收藏腿
        // syncRecords 同口径）＋合并后头像的本机字节。
        let merged = BearyProfileAssetsStore.syncSet(accountId: accountId)
        // 调用方凭它补齐自己缺的字节，一次往返双向收敛。
        let replyData = merged.avatar.hash.flatMap { BearyProfileAssetsStore.assetData(forHash: $0) }
        completion(.success((set: merged, avatarData: replyData)))
    }

    /// created_at for a LAN-published entry: the "date" field (YYYY-MM-DD)
    /// keeps its day, at the current time of day in the entry's time zone;
    /// without a date, now.
    private static func createdAtMs(for body: [String: Any]) -> Int {
        let nowMs = Date.nowMs
        guard let dateString = body["date"] as? String else { return nowMs }
        let tzName = body["tz_name"] as? String
        let timeZone = TimeZone(identifier: tzName ?? "") ?? TimeZone(identifier: "Asia/Shanghai") ?? TimeZone.current
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        guard let day = formatter.date(from: dateString) else { return nowMs }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let nowComponents = calendar.dateComponents([.hour, .minute, .second], from: Date())
        let merged = calendar.date(
            bySettingHour: nowComponents.hour ?? 0,
            minute: nowComponents.minute ?? 0,
            second: nowComponents.second ?? 0, of: day
        ) ?? day
        return Int(merged.timeIntervalSince1970 * 1000)
    }
}
