import CloudKit
import Foundation

// ===== iCloud sync P1 skeleton: CloudKit transport (dormant) =====
//
// BearyCloudKitSync is the third BearySyncTransport (design
// ~/workspace/tmp-checks/icloud-sync-design/DESIGN.md §3): CloudKit private
// database + CKSyncEngine over one custom zone ("BearySync"). It only swaps
// the bottom layer — local store and merge logic never see it; the sync loop
// calls the same BearySyncTransport methods it already calls on the LAN
// transport.
//
// This slice is the skeleton only, dormant by default:
//   - every transport method is a stub returning .network(unavailable) —
//     record mapping (§4), the engine (§3), media (§4.2/4.3) and quota
//     handling (§9) land in later slices;
//   - the road is off until BearyCloudKitSync.isEnabled is flipped
//     (UserDefaults, per-device, never synced). The router returns nil
//     while it is off, so resolveRoad falls through to the existing
//     LAN/cloud logic and behaviour is unchanged.
//   - `engine` is declared (not behind @available) so this file only
//     compiles with the iOS 17 deployment target — CKSyncEngine is iOS 17+;
//     if the floor ever drops back to 16, this line fails the build instead
//     of silently shipping a dead transport.
//
// Later slices fill in, in order: record mapping + engine + diary leg,
// then trash / drafts (+ media, Li 2026-12-08 定同步) / books / settings,
// then status UI + quotaExceeded + silent push. Server sync stays dormant
// throughout (§11).

final class BearyCloudKitSync: BearySyncTransport {

    /// CloudKit container (created in the developer account; production).
    static let containerIdentifier = "iCloud.com.teddyhn.beary"

    /// The one custom zone every record type lives in (§3).
    static let zoneName = "BearySync"

    /// Kill switch, per-device, never synced (§11: same class of switch as
    /// BearySyncBackendMode). Off by default: the road is dormant until a
    /// later slice fills in the engine.
    private static let enabledDefaultsKey = "beary.icloudSync.enabled"

    static var isEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: enabledDefaultsKey) }
        set { UserDefaults.standard.set(newValue, forKey: enabledDefaultsKey) }
    }

    let accountId: Int

    var transportKind: BearySyncTransportKind { .iCloud }

    /// True only when the road is enabled AND this device's iCloud account
    /// is usable. accountUsable is refreshed by the accountStatus probe
    /// (init when enabled, or refreshAvailability()); until the probe
    /// returns, the road reads as unavailable and rounds fall through to
    /// LAN/cloud — never a crash, never a hang.
    var isAvailable: Bool { Self.isEnabled && accountUsable }

    private(set) var accountUsable = false

    /// P1 owns this: the sync engine over the BearySync zone.
    private var engine: CKSyncEngine?

    init(accountId: Int) {
        self.accountId = accountId
        if Self.isEnabled {
            refreshAvailability()
        }
    }

    /// Re-probes CKContainer.accountStatus; usable only when .available
    /// (no account / restricted / undetermined all read as unavailable and
    /// the round falls back, per design §5).
    func refreshAvailability() {
        CKContainer(identifier: Self.containerIdentifier).accountStatus { [weak self] status, _ in
            let usable = (status == .available)
            DispatchQueue.main.async { self?.accountUsable = usable }
        }
    }

    /// What every stub below fails with until its slice lands.
    private static var unavailableError: NSError {
        NSError(
            domain: "BearyCloudKitSync", code: 1,
            userInfo: [NSLocalizedDescriptionKey: "iCloud sync is not implemented yet"]
        )
    }

    // MARK: - Reads (stubs; P1 fills in record mapping + engine)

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
    ) {
        completion(.failure(.network(Self.unavailableError)))
    }

    func fetchEntry(id: String, completion: @escaping (Result<Entry, APIError>) -> Void) {
        completion(.failure(.network(Self.unavailableError)))
    }

    func fetchTrash(before: String?, beforeId: String?, completion: @escaping (Result<TrashPage, APIError>) -> Void) {
        completion(.failure(.network(Self.unavailableError)))
    }

    // MARK: - Writes (stubs; P1 fills in)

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
    ) {
        completion(.failure(.network(Self.unavailableError)))
    }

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
    ) {
        completion(.failure(.network(Self.unavailableError)))
    }

    func deleteEntry(id: String, completion: @escaping (Result<Void, APIError>) -> Void) {
        completion(.failure(.network(Self.unavailableError)))
    }

    func purgeTrash(id: String, completion: @escaping (Result<Void, APIError>) -> Void) {
        completion(.failure(.network(Self.unavailableError)))
    }

    // MARK: - Media (stubs; P1 fills in CKAsset pipeline)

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
    ) -> URLSessionDataTask? {
        completion(.failure(.network(Self.unavailableError)))
        return nil
    }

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
    ) {
        completion(.failure(.network(Self.unavailableError)))
    }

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
    ) {
        completion(.failure(.network(Self.unavailableError)))
    }
}
