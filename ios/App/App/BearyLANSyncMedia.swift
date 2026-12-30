import CryptoKit
import Foundation
import Network
import Security
import UIKit

// O-2 拆分：分块媒体会话（自 BearyLANSync.swift 纯搬移，零行为变化）

// MARK: - 分块媒体会话

extension BearyLANSync {

    // MARK: Chunked media session (init -> part -> complete, resumable)

    /// Runs one chunked upload on the upload queue (NOT the connection queue:
    /// part acks arrive on the connection queue, so blocking this queue on a
    /// semaphore is safe). Mirrors BearyVideoChunkedUpload.upload's flow.
    func runMediaSession(
        submission: BearyLANMessage.Submission? = nil,
        expectedConnection: BearyLANConnection? = nil,
        totalSize: Int, mimeType: String, width: Int, height: Int,
        fingerprint: String?, previewData: Data?,
        profileAssetHash: String? = nil,
        readChunk: @escaping (Int, Int) -> Data?,
        resume: BearyMediaResumeState,
        progress: ((Int64, Int64) -> Void)?,
        onResumeState: ((BearyMediaResumeState) -> Void)?,
        isCancelled: @escaping () -> Bool,
        completion: @escaping (Result<(key: String, previewKey: String?), APIError>) -> Void
    ) {
        uploadQueue.async { [weak self] in
            guard let self else { return }
            guard let connection = self.liveConnection(), expectedConnection == nil || expectedConnection === connection else {
                completion(.failure(.network(URLError(.notConnectedToInternet))))
                return
            }
            var state = resume
            let isResume = state.uploadId != nil
            let uploadId = state.uploadId ?? UUID().uuidString
            // init (fresh or resume): the server answers with the next part
            // index and the confirmed etags for this uploadId.
            var initPayload: [String: Any] = [
                "uploadId": uploadId,
                "totalSize": totalSize,
                "partSize": BearyLANConstants.mediaPartBytes,
                "mimeType": mimeType,
                "width": width,
                "height": height,
            ]
            if let fingerprint { initPayload["fingerprint"] = fingerprint }
            if let profileAssetHash { initPayload["profileAssetHash"] = profileAssetHash }
            if !isResume, let previewData {
                initPayload["previewBase64"] = previewData.base64EncodedString()
            }
            guard !isCancelled() else {
                completion(.failure(.cancelled))
                return
            }
            let initResult = self.sendRequestSync(submission: submission, connection: connection, op: Self.opMediaInit, payload: initPayload)
            switch initResult {
            case .failure(let error):
                if case .http(404, _) = error {
                    // Unknown session (peer restarted): start over fresh.
                    self.runMediaSession(submission: submission, expectedConnection: expectedConnection,
                        totalSize: totalSize, mimeType: mimeType, width: width, height: height,
                        fingerprint: fingerprint, previewData: previewData,
                        profileAssetHash: profileAssetHash, readChunk: readChunk,
                        resume: BearyMediaResumeState(), progress: progress,
                        onResumeState: onResumeState, isCancelled: isCancelled, completion: completion
                    )
                    return
                }
                completion(.failure(error))
                return
            case .success(let reply):
                guard let payload = reply.payload,
                      let serverUploadId = payload["uploadId"] as? String,
                      let nextPartIndex = payload["nextPartIndex"] as? Int,
                      let partSize = payload["partSize"] as? Int,
                      let totalParts = payload["totalParts"] as? Int,
                      partSize > 0, partSize <= 64 * 1024 * 1024,
                      totalParts > 0, totalParts <= 100_000,
                      nextPartIndex >= 0, nextPartIndex <= totalParts else {
                    completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN media-init reply does not decode")))))
                    return
                }
                state.uploadId = serverUploadId
                state.partSize = partSize
                state.totalParts = totalParts
                state.nextPartIndex = nextPartIndex
                if let confirmed = payload["confirmed"] as? [String: String] {
                    for (key, sha) in confirmed {
                        if let number = Int(key) {
                            state.etags[number] = sha
                        }
                    }
                }
                if isResume {
                    self.metrics.noteResume(
                        uploadId: serverUploadId,
                        fromOffset: resume.nextPartIndex * resume.partSize,
                        toOffset: nextPartIndex * partSize
                    )
                }
                onResumeState?(state)
            }
            guard let confirmedUploadId = state.uploadId,
                  state.partSize > 0, state.totalParts > 0 else {
                completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN media-init left no session")))))
                return
            }
            let total = Int64(totalSize)
            // Parts in order; each confirmed before the next is sent.
            while state.nextPartIndex < state.totalParts {
                guard !isCancelled() else {
                    // No abort: the server session stays so the next
                    // foreground resumes from nextPartIndex.
                    completion(.failure(.cancelled))
                    return
                }
                let index = state.nextPartIndex
                let partNumber = index + 1
                let offset = index * state.partSize
                let length = min(state.partSize, totalSize - offset)
                guard length > 0, let chunk = readChunk(offset, length) else {
                    completion(.failure(.network(URLError(.fileDoesNotExist))))
                    return
                }
                let sha = BearyCrypto.sha256Hex(chunk)
                let header = BearyLANMediaPartHeader(
                    uploadId: confirmedUploadId, partNumber: partNumber,
                    offset: offset, length: length, sha256: sha
                )
                var partOK = false
                var lastError: APIError?
                for attempt in 1...BearyLANConstants.maxPartAttempts {
                    guard !isCancelled() else { break }
                    if attempt > 1 {
                        Thread.sleep(forTimeInterval: 1)
                        guard !isCancelled() else { break }
                        self.metrics.noteRetry(partNumber: partNumber, attempt: attempt)
                    }
                    let ack = self.sendPartSync(submission: submission, connection: connection, header: header, chunk: chunk)
                    switch ack {
                    case .success(let ackSha):
                        if ackSha == sha {
                            partOK = true
                        } else {
                            lastError = .http(400, nil)
                        }
                    case .failure(let error):
                        // "mismatch" (400) means the bytes arrived corrupted:
                        // re-read and resend the same part. Network errors
                        // retry too; anything else fails fast.
                        switch error {
                        case .http(400, _), .network:
                            lastError = error
                        case .cancelled:
                            lastError = error
                            break
                        default:
                            lastError = error
                        }
                        if case .cancelled = error { break }
                        if case .http(let status, _) = error, status != 400 {
                            // Non-retryable HTTP error (e.g. unknown-upload
                            // 404): do not burn the remaining attempts.
                            if status == 404 {
                                completion(.failure(error))
                                return
                            }
                        }
                    }
                    if partOK { break }
                    if case .cancelled = lastError { break }
                }
                guard !isCancelled() else {
                    completion(.failure(.cancelled))
                    return
                }
                guard partOK else {
                    completion(.failure(lastError ?? .network(URLError(.timedOut))))
                    return
                }
                state.etags[partNumber] = sha
                state.nextPartIndex += 1
                onResumeState?(state)
                progress?(min(total, Int64(state.nextPartIndex) * Int64(state.partSize)), total)
            }
            // Complete: hand the etags back for the server to verify.
            guard !isCancelled() else {
                completion(.failure(.cancelled))
                return
            }
            let parts = state.etags.sorted(by: { $0.key < $1.key })
                .map { ["partNumber": $0.key, "sha256": $0.value] as [String: Any] }
            guard parts.count == state.totalParts else {
                completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN media parts incomplete at complete")))))
                return
            }
            let completeResult = self.sendRequestSync(submission: submission,
                connection: connection, op: Self.opMediaComplete,
                payload: ["uploadId": confirmedUploadId, "parts": parts]
            )
            switch completeResult {
            case .failure(let error):
                completion(.failure(error))
            case .success(let reply):
                guard let payload = reply.payload,
                      let key = payload["key"] as? String else {
                    completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN media-complete reply does not decode")))))
                    return
                }
                completion(.success((key: key, previewKey: payload["previewKey"] as? String)))
            }
        }
    }

    /// Synchronous request wrapper for the upload queue: blocks the upload
    /// queue (never the connection queue) until the response arrives.
    func sendRequestSync(
        submission: BearyLANMessage.Submission? = nil,
        connection: BearyLANConnection, op: String, payload: [String: Any]
    ) -> Result<BearyLANMessage, APIError> {
        guard isLifecycleActive, liveConnection() === connection else { return .failure(.cancelled) }
        let semaphore = DispatchSemaphore(value: 0)
        var result: Result<BearyLANMessage, APIError>?
        var message = BearyLANMessage(
            id: UUID().uuidString, kind: BearyLANMessage.Kind.request, op: op, payload: payload
        )
        message.submission = submission
        let submitted = transportLifetime.performIfActive {
            guard isLifecycleActive, liveConnection() === connection else { return false }
            connection.request(message) { outcome in
                result = outcome
                semaphore.signal()
            }
            return true
        } ?? false
        guard submitted else { return .failure(.cancelled) }
        let wait = semaphore.wait(timeout: .now() + BearyLANConstants.partTimeoutSeconds)
        guard isLifecycleActive, liveConnection() === connection else { return .failure(.cancelled) }
        // A late callback may still be writing result if the signal never arrived.
        guard wait == .success else { return .failure(.network(URLError(.timedOut))) }
        return result ?? .failure(.network(URLError(.timedOut)))
    }

    /// Sends one part and waits for its ack (upload queue only).
    func sendPartSync(
        submission: BearyLANMessage.Submission? = nil,
        connection: BearyLANConnection, header: BearyLANMediaPartHeader, chunk: Data
    ) -> Result<String, APIError> {
        guard isLifecycleActive, liveConnection() === connection else { return .failure(.cancelled) }
        let semaphore = DispatchSemaphore(value: 0)
        var result: Result<String, APIError>?
        let deadline = DispatchTime.now() + BearyLANConstants.partTimeoutSeconds
        var discard: (() -> Void)?
        transportLifetime.performIfActive {
            guard isLifecycleActive, liveConnection() === connection else { return }
            guard let attempt = connection.registerPartAttempt(uploadId: header.uploadId, partNumber: header.partNumber, completion: { outcome in
                result = outcome
                semaphore.signal()
            }) else { return }
            let submitted = connection.sendMediaPart(header: header, bytes: chunk, admission: submission) { sent in
                if !sent { attempt.reject() }
            }
            // A late ACK for a reused wire ID cannot turn a refused submission into success.
            if submitted { discard = attempt.discard }
        }
        guard let discard else { return .failure(.cancelled) }
        let wait = semaphore.wait(timeout: deadline)
        if wait == .timedOut { discard() }
        guard isLifecycleActive, liveConnection() === connection else { return .failure(.cancelled) }
        guard wait == .success else { return .failure(.network(URLError(.timedOut))) }
        return result ?? .failure(.network(URLError(.timedOut)))
    }
}
