import CryptoKit
import Foundation
import Network
import Security
import UIKit

// O-2 拆分：入站消息（自 BearyLANSync.swift 纯搬移，零行为变化）

// MARK: - 入站消息

extension BearyLANSync {

    // Capture BEFORE deriving a response or encoding a request. No disk work,
    // JSON, peer lookup or callback inside the shared writer locks.
    func exportSubmission(on connection: BearyLANConnection, rows: Bool, profile: Bool = false) -> BearyLANMessage.Submission {
        let retirement = BearyEntrySyncStore.RowSnapshot.exportRetirement
        let peer = BearyTransportCommitIdentity.captureLANPeer(accountId: accountId)
        let revision = profile ? BearyProfileAssetsStore.cardRevision() : nil
        let source = rows ? BearyEntrySyncStore.RowSnapshot.capture() : nil
        return BearyLANMessage.Submission { [weak self, weak connection] send, busy in
            guard let self, let connection else { return false }
            return self.transportLifetime.performIfActive {
                guard self.isLifecycleActive, self.liveConnection() === connection,
                      peer.isCurrentLANPeer() else { return false }
                if profile, revision == nil || revision != BearyProfileAssetsStore.cardRevision() { return false }
                guard rows else { send(); return true }
                return source?.submitExport(send, retirement: retirement, onBusy: busy) == true
            } ?? false
        }
    }

    // MARK: Incoming messages (server side)

    func handleIncomingMessage(_ message: BearyLANMessage, from connection: BearyLANConnection) {
        guard isLifecycleActive else { connection.close(); return }
        if message.kind == BearyLANMessage.Kind.request, message.op == Self.opHello {
            // peerAccountId is not validated (single bucket; absent reads
            // as 0); isPairingValid checks the pairing + PSK only. Our
            // reply still carries our uid for older peers.
            let peerAccountId = message.payload?["accountId"] as? Int ?? 0
            guard let payload = message.payload,
                  let peerDeviceId = payload["peerDeviceId"] as? String,
                  let proto = payload["proto"] as? Int,
                  proto == BearyLANConstants.protocolVersion,
                  pairingManager.isPairingValid(accountId: accountId, peerDeviceId: peerDeviceId, peerAccountId: peerAccountId) else {
                reply(to: message, payload: nil, errorCode: "failed", on: connection)
                dropPendingConnection(connection)
                connection.close()
                return
            }
            let key = ObjectIdentifier(connection)
            lock.lock()
            pendingHellos.removeValue(forKey: key)?.cancel()
            pendingConnections.removeValue(forKey: key)
            let alreadyConnected = currentConnection != nil
            lock.unlock()
            reply(to: message, payload: [
                "peerDeviceId": pairingManager.localPeerID,
                "peerDeviceName": pairingManager.localDeviceName,
                "accountId": accountId,
                "proto": BearyLANConstants.protocolVersion,
            ], errorCode: nil, on: connection)
            guard !alreadyConnected else {
                // A second peer connected while one is live: answer the hello
                // (so it knows we are here) but do not adopt it. Close after
                // a beat so the reply flushes first.
                Self.queue.asyncAfter(deadline: .now() + 1) {
                    connection.close()
                }
                return
            }
            let peerDeviceName = payload["peerDeviceName"] as? String
            lock.lock()
            currentConnection = connection
            let peer = PeerInfo(
                peerDeviceId: peerDeviceId, peerDeviceName: peerDeviceName,
                interfaceDescription: connection.currentInterfaceDescription
            )
            currentPeer = peer
            lock.unlock()
            stopBrowser()
            connection.noteAdoptedSession(
                direction: "incoming", peerID: peerDeviceId, peerName: peerDeviceName,
                interfaceDescription: peer.interfaceDescription
            )
            onAvailabilityChanged?(true)
            onPeerConnected?(peer)
            return
        }
        guard message.kind == BearyLANMessage.Kind.request, let op = message.op else { return }
        guard liveConnection() === connection else { connection.close(); return }
        let mediaScope = (op == Self.opFetchMediaBytes || op == Self.opFetchAttachmentBytes || op == Self.opFetchProfileAsset)
            ? MediaAdmission(self, profile: op == Self.opFetchProfileAsset) : nil
        var bound = message
        let needsRows = [Self.opFetchEntries, Self.opFetchEntry, Self.opFetchTrash,
                         Self.opSyncBooks, Self.opSyncBookmarks, Self.opSyncProfileAssets,
                         Self.opFetchProfileAsset, Self.opSyncAttachments, Self.opFetchAttachmentBytes]
        bound.submission = exportSubmission(on: connection, rows: needsRows.contains(op),
            profile: op == Self.opFetchProfileAsset || (op == Self.opSyncProfileAssets && message.payload?["phase"] as? String == "negotiate"))
        if let mediaScope, let ticket = bound.submission {
            bound.submission = mediaScope.bind(ticket, on: self)
        }
        let message = bound
        let payload = message.payload ?? [:]
        switch op {
        case Self.opFetchEntries:
            let scope = scopeFromRaw(payload["scope"] as? String)
            peerServer.serveFetchEntries(
                scope: scope, limit: payload["limit"] as? Int ?? BearySyncTransportDefaults.pageLimit,
                before: payload["before"] as? Int, beforeId: payload["beforeId"] as? String
            ) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success(let list):
                    guard let dicts = BearyLANJSON.array(from: list.entries ?? []) else {
                        self.reply(to: message, payload: nil, errorCode: "failed", on: connection)
                        return
                    }
                    self.reply(to: message, payload: ["entries": dicts], errorCode: nil, on: connection)
                case .failure(let error):
                    self.reply(to: message, payload: nil, errorCode: Self.errorCode(for: error), on: connection)
                }
            }
        case Self.opFetchEntry:
            guard let id = payload["id"] as? String else {
                reply(to: message, payload: nil, errorCode: "failed", on: connection)
                return
            }
            peerServer.serveFetchEntry(id: id) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success(let entry):
                    self.reply(to: message, payload: BearyLANJSON.dictionary(from: entry), errorCode: nil, on: connection)
                case .failure(let error):
                    self.reply(to: message, payload: nil, errorCode: Self.errorCode(for: error), on: connection)
                }
            }
        case Self.opFetchTrash:
            peerServer.serveFetchTrash(before: payload["before"] as? String, beforeId: payload["beforeId"] as? String) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success(let page):
                    guard let dicts = BearyLANJSON.array(from: page.items) else {
                        self.reply(to: message, payload: nil, errorCode: "failed", on: connection)
                        return
                    }
                    self.reply(to: message, payload: ["items": dicts, "has_more": page.hasMore], errorCode: nil, on: connection)
                case .failure(let error):
                    self.reply(to: message, payload: nil, errorCode: Self.errorCode(for: error), on: connection)
                }
            }
        case Self.opPublishEntry:
            peerServer.servePublishEntry(body: payload) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success(let response):
                    guard let id = response.id else {
                        self.reply(to: message, payload: nil, errorCode: "failed", on: connection)
                        return
                    }
                    var payload: [String: Any] = ["id": id]
                    if let publishAt = response.publishAt { payload["publish_at"] = publishAt }
                    self.reply(to: message, payload: payload, errorCode: nil, on: connection)
                case .failure(let error):
                    self.reply(to: message, payload: nil, errorCode: Self.errorCode(for: error), on: connection)
                }
            }
        case Self.opUpdateEntry:
            guard let id = payload["id"] as? String else {
                reply(to: message, payload: nil, errorCode: "failed", on: connection)
                return
            }
            peerServer.serveUpdateEntry(id: id, body: payload) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success:
                    self.reply(to: message, payload: [:], errorCode: nil, on: connection)
                case .failure(let error):
                    self.reply(to: message, payload: nil, errorCode: Self.errorCode(for: error), on: connection)
                }
            }
        case Self.opDeleteEntry:
            guard let id = payload["id"] as? String else {
                reply(to: message, payload: nil, errorCode: "failed", on: connection)
                return
            }
            peerServer.serveDeleteEntry(id: id) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success:
                    self.reply(to: message, payload: [:], errorCode: nil, on: connection)
                case .failure(let error):
                    self.reply(to: message, payload: nil, errorCode: Self.errorCode(for: error), on: connection)
                }
            }
        case Self.opPurgeTrash:
            guard let id = payload["id"] as? String else {
                reply(to: message, payload: nil, errorCode: "failed", on: connection)
                return
            }
            peerServer.servePurgeTrash(id: id, commitIfAuthorized: { [weak self, weak connection] commit in
                guard let self, let connection else { return nil }
                // Life -> connection -> disk publication. Do not call
                // liveConnection() from inside the connection lock.
                return self.transportLifetime.performIfActive {
                    self.lock.lock()
                    defer { self.lock.unlock() }
                    guard self.currentConnection === connection,
                          let peerId = self.currentPeer?.peerDeviceId,
                          self.pairingManager.pairedDevices(accountId: self.accountId)
                            .contains(where: { $0.peerDeviceId == peerId })
                    else { return .failure(.network(URLError(.cancelled))) }
                    return commit()
                }
            }) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success:
                    self.reply(to: message, payload: [:], errorCode: nil, on: connection)
                case .failure(let error):
                    self.reply(to: message, payload: nil, errorCode: Self.errorCode(for: error), on: connection)
                }
            }
        case Self.opRevokeReplica:
            guard let id = payload["id"] as? String else {
                reply(to: message, payload: nil, errorCode: "failed", on: connection)
                return
            }
            peerServer.serveRevokeReplica(id: id) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success:
                    self.reply(to: message, payload: [:], errorCode: nil, on: connection)
                case .failure(let error):
                    self.reply(to: message, payload: nil, errorCode: Self.errorCode(for: error), on: connection)
                }
            }
        case Self.opRestoreTrash:
            guard let id = payload["id"] as? String else {
                reply(to: message, payload: nil, errorCode: "failed", on: connection)
                return
            }
            peerServer.serveRestoreTrash(id: id) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success:
                    self.reply(to: message, payload: [:], errorCode: nil, on: connection)
                case .failure(let error):
                    self.reply(to: message, payload: nil, errorCode: Self.errorCode(for: error), on: connection)
                }
            }
        case Self.opSyncBookmarks:
            // Capture request admission before decoding or waiting for a commit.
            let admission = BearyBookmarkSyncStore.remoteAdmission()
            let ownerId = SessionManager.shared.currentUser?.id
            let ownerGeneration = SessionManager.shared.currentSessionGeneration
            let ownerEpoch = BearyAPI.shared.authEpoch // local-first: allow read-only local auth epoch; no request
            guard let dicts = payload["bookmarks"] as? [[String: Any]],
                  let list = BearyLANJSON.decode(BearyBookmarkSyncList.self, from: ["bookmarks": dicts]) else {
                reply(to: message, payload: nil, errorCode: "failed", on: connection)
                return
            }
            peerServer.serveSyncBookmarks(list.bookmarks, admission: admission, commitIfAuthorized: { [weak self, weak connection] commit in
                guard let self, let connection else { return nil }
                return self.transportLifetime.performIfActive {
                    self.lock.lock()
                    defer { self.lock.unlock() }
                    guard self.currentConnection === connection,
                          let peerId = self.currentPeer?.peerDeviceId,
                          self.pairingManager.pairedDevices(accountId: self.accountId)
                            .contains(where: { $0.peerDeviceId == peerId }),
                          SessionManager.shared.currentUser?.id == ownerId,
                          SessionManager.shared.currentSessionGeneration == ownerGeneration,
                          BearyAPI.shared.authEpoch == ownerEpoch // local-first: allow read-only local auth epoch; no request
                    else { return .stale }
                    return commit()
                }
            }) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success(let merged):
                    guard let dicts = BearyLANJSON.array(from: merged) else {
                        self.reply(to: message, payload: nil, errorCode: "failed", on: connection)
                        return
                    }
                    self.reply(to: message, payload: ["bookmarks": dicts], errorCode: nil, on: connection)
                case .failure(let error):
                    self.reply(to: message, payload: nil, errorCode: Self.errorCode(for: error), on: connection)
                }
            }
        case Self.opSyncProfileAssets:
            guard let setDict = payload["profileAssets"] as? [String: Any],
                  let set = BearyLANJSON.decode(BearyProfileAssetsSet.self, from: setDict) else {
                reply(to: message, payload: nil, errorCode: "failed", on: connection)
                return
            }
            let avatarData = (payload["avatarDataBase64"] as? String)
                .flatMap { Data(base64Encoded: $0) }
            if payload["phase"] as? String == "negotiate" {
                // 协商阶段（评论图字节）：
                // 只算合并预览、不落记录。wantHashes＝合并后
                // 活评论图里本机缺字节、对方有字节的，对方随后走
                // 媒体会话逐份推（整库内联会爆 16MB 帧上限）；
                // offerHashes＝本机有字节、对方缺的，对方逐份
                // fetchProfileAsset 拉。字节都落盘验哈希后，对方再发
                // commit 阶段正式合并——先字节、后记录。旧对端不发
                // phase，走下面 commit 旧路；旧对端 present 清单含
                // 已删的表情哈希时自然忽略，评论图走 offer 拉取照常补齐。
                // 本机集走外发过滤（只留本机篇评论不进预览与清单）。
                let present = Set(payload["presentEmojiHashes"] as? [String] ?? [])
                let localSet = BearyProfileAssetsStore.syncSet(accountId: accountId)
                var merged = BearyProfileAssetsSet.merge(local: localSet, remote: set)
                let proof = BearyEntrySync.diaryAdmission(accountId: accountId)
                merged.comments.removeAll { proof?.permits(.comment, $0.entryId) != true }
                guard let dict = BearyLANJSON.dictionary(from: merged) else {
                    reply(to: message, payload: nil, errorCode: "failed", on: connection)
                    return
                }
                let assetHashes = merged.liveCommentImageHashes
                let want = assetHashes.filter {
                    present.contains($0) && !BearyProfileAssetsStore.hasAssetData(forHash: $0)
                }
                let offer = assetHashes.filter {
                    !present.contains($0) && BearyProfileAssetsStore.hasAssetData(forHash: $0)
                }
                reply(to: message, payload: [
                    "profileAssets": dict,
                    "wantHashes": want,
                    "offerHashes": offer,
                ], errorCode: nil, on: connection)
                return
            }
            peerServer.serveSyncProfileAssets(set, avatarData: avatarData) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success(let merged):
                    guard let dict = BearyLANJSON.dictionary(from: merged.set) else {
                        self.reply(to: message, payload: nil, errorCode: "failed", on: connection)
                        return
                    }
                    var replyPayload: [String: Any] = ["profileAssets": dict]
                    if let data = merged.avatarData {
                        replyPayload["avatarDataBase64"] = data.base64EncodedString()
                    }
                    self.reply(to: message, payload: replyPayload, errorCode: nil, on: connection)
                case .failure(let error):
                    self.reply(to: message, payload: nil, errorCode: Self.errorCode(for: error), on: connection)
                }
            }
        case Self.opSyncSettings:
            guard let dicts = payload["settings"] as? [[String: Any]],
                  let list = BearyLANJSON.decode(BearySettingsSyncList.self, from: ["settings": dicts]) else {
                reply(to: message, payload: nil, errorCode: "failed", on: connection)
                return
            }
            peerServer.serveSyncSettings(list.settings) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success(let merged):
                    guard let dicts = BearyLANJSON.array(from: merged) else {
                        self.reply(to: message, payload: nil, errorCode: "failed", on: connection)
                        return
                    }
                    self.reply(to: message, payload: ["settings": dicts], errorCode: nil, on: connection)
                case .failure(let error):
                    self.reply(to: message, payload: nil, errorCode: Self.errorCode(for: error), on: connection)
                }
            }
        case Self.opSyncDrafts:
            let owner = BearyDraftExchangeOwner(accountId: accountId)
            guard owner.isCurrent(), let dicts = payload["drafts"] as? [[String: Any]],
                  let list = BearyLANJSON.decode(BearyDraftSyncList.self, from: ["drafts": dicts]) else {
                reply(to: message, payload: nil, errorCode: "failed", on: connection)
                return
            }
            // 两阶段（草稿媒体字节，摆设审计第 4 条）：negotiate
            // 算 want/offer，字节走媒体会话补齐后 commit 合并。
            // 旧对端不带 phase 按 commit 走（元数据照常交换）。
            let draftPhase = payload["phase"] as? String ?? "commit"
            let draftPresent = payload["presentHashes"] as? [String] ?? []
            peerServer.serveSyncDrafts(list.drafts, phase: draftPhase, presentHashes: draftPresent, owner: owner) { [weak self] result in
                guard let self else { return }
                guard owner.isCurrent() else {
                    self.reply(to: message, payload: nil, errorCode: "failed", on: connection)
                    return
                }
                switch result {
                case .success(let outcome):
                    guard let dicts = BearyLANJSON.array(from: outcome.merged), owner.isCurrent() else {
                        self.reply(to: message, payload: nil, errorCode: "failed", on: connection)
                        return
                    }
                    self.reply(to: message, payload: [
                        "drafts": dicts,
                        "wantHashes": outcome.wantHashes,
                        "offerHashes": outcome.offerHashes,
                    ], errorCode: nil, on: connection)
                case .failure(let error):
                    self.reply(to: message, payload: nil, errorCode: Self.errorCode(for: error), on: connection)
                }
            }
        case Self.opSyncTemplates:
            guard let dicts = payload["templates"] as? [[String: Any]],
                  let list = BearyLANJSON.decode(BearyTemplateSyncList.self, from: ["templates": dicts]) else {
                reply(to: message, payload: nil, errorCode: "failed", on: connection)
                return
            }
            peerServer.serveSyncTemplates(list.templates) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success(let merged):
                    guard let dicts = BearyLANJSON.array(from: merged) else {
                        self.reply(to: message, payload: nil, errorCode: "failed", on: connection)
                        return
                    }
                    self.reply(to: message, payload: ["templates": dicts], errorCode: nil, on: connection)
                case .failure(let error):
                    self.reply(to: message, payload: nil, errorCode: Self.errorCode(for: error), on: connection)
                }
            }
        case Self.opFetchMediaBytes:
            guard let scope = mediaScope, scope.connection === connection, scope.allows(self) else {
                return reply(to: message, payload: nil, errorCode: "failed", on: connection)
            }
            // 对端按哈希拉草稿媒体字节：只放行本机可同步草稿
            // 引用的哈希（只留本机草稿不进集、其字节不外发），
            // 本机走媒体会话把字节推回去，complete 后才回包。
            let owner = BearyDraftExchangeOwner(accountId: accountId)
            guard owner.isCurrent(), let hash = payload["hash"] as? String,
                  BearyCloudKitSync.isContentHash(hash),
                  let localDrafts = BearyDraftSync.shared.localSnapshot(
                    accountId: accountId, shouldContinue: owner.isCurrent),
                  localDrafts.contains(where: {
                      $0.deleted == 0
                          && BearyDraftSync.mediaHashes(
                            inPayload: $0.payload).contains(hash)
                  }),
                  let fileURL = BearyCloudKitSync.localMediaFileURL(forKey: hash),
                  owner.isCurrent(),
                  scope.allows(self),
                  let handle = try? FileHandle(forReadingFrom: fileURL),
                  let size = try? FileManager.default.attributesOfItem(
                    atPath: fileURL.path)[.size] as? NSNumber
            else {
                reply(to: message, payload: nil, errorCode: "not-found", on: connection)
                return
            }
            runMediaSession(submission: message.submission, admission: scope,
                totalSize: size.intValue,
                mimeType: "application/octet-stream",
                width: 0, height: 0,
                fingerprint: hash, previewData: nil,
                readChunk: { offset, length in
                    guard owner.isCurrent() else { return nil }
                    do {
                        try handle.seek(toOffset: UInt64(offset))
                        let bytes = try handle.read(upToCount: length)
                        return owner.isCurrent() ? bytes : nil
                    } catch {
                        return nil
                    }
                },
                resume: BearyMediaResumeState(), progress: nil,
                onResumeState: nil, isCancelled: { !owner.isCurrent() }
            ) { [weak self] result in
                try? handle.close()
                guard let self else { return }
                switch result {
                case .success(let uploaded) where scope.allows(self) && uploaded.key == hash && owner.isCurrent():
                    self.reply(to: message, payload: ["hash": hash],
                               errorCode: nil, on: connection)
                default:
                    self.reply(to: message, payload: nil,
                               errorCode: "failed", on: connection)
                }
            }
        case Self.opSyncBooks:
            guard let setDict = payload["books"] as? [String: Any],
                  let set = BearyLANJSON.decode(BearyBookSyncSet.self, from: setDict) else {
                reply(to: message, payload: nil, errorCode: "failed", on: connection)
                return
            }
            peerServer.serveSyncBooks(set) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success(let merged):
                    guard let dict = BearyLANJSON.dictionary(from: merged) else {
                        self.reply(to: message, payload: nil, errorCode: "failed", on: connection)
                        return
                    }
                    self.reply(to: message, payload: ["books": dict], errorCode: nil, on: connection)
                case .failure(let error):
                    self.reply(to: message, payload: nil, errorCode: Self.errorCode(for: error), on: connection)
                }
            }
        case Self.opSyncPurges:
            guard let dicts = payload["purges"] as? [[String: Any]],
                  let list = BearyLANJSON.decode(BearyPurgeSyncList.self, from: ["purges": dicts]) else {
                reply(to: message, payload: nil, errorCode: "failed", on: connection)
                return
            }
            // 强持有 self 到回复发出：weak＋guard return 会
            // 让对端等不到回复、整轮墓碑交换挂起超时。
            peerServer.serveSyncPurges(list.purges) { result in
                switch result {
                case .success(let merged):
                    guard let dicts = BearyLANJSON.array(from: merged) else {
                        self.reply(to: message, payload: nil, errorCode: "failed", on: connection)
                        return
                    }
                    self.reply(to: message, payload: ["purges": dicts], errorCode: nil, on: connection)
                case .failure(let error):
                    self.reply(to: message, payload: nil, errorCode: Self.errorCode(for: error), on: connection)
                }
            }
        case Self.opSyncAttachments:
            let format = payload["shelfFormat"] as? String ?? ""
            let sameAccount = payload["shelfAccount"] as? Int == accountId
            let capable = sameAccount && DiaryStamp.enabled && format == BearyDiaryAttachmentStore.shelfFormat
            if sameAccount, DiaryStamp.enabled, format.isEmpty, payload["shelfProbe"] as? Bool == true,
               payload["phase"] as? String == "negotiate" {
                reply(to: message,payload: ["shelfFormat": BearyDiaryAttachmentStore.shelfFormat,"shelfAccount": accountId],errorCode: nil,on: connection)
                return
            }
            guard let dicts = payload["attachments"] as? [[String: Any]],
                  let list = BearyLANJSON.decode(
                    BearyAttachmentSyncList.self,
                    from: ["attachments": dicts]) else {
                reply(to: message, payload: nil, errorCode: "failed", on: connection)
                return
            }
            let phase = payload["phase"] as? String ?? "commit"
            let present = payload["presentHashes"] as? [String] ?? []
            guard ["negotiate","commit"].contains(phase), format.isEmpty || capable,
                  BearyDiaryAttachmentStore.transportRows(list.attachments,format: format) == list.attachments else {
                reply(to: message,payload: nil,errorCode: "failed",on: connection)
                return
            }
            peerServer.serveSyncAttachments(
                list.attachments, phase: capable ? phase + ".shelf1" : phase, presentHashes: present
            ) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success(let outcome):
                    guard let ticket = message.submission,
                          let proof = BearyEntrySync.diaryAdmission(accountId: self.accountId),
                          let receipt = BearyDiaryAttachmentStore.transportInventory(accountId: self.accountId, proof: proof),
                          BearyDiaryAttachmentStore.transportRows(receipt.records, format: format).sorted(by: { $0.attachmentId < $1.attachmentId }) ==
                            outcome.merged.sorted(by: { $0.attachmentId < $1.attachmentId }),
                          let dicts = BearyLANJSON.array(from: outcome.merged) else {
                        self.reply(to: message, payload: nil, errorCode: "failed", on: connection)
                        return
                    }
                    var request = message
                    request.submission = ticket.binding(receipt)
                    self.reply(to: request, payload: [
                        "attachments": dicts, "shelfFormat": format,
                        "wantHashes": outcome.wantHashes,
                        "offerHashes": outcome.offerHashes,
                    ], errorCode: nil, on: connection)
                case .failure(let error):
                    self.reply(to: message, payload: nil, errorCode: Self.errorCode(for: error), on: connection)
                }
            }
        case Self.opFetchAttachmentBytes:
            guard let scope = mediaScope, scope.connection === connection, scope.allows(self) else {
                return reply(to: message, payload: nil, errorCode: "failed", on: connection)
            }
            // 对端按哈希拉附件字节：本机走媒体会话把字节推
            // 回去（大附件分块，不进 JSON 帧），complete 后
            // 才回包；对端从媒体缓存装入附件目录。
            guard let hash = payload["hash"] as? String,
                  BearyCloudKitSync.isContentHash(hash) else {
                reply(to: message, payload: nil, errorCode: "failed", on: connection)
                return
            }
            let peer = scope.owner
            guard peer.isCurrentLANPeer(), let proof = BearyEntrySync
                .diaryAdmission(accountId: accountId)
            else {
                reply(to: message, payload: nil,
                      errorCode: "failed", on: connection)
                return
            }
            guard let inventory = BearyDiaryAttachmentStore.transportInventory(accountId: accountId, proof: proof) else {
                reply(to: message, payload: nil, errorCode: "failed", on: connection)
                return
            }
            let record = BearyPerf.measure(BearyPerf.Name.syncLanFetchAttachmentLookup) {
                inventory.records.first { proof.permits(.attachment, $0.entryId) && $0.deleted == 0 && $0.contentHash == hash &&
                        (!$0.attachmentId.hasPrefix(BearyDiaryAttachmentStore.shelfPrefix) ||
                         (DiaryStamp.enabled && payload["shelfAccount"] as? Int == accountId && payload["shelfFormat"] as? String == BearyDiaryAttachmentStore.shelfFormat)) }
            }
            guard let record else {
                reply(to: message, payload: nil, errorCode: "not-found", on: connection)
                return
            }
            guard let stage = inventory.stage(record, authorized: { scope.allows(self) && peer.isCurrentLANPeer() }),
                  scope.allows(self), let url = stage.temporary, let handle = try? FileHandle(forReadingFrom: url),
                  stage.isUnchanged(), inventory.current, peer.isCurrentLANPeer() else {
                reply(to: message, payload: nil, errorCode: "failed", on: connection)
                return
            }
            guard let requestTicket = message.submission else {
                reply(to: message, payload: nil, errorCode: "failed", on: connection)
                return
            }
            var boundRequest = message
            boundRequest.submission = requestTicket.binding(inventory, file: stage)
            let stagedRequest = boundRequest
            runMediaSession(submission: stagedRequest.submission, admission: scope,
                totalSize: Int(record.size),
                mimeType: record.mimeType ?? "application/octet-stream",
                width: 0, height: 0,
                fingerprint: hash, previewData: nil,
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
                guard let self else { return }
                switch result {
                case .success(let uploaded) where scope.allows(self) && uploaded.key == hash && inventory.current && peer.isCurrentLANPeer() && stage.isUnchanged():
                    self.reply(to: stagedRequest, payload: ["hash": hash],
                               errorCode: nil, on: connection)
                default:
                    self.reply(to: message, payload: nil,
                               errorCode: "failed", on: connection)
                }
            }
        case Self.opFetchProfileAsset:
            // 逐份拉表情／评论图字节：单份上限 8MB，base64 后仍在帧上限内；
            // 只回本机持久目录／媒体缓存里有的哈希字节，哈希即校验。
            guard let hash = payload["hash"] as? String,
                  BearyCloudKitSync.isContentHash(hash),
                  BearyProfileAssetsStore.syncSet(accountId: accountId).liveCommentImageHashes.contains(hash),
                  let scope = mediaScope, scope.connection === connection,
                  let data = scope.profileData(for: hash, on: self),
                  data.count <= 8 * 1024 * 1024, BearyCrypto.sha256Hex(data) == hash else {
                reply(to: message, payload: nil, errorCode: "failed", on: connection)
                return
            }
            reply(to: message, payload: [
                "hash": hash,
                "dataBase64": data.base64EncodedString(),
            ], errorCode: nil, on: connection)
        case Self.opMediaInit:
            guard let mediaStore,
                  let replyPayload = mediaStore.handleInit(payload: payload) else {
                reply(to: message, payload: nil, errorCode: "failed", on: connection)
                return
            }
            reply(to: message, payload: replyPayload, errorCode: nil, on: connection)
        case Self.opMediaComplete:
            guard let mediaStore,
                  let replyPayload = mediaStore.handleComplete(payload: payload) else {
                reply(to: message, payload: nil, errorCode: "mismatch", on: connection)
                return
            }
            reply(to: message, payload: replyPayload, errorCode: nil, on: connection)
        case Self.opMediaAbort:
            if let uploadId = payload["uploadId"] as? String {
                mediaStore?.handleAbort(uploadId: uploadId)
            }
            reply(to: message, payload: [:], errorCode: nil, on: connection)
        default:
            reply(to: message, payload: nil, errorCode: "unknown-op", on: connection)
        }
    }

    func handleIncomingMediaPart(header: BearyLANMediaPartHeader, bytes: Data, on connection: BearyLANConnection) {
        guard isLifecycleActive, liveConnection() === connection, let mediaStore else { return }
        if let sha = mediaStore.handlePart(header: header, bytes: bytes) {
            metrics.noteChunk(uploadId: header.uploadId, offset: header.offset, bytes: bytes.count, hashOK: true)
            let ack = BearyLANMessage(
                id: "\(header.uploadId):\(header.partNumber)",
                kind: BearyLANMessage.Kind.response, op: Self.opMediaPartAck,
                payload: ["partNumber": header.partNumber, "sha256": sha]
            )
            connection.sendMessage(ack)
        } else {
            metrics.noteChunk(uploadId: header.uploadId, offset: header.offset, bytes: bytes.count, hashOK: false)
            let ack = BearyLANMessage(
                id: "\(header.uploadId):\(header.partNumber)",
                kind: BearyLANMessage.Kind.response, op: Self.opMediaPartAck,
                payload: ["partNumber": header.partNumber], errorCode: "mismatch"
            )
            connection.sendMessage(ack)
        }
    }

    func reply(to request: BearyLANMessage, payload: [String: Any]?, errorCode: String?, on connection: BearyLANConnection) {
        guard isLifecycleActive,
              request.op == Self.opHello || liveConnection() === connection else { connection.close(); return }
        var response = BearyLANMessage(
            id: request.id, kind: BearyLANMessage.Kind.response,
            op: nil, payload: payload, errorCode: errorCode
        )
        if errorCode == nil { response.submission = request.submission }
        _ = transportLifetime.performIfActive {
            guard isLifecycleActive,
                  request.op == Self.opHello || liveConnection() === connection else { return }
            connection.sendMessage(response)
        }
    }

    func scopeFromRaw(_ raw: String?) -> BearyAPI.Scope {
        switch raw {
        case "mine": return .mine
        case "saved": return .saved
        case "liked": return .liked
        case "mailbox": return .mailbox
        // Deleted social scopes (plaza/delivered/friends/following) fall through to .timeline.
        default: return .timeline
        }
    }

    // MARK: BearySyncTransport

    func liveConnection() -> BearyLANConnection? {
        guard isLifecycleActive else { return nil }
        lock.lock()
        let connection = currentConnection
        let peerId = currentPeer?.peerDeviceId
        lock.unlock()
        guard let peerId, pairingManager.pairedDevices(accountId: accountId).contains(where: { $0.peerDeviceId == peerId }) else { return nil }
        return connection
    }

    func sendRequest(
        op: String, submission: BearyLANMessage.Submission? = nil, expectedConnection: BearyLANConnection? = nil, payload: [String: Any],
        completion: @escaping (Result<BearyLANMessage, APIError>) -> Void
    ) {
        guard let connection = liveConnection(), expectedConnection == nil || expectedConnection === connection else {
            completion(.failure(.network(URLError(.notConnectedToInternet))))
            return
        }
        if [Self.opPublishEntry, Self.opUpdateEntry, Self.opSyncAttachments, Self.opSyncBooks, Self.opSyncBookmarks,
            Self.opSyncProfileAssets].contains(op), submission == nil {
            completion(.failure(.cancelled))
            return
        }
        var message = BearyLANMessage(
            id: UUID().uuidString, kind: BearyLANMessage.Kind.request, op: op, payload: payload
        )
        message.submission = submission ?? exportSubmission(on: connection, rows: false)
        let submitted = transportLifetime.performIfActive {
            guard isLifecycleActive, liveConnection() === connection else { return false }
            connection.request(message) { [weak self] result in
                guard let self, self.isLifecycleActive, self.liveConnection() === connection else {
                    completion(.failure(.network(URLError(.cancelled))))
                    return
                }
                completion(result)
            }
            return true
        } ?? false
        if !submitted { completion(.failure(.network(URLError(.cancelled)))) }
    }
}
