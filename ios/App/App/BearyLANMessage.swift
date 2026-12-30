import CryptoKit
import Foundation
import Network
import Security
import UIKit

// O-2 拆分：消息信封＋媒体分片头（自 BearyLANSync.swift 纯搬移，零行为变化）

// MARK: - Messages (JSON envelope over a frame)

/// One control message. Payload is a plain JSON dictionary (keys are the
/// same snake_case names the cloud API uses, so the server side can reuse
/// the Entry/TrashPage decoding verbatim).
struct BearyLANMessage {
    enum Kind {
        static let request = "request"
        static let response = "response"
        static let hello = "hello"
        static let pairHello = "pair-hello"
        static let pairShare = "pair-share"
        static let pairConfirm = "pair-confirm"
        static let pairKey = "pair-key"
        static let pairError = "pair-error"
        static let pairDiscHello = "pair-disc-hello"
        static let pairDiscChallenge = "pair-disc-challenge"
        static let pairDiscAccept = "pair-disc-accept"
        static let pairDiscReject = "pair-disc-reject"
    }

    /// Request/response correlation. Media-part acks reuse
    /// "<uploadId>:<partNumber>" as the id.
    // Local only. Never decoded from the peer or included in dictionary encoding.
    struct Submission {
        let attempt: (() -> Void, () -> Void) -> Bool

        func callAsFunction(_ send: () -> Void) -> Bool { attempt(send, {}) }
    }
    var submission: Submission? = nil
    var id: String
    var kind: String
    /// Operation for requests ("fetchEntries", "publishEntry", "media-init",
    /// ...); for responses, the ack kind ("media-part-ack").
    var op: String?
    var payload: [String: Any]?
    /// Error code on failed responses ("not-found", "unknown-upload",
    /// "unknown-op", "mismatch", "failed").
    var errorCode: String?

    init(id: String, kind: String, op: String? = nil, payload: [String: Any]? = nil, errorCode: String? = nil) {
        self.id = id
        self.kind = kind
        self.op = op
        self.payload = payload
        self.errorCode = errorCode
    }

    func encode() -> Data? {
        var dict: [String: Any] = ["id": id, "kind": kind]
        if let op { dict["op"] = op }
        if let payload { dict["payload"] = payload }
        if let errorCode { dict["error"] = errorCode }
        return try? JSONSerialization.data(withJSONObject: dict)
    }

    static func decode(_ data: Data) -> BearyLANMessage? {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let dict = object as? [String: Any],
              let id = dict["id"] as? String,
              let kind = dict["kind"] as? String else {
            return nil
        }
        return BearyLANMessage(
            id: id, kind: kind,
            op: dict["op"] as? String,
            payload: dict["payload"] as? [String: Any],
            errorCode: dict["error"] as? String
        )
    }

    /// Decodes the payload through the cloud decoder (snake_case), so a peer
    /// returning Entry/TrashPage JSON is read exactly like a cloud response.
    func decodePayload<T: Decodable>(_ type: T.Type) -> T? {
        guard let payload else { return nil }
        guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return nil }
        let decoder = BearyJSON.decoder
        return try? decoder.decode(type, from: data)
    }
}

/// Header of one media-part frame (JSON) + the raw bytes that follow it.
struct BearyLANMediaPartHeader {
    var uploadId: String
    /// Part numbers start at 1 (video-diary convention).
    var partNumber: Int
    var offset: Int
    var length: Int
    /// SHA-256 hex of the part bytes (the "etag" of the video protocol).
    var sha256: String

    var dictionary: [String: Any] {
        [
            "uploadId": uploadId,
            "partNumber": partNumber,
            "offset": offset,
            "length": length,
            "sha256": sha256,
        ]
    }

    static func decode(_ dict: [String: Any]) -> BearyLANMediaPartHeader? {
        guard let uploadId = dict["uploadId"] as? String,
              let partNumber = dict["partNumber"] as? Int,
              let offset = dict["offset"] as? Int,
              let length = dict["length"] as? Int,
              let sha256 = dict["sha256"] as? String else {
            return nil
        }
        return BearyLANMediaPartHeader(
            uploadId: uploadId, partNumber: partNumber,
            offset: offset, length: length, sha256: sha256
        )
    }
}
