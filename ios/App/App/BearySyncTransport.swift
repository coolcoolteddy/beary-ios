import Foundation

// ===== LAN sync piece 1: transport abstraction =====
//
// Sync is three layers: local store (BearyEntrySyncStore) -> merge/verify
// (BearyEntrySync) -> transport (BearyAPI). LAN only swaps the bottom layer:
// a LAN transport returns the same Entry / TrashPage JSON shapes as the cloud
// API, so mergeDayPage / verifyDiaryFinalState run untouched.
//
// This protocol mirrors the BearyAPI read/write operations the sync and
// publish paths use (see DEPENDENCIES.md b-2). Signatures intentionally match
// BearyAPI (including the 20+ parameter publishEntry / updateEntry lists) so
// a cloud adapter can conform later without changing any call site; the cloud
// side stays as BearyAPI.shared in this PR and no cloud adapter is added.
//
// Deliberately NOT mirrored: fetchEntriesSince -- it has no callers anywhere
// (BearyAPI wrapper only); the sync loop pages with fetchEntries.
// Diary notes (fetch/create/deleteDiaryNote) are not in v1; they ride a later
// piece if the sync surface grows to cover them.
//
// Media: uploadImage keeps the cloud base64 dataUrl contract so a cloud
// adapter is a straight pass-through; a LAN implementation decodes the dataUrl
// back to bytes internally and streams raw bytes. uploadMedia /
// uploadMediaFile are the raw-byte entry points (LAN-native; a future cloud
// adapter can base64-encode inside them). Chunked media copies the landed
// video-diary pattern (BearyVideoDiary.swift: init -> part -> complete, part
// numbers from 1, per-part sha256 as etag, resume by offset).

/// Publish reply envelope (LAN-local mirror of `CreateResponse`).
///
/// `CreateResponse` lives in `BearyNativeCommon.swift`, which the test target
/// does not compile, so the transport carries its own copy with the exact
/// same JSON shape (`id` / `publish_at` / `edit_deadline` / `deduped`, all
/// optional). A future cloud adapter maps `CreateResponse` onto this type.
public struct BearyPublishResult: Decodable {
    public var id: String?
    public var publishAt: Int?
    public var editDeadline: Int?
    public var deduped: Bool?
}

/// Upload reply envelope (LAN-local mirror of `UploadResponse`, same reason
/// and same JSON shape: `key` / `live_key` / `library_full` / `duplicate`).
public struct BearyUploadResult: Decodable {
    public var key: String?
    public var liveKey: String?
    public var libraryFull: Bool?
    public var duplicate: Bool?
}

/// Which road a transport uses. Routing (BearySyncRouter) picks iCloud
/// when the iCloud account is available, LAN when a paired peer is
/// connected and its first sync is confirmed, otherwise local-only.
/// The cloud road (BearyAPI.shared) is dormant: server sync is out
/// (Li 2026-12-08) and `.cloud` is never selected — it stays in the enum
/// so the dormant server code keeps compiling.
enum BearySyncTransportKind {
    case cloud
    case lan
    case iCloud
    case local
}

/// Success of a chunked media upload: the key the peer stored the media
/// under, plus the poster key for video (nil for photos).
struct BearyMediaUploadSuccess {
    let key: String
    let posterKey: String?
}

/// Resume state for a chunked media upload. Mirrors
/// BearyVideoChunkedUpload.ResumeState: uploadId empty means no session yet;
/// nextPartIndex is the next part to send (confirmed parts are not resent);
/// etags maps confirmed part numbers (from 1) to their sha256 hex, handed
/// back verbatim at complete time.
struct BearyMediaResumeState {
    var uploadId: String?
    var partSize: Int = 0
    var totalParts: Int = 0
    var nextPartIndex: Int = 0
    var etags: [Int: String] = [:]
}

protocol BearySyncTransport: AnyObject {

    /// Road this transport uses (routing + status display read this).
    var transportKind: BearySyncTransportKind { get }

    /// True when this transport can serve a sync round right now (LAN: a
    /// paired peer is connected; cloud: always true while logged in).
    var isAvailable: Bool { get }

    // MARK: - Reads (same shapes as BearyAPI)

    /// Paged entry fetch. Mirrors BearyAPI.fetchEntries: limit is clamped
    /// 1...50 by the implementation; since and before are never sent together.
    func fetchEntries(
        scope: BearyAPI.Scope,
        limit: Int,
        before: Int?,
        beforeId: String?,
        since: Int?,
        sinceId: String?,
        vis: String?,
        forceRefresh: Bool,
        completion: @escaping (Result<EntryList, APIError>) -> Void
    )

    /// Single entry. Mirrors BearyAPI.fetchEntry.
    func fetchEntry(id: String, completion: @escaping (Result<Entry, APIError>) -> Void)

    /// Trash page. Mirrors BearyAPI.fetchTrash (limit fixed at 50 server-side;
    /// before is the previous page's last deleted_at in milliseconds, as a string).
    func fetchTrash(before: String?, beforeId: String?, completion: @escaping (Result<TrashPage, APIError>) -> Void)

    // MARK: - Writes (same shapes as BearyAPI, BearyNativeCommon extension)

    /// Publish a diary entry. Parameter list mirrors BearyAPI.publishEntry
    /// one-for-one so a cloud adapter is a pass-through.
    func publishEntry(
        content: String,
        images: [String],
        weather: String?,
        quoteId: String?,
        published: Int?,
        mentionedUserId: Int?,
        title: String?,
        clientReq: String,
        locationName: String?,
        locationDistrict: String?,
        locationLatitude: Double?,
        locationLongitude: Double?,
        locationCountry: String?,
        locationRegion: String?,
        locationCity: String?,
        locationStreet: String?,
        temperature: Int?,
        liveVideos: [String: String]?,
        visibility: String?,
        tags: [String]?,
        date: String?,
        timeZoneName: String?,
        video: EntryVideo?,
        publishQuote: Bool,
        uploadProgress: ((Int64, Int64) -> Void)?,
        completion: @escaping (Result<BearyPublishResult, APIError>) -> Void
    )

    /// Edit a published entry. Parameter list mirrors BearyAPI.updateEntry
    /// one-for-one.
    func updateEntry(
        id: String,
        content: String,
        images: [String],
        weather: String?,
        quoteId: String?,
        title: String?,
        mentionedUserId: Int?,
        clearMentioned: Bool,
        locationName: String?,
        locationDistrict: String?,
        clearLocationName: Bool,
        clearLocationDistrict: Bool,
        locationLatitude: Double?,
        locationLongitude: Double?,
        clearLocationCoords: Bool,
        locationCountry: String?,
        locationRegion: String?,
        locationCity: String?,
        locationStreet: String?,
        clearLocationDetail: Bool,
        temperature: Int?,
        liveVideos: [String: String]?,
        tags: [String]?,
        baselineUpdatedAt: Int?,
        force: Bool,
        silentImageSwap: Bool,
        video: EntryVideo?,
        clearVideo: Bool,
        completion: @escaping (Result<Void, APIError>) -> Void
    )

    /// Delete one entry (moves it to trash on the peer). Mirrors
    /// BearyAPI.deleteEntry.
    func deleteEntry(id: String, completion: @escaping (Result<Void, APIError>) -> Void)

    /// Permanently delete one trash item. Mirrors BearyAPI.purgeTrash.
    func purgeTrash(id: String, completion: @escaping (Result<Void, APIError>) -> Void)

    // MARK: - Media

    /// Upload one image (plus optional thumbnail / live-video bytes) using the
    /// cloud base64 dataUrl contract. A LAN implementation decodes the dataUrl
    /// back to bytes and streams them raw; the caller never sees the difference.
    /// Returns the in-flight task when the transport has one (cloud), nil otherwise.
    @discardableResult
    func uploadImage(
        dataUrl: String,
        width: Int,
        height: Int,
        thumbDataUrl: String?,
        videoDataUrl: String?,
        fingerprint: String?,
        uploadProgress: ((Int64, Int64) -> Void)?,
        completion: @escaping (Result<BearyUploadResult, APIError>) -> Void
    ) -> URLSessionDataTask?

    /// Upload media as raw bytes (LAN-native entry point). The transport chunks
    /// the bytes over the wire (init -> part -> complete) and resumes by offset;
    /// small media still goes through the same session so the wire path is one.
    func uploadMedia(
        data: Data,
        mimeType: String,
        width: Int,
        height: Int,
        thumbData: Data?,
        liveVideoData: Data?,
        fingerprint: String?,
        progress: ((Int64, Int64) -> Void)?,
        completion: @escaping (Result<BearyUploadResult, APIError>) -> Void
    )

    /// Upload a video file as raw bytes, streamed part by part from disk (the
    /// whole file is never loaded into memory). Mirrors
    /// BearyVideoChunkedUpload.upload: posterData is the first-frame JPEG
    /// (<= 2MB) sent with init; onResumeState fires after every confirmed part
    /// so the caller can persist the resume state (killing the app mid-upload
    /// resumes from nextPartIndex instead of restarting); isCancelled is
    /// checked before every part.
    func uploadMediaFile(
        fileURL: URL,
        mimeType: String,
        duration: Int,
        width: Int,
        height: Int,
        fileSize: Int,
        posterData: Data,
        resume: BearyMediaResumeState,
        progress: @escaping (_ sentBytes: Int64, _ totalBytes: Int64) -> Void,
        onResumeState: @escaping (_ state: BearyMediaResumeState) -> Void,
        isCancelled: @escaping () -> Bool,
        completion: @escaping (Result<BearyMediaUploadSuccess, APIError>) -> Void
    )
}

// MARK: - Defaults shared by every transport

extension BearySyncTransport {

    /// fetchEntries with the same defaults as BearyAPI.fetchEntries, so call
    /// sites that only page (the sync loop) stay short.
    func fetchEntries(
        scope: BearyAPI.Scope,
        limit: Int = BearySyncTransportDefaults.pageLimit,
        before: Int? = nil,
        beforeId: String? = nil,
        completion: @escaping (Result<EntryList, APIError>) -> Void
    ) {
        fetchEntries(
            scope: scope, limit: limit, before: before, beforeId: beforeId,
            since: nil, sinceId: nil, vis: nil, forceRefresh: false,
            completion: completion
        )
    }
}

/// Named constants for the transport defaults above. Kept in one place so no
/// call site spells a bare page size.
enum BearySyncTransportDefaults {
    /// Sync pages fetch 50 entries at a time (same as the cloud sync loop).
    static let pageLimit = 50
}
