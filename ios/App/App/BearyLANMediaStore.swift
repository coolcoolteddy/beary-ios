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
        /// profile-assets 表情字节：complete 时总哈希与它对上，
        /// 字节另落小资产持久目录（Caches 的 lan-media 可被系统清，
        /// 不能当表情唯一副本）。
        var profileAssetHash: String?
    }

    private let directory: URL
    private var sessions: [String: Session] = [:]
    private let lock = NSLock()

    init?() {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return nil
        }
        let directory = caches.appendingPathComponent("lan-media", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        self.directory = directory
    }

    private func sessionDirectory(uploadId: String) -> URL {
        return directory.appendingPathComponent(uploadId, isDirectory: true)
    }

    private func partURL(uploadId: String, partNumber: Int) -> URL {
        return sessionDirectory(uploadId: uploadId).appendingPathComponent("part-\(partNumber)")
    }

    /// Init (or re-init for resume): an existing uploadId with the same
    /// total size resumes from the first unconfirmed part; anything else
    /// starts a fresh session. Returns the resume payload for the reply.
    func handleInit(payload: [String: Any]) -> [String: Any]? {
        guard let totalSize = payload["totalSize"] as? Int, totalSize > 0 else { return nil }
        let requestedId = payload["uploadId"] as? String
        lock.lock()
        defer { lock.unlock() }
        if let requestedId, let session = sessions[requestedId], session.totalSize == totalSize {
            let next = nextPartIndex(of: session)
            return resumePayload(for: session, nextPartIndex: next)
        }
        let uploadId = requestedId ?? UUID().uuidString
        let partSize = BearyLANConstants.mediaPartBytes
        let totalParts = (totalSize + partSize - 1) / partSize
        let session = Session(
            uploadId: uploadId, totalSize: totalSize, partSize: partSize,
            totalParts: totalParts, mimeType: payload["mimeType"] as? String ?? "application/octet-stream",
            previewBase64: payload["previewBase64"] as? String,
            // 同类扫描顺手修：init 带的 profileAssetHash 此前
            // 没读进 session，complete 的小资产落盘恒不触发。
            profileAssetHash: payload["profileAssetHash"] as? String
        )
        sessions[uploadId] = session
        try? FileManager.default.createDirectory(at: sessionDirectory(uploadId: uploadId), withIntermediateDirectories: true)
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
        do {
            try bytes.write(to: partURL(uploadId: header.uploadId, partNumber: header.partNumber), options: .atomic)
        } catch {
            return nil
        }
        lock.lock()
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
        guard parts.count == session.totalParts else { return nil }
        for part in parts {
            guard let number = part["partNumber"] as? Int,
                  let sha = part["sha256"] as? String,
                  session.confirmed[number] == sha else {
                return nil
            }
        }
        let finalURL = directory.appendingPathComponent("assembled-\(uploadId)")
        FileManager.default.createFile(atPath: finalURL.path, contents: nil)
        guard let handle = try? FileHandle(forWritingTo: finalURL) else { return nil }
        var hasher = SHA256()
        var ok = true
        for partNumber in 1...session.totalParts {
            guard let chunk = try? Data(contentsOf: partURL(uploadId: uploadId, partNumber: partNumber)) else {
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
        let totalHash = hasher.finalize().map { String(format: "%02x", $0) }.joined()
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
        if let expected = session.profileAssetHash, expected == totalHash,
           let data = try? Data(contentsOf: storedURL) {
            _ = BearyProfileAssetsStore.storeAssetData(data, expectedHash: expected)
        }
        var result: [String: Any] = ["key": totalHash, "size": session.totalSize]
        if let previewBase64 = session.previewBase64,
           let previewData = Data(base64Encoded: previewBase64) {
            let previewHash = BearyCrypto.sha256Hex(previewData)
            let previewURL = directory.appendingPathComponent(previewHash)
            try? previewData.write(to: previewURL, options: .atomic)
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
        sessions.removeValue(forKey: uploadId)
        lock.unlock()
        try? FileManager.default.removeItem(at: sessionDirectory(uploadId: uploadId))
    }

    /// Stored media file for a completed key (nil when absent).
    func fileURL(forKey key: String) -> URL? {
        let url = directory.appendingPathComponent(key)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}
