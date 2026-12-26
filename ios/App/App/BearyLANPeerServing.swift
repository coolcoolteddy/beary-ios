import CryptoKit
import Foundation
import Network
import Security
import UIKit

// O-2 拆分：对端服务协议＋JSON 助手（自 BearyLANSync.swift 纯搬移，零行为变化）

// MARK: - Peer serving (the listener side answers from the local store)

/// Server half of the LAN protocol: answers a peer's requests from local
/// data. The transport never merges anything itself; it only serves what the
/// local store already holds, in the same JSON shapes the cloud serves.
/// The transport lends its live permission only during a synchronous commit.
typealias BearyLANPurgeCommitGate = (() -> Result<Void, APIError>) -> Result<Void, APIError>?

protocol BearyLANPeerServing: AnyObject {
    func serveFetchEntries(
        scope: BearyAPI.Scope, limit: Int, before: Int?, beforeId: String?,
        completion: @escaping (Result<EntryList, APIError>) -> Void
    )
    func serveFetchEntry(id: String, completion: @escaping (Result<Entry, APIError>) -> Void)
    func serveFetchTrash(
        before: String?, beforeId: String?,
        completion: @escaping (Result<TrashPage, APIError>) -> Void
    )
    func servePublishEntry(body: [String: Any], completion: @escaping (Result<BearyPublishResult, APIError>) -> Void)
    func serveUpdateEntry(id: String, body: [String: Any], completion: @escaping (Result<Void, APIError>) -> Void)
    func serveDeleteEntry(id: String, completion: @escaping (Result<Void, APIError>) -> Void)
    func servePurgeTrash(id: String, commitIfAuthorized: @escaping BearyLANPurgeCommitGate,
                         completion: @escaping (Result<Void, APIError>) -> Void)
    func serveRevokeReplica(id: String, completion: @escaping (Result<Void, APIError>) -> Void)
    func serveRestoreTrash(id: String, completion: @escaping (Result<Void, APIError>) -> Void)

    /// One bookmark exchange: merge the caller's full set into this peer's
    /// store and return this peer's merged full set. Both sides converge
    /// in one round trip.
    func serveSyncBookmarks(_ records: [BearyBookmarkSyncRecord], admission: UUID,
                            commitIfAuthorized: @escaping BearyBookmarkSyncStore.RemoteCommitGate,
                            completion: @escaping (Result<[BearyBookmarkSyncRecord], APIError>) -> Void)

    /// One profile-assets exchange: merge the caller's full set into
    /// this peer's store and return this peer's merged full set.
    /// avatarData carries the caller's avatar bytes when it has them
    /// (avatar-sized asset, inline fill); the reply's avatarData
    /// carries this peer's avatar bytes likewise. Both sides verify
    /// bytes against the record hash and land them in the persistent
    /// small-asset directory.
    func serveSyncProfileAssets(_ set: BearyProfileAssetsSet, avatarData: Data?, completion: @escaping (Result<(set: BearyProfileAssetsSet, avatarData: Data?), APIError>) -> Void)

    /// One settings exchange: merge the caller's whitelisted set into
    /// this peer's settings and return the merged full set.
    func serveSyncSettings(_ entries: [BearySettingsSyncEntry], completion: @escaping (Result<[BearySettingsSyncEntry], APIError>) -> Void)

    /// One draft exchange phase: negotiate returns the merged
    /// preview plus media want/offer hash lists (bytes move over
    /// media sessions between phases); commit merges the
    /// caller's full set (live + tombstones) into this peer's
    /// draft store and returns the merged set.
    func serveSyncDrafts(_ records: [BearyDraftSyncRecord], phase: String, presentHashes: [String],
                         owner: BearyDraftExchangeOwner, completion: @escaping (Result<(merged: [BearyDraftSyncRecord], wantHashes: [String], offerHashes: [String]), APIError>) -> Void)

    /// One custom-template exchange: merge the caller's full
    /// set (live + delete tombstones) into this peer's template
    /// store, return the merged set.
    func serveSyncTemplates(_ records: [BearyTemplateSyncRecord], completion: @escaping (Result<[BearyTemplateSyncRecord], APIError>) -> Void)

    /// One diary-book exchange: merge the caller's full set into
    /// this peer's book store, return the merged set.
    func serveSyncBooks(_ set: BearyBookSyncSet, completion: @escaping (Result<BearyBookSyncSet, APIError>) -> Void)

    /// One purge-tombstone exchange: record the caller's full
    /// set (deleting local copies, purge always wins) and
    /// return this peer's merged full set.
    func serveSyncPurges(_ records: [BearyPurgeSyncRecord], completion: @escaping (Result<[BearyPurgeSyncRecord], APIError>) -> Void)

    /// One attachment exchange phase: negotiate returns the
    /// merged preview plus want/offer hash lists (bytes move
    /// over media sessions between phases); commit applies
    /// the set and returns the merged full set.
    func serveSyncAttachments(_ records: [BearyAttachmentSyncRecord], phase: String, presentHashes: [String], completion: @escaping (Result<(merged: [BearyAttachmentSyncRecord], wantHashes: [String], offerHashes: [String]), APIError>) -> Void)
}

extension BearyLANPeerServing {

    /// Replica withdrawal is not a global purge. A peer without this op
    /// fails closed so the caller keeps the pending withdrawal.
    func serveRevokeReplica(id: String, completion: @escaping (Result<Void, APIError>) -> Void) {
        completion(.failure(.http(400, nil)))
    }

    /// Default for peers that do not serve restore (test fakes):
    /// fail loudly so the caller's pending restore record stays.
    func serveRestoreTrash(id: String, completion: @escaping (Result<Void, APIError>) -> Void) {
        completion(.failure(.network(NSError(domain: "BearyLANSync", code: 0, userInfo: [NSLocalizedDescriptionKey: "restoreTrash is not supported by this peer"]))))
    }

    /// Default for peers that do not sync bookmarks (test fakes that only
    /// serve entries): fail loudly instead of silently dropping the set.
    func serveSyncBookmarks(_ records: [BearyBookmarkSyncRecord], admission: UUID,
                            commitIfAuthorized: @escaping BearyBookmarkSyncStore.RemoteCommitGate,
                            completion: @escaping (Result<[BearyBookmarkSyncRecord], APIError>) -> Void) {
        completion(.failure(.network(NSError(domain: "BearyLANSync", code: 0, userInfo: [NSLocalizedDescriptionKey: "bookmark sync is not supported by this peer"]))))
    }

    /// Default for peers that do not sync profile assets (test fakes):
    /// fail loudly instead of silently dropping the set.
    func serveSyncProfileAssets(_ set: BearyProfileAssetsSet, avatarData: Data?, completion: @escaping (Result<(set: BearyProfileAssetsSet, avatarData: Data?), APIError>) -> Void) {
        completion(.failure(.network(NSError(domain: "BearyLANSync", code: 0, userInfo: [NSLocalizedDescriptionKey: "profile-assets sync is not supported by this peer"]))))
    }

    /// Default for peers that do not sync settings (test fakes):
    /// fail loudly instead of silently dropping the set.
    func serveSyncSettings(_ entries: [BearySettingsSyncEntry], completion: @escaping (Result<[BearySettingsSyncEntry], APIError>) -> Void) {
        completion(.failure(.network(NSError(domain: "BearyLANSync", code: 0, userInfo: [NSLocalizedDescriptionKey: "settings sync is not supported by this peer"]))))
    }

    /// Default for peers that do not sync drafts (test fakes):
    /// fail loudly instead of silently dropping the set.
    func serveSyncDrafts(_ records: [BearyDraftSyncRecord], phase: String, presentHashes: [String],
                         owner: BearyDraftExchangeOwner, completion: @escaping (Result<(merged: [BearyDraftSyncRecord], wantHashes: [String], offerHashes: [String]), APIError>) -> Void) {
        completion(.failure(.network(NSError(domain: "BearyLANSync", code: 0, userInfo: [NSLocalizedDescriptionKey: "draft sync is not supported by this peer"]))))
    }

    /// Default for peers that do not sync templates (test
    /// fakes): fail loudly instead of dropping the set.
    func serveSyncTemplates(_ records: [BearyTemplateSyncRecord], completion: @escaping (Result<[BearyTemplateSyncRecord], APIError>) -> Void) {
        completion(.failure(.network(NSError(domain: "BearyLANSync", code: 0, userInfo: [NSLocalizedDescriptionKey: "template sync is not supported by this peer"]))))
    }

    /// Default for peers that do not sync diary books (test fakes):
    /// fail loudly instead of silently dropping the set.
    func serveSyncBooks(_ set: BearyBookSyncSet, completion: @escaping (Result<BearyBookSyncSet, APIError>) -> Void) {
        completion(.failure(.network(NSError(domain: "BearyLANSync", code: 0, userInfo: [NSLocalizedDescriptionKey: "book sync is not supported by this peer"]))))
    }

    /// Default for peers that do not exchange purge tombstones
    /// (test fakes): fail loudly instead of dropping the set.
    func serveSyncPurges(_ records: [BearyPurgeSyncRecord], completion: @escaping (Result<[BearyPurgeSyncRecord], APIError>) -> Void) {
        completion(.failure(.network(NSError(domain: "BearyLANSync", code: 0, userInfo: [NSLocalizedDescriptionKey: "purge sync is not supported by this peer"]))))
    }

    /// Default for peers that do not sync attachments (test
    /// fakes): fail loudly instead of dropping the set.
    func serveSyncAttachments(_ records: [BearyAttachmentSyncRecord], phase: String, presentHashes: [String], completion: @escaping (Result<(merged: [BearyAttachmentSyncRecord], wantHashes: [String], offerHashes: [String]), APIError>) -> Void) {
        completion(.failure(.network(NSError(domain: "BearyLANSync", code: 0, userInfo: [NSLocalizedDescriptionKey: "attachment sync is not supported by this peer"]))))
    }
}

/// JSON helpers shared by the store server: encode a Codable value to a
/// plain dictionary (snake_case, like the cloud wire) and decode one back.
/// Using dictionaries throughout avoids depending on any struct's memberwise
/// initialiser.
enum BearyLANJSON {
    static func dictionary<T: Encodable>(from value: T) -> [String: Any]? {
        let encoder = BearyJSON.encoder
        guard let data = try? encoder.encode(value),
              let object = try? JSONSerialization.jsonObject(with: data),
              let dict = object as? [String: Any] else {
            return nil
        }
        return dict
    }

    static func array<T: Encodable>(from values: [T]) -> [[String: Any]]? {
        let encoder = BearyJSON.encoder
        guard let data = try? encoder.encode(values),
              let object = try? JSONSerialization.jsonObject(with: data),
              let array = object as? [[String: Any]] else {
            return nil
        }
        return array
    }

    static func decode<T: Decodable>(_ type: T.Type, from dict: [String: Any]) -> T? {
        guard let data = try? JSONSerialization.data(withJSONObject: dict) else { return nil }
        let decoder = BearyJSON.decoder
        return try? decoder.decode(type, from: data)
    }
}
