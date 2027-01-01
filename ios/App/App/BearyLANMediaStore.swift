import CryptoKit
import Foundation
import Network
import Security
import UIKit

// O-2 拆分：服务端媒体会话（自 BearyLANSync.swift 纯搬移，零行为变化）

// MARK: - Server-side media sessions (init -> part -> complete)

/// Receives chunked media on the listener side. Parts land as temp files
/// (never whole media in memory); on complete the parts are verified against
/// the caller's etags, concatenated, and stored under their content hash.
/// Sessions live in memory only: a restart drops them and the sender re-inits
/// from scratch (the client treats "unknown-upload" as start-over, same as
/// the video protocol's 404 handling).
final class BearyLANMediaStore {

    struct Session {
        var uploadId: String
        var totalSize: Int
        var partSize: Int
        var totalParts: Int
        var mimeType: String
        var confirmed: [Int: String] = [:]
        var previewBase64: String?
        /// Profile-asset transfers are comments in the diary-only leg.
        /// Keep their original clear admission across all resumed parts.
        var profileAssetHash: String?
        var profileClearTicket: BearyLocalClearDurableState.LocalMutationTicket?
        var profileSessionID: UUID?
    }

    private let directory: URL
    private var sessions: [String: Session] = [:]
    private let lock = NSLock()

    init?() {
        guard let caches = BearyPaths.caches else {
            return nil
        }
        let directory = caches.appendingPathComponent("lan-media", isDirectory: true)
        do {
            try FileManager.ensureDirectory(at: directory)
        } catch {
            return nil
        }
        self.directory = directory
    }

    private func sessionDirectory(uploadId: String) -> URL {
        return directory.appendingPathComponent(uploadId, isDirectory: true)
    }

    private func sessionDirectory(_ session: Session) -> URL? {
        guard session.profileAssetHash != nil else { return sessionDirectory(uploadId: session.uploadId) }
        // The confirmed diary clear already covers this persistent media root.
        // An interrupted comment transfer must not leave a sibling hash in the
        // shared legacy LAN or account-asset directories.
        guard let id = session.profileSessionID, let support = BearyPaths.appSupport else { return nil }
        return support.appendingPathComponent("icloud-media", isDirectory: true)
            .appendingPathComponent(".beary-comment-upload-" + id.uuidString, isDirectory: true)
    }

    private func partURL(_ session: Session, partNumber: Int) -> URL? {
        sessionDirectory(session)?.appendingPathComponent("part-\(partNumber)")
    }

    /// Init (or re-init for resume): an existing uploadId with the same
    /// total size resumes from the first unconfirmed part; anything else
    /// starts a fresh session. Returns the resume payload for the reply.
    func handleInit(payload: [String: Any]) -> [String: Any]? {
        // 上限 4GB：原图/原视频足够，极值 totalSize 不进分片算术。
        guard let totalSize = payload["totalSize"] as? Int, totalSize > 0, totalSize <= 4 * 1024 * 1024 * 1024 else { return nil }
        let requestedId = payload["uploadId"] as? String
        let profileHash = payload["profileAssetHash"] as? String
        let profileTicket = profileHash == nil ? nil : BearyLocalClearDurableState.captureLocalMutation()
        if let profileHash {
            guard BearyCloudKitSync.isCanonicalPrivateMediaHash(profileHash),
                  BearyLocalClearDurableState.acceptsLocalMutation(profileTicket),
                  requestedId.map({ UUID(uuidString: $0) != nil }) != false else { return nil }
        }
        lock.lock()
        defer { lock.unlock() }
        if let requestedId, let session = sessions[requestedId], session.totalSize == totalSize {
            guard session.profileAssetHash == profileHash,
                  profileHash == nil || BearyLocalClearDurableState.acceptsLocalMutation(session.profileClearTicket)
            else { return nil }
            let next = nextPartIndex(of: session)
            return resumePayload(for: session, nextPartIndex: next)
        }
        if let requestedId, let old = sessions[requestedId],
           old.profileAssetHash != nil || profileHash != nil { return nil }
        let uploadId = requestedId ?? UUID().uuidString
        let partSize = BearyLANConstants.mediaPartBytes
        let totalParts = (totalSize - 1) / partSize + 1
        let session = Session(
            uploadId: uploadId, totalSize: totalSize, partSize: partSize,
            totalParts: totalParts, mimeType: payload["mimeType"] as? String ?? "application/octet-stream",
            previewBase64: payload["previewBase64"] as? String,
            profileAssetHash: profileHash, profileClearTicket: profileTicket,
            profileSessionID: profileHash == nil ? nil : UUID()
        )
        if profileHash != nil {
            guard let dir = sessionDirectory(session),
                  BearyLocalClearDurableState.withLocalMutation(profileTicket, {
                      (try? FileManager.ensureDirectory(at: dir)) != nil
                  }) == true else { return nil }
        } else {
            try? FileManager.ensureDirectory(at: sessionDirectory(uploadId: uploadId))
        }
        sessions[uploadId] = session
        return resumePayload(for: session, nextPartIndex: 0)
    }

    private func nextPartIndex(of session: Session) -> Int {
        for index in 0..<session.totalParts {
            if session.confirmed[index + 1] == nil { return index }
        }
        return session.totalParts
    }

    private func resumePayload(for session: Session, nextPartIndex: Int) -> [String: Any] {
        var confirmed: [String: String] = [:]
        for (partNumber, sha) in session.confirmed {
            confirmed[String(partNumber)] = sha
        }
        return [
            "uploadId": session.uploadId,
            "nextPartIndex": nextPartIndex,
            "partSize": session.partSize,
            "totalParts": session.totalParts,
            "confirmed": confirmed,
        ]
    }

    /// Stores one part after verifying its sha256. Returns the sha on
    /// success, nil on mismatch / unknown session / bad length.
    func handlePart(header: BearyLANMediaPartHeader, bytes: Data) -> String? {
        guard bytes.count == header.length,
              BearyCrypto.sha256Hex(bytes) == header.sha256 else {
            return nil
        }
        lock.lock()
        guard var session = sessions[header.uploadId],
              header.partNumber >= 1, header.partNumber <= session.totalParts else {
            lock.unlock()
            return nil
        }
        lock.unlock()
        guard let target = partURL(session, partNumber: header.partNumber) else { return nil }
        func writePart() -> Bool {
            do { try bytes.writeAtomically(to: target); return true }
            catch { return false }
        }
        if session.profileAssetHash != nil {
            guard BearyLocalClearDurableState.withLocalMutation(session.profileClearTicket, writePart) == true else { return nil }
        } else if !writePart() { return nil }
        lock.lock()
        if session.profileAssetHash != nil {
            guard sessions[header.uploadId]?.profileSessionID == session.profileSessionID,
                  BearyLocalClearDurableState.acceptsLocalMutation(session.profileClearTicket) else {
                lock.unlock()
                return nil
            }
        }
        session.confirmed[header.partNumber] = header.sha256
        sessions[header.uploadId] = session
        lock.unlock()
        return header.sha256
    }

    /// Verifies every part against the caller's etags, concatenates them
    /// into one file named by the content hash, and returns
    /// {key, previewKey?, size}. Key is the total-content sha256 hex; the
    /// peer resolves it by reading that file (wired by the routing piece).
    func handleComplete(payload: [String: Any]) -> [String: Any]? {
        guard let uploadId = payload["uploadId"] as? String,
              let parts = payload["parts"] as? [[String: Any]] else {
            return nil
        }
        lock.lock()
        guard let session = sessions[uploadId] else {
            lock.unlock()
            return nil
        }
        lock.unlock()
        if session.profileAssetHash != nil {
            return BearyLocalClearDurableState.withLocalMutation(session.profileClearTicket) {
                self.complete(session: session, parts: parts)
            } ?? nil
        }
        return complete(session: session, parts: parts)
    }

    private func complete(session: Session, parts: [[String: Any]]) -> [String: Any]? {
        let uploadId = session.uploadId
        guard parts.count == session.totalParts else { return nil }
        for part in parts {
            guard let number = part["partNumber"] as? Int,
                  let sha = part["sha256"] as? String,
                  session.confirmed[number] == sha else {
                return nil
            }
        }
        guard let sessionDir = sessionDirectory(session) else { return nil }
        let finalURL = session.profileAssetHash == nil
            ? directory.appendingPathComponent("assembled-\(uploadId)")
            : sessionDir.appendingPathComponent("assembled-" + UUID().uuidString)
        defer {
            // Only this transfer's private assembly, never a content-addressed
            // shared file. Failure leaves validated parts available for retry.
            if session.profileAssetHash != nil { try? FileManager.default.removeItem(at: finalURL) }
        }
        FileManager.default.createFile(atPath: finalURL.path, contents: nil)
        guard let handle = try? FileHandle(forWritingTo: finalURL) else { return nil }
        var hasher = SHA256()
        var ok = true
        for partNumber in 1...session.totalParts {
            guard let part = partURL(session, partNumber: partNumber),
                  let chunk = try? Data(contentsOf: part) else {
                ok = false
                break
            }
            hasher.update(data: chunk)
            handle.write(chunk)
        }
        try? handle.close()
        guard ok else {
            try? FileManager.default.removeItem(at: finalURL)
            return nil
        }
        let totalHash = BearyCrypto.hex(hasher.finalize())
        if let expected = session.profileAssetHash {
            guard expected == totalHash, BearyLocalClearDurableState.acceptsLocalMutation(session.profileClearTicket),
                  BearyCloudKitSync.installMediaFile(from: finalURL, expectedHash: totalHash),
                  BearyLocalClearDurableState.acceptsLocalMutation(session.profileClearTicket) else { return nil }
            // Do not create a retained profile-assets copy or a legacy LAN
            // shared hash. The diary media store is the sole new durable copy.
            lock.lock()
            guard sessions[uploadId]?.profileSessionID == session.profileSessionID else {
                lock.unlock()
                return nil
            }
            sessions.removeValue(forKey: uploadId)
            lock.unlock()
            try? FileManager.default.removeItem(at: sessionDir)
            return ["key": totalHash, "size": session.totalSize]
        }
        let storedURL = directory.appendingPathComponent(totalHash)
        try? FileManager.default.removeItem(at: storedURL)
        do {
            try FileManager.default.moveItem(at: finalURL, to: storedURL)
        } catch {
            return nil
        }
        // 本地优先 P0-1：组装字节校验装入持久媒体目录——
        // lan-media 在 Caches，系统回收即本地唯一字节真丢。
        // 装入失败回 nil 让对端重试（会话分片保留不删）。
        guard BearyCloudKitSync.installMediaFile(from: storedURL, expectedHash: totalHash) else {
            return nil
        }
        var result: [String: Any] = ["key": totalHash, "size": session.totalSize]
        if let previewBase64 = session.previewBase64,
           let previewData = Data(base64Encoded: previewBase64) {
            let previewHash = BearyCrypto.sha256Hex(previewData)
            let previewURL = directory.appendingPathComponent(previewHash)
            try? previewData.writeAtomically(to: previewURL)
            _ = BearyCloudKitSync.cacheMediaData(previewData)
            // 持久副本校验通过才回 previewKey，不回悬空哈希。
            if BearyCloudKitSync.ensurePersistentMedia(forKey: previewHash) {
                result["previewKey"] = previewHash
            }
        }
        lock.lock()
        sessions.removeValue(forKey: uploadId)
        lock.unlock()
        try? FileManager.default.removeItem(at: sessionDirectory(uploadId: uploadId))
        return result
    }

    func handleAbort(uploadId: String) {
        lock.lock()
        let session = sessions.removeValue(forKey: uploadId)
        lock.unlock()
        if let session, session.profileAssetHash != nil {
            // An expired abort cannot remove a new transfer after a clear.
            _ = BearyLocalClearDurableState.withLocalMutation(session.profileClearTicket) {
                if let dir = sessionDirectory(session) { try? FileManager.default.removeItem(at: dir) }
            }
        } else {
            try? FileManager.default.removeItem(at: sessionDirectory(uploadId: uploadId))
        }
    }

    /// Stored media file for a completed key (nil when absent).
    func fileURL(forKey key: String) -> URL? {
        let url = directory.appendingPathComponent(key)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}
