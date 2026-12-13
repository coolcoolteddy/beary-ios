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
        var payload: [String: Any] = ["scope": scope.rawValue, "limit": limit]
        if let before { payload["before"] = before }
        if let beforeId { payload["beforeId"] = beforeId }
        sendRequest(op: Self.opFetchEntries, payload: payload) { result in
            switch result {
            case .success(let reply):
                guard let list = reply.decodePayload(EntryList.self) else {
                    completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN fetchEntries reply does not decode")))))
                    return
                }
                completion(.success(list))
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    func fetchEntry(id: String, completion: @escaping (Result<Entry, APIError>) -> Void) {
        sendRequest(op: Self.opFetchEntry, payload: ["id": id]) { result in
            switch result {
            case .success(let reply):
                guard let entry = reply.decodePayload(Entry.self) else {
                    completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN fetchEntry reply does not decode")))))
                    return
                }
                completion(.success(entry))
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    func fetchTrash(before: String?, beforeId: String?, completion: @escaping (Result<TrashPage, APIError>) -> Void) {
        var payload: [String: Any] = [:]
        if let before { payload["before"] = before }
        if let beforeId { payload["beforeId"] = beforeId }
        sendRequest(op: Self.opFetchTrash, payload: payload) { result in
            switch result {
            case .success(let reply):
                guard let page = reply.decodePayload(TrashPage.self) else {
                    completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN fetchTrash reply does not decode")))))
                    return
                }
                completion(.success(page))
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
        liveVideos: [String: String]?, visibility: String?, tags: [String]?,
        date: String?, timeZoneName: String?, video: EntryVideo?, publishQuote: Bool,
        uploadProgress: ((Int64, Int64) -> Void)?,
        completion: @escaping (Result<BearyPublishResult, APIError>) -> Void
    ) {
        let body = BearyLANPublishBody.publish(
            content: content, images: images, weather: weather, quoteId: quoteId,
            published: published, mentionedUserId: mentionedUserId, title: title,
            clientReq: clientReq, locationName: locationName,
            locationDistrict: locationDistrict, locationLatitude: locationLatitude,
            locationLongitude: locationLongitude, locationCountry: locationCountry,
            locationRegion: locationRegion, locationCity: locationCity,
            locationStreet: locationStreet, temperature: temperature,
            liveVideos: liveVideos, visibility: visibility, tags: tags,
            date: date, timeZoneName: timeZoneName, video: video, publishQuote: publishQuote
        )
        sendRequest(op: Self.opPublishEntry, payload: body) { result in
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
        sendRequest(op: Self.opUpdateEntry, payload: body) { result in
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


    func syncBookmarks(_ local: [BearyBookmarkSyncRecord], completion: @escaping (Result<[BearyBookmarkSyncRecord], APIError>) -> Void) {
        guard let dicts = BearyLANJSON.array(from: local) else {
            completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN syncBookmarks local records do not encode")))))
            return
        }
        sendRequest(op: Self.opSyncBookmarks, payload: ["bookmarks": dicts]) { result in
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

    func syncProfileAssets(_ local: BearyProfileAssetsSet, completion: @escaping (Result<BearyProfileAssetsSet, APIError>) -> Void) {
        guard let dict = BearyLANJSON.dictionary(from: local) else {
            completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN syncProfileAssets local set does not encode")))))
            return
        }
        var payload: [String: Any] = ["profileAssets": dict]
        // 头像字节内联补齐（256px JPEG，百 KB 级）：本机有字节就带上，
        // 对端验哈希落持久目录；记录本身只存哈希，字节进 SHA-256
        // 媒体库。表情／评论图的字节补齐留切片 2／3 的媒体会话路。
        if let hash = local.avatar.hash,
           let data = BearyProfileAssetsStore.assetData(forHash: hash) {
            payload["avatarDataBase64"] = data.base64EncodedString()
        }
        sendRequest(op: Self.opSyncProfileAssets, payload: payload) { result in
            switch result {
            case .success(let reply):
                guard let replyPayload = reply.payload,
                      let setDict = replyPayload["profileAssets"] as? [String: Any],
                      let remote = BearyLANJSON.decode(BearyProfileAssetsSet.self, from: setDict) else {
                    completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN syncProfileAssets reply does not decode")))))
                    return
                }
                // 对端回带的头像字节先验哈希落盘，再把记录集交腿合并。
                if let base64 = replyPayload["avatarDataBase64"] as? String,
                   let data = Data(base64Encoded: base64),
                   let hash = remote.avatar.hash {
                    _ = BearyProfileAssetsStore.storeAssetData(data, expectedHash: hash)
                }
                completion(.success(remote))
            case .failure(let error):
                completion(.failure(error))
            }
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
        let resume = BearyMediaResumeState()
        runMediaSession(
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
                self.runMediaSession(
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
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else {
            completion(.failure(.network(URLError(.fileDoesNotExist))))
            return
        }
        runMediaSession(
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
