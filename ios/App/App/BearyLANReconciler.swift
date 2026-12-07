import Foundation
import UIKit

// ===== LAN sync piece 2: lan-<uuid> -> cloud id reconciliation =====
//
// Runs after a successful CLOUD diary round (wired in register(), fired by
// BearyEntrySync via BearySyncRouter.onCloudDiaryRoundFinished). For every
// local entry that still carries a lan id and has a recorded client_req, it
// re-publishes the entry to the cloud with the ORIGINAL client_req. The
// cloud dedupes by client_req (CreateResponse.deduped) and returns the one
// cloud id; the device records lanId -> cloudId and rewrites the local
// entry id to the cloud id. If the peer already pushed the same entry, the
// second publish returns the same cloud id — no duplicate is ever created.
//
// Media: LAN image/live keys are SHA-256 hashes of bytes the peer stored in
// its LAN media store (Caches/lan-media/<hash>), so they are re-uploaded to
// the cloud from those bytes (same uploadImage call the normal publish path
// uses). A key that does NOT resolve in the LAN media store is already a
// cloud key (e.g. a video the editor pre-uploaded to the cloud before a LAN
// publish) and passes through untouched. Video diary bytes re-upload through
// the existing chunked uploader (BearyVideoChunkedUpload); the poster comes
// from the LAN media store too.
//
// Anything that fails — unresolvable media, a failed upload, a publish
// without an id — is left lan-local and retried on the next cloud round.
// The entry is never dropped and never published without its media: a
// partial re-publish would strand the entry on the cloud with missing
// images. Text-only entries reconcile immediately.
//
// Runs on its own serial queue, one entry at a time, capped per round.
// Store rewrites go through BearyEntrySync's disk-write ports so they
// serialize with an in-flight sync round instead of racing it.

enum BearyLANReconciler {

    /// Entries reconciled per cloud round (keeps a big LAN catch-up from
    /// hogging the queue; the rest wait for the next round).
    static let maxEntriesPerRound = 10

    /// Per-step ceiling: the underlying uploads have their own timeouts,
    /// this only stops a hung callback from stalling the queue forever.
    private static let stepTimeoutSeconds: TimeInterval = 120

    private static let queue = DispatchQueue(label: "com.teddyhn.beary.lan-reconcile", qos: .utility)

    /// Wires the reconciliation hook. Called once at launch (AppDelegate).
    static func register() {
        BearySyncRouter.onCloudDiaryRoundFinished = { accountId in
            reconcile(accountId: accountId)
        }
    }

    /// Starts one reconciliation pass (fire-and-forget from the finish path).
    static func reconcile(accountId: Int) {
        queue.async {
            let pending = BearyLANIdMap.localLanEntries(accountId: accountId)
                .filter { BearyLANIdMap.clientReq(forLanId: $0.id ?? "", accountId: accountId) != nil }
            guard !pending.isEmpty else { return }
            BearyLog.debug(tag: "BearyLANReconciler", "reconciling %d lan entries account=%d", min(pending.count, maxEntriesPerRound), accountId)
            for entry in pending.prefix(maxEntriesPerRound) {
                reconcileOne(entry, accountId: accountId)
            }
        }
    }

    // MARK: - One entry

    private static func reconcileOne(_ entry: Entry, accountId: Int) {
        guard let lanId = entry.id, BearyLANIdMap.isLanId(lanId),
              let clientReq = BearyLANIdMap.clientReq(forLanId: lanId, accountId: accountId) else {
            return
        }
        guard let resolved = resolveMedia(for: entry, accountId: accountId) else {
            BearyLog.debug(tag: "BearyLANReconciler", "media unresolvable, deferring lan entry account=%d id=%@", accountId, lanId)
            return
        }
        guard let cloudId = publishToCloud(entry: entry, clientReq: clientReq, resolved: resolved) else {
            BearyLog.debug(tag: "BearyLANReconciler", "cloud publish failed, deferring lan entry account=%d id=%@", accountId, lanId)
            return
        }
        BearyLANIdMap.noteCloudId(accountId: accountId, lanId: lanId, cloudId: cloudId)
        rewriteLocalId(accountId: accountId, lanId: lanId, cloudId: cloudId, entry: entry)
        BearyLog.debug(tag: "BearyLANReconciler", "lan entry reconciled account=%d lan=%@ cloud=%@", accountId, lanId, cloudId)
    }

    // MARK: - Media resolution

    /// Resolved media for one entry: cloud image keys + live mapping + video.
    /// Nil = something needed is missing; the entry waits for the next round.
    private struct ResolvedMedia {
        var images: [String]
        var liveVideos: [String: String]?
        var video: EntryVideo?
    }

    private static func resolveMedia(for entry: Entry, accountId: Int) -> ResolvedMedia? {
        guard let mediaStore = BearyLANMediaStore() else { return nil }
        var images: [String] = []
        var liveVideos: [String: String] = [:]
        for key in entry.images ?? [] {
            guard let cloudKey = resolveImageKey(
                key, liveKey: entry.liveVideos?[key], mediaStore: mediaStore, entry: entry
            ) else {
                return nil
            }
            images.append(cloudKey.key)
            if let live = cloudKey.liveKey {
                liveVideos[cloudKey.key] = live
            } else if let liveKey = entry.liveVideos?[key] {
                // No live bytes to re-upload, but the mapping already points
                // at a cloud key: keep it.
                liveVideos[cloudKey.key] = liveKey
            }
        }
        var video: EntryVideo?
        if let videoKey = entry.videoKey, let duration = entry.videoDuration {
            guard let resolvedVideo = resolveVideoKey(
                videoKey, posterKey: entry.videoPosterKey, duration: duration, mediaStore: mediaStore
            ) else {
                return nil
            }
            video = resolvedVideo
        }
        return ResolvedMedia(images: images, liveVideos: liveVideos.isEmpty ? nil : liveVideos, video: video)
    }

    /// One image key -> cloud key. A LAN-store hit re-uploads the bytes; a
    /// miss passes the key through (already a cloud key). Returns nil when
    /// the re-upload fails.
    private static func resolveImageKey(
        _ key: String, liveKey: String?, mediaStore: BearyLANMediaStore, entry: Entry
    ) -> (key: String, liveKey: String?)? {
        guard let fileURL = mediaStore.fileURL(forKey: key),
              let data = try? Data(contentsOf: fileURL), !data.isEmpty else {
            return (key, nil)
        }
        guard data.count <= BearyLANMediaLimits.cloudImageMaxBytes else {
            return nil
        }
        let dims = entry.imgDims?[key].flatMap { pair -> (Int, Int)? in
            guard pair.count >= 2 else { return nil }
            return (pair[0], pair[1])
        } ?? imageSize(of: data)
        guard let dims, dims.0 > 0, dims.1 > 0 else {
            return nil
        }
        let thumbData = thumbData(for: data)
        let liveData = liveKey.flatMap { mediaStore.fileURL(forKey: $0) }
            .flatMap { try? Data(contentsOf: $0) }
        let semaphore = DispatchSemaphore(value: 0)
        var result: Result<UploadResponse, APIError>?
        let dataUrl = BearyImagePrep.dataURL(data, mimeType: BearyLANMediaLimits.jpegMimeType)
        let thumbDataUrl = thumbData.map { BearyImagePrep.dataURL($0) }
        let videoDataUrl = liveData.map { BearyLivePhoto.videoDataURL($0) }
        _ = BearyAPI.shared.uploadImage(
            dataUrl: dataUrl, width: dims.0, height: dims.1,
            thumbDataUrl: thumbDataUrl, videoDataUrl: videoDataUrl
        ) { uploadResult in
            result = uploadResult
            semaphore.signal()
        }
        guard semaphore.wait(timeout: .now() + stepTimeoutSeconds) == .success,
              case .success(let resp) = result,
              let cloudKey = resp.key, !cloudKey.isEmpty else {
            return nil
        }
        if liveData != nil, resp.liveKey == nil || resp.liveKey?.isEmpty == true {
            return nil
        }
        return (cloudKey, resp.liveKey)
    }

    /// One video-diary key -> cloud video. A LAN-store hit re-uploads the
    /// file through the chunked uploader; a miss passes the keys through
    /// (the editor already put this video on the cloud). Nil on failure.
    private static func resolveVideoKey(
        _ key: String, posterKey: String?, duration: Int, mediaStore: BearyLANMediaStore
    ) -> EntryVideo? {
        guard let fileURL = mediaStore.fileURL(forKey: key),
              let fileSize = (try? FileManager.default.attributesOfItem(atPath: fileURL.path))?[.size] as? NSNumber,
              let posterKey, let posterURL = mediaStore.fileURL(forKey: posterKey),
              let posterData = try? Data(contentsOf: posterURL), !posterData.isEmpty,
              let posterImage = UIImage(data: posterData) else {
            // No local bytes: the keys are already cloud keys.
            guard let posterKey else { return nil }
            return EntryVideo(key: key, posterKey: posterKey, duration: duration)
        }
        let width = Int(posterImage.size.width)
        let height = Int(posterImage.size.height)
        guard width > 0, height > 0 else { return nil }
        let semaphore = DispatchSemaphore(value: 0)
        var uploadResult: Result<BearyVideoChunkedUpload.Success, BearyVideoChunkedUpload.Failure>?
        BearyVideoChunkedUpload.upload(
            fileURL: fileURL, mimeType: mimeType(ofFileAt: fileURL), duration: duration,
            width: width, height: height, fileSize: fileSize.intValue, posterData: posterData,
            resume: BearyVideoChunkedUpload.ResumeState(),
            progress: { _, _ in },
            onResumeState: { _ in },
            onTask: { _ in },
            isCancelled: { false }
        ) { result in
            uploadResult = result
            semaphore.signal()
        }
        guard semaphore.wait(timeout: .now() + stepTimeoutSeconds) == .success,
              case .success(let uploaded) = uploadResult else {
            return nil
        }
        return EntryVideo(key: uploaded.key, posterKey: uploaded.posterKey, duration: duration)
    }

    /// Video container from the first bytes: an ftyp box whose brand names
    /// mp4/isom is an MP4, anything else QuickTime. MP4 is the default when
    /// the header cannot be read.
    private static func mimeType(ofFileAt url: URL) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url),
              let head = try? handle.read(upToCount: 12), head.count >= 12 else {
            return BearyLANMediaLimits.mp4MimeType
        }
        try? handle.close()
        let ftyp = head[4..<8]
        guard ftyp.elementsEqual(BearyLANMediaLimits.ftypMarker.utf8) else {
            return BearyLANMediaLimits.mp4MimeType
        }
        let brand = String(bytes: head[8..<12], encoding: .ascii) ?? ""
        if brand.contains("mp4") || brand.contains("isom") {
            return BearyLANMediaLimits.mp4MimeType
        }
        return BearyLANMediaLimits.quickTimeMimeType
    }

    private static func imageSize(of data: Data) -> (Int, Int)? {
        guard let image = UIImage(data: data) else { return nil }
        let width = Int(image.size.width)
        let height = Int(image.size.height)
        guard width > 0, height > 0 else { return nil }
        return (width, height)
    }

    private static func thumbData(for data: Data) -> Data? {
        guard let image = UIImage(data: data) else { return nil }
        return BearyImagePrep.thumbData(image)
    }

    // MARK: - Cloud publish

    /// Publishes one lan entry to the cloud under its original client_req.
    /// Returns the cloud id (deduped or fresh), nil on failure.
    private static func publishToCloud(entry: Entry, clientReq: String, resolved: ResolvedMedia) -> String? {
        let visibility = entry.visibility ?? (entry.isPublic == true ? "public" : "private")
        let published = visibility == "public" ? 1 : 0
        let date: String?
        if let createdAt = entry.createdAt {
            date = BearyBeijingDay.dayKey(ofMs: createdAt, tzName: entry.tzName)
        } else {
            date = nil
        }
        let semaphore = DispatchSemaphore(value: 0)
        var result: Result<CreateResponse, APIError>?
        BearyAPI.shared.publishEntry(
            content: entry.content ?? "", images: resolved.images,
            weather: entry.weather, quoteId: entry.quoteId, published: published,
            mentionedUserId: entry.mentionedUserId, title: entry.title,
            clientReq: clientReq, locationName: entry.locationName,
            locationDistrict: entry.locationDistrict,
            locationLatitude: entry.locationLatitude,
            locationLongitude: entry.locationLongitude,
            locationCountry: entry.locationCountry,
            locationRegion: entry.locationRegion,
            locationCity: entry.locationCity,
            locationStreet: entry.locationStreet,
            temperature: entry.temperatureC,
            liveVideos: resolved.liveVideos,
            visibility: visibility,
            tags: entry.tags,
            date: date,
            timeZoneName: entry.tzName,
            video: resolved.video,
            publishQuote: false
        ) { publishResult in
            result = publishResult
            semaphore.signal()
        }
        guard semaphore.wait(timeout: .now() + stepTimeoutSeconds) == .success,
              case .success(let resp) = result,
              let cloudId = resp.id, !cloudId.isEmpty else {
            return nil
        }
        return cloudId
    }

    // MARK: - Local id rewrite

    /// Rewrites the local entry id lan -> cloud (day file + trash). When the
    /// cloud id is already in the day file (the cloud copy arrived first),
    /// the lan copy is simply removed instead of renamed — no duplicate.
    private static func rewriteLocalId(accountId: Int, lanId: String, cloudId: String, entry: Entry) {
        guard let createdAt = entry.createdAt,
              let dayKey = BearyBeijingDay.dayKey(ofMs: createdAt, tzName: entry.tzName) else {
            return
        }
        BearyEntrySync.shared.runDiaryDiskWrite(accountId: accountId) {
            guard var entries = BearyEntrySyncStore.loadDay(accountId: accountId, dayKey: dayKey) else { return }
            let hadCloudCopy = entries.contains(where: { $0.id == cloudId })
            entries.removeAll(where: { $0.id == lanId })
            if !hadCloudCopy {
                var renamed = entry
                renamed.id = cloudId
                entries.append(renamed)
                entries.sort { (a, b) in
                    if a.createdAt != b.createdAt { return (a.createdAt ?? 0) > (b.createdAt ?? 0) }
                    return (a.id ?? "") > (b.id ?? "")
                }
            }
            _ = BearyEntrySyncStore.saveDay(accountId: accountId, dayKey: dayKey, entries: entries)
        }
        BearyEntrySync.shared.runTrashDiskWrite(accountId: accountId) {
            guard var items = BearyTrashSyncStore.loadAll(accountId: accountId) else { return }
            let hadCloudCopy = items.contains(where: { $0.id == cloudId })
            if hadCloudCopy {
                items.removeAll(where: { $0.id == lanId })
            } else {
                for index in items.indices where items[index].id == lanId {
                    items[index].id = cloudId
                }
            }
            _ = BearyTrashSyncStore.saveAll(accountId: accountId, items: items)
        }
    }
}

/// Media limits the reconciler enforces before re-uploading to the cloud
/// (same ceilings the normal publish path already obeys).
enum BearyLANMediaLimits {
    /// Cloud image upload ceiling (BearyAPI.uploadImage: single image 5MB).
    static let cloudImageMaxBytes = 5 * 1024 * 1024
    /// JPEG data-URL mime for re-uploaded photos.
    static let jpegMimeType = "image/jpeg"
    /// MP4 mime for re-uploaded video files.
    static let mp4MimeType = "video/mp4"
    /// QuickTime mime for re-uploaded .mov video files.
    static let quickTimeMimeType = "video/quicktime"
    /// The four ftyp box marker bytes in a video file header.
    static let ftypMarker = "ftyp"
}
