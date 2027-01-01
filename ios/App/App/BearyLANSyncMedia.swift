import CryptoKit
import Foundation
import Network
import Security
import UIKit

// O-2 拆分：分块媒体会话（自 BearyLANSync.swift 纯搬移，零行为变化）

// MARK: - 分块媒体会话

extension BearyLANSync {

    // MARK: Chunked media session (init -> part -> complete, resumable)

    // Capture before opening a file or queuing work. A nil clear ticket is
    // a refusal, never a reason to recapture after a clear has completed.
    struct MediaAdmission {
        let clear = BearyLocalClearDurableState.captureLocalMutation()
        private let profile: Bool
        private let restoreRevision: UUID?
        let generation = SessionManager.shared.currentSessionGeneration
        let owner: BearyTransportCommitIdentity
        let connection: BearyLANConnection?

        init(_ sync: BearyLANSync, profile: Bool = false) {
            self.profile = profile
            restoreRevision = profile ? BearyPaths.restoreAdmission.withAttachmentRead { $0 } : nil
            owner = BearyTransportCommitIdentity.captureLANPeer(accountId: sync.accountId)
            connection = sync.liveConnection()
        }

        func allows(_ sync: BearyLANSync) -> Bool {
            guard connection != nil, sync.isLifecycleActive, sync.liveConnection() === connection, current else { return false }
            guard profile else { return true }
            guard let restoreRevision else { return false }
            return BearyPaths.restoreAdmission.withAttachmentRead(matching: restoreRevision) { _ in true } == true
        }

        // Even a profile cache hit can promote bytes to persistent storage.
        // Reserve only the synchronous store call, never TLS, encoding or callbacks.
        func withProfileAsset(on sync: BearyLANSync, _ work: () -> Void) -> Bool {
            guard let restoreRevision, allows(sync) else { return false }
            #if DEBUG
            connection?.testBeforeProfileMutation?()
            #endif
            return BearyPaths.restoreAdmission.withAttachmentRead(matching: restoreRevision) { _ in
                BearyLocalClearDurableState.withLocalMutation(clear) {
                    guard allows(sync) else { return false }
                    work()
                    return allows(sync)
                } ?? false
            } ?? false
        }

        func admitsProfileReply(on sync: BearyLANSync) -> Bool {
            #if DEBUG
            guard allows(sync) else { return false }
            connection?.testBeforeProfileMutation?()
            #endif
            return allows(sync)
        }

        func profileData(for hash: String, on sync: BearyLANSync) -> Data? {
            var data: Data?
            guard withProfileAsset(on: sync, {
                data = BearyProfileAssetsStore.commentAssetData(forHash: hash, admit: { allows(sync) })
            }) else { return nil }
            return data
        }

        // Bind the original row/profile gate as well as the batch lifetime.
        // A deferred JSON submission must present both again at enqueue.
        func bind(_ original: BearyLANMessage.Submission, on sync: BearyLANSync) -> BearyLANMessage.Submission {
            BearyLANMessage.Submission { [weak sync] send, busy in
                guard let sync, allows(sync) else { return false }
                return BearyLocalClearDurableState.withLocalMutation(clear) {
                    guard allows(sync) else { return false }
                    return original.attempt(send, busy)
                } ?? false
            }
        }

        var current: Bool {
            generation == SessionManager.shared.currentSessionGeneration &&
                BearyLocalClearDurableState.acceptsLocalMutation(clear) && owner.isCurrentLANPeer()
        }
    }

    /// Runs one chunked upload on the upload queue (NOT the connection queue:
    /// part acks arrive on the connection queue, so blocking this queue on a
    /// semaphore is safe). Mirrors BearyVideoChunkedUpload.upload's flow.
    func runMediaSession(
        submission: BearyLANMessage.Submission? = nil,
        admission scope: MediaAdmission, restarted: Bool = false,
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
            guard let self else { return completion(.failure(.cancelled)) }
            guard let connection = scope.connection else {
                completion(.failure(.network(URLError(.notConnectedToInternet))))
                return
            }
            func active() -> Bool {
                !isCancelled() && scope.allows(self)
            }
            // Revalidate on every actual submission, including deferred JSON
            // retries. The finite claim covers enqueue only, never the ACK wait.
            let ticket = BearyLANMessage.Submission { send, busy in
                guard active() else { return false }
                return BearyLocalClearDurableState.withLocalMutation(scope.clear) {
                    guard active() else { return false }
                    if let submission { return submission.attempt(send, busy) }
                    send()
                    return true
                } ?? false
            }
            func restart() {
                guard active(), !restarted else {
                    completion(.failure(.cancelled))
                    return
                }
                self.runMediaSession(submission: submission, admission: scope, restarted: true,
                    totalSize: totalSize, mimeType: mimeType, width: width, height: height,
                    fingerprint: fingerprint, previewData: previewData,
                    profileAssetHash: profileAssetHash, readChunk: readChunk,
                    resume: BearyMediaResumeState(), progress: progress,
                    onResumeState: onResumeState, isCancelled: isCancelled, completion: completion)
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
            guard active() else {
                completion(.failure(.cancelled))
                return
            }
            let initResult = self.sendRequestSync(submission: ticket, connection: connection, op: Self.opMediaInit, payload: initPayload)
            guard active() else { return completion(.failure(.cancelled)) }
            switch initResult {
            case .failure(let error):
                if case .http(404, _) = error, isResume, !restarted {
                    restart()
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
                guard active() else { return completion(.failure(.cancelled)) }
                if restarted {
                    guard serverUploadId == uploadId, nextPartIndex == 0,
                          totalParts == (totalSize - 1) / partSize + 1,
                          (payload["confirmed"] as? [String: String])?.isEmpty == true else {
                        return completion(.failure(.http(400, nil)))
                    }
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
            var usedProbe = false
            // Parts in order; each confirmed before the next is sent.
            while state.nextPartIndex < state.totalParts {
                guard active() else {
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
                guard !connection.partRetired(uploadId: confirmedUploadId, partNumber: partNumber) else {
                    return completion(.failure(.network(URLError(.timedOut))))
                }
                var partOK = false
                var lastError: APIError?
                for attempt in 1...BearyLANConstants.maxPartAttempts {
                    guard active() else { break }
                    if attempt > 1 {
                        Thread.sleep(forTimeInterval: 1)
                        guard active() else { break }
                        self.metrics.noteRetry(partNumber: partNumber, attempt: attempt)
                    }
                    let ack = self.sendPartSync(submission: ticket, connection: connection, header: header, chunk: chunk)
                    guard active() else { return completion(.failure(.cancelled)) }
                    switch ack {
                    case .success(let ackSha):
                        if ackSha == sha {
                            partOK = true
                        } else {
                            lastError = .http(400, nil)
                        }
                    case .failure(let error):
                        if connection.partRetired(uploadId: confirmedUploadId, partNumber: partNumber) {
                            guard !restarted, !usedProbe,
                                  case .network(let cause) = error,
                                  (cause as NSError).code == URLError.Code.timedOut.rawValue else {
                                return completion(.failure(error))
                            }
                            usedProbe = true
                            // A new JSON request UUID resolves uncertainty without
                            // registering another waiter for the retired binary ID.
                            var probe = initPayload
                            probe["uploadId"] = confirmedUploadId
                            probe.removeValue(forKey: "previewBase64")
                            let reply = self.sendRequestSync(submission: ticket, connection: connection,
                                                             op: Self.opMediaInit, payload: probe)
                            guard active() else { return completion(.failure(.cancelled)) }
                            switch reply {
                            case .failure(.http(404, _)):
                                return restart()
                            case .failure(let failure):
                                return completion(.failure(failure))
                            case .success(let message):
                                guard let body = message.payload,
                                      body["uploadId"] as? String == confirmedUploadId,
                                      body["partSize"] as? Int == state.partSize,
                                      body["totalParts"] as? Int == state.totalParts,
                                      let next = body["nextPartIndex"] as? Int,
                                      let confirmed = body["confirmed"] as? [String: String] else {
                                    return completion(.failure(.http(400, nil)))
                                }
                                if next <= index, next >= 0, confirmed[String(partNumber)] == nil {
                                    return restart()
                                }
                                guard next == partNumber, confirmed[String(partNumber)] == sha,
                                      (0..<index).allSatisfy({ i in
                                          guard let prior = state.etags[i + 1] else { return false }
                                          return confirmed[String(i + 1)] == prior
                                      }) else { return completion(.failure(.http(400, nil))) }
                                partOK = true
                            }
                            break
                        }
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
                guard active() else {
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
            guard active() else {
                completion(.failure(.cancelled))
                return
            }
            let parts = state.etags.sorted(by: { $0.key < $1.key })
                .map { ["partNumber": $0.key, "sha256": $0.value] as [String: Any] }
            guard parts.count == state.totalParts else {
                completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN media parts incomplete at complete")))))
                return
            }
            let completeResult = self.sendRequestSync(submission: ticket,
                connection: connection, op: Self.opMediaComplete,
                payload: ["uploadId": confirmedUploadId, "parts": parts]
            )
            guard active() else { return completion(.failure(.cancelled)) }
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
        guard !connection.partRetired(uploadId: header.uploadId, partNumber: header.partNumber) else {
            return .failure(.network(URLError(.timedOut)))
        }
        #if DEBUG
        let timeout = connection.testPartTimeout ?? BearyLANConstants.partTimeoutSeconds
        #else
        let timeout = BearyLANConstants.partTimeoutSeconds
        #endif
        let deadline = DispatchTime.now() + timeout
        var expire: (() -> Void)?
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
            if submitted { expire = attempt.expire }
        }
        guard let expire else { return .failure(.cancelled) }
        let wait = semaphore.wait(timeout: deadline)
        if wait == .timedOut { expire() }
        guard isLifecycleActive, liveConnection() === connection else { return .failure(.cancelled) }
        guard wait == .success else { return .failure(.network(URLError(.timedOut))) }
        return result ?? .failure(.network(URLError(.timedOut)))
    }
}
