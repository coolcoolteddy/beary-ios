import AVFoundation
import Foundation
import Darwin

/// Startup recovery only. Never use display-normalized, cached or partially salvaged drafts.
struct BearyRecordingRecovery {
    typealias Stamp = BearyDraftImageStore.VideoFileFingerprint
    let tmp: URL
    let directory: URL
    let ticket: BearyLocalClearDurableState.LocalMutationTicket?
    var readDrafts: () -> [BearyDraft]? = {
        BearyDraftStore.strictDeletionSettlementDrafts(forAccount: -1, requireOwnedFile: true)
    }
    var owner: Owner?
    var fence = BearyPeoplePublicationFence.shared
    var draftDestination: () -> URL? = { BearyDraftStore.fileURL(for: -1, createDirectory: false) }
    var beforeInstall: ((URL) -> Void)?
    var readEntries: (Set<String>) -> [Entry]? = { voiceIds in
        // The complete archive verifies the completion count but folds duplicate IDs.
        // Also require raw owners, including collisions with recoverable/staged files.
        guard let all = BearyDiaryBookStore.completeExportEntries(accountId: -1) else { return nil }
        let ids = Set(all.compactMap { $0.id })
        guard ids.count == all.count,
              let raw = BearyEntrySyncStore.strictBackupVoiceOwners(accountId: -1, matching: ids.union(voiceIds)),
              raw.count == all.count, Set(raw.compactMap { $0.id }) == ids else { return nil }
        guard let snapshot = BearyEntrySyncStore.RowSnapshot.capture(),
              let blocked = BearyTombstoneStore.strictPeopleBlockedIds(accountId: -1),
              let trash = BearyTrashSyncStore.strictPeopleTrashIds(accountId: -1, expectedSequence: snapshot.trash,
                  expectedPublication: snapshot.publication),
              ids.union(voiceIds).isDisjoint(with: blocked.union(trash)), snapshot.current() else { return nil }
        return raw.sorted { ($0.id ?? "") < ($1.id ?? "") }
    }
    var readTrash: () -> [TrashItem]? = {
        guard let snapshot = BearyEntrySyncStore.RowSnapshot.capture(),
              let items = BearyTrashSyncStore.strictVoiceTrashItems(accountId: -1, expectedSequence: snapshot.trash,
                  expectedPublication: snapshot.publication), snapshot.current() else { return nil }
        return items
    }
    var writeDrafts: ([BearyDraft]) -> Bool = { BearyDraftStore.saveAll($0, forAccount: -1) }
    var copy: (URL, URL) throws -> Void = { try FileManager.default.copyItem(at: $0, to: $1) }
    var duration: (URL) -> Double? = { (try? AVAudioPlayer(contentsOf: $0))?.duration }

    var current: Bool {
        BearyLocalClearDurableState.acceptsLocalMutation(ticket) && !BearyLocalClearDurableState.hasUnresolved
    }

    private static func legacyName(_ name: String) -> Bool {
        name.hasPrefix("beary-voice-" + "record-") && name.hasSuffix(".m4a") && !name.contains("/")
    }

    /// Only called by explicit clear after the admitted workers drain. Never sweep other tmp items.
    static func clearLegacy(in tmp: URL) -> Int {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: tmp.path) else { return 1 }
        var failures = 0
        for name in names where legacyName(name) {
            let source = tmp.appendingPathComponent(name)
            var info = stat()
            guard source.path.withCString({ Darwin.lstat($0, &info) }) == 0,
                  info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else { failures += 1; continue }
            do { try FileManager.default.removeItem(at: source) } catch { failures += 1 }
        }
        return failures
    }

    // Two different captures can have identical audio. A source instance gets its own
    // durable IDs before copying. The digest verifies bytes, never ownership.
    private struct Transfer: Codable, Equatable {
        let source: String
        let key: String
        let digest: String
        let voiceId: String
        let draftId: String
        let clientReq: String
        var attempted = false

        func write(_ url: URL) throws {
            guard url.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
            try JSONEncoder().encode(self).writeAtomically(to: url)
            guard try JSONDecoder().decode(Self.self, from: Data(contentsOf: url)) == self else { // local-first: allow local legacy transfer journal readback only
                throw CocoaError(.fileReadCorruptFile)
            }
        }
    }

    private func key(_ source: URL, _ stamp: Stamp) -> String? {
        // Reading or changing protection may update ctime. Use birth time for the
        // persistent identity; keep the full stamp for in-flight replacement checks.
        var info = stat()
        guard source.path.withCString({ Darwin.lstat($0, &info) }) == 0,
              Stamp.read(source) == stamp else { return nil }
        return BearyCrypto.sha256Hex([source.lastPathComponent, String(stamp.device), String(stamp.inode),
            String(info.st_birthtimespec.tv_sec), String(info.st_birthtimespec.tv_nsec)].joined(separator: "|"))
    }

    private static let migrationLock = NSLock()

    func recoverLegacy() {
        Self.migrationLock.lock()
        defer { Self.migrationLock.unlock() }
        guard current, let names = try? FileManager.default.contentsOfDirectory(atPath: tmp.path) else { return }
        let prefix = ".legacy-voice-"
        let sources = names.filter(Self.legacyName)
        let existing = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        var journals = Set(existing.filter { $0.hasPrefix(prefix) && $0.hasSuffix(".json") })
        for name in sources {
            let source = tmp.appendingPathComponent(name)
            guard current, let stamp = Stamp.read(source) else { continue }
            guard let id = key(source, stamp) else { continue }
            let journal = prefix + id + ".json"
            guard !journals.contains(journal),
                  let hash = BearyVoiceWaveform.hashFile(source, isCurrent: { current }),
                  Stamp.read(source) == stamp else { continue }
            let transfer = Transfer(source: name, key: id, digest: hash, voiceId: UUID().uuidString,
                                    draftId: BearyDraftStore.newDraftId(), clientReq: BearyDraftStore.newClientReq())
            _ = BearyLocalClearDurableState.withLocalMutation(ticket) {
                guard current, (try? FileManager.ensureDirectory(at: directory)) != nil,
                      let files = try? FileManager.default.contentsOfDirectory(atPath: directory.path),
                      !files.contains(journal), (try? transfer.write(directory.appendingPathComponent(journal))) != nil
                else { return }
                journals.insert(journal)
            }
        }
        // A purged tmp directory must not strand a verified library copy.
        for name in journals {
            let url = directory.appendingPathComponent(name)
            guard current, url.isFileURL, Stamp.read(url) != nil,
                  let bytes = try? Data(contentsOf: url), // local-first: allow local legacy transfer journal only
                  let transfer = try? JSONDecoder().decode(Transfer.self, from: bytes),
                  name == prefix + transfer.key + ".json", Self.legacyName(transfer.source),
                  UUID(uuidString: transfer.voiceId) != nil, UUID(uuidString: transfer.draftId) != nil
            else { continue }
            _ = BearyLocalClearDurableState.withLocalMutation(ticket) {
                do { try resume(transfer, journal: url) } catch { return } // keep the transfer for retry
            }
        }
    }

    private func resume(_ transfer: Transfer, journal: URL) throws {
        let fm = FileManager.default
        let source = tmp.appendingPathComponent(transfer.source)
        let target = directory.appendingPathComponent(transfer.voiceId + ".m4a")
        let stamp = Stamp.read(source)
        if let stamp {
            guard key(source, stamp) == transfer.key,
                  BearyVoiceWaveform.hashFile(source, isCurrent: { current }) == transfer.digest else { return }
        } else if try fm.contentsOfDirectory(atPath: tmp.path).contains(transfer.source) { return }

        if Stamp.read(target) == nil {
            // A completed copy can outlive both the process and the OS-purgeable
            // source. Resume that exact stage; never discard the only verified bytes.
            guard !transfer.attempted, current else { return }
            let scratch = directory.appendingPathComponent(".copy-" + transfer.voiceId)
            let stagedHash = BearyVoiceWaveform.hashFile(scratch, isCurrent: { current })
            if stagedHash != transfer.digest {
                guard let stamp, Stamp.read(source) == stamp, current else { return }
                if fm.fileExists(atPath: scratch.path) {
                    var info = stat()
                    guard scratch.path.withCString({ Darwin.lstat($0, &info) }) == 0,
                          info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
                          info.st_size == 0 || stagedHash != nil,
                          BearyVoiceWaveform.hashFile(source, isCurrent: { current }) == transfer.digest else { return }
                    try fm.removeItem(at: scratch)
                }
                try copy(source, scratch)
            }
            guard Stamp.read(scratch) != nil,
                  BearyVoiceWaveform.hashFile(scratch, isCurrent: { current }) == transfer.digest else { return }
            try fm.moveItem(at: scratch, to: target) // never replace a different recording
        }
        guard let saved = Stamp.read(target),
              BearyVoiceWaveform.hashFile(target, isCurrent: { current }) == transfer.digest,
              let seconds = duration(target), seconds.isFinite, seconds >= 1, seconds < Double(Int.max),
              let journalStamp = Stamp.read(journal) else { return }
        let voice = BearyDraftVoiceItem(voiceId: transfer.voiceId, duration: Int(seconds.rounded()))
        let draft = Self.localDraft(voice, id: transfer.draftId, request: transfer.clientReq)
        func unchanged() -> Bool { current && Stamp.read(source) == stamp && Stamp.read(target) == saved }

        BearyDraftStore.writeLock.lock()
        defer { BearyDraftStore.writeLock.unlock() }
        guard unchanged(), Stamp.read(journal) == journalStamp, let rows = readDrafts() else { return }
        var state = transfer
        if !state.attempted {
            guard !rows.contains(where: { Self.overlaps($0, draft) }) else { return }
            state.attempted = true
            try state.write(journal)
            guard writeDrafts(rows + [draft]) else {
                // Only a definite failed write with a clean negative read permits another insert.
                if let after = readDrafts(), !after.contains(where: { Self.overlaps($0, draft) }) {
                    try transfer.write(journal)
                }
                return
            }
        }
        // An ambiguous write followed by absence may mean a user deleted or published it.
        guard let after = readDrafts(), Self.confirmed(draft, in: after), unchanged() else { return }
        if stamp != nil { try fm.removeItem(at: source) }
        try fm.removeItem(at: journal)
    }

    static func overlaps(_ row: BearyDraft, _ expected: BearyDraft) -> Bool {
        row.draftId == expected.draftId || row.clientReq == expected.clientReq ||
            row.voice?.voiceId.lowercased() == expected.voice?.voiceId.lowercased()
    }

    static func confirmed(_ expected: BearyDraft, in rows: [BearyDraft]) -> Bool {
        let matches = rows.filter { overlaps($0, expected) }
        guard matches.count == 1, let row = matches.first else { return false }
        return row.draftId == expected.draftId && row.clientReq == expected.clientReq &&
            row.voice?.voiceId == expected.voice?.voiceId && row.voice?.fileExtension == expected.voice?.fileExtension &&
            row.voice?.duration == expected.voice?.duration && row.deviceOnly && row.committedReceipt == nil
    }

    static func localDraft(_ voice: BearyDraftVoiceItem, id: String, request: String) -> BearyDraft {
        BearyDraft(draftId: id, content: "", images: [], voice: voice, clientReq: request,
            updatedAt: Date().timeIntervalSince1970, weather: nil, recipientId: nil, recipientName: nil,
            recipientAvatar: nil, quoteId: nil, quoteAuthorName: nil, quoteAuthorAvatar: nil,
            quoteCreatedAt: nil, quoteContent: nil, quoteImages: [], quoteIsPublic: nil,
            quoteDeleted: false, deviceOnly: true)
    }
}

extension BearyRecordingRecovery {
    static let suffix = ".recording.json"

    // The storage bucket is always local. Only an independently resolved
    // editor identity may assert which account (including guest) acted.
    struct Owner {
        let id: Int
        let generation: UInt64

        static func resolved(userId: Int?, identityResolved: Bool, authUnknown: Bool,
                             expired: Bool, bucket: Int?) -> Self? {
            guard identityResolved, !authUnknown, !expired else { return nil }
            return Self(userId: userId, resolvedGuest: userId == nil, bucket: bucket)
        }

        init?(userId: Int?, resolvedGuest: Bool, bucket: Int?,
              fence: BearyPeoplePublicationFence = .shared) {
            guard bucket == nil || bucket == -1 else { return nil }
            if let userId {
                guard userId > 0, !resolvedGuest else { return nil }
                id = userId
            } else {
                guard resolvedGuest else { return nil }
                id = -1
            }
            generation = fence.rowOwnerGeneration
        }
    }

    // Session and document proof stay in memory. A physical -1 directory
    // never substitutes for the actor who opened or replaced the document.
    struct EditorDocument {
        let generation: Int
        let session: BearyBookmarkProjection.Owner
        let ticket: BearyLocalClearDurableState.LocalMutationTicket?
        let ownerGeneration: UInt64

        init(_ document: BearyDraftDocumentIdentity, session: BearyBookmarkProjection.Owner,
             ticket: BearyLocalClearDurableState.LocalMutationTicket?,
             fence: BearyPeoplePublicationFence = .shared) {
            generation = document.generation
            self.session = session
            self.ticket = ticket
            ownerGeneration = fence.rowOwnerGeneration
        }

        func accepts(_ document: BearyDraftDocumentIdentity, current: BearyBookmarkProjection.Owner,
                     ticket: BearyLocalClearDurableState.LocalMutationTicket?,
                     fence: BearyPeoplePublicationFence = .shared) -> Bool {
            document.matches(generation) && current == session && self.ticket == ticket &&
                BearyLocalClearDurableState.acceptsLocalMutation(ticket) && ownerGeneration == fence.rowOwnerGeneration
        }

        func capture(_ action: Origin.Action, accountId: Int?, fresh: BearyBookmarkProjection.Owner?,
                     owner: Owner?, entry: Entry?, draftId: String?, request: String?, deviceOnly: Bool) -> Capture? {
            guard BearyLocalClearDurableState.acceptsLocalMutation(ticket) else { return nil }
            if let owner {
                guard owner.id == session.accountId, owner.generation == ownerGeneration else { return nil }
            }
            if let accountId {
                guard accountId == session.accountId else { return nil }
            } else {
                // A reset deliberately clears composerOriginAccountId. Only the
                // original replacement's fresh-document proof can fill this gap.
                guard entry == nil, fresh == session else { return nil }
            }
            // Local writing is allowed before /me settles. The live document,
            // not a later login, owns those callbacks. Never grant recovery here.
            guard let owner else {
                var unknown = Origin.composer(action, accountId: accountId, owner: nil, entry: entry,
                                              draftId: draftId, request: request, deviceOnly: deviceOnly)
                unknown.unresolved = true
                return Capture(document: self, origin: unknown)
            }
            let origin = Origin.composer(action, accountId: owner.id, owner: owner, entry: entry,
                                         draftId: draftId, request: request, deviceOnly: deviceOnly)
            return Capture(document: self, origin: origin)
        }
    }

    struct Capture {
        let document: EditorDocument
        let origin: Origin
    }

    struct Origin: Codable, Equatable {
        enum Kind: String, Codable { case entry, draft, newDraft, onboarding }
        enum Action: String, Codable { case microphone, imported }
        let kind: Kind
        let documentId: String?
        let accountId: Int?
        let deviceOnly: Bool
        var action: Action?
        var localOwner: Int?
        var clientReq: String?
        var entryCreatedAt: Int?
        var entryAuthor: Int?
        var unresolved: Bool?

        static func composer(_ action: Action, accountId: Int?, owner: Owner?, entry: Entry?,
                             draftId: String?, request: String?, deviceOnly: Bool) -> Self {
            let matches = owner.map { $0.id == accountId || ($0.id == -1 && accountId == nil) } ?? false
            return Self(kind: entry != nil ? .entry : (draftId == nil ? .newDraft : .draft),
                        documentId: entry == nil ? draftId : entry?.id, accountId: accountId,
                        deviceOnly: entry?.isDeviceOnly == true || deviceOnly, action: action,
                        localOwner: matches ? owner?.id : nil, clientReq: entry == nil ? request : nil,
                        entryCreatedAt: entry?.createdAt, entryAuthor: entry?.authorId)
        }

        func authorized(by owner: Owner, version: Int?) -> Bool {
            guard unresolved == nil else { return false }
            switch version {
            case 2:
                guard accountId == owner.id, action == nil, localOwner == nil, clientReq == nil,
                      entryCreatedAt == nil, entryAuthor == nil else { return false }
                return kind == .newDraft ? documentId == nil : documentId?.isEmpty == false
            case 3, 4:
                guard action != nil, localOwner == owner.id,
                      accountId == owner.id || (owner.id == -1 && accountId == nil) else { return false }
                switch kind {
                case .entry: return entryCreatedAt != nil && documentId?.isEmpty == false
                case .draft: return clientReq?.isEmpty == false && documentId?.isEmpty == false
                case .newDraft: return documentId == nil && entryCreatedAt == nil && entryAuthor == nil
                case .onboarding: return false
                }
            default: return false
            }
        }

        func owns(_ entry: Entry) -> Bool {
            guard kind == .entry, entry.id == documentId, !entry.isPlaceholder,
                  entry.isDeviceOnly == deviceOnly else { return false }
            if action == nil { return entry.authorId == nil || entry.authorId == accountId }
            return entry.createdAt == entryCreatedAt && entry.authorId == entryAuthor
        }
    }

    private static func localReferenceData(_ url: URL) throws -> Data {
        guard url.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
        return try Data(contentsOf: url) // local-first: allow local recording lifecycle and edit checkpoint only
    }

    struct Marker: Codable, Equatable {
        let voiceId: String
        let createdAtMs: Int
        let version: Int?
        let origin: Origin?
        var pendingDraftId: String?
        var pendingRequest: String?
        var captureId: UUID?

        // Both production paths reserve the sidecar before the first audio byte.
        // The caller holds the original clear admission while reserving.
        static func reserve(in directory: URL, accountId: Int?, origin: Origin, ext: String) -> (voiceId: String, url: URL)? {
            let id = UUID().uuidString
            guard directory.isFileURL, BearyVoiceFileNaming.supportedExtensions.contains(ext),
                  begin(voiceId: id, createdAtMs: Date.nowMs, accountId: accountId, origin: origin,
                        at: directory.appendingPathComponent(id + BearyRecordingRecovery.suffix)) else { return nil }
            return (id, directory.appendingPathComponent(id + "." + ext))
        }

        private static func hasReadableAudio(_ url: URL) -> Bool {
            guard let player = try? AVAudioPlayer(contentsOf: url),
                  player.duration.isFinite, player.duration > 0 else { return false }
            return true
        }

        static func importAudio(from source: URL, accountId: Int?, origin: Origin,
                                clearTicket: BearyLocalClearDurableState.LocalMutationTicket?,
                                directory: () -> URL?) -> (voiceId: String, fileExtension: String)? {
            let ext = source.pathExtension.lowercased()
            guard source.isFileURL, origin.action == .imported, BearyVoiceFileNaming.supportedExtensions.contains(ext),
                  BearyLocalClearDurableState.acceptsLocalMutation(clearTicket),
                  let size = BearyDiaryAttachmentStore.regularFileSize(at: source), size > 0,
                  hasReadableAudio(source) else { return nil }
            let staged = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
            defer { try? FileManager.default.removeItem(at: staged) }
            do { try FileManager.default.copyItem(at: source, to: staged) } catch { return nil }
            // Only validated private bytes get a recoverable voice id. A
            // source extension or an earlier successful read is not proof.
            guard BearyDiaryAttachmentStore.regularFileSize(at: staged) == size,
                  hasReadableAudio(staged) else { return nil }
            return BearyLocalClearDurableState.withLocalMutation(clearTicket) { () -> (String, String)? in
                guard let directory = directory(),
                      let file = reserve(in: directory, accountId: accountId, origin: origin, ext: ext) else { return nil }
                do {
                    try FileManager.default.moveItem(at: staged, to: file.url)
                    bindUnpublishedAudio(file.url)
                    return (file.voiceId, ext)
                } catch { return nil }
            } ?? nil
        }

        static func begin(voiceId: String, createdAtMs: Int, accountId: Int?, origin: Origin, at url: URL) -> Bool {
            guard accountId == origin.accountId, url.lastPathComponent == voiceId + BearyRecordingRecovery.suffix else {
                return false
            }
            let marker = Self(voiceId: voiceId, createdAtMs: createdAtMs,
                              version: origin.action == nil ? 2 : 4, origin: origin, captureId: UUID())
            return (try? marker.write(to: url)) != nil
        }

        // A marker is only a locator. This separate, one-use local proof is
        // issued by the original writer, never by a restart or a retry. The
        // audio can still be growing, so bind its birth, not its final size.
        private struct Unpublished: Codable, Equatable {
            let marker: Marker
            let name: String
            let device: Int64
            let inode: UInt64
            let birthSeconds: Int64
            let birthNanos: Int64

            init?(_ marker: Marker, audio: URL) {
                var file = stat()
                guard marker.version == 4, marker.captureId != nil,
                      marker.pendingDraftId == nil, marker.pendingRequest == nil,
                      let source = marker.origin, source.localOwner != nil, source.unresolved == nil,
                      source.kind == .newDraft || source.kind == .draft,
                      audio.isFileURL, audio.deletingPathExtension().lastPathComponent == marker.voiceId,
                      audio.path.withCString({ Darwin.lstat($0, &file) }) == 0,
                      file.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), file.st_nlink == 1,
                      file.st_birthtimespec.tv_sec > 0 else { return nil }
                self.marker = marker
                name = audio.lastPathComponent
                device = Int64(file.st_dev)
                inode = UInt64(file.st_ino)
                birthSeconds = Int64(file.st_birthtimespec.tv_sec)
                birthNanos = Int64(file.st_birthtimespec.tv_nsec)
            }
        }

        private static func proofURL(_ id: String, in directory: URL) -> URL {
            directory.appendingPathComponent(".unpublished-" + id)
        }

        static func bindUnpublishedAudio(_ audio: URL) {
            let id = audio.deletingPathExtension().lastPathComponent
            let base = audio.deletingLastPathComponent()
            let url = base.appendingPathComponent(id + BearyRecordingRecovery.suffix)
            guard UUID(uuidString: id) != nil, let stamp = Stamp.read(url), stamp.bytes <= 16384,
                  let data = try? BearyRecordingRecovery.localReferenceData(url),
                  let marker = try? JSONDecoder().decode(Self.self, from: data),
                  let proof = Unpublished(marker, audio: audio),
                  let bytes = try? JSONEncoder().encode(proof) else { return }
            try? bytes.write(to: proofURL(id, in: base), options: .withoutOverwriting)
        }

        private static func retiredURL(_ capture: UUID, in directory: URL) -> URL {
            // A read-only voice directory can still have a writable sibling
            // beside the draft store. Explicit clear covers the voice prefix.
            directory.deletingLastPathComponent().appendingPathComponent(
                directory.lastPathComponent + ".retired-" + capture.uuidString)
        }

        private static func absent(_ url: URL) -> Bool {
            var info = stat()
            return url.path.withCString { Darwin.lstat($0, &info) != 0 && errno == ENOENT }
        }

        func isUnpublished(_ audio: URL) -> Bool {
            let directory = audio.deletingLastPathComponent()
            let url = Self.proofURL(voiceId, in: directory)
            guard let captureId, Self.absent(Self.retiredURL(captureId, in: directory)),
                  let expected = Unpublished(self, audio: audio),
                  let stamp = Stamp.read(url), stamp.bytes <= 32768,
                  let data = try? BearyRecordingRecovery.localReferenceData(url),
                  let proof = try? JSONDecoder().decode(Unpublished.self, from: data)
            else { return false }
            return expected == proof && Stamp.read(url) == stamp
        }

        // The draft lock serializes release with the last pre-install check.
        // Only unlink the capability, never the source audio or its marker.
        static func unlinkProof(_ url: URL) -> Bool {
            url.path.withCString { Darwin.unlink($0) == 0 || errno == ENOENT }
        }

        static func withdraw(_ id: String?, in directory: URL? = BearyVoiceFileNaming.directory,
                             unlink: (URL) -> Bool = unlinkProof) -> Bool {
            guard let id, let uuid = UUID(uuidString: id), uuid.uuidString.lowercased() == id.lowercased() else { return true }
            guard let directory, directory.isFileURL else { return false }
            let url = proofURL(id, in: directory)
            if unlink(url) || absent(url) { return true }
            // A denied unlink need not block the draft. Persist a negative
            // receipt for this exact writer instance, never for an audio hash
            // or a reusable voice ID. Even a torn receipt denies auto-claim.
            guard let stamp = Stamp.read(url), stamp.bytes <= 32768,
                  let data = try? BearyRecordingRecovery.localReferenceData(url),
                  let proof = try? JSONDecoder().decode(Unpublished.self, from: data),
                  proof.marker.voiceId.lowercased() == id.lowercased(),
                  let capture = proof.marker.captureId else { return false }
            let retired = retiredURL(capture, in: directory)
            let receipt = Data(capture.uuidString.utf8)
            if absent(retired) {
                do { try receipt.write(to: retired, options: .withoutOverwriting) }
                catch { return false }
            }
            guard let saved = Stamp.read(retired), saved.bytes == receipt.count,
                  (try? BearyRecordingRecovery.localReferenceData(retired)) == receipt,
                  Stamp.read(retired) == saved, Stamp.read(url) == stamp else { return false }
            return true
        }

        static func claimPublication(_ draft: BearyDraft, receipt: BearyPublishReceipt,
                                     accountId: Int?, in directory: URL? = BearyVoiceFileNaming.directory) -> Bool {
            guard let voice = draft.voice, UUID(uuidString: voice.voiceId) != nil else { return true }
            guard let directory, directory.isFileURL else { return false }
            var info = stat()
            let proof = proofURL(voice.voiceId, in: directory)
            if proof.path.withCString({ Darwin.lstat($0, &info) }) != 0 { return errno == ENOENT }
            guard receipt.accountId == accountId, receipt.clientReq == draft.clientReq,
                  !receipt.entryId.isEmpty, let fingerprint = receipt.draftFingerprint,
                  draft.publicationFingerprint == fingerprint else { return false }
            return withdraw(voice.voiceId, in: directory)
        }

        // Shared by the app's final sidecar adoption and the synthetic disk test.
        static func copyForCommit(source: URL, target: URL, hashFile: (URL) -> String?) -> Bool {
            guard source.isFileURL, target.isFileURL,
                  source.deletingLastPathComponent() == target.deletingLastPathComponent(),
                  let hash = hashFile(source) else { return false }
            let id = source.deletingPathExtension().lastPathComponent
            BearyDraftStore.writeLock.lock()
            let released = withdraw(id, in: source.deletingLastPathComponent())
            BearyDraftStore.writeLock.unlock()
            guard released else { return false }
            if source == target || hashFile(target) == hash { return true }
            let temp = target.deletingLastPathComponent().appendingPathComponent(".commit-" + UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: temp) }
            do {
                try FileManager.default.copyItem(at: source, to: temp)
                guard hashFile(temp) == hash else { return false }
                try FileManager.replaceItemOrMove(at: temp, to: target)
                return true
            } catch { return false }
        }

        func write(to url: URL) throws {
            guard url.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
            let data = try JSONEncoder().encode(self)
            try data.writeAtomically(to: url)
            guard try BearyRecordingRecovery.localReferenceData(url) == data else { throw CocoaError(.fileReadCorruptFile) }
        }
    }

    // All editors share the -1 bucket, including editors bound to a signed-in owner.
    // Never run the UI's partial salvage or corrupt-backup writer during this scan.
    private func checkpoints() throws -> [BearyDraftStore.BearyEditCheckpoint] {
        let base = directory.deletingLastPathComponent()
        let prefix = "beary_edit_checkpoint_-1_"
        let names = try FileManager.default.contentsOfDirectory(atPath: base.path)
        return try names.filter { $0.lowercased().hasPrefix(prefix) }.map { name in
            let url = base.appendingPathComponent(name)
            guard let stamp = Stamp.read(url), name.hasSuffix(".json") else { throw CocoaError(.fileReadCorruptFile) }
            let data = try Self.localReferenceData(url)
            let row = try JSONDecoder().decode(BearyDraftStore.BearyEditCheckpoint.self, from: data)
            guard !BearyStoreSchema.isNewerThanSupported(data), Stamp.read(url) == stamp,
                  !row.entryId.isEmpty, row.accountId == -1 || row.accountId > 0,
                  name == prefix + row.entryId.sanitizedFileStem(replacingWith: "-") + ".json"
            else { throw CocoaError(.fileReadCorruptFile) }
            return row
        }
    }

    // Only the final rename/unlink executes inside the writer fence. The draft
    // lock serializes ordinary draft and checkpoint changes throughout.
    private struct Receipt {
        let claim: BearyPeoplePublicationFence.VoiceClaim
        let fence: BearyPeoplePublicationFence
        let tombstones: Int
        let trash: Int

        var valid: Bool {
            fence.voiceClaim() == claim &&
                BearyTombstoneStore.currentPeopleExposureRevision() == tombstones &&
                BearyTrashSyncStore.currentWriteSequence() == trash
        }

        func install(_ staged: URL?, at url: URL, pending: (URL, URL)? = nil) -> Bool {
            guard valid else { return false }
            var ok = false
            _ = BearyTombstoneStore.performIfPeopleExposureCurrent(tombstones) {
                ok = fence.installVoiceRecovery(claim, staged: staged, destination: url, pending: pending)
            }
            return ok
        }
    }

    private struct EntryVersion: Equatable {
        let id: String?
        let author: Int?
        let created: Int?
        let updated: Int?
        let key: String?
        let ext: String?
        let local: Bool
        let placeholder: Bool

        init(_ row: Entry) {
            id = row.id
            author = row.authorId
            created = row.createdAt
            updated = row.updatedAt
            key = row.voiceKey
            ext = row.voiceFileExtension
            local = row.isDeviceOnly
            placeholder = row.isPlaceholder
        }
    }

    private func saveReference(_ rows: [BearyDraft], receipt: Receipt, marker: URL, pending: Marker,
                               valid: () -> Bool) -> Bool {
        guard let url = draftDestination(), BearyStoreSchema.mayWrite(to: url),
              let data = BearyStoreSchema.encodeArray(rows.map(\.quoteReferenceOnly), encoder: JSONEncoder())
        else { return false }
        let staged = url.appendingPathExtension("tmp")
        let intent = marker.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".tmp")
        defer {
            try? FileManager.default.removeItem(at: staged)
            try? FileManager.default.removeItem(at: intent)
        }
        do {
            try data.writeAtomically(to: staged)
            try pending.write(to: intent)
        } catch { return false }
        beforeInstall?(url)
        guard valid(), receipt.install(staged, at: url, pending: (intent, marker)) else { return false }
        BearyDraftStore.noteCommittedWrite()
        return true
    }

    private func deletedEntries() -> [Entry]? {
        guard let rows = readTrash() else { return nil }
        var ids = Set<String>()
        var entries = [Entry]()
        for row in rows {
            guard !row.id.isEmpty, ids.insert(row.id).inserted,
                  let snapshot = row.entrySnapshot, snapshot.id == row.id, !snapshot.isPlaceholder
            else { return nil }
            entries.append(snapshot)
        }
        return entries.sorted { ($0.id ?? "") < ($1.id ?? "") }
    }

    // Physical adoption can predate voiceKey. Equal bytes are a reason to
    // defer an ambiguous claim, never a receipt for deleting a source.
    private func possibleAdoption(_ entries: [Entry], files: [String: [String]], source: Stamp,
                                  hash: String, origin: Origin) -> Bool {
        for entry in entries {
            guard let id = entry.id, !id.isEmpty else { return true }
            if id == origin.clientReq || id == origin.documentId || entry.voiceKey?.lowercased() == hash { return true }
            guard let names = files[BearyVoiceFileNaming.sanitizedId(id).lowercased()] else { continue }
            guard names.count == 1, let name = names.first else { return true }
            let adopted = directory.appendingPathComponent(name)
            guard let stamp = Stamp.read(adopted) else { return true }
            guard stamp.bytes == source.bytes else { continue }
            guard let digest = BearyVoiceWaveform.hashFile(adopted, isCurrent: { current }),
                  Stamp.read(adopted) == stamp, digest != hash else { return true }
        }
        return false
    }

    func recoverReferences(before launch: Int) {
        guard current, let owner, let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
        let suffix = Self.suffix
        let voiceIds: [String] = names.compactMap { name in
            guard name.hasSuffix(suffix) else { return nil }
            let voiceId = String(name.dropLast(suffix.count))
            return UUID(uuidString: voiceId) == nil ? nil : voiceId
        }
        guard !voiceIds.isEmpty else { return }
        let audioFiles = Dictionary(grouping: names.filter {
            BearyVoiceFileNaming.supportedExtensions.contains(($0 as NSString).pathExtension.lowercased())
        }, by: { ($0 as NSString).deletingPathExtension.lowercased() })
        guard voiceIds.contains(where: { audioFiles[$0.lowercased()]?.count == 1 }),
              let claim = fence.voiceClaim(), owner.generation == claim.owner else { return }
        let receipt = Receipt(claim: claim, fence: fence,
                              tombstones: BearyTombstoneStore.currentPeopleExposureRevision(),
                              trash: BearyTrashSyncStore.currentWriteSequence())
        guard let entries = readEntries(Set(voiceIds)), let deleted = deletedEntries(), receipt.valid else { return }
        let deletedVersions = deleted.map(EntryVersion.init)
        let versions = entries.map(EntryVersion.init)
        let entryStems = Set((entries + deleted).compactMap { $0.id?.sanitizedFileStem(replacingWith: "-").lowercased() })
        for voiceId in voiceIds {
            let url = directory.appendingPathComponent(voiceId + suffix)
            let files = audioFiles[voiceId.lowercased()] ?? []
            guard current, files.count == 1, let file = files.first, file.hasPrefix(voiceId + "."),
                  let markerStamp = Stamp.read(url), markerStamp.bytes <= 16384,
                  let marker = try? JSONDecoder().decode(Marker.self, from: Self.localReferenceData(url)),
                  marker.voiceId == voiceId, marker.createdAtMs > 0, marker.createdAtMs < launch,
                  let origin = marker.origin, origin.authorized(by: owner, version: marker.version),
                  (marker.pendingDraftId == nil) == (marker.pendingRequest == nil),
                  marker.pendingDraftId == nil || origin.kind == .draft || origin.kind == .newDraft
            else { continue }
            let audio = directory.appendingPathComponent(file)
            guard let stamp = Stamp.read(audio), let hash = BearyVoiceWaveform.hashFile(audio, isCurrent: { current }),
                  let seconds = duration(audio), seconds.isFinite, seconds >= 1, seconds < Double(Int.max),
                  receipt.valid, let fresh = readEntries(Set(voiceIds)),
                  fresh.map(EntryVersion.init) == versions, let trash = deletedEntries(),
                  trash.map(EntryVersion.init) == deletedVersions, receipt.valid
            else { continue }
            let voice = BearyDraftVoiceItem(voiceId: voiceId, duration: Int(seconds.rounded()),
                                           fileExtension: audio.pathExtension.lowercased())
            let published = fresh.filter { $0.voiceKey?.lowercased() == hash }
            let canRestore = marker.isUnpublished(audio) &&
                !possibleAdoption(fresh + trash, files: audioFiles, source: stamp, hash: hash, origin: origin)
            let owners = fresh.filter { $0.id != nil && $0.id == origin.documentId }
            _ = BearyLocalClearDurableState.withLocalMutation(ticket) {
                BearyDraftStore.writeLock.lock()
                defer { BearyDraftStore.writeLock.unlock() }
                func unchanged() -> Bool { current && receipt.valid && Stamp.read(audio) == stamp }
                guard unchanged(), Stamp.read(url) == markerStamp, let rows = readDrafts(),
                      let edits = try? checkpoints() else { return }
                func matches(_ item: BearyDraftVoiceItem?) -> Bool {
                    item?.voiceId.lowercased() == voiceId.lowercased()
                }
                let drafts = rows.filter { matches($0.voice) }
                let hits = edits.filter { matches($0.voice) }
                var expectedStamp = markerStamp
                if !drafts.isEmpty || !hits.isEmpty {
                    guard drafts.count + hits.count == 1, let item = drafts.first?.voice ?? hits.first?.voice,
                          item.voiceId == voiceId, item.fileExtension == voice.fileExtension, item.duration > 0
                    else { return }
                    if let edit = hits.first {
                        guard !edit.needsUnknownVoiceRefill,
                              edit.accountId == owner.id, origin.documentId == edit.entryId,
                              owners.count == 1, let entry = owners.first, origin.owns(entry) else { return }
                    } else if let id = marker.pendingDraftId, let request = marker.pendingRequest {
                        guard Self.confirmed(Self.localDraft(voice, id: id, request: request), in: rows) else { return }
                    } else if let row = drafts.first {
                        guard origin.kind == .newDraft || origin.kind == .draft,
                              origin.kind != .draft || origin.documentId == row.draftId,
                              origin.clientReq == nil || origin.clientReq == row.clientReq,
                              !origin.deviceOnly || row.deviceOnly else { return }
                    }
                } else if !published.isEmpty {
                    // Equal bytes alone cannot identify a capture. A proven edit may
                    // retire its marker, never the audio that is still awaiting adoption.
                    guard owners.count == 1, let entry = owners.first, origin.owns(entry),
                          entry.voiceKey?.lowercased() == hash else { return }
                } else {
                    // No authority to turn an edit, unknown legacy source or removed
                    // draft into a fresh document. Leave its only media and marker intact.
                    guard canRestore, marker.isUnpublished(audio), !entryStems.contains(voiceId.lowercased()),
                          !rows.contains(where: { row in
                              guard let committed = row.committedReceipt else { return false }
                              return committed.clientReq == origin.clientReq || committed.voiceKey?.lowercased() == hash
                          }),
                          marker.pendingDraftId == nil, marker.pendingRequest == nil else { return }
                    var original: BearyDraft?
                    switch origin.kind {
                    case .newDraft:
                        guard origin.documentId == nil, !rows.contains(where: { $0.clientReq == origin.clientReq })
                        else { return }
                    case .draft:
                        guard let id = origin.documentId, !id.isEmpty else { return }
                        let source = rows.filter { $0.draftId == id }
                        guard source.count == 1, let row = source.first, row.committedReceipt == nil,
                              !row.sourcePublished, row.deviceOnly == origin.deviceOnly, row.voice == nil,
                              origin.clientReq == nil || origin.clientReq == row.clientReq,
                              row.updatedAt * 1000 < Double(marker.createdAtMs) else { return }
                        if row.deviceOnly && origin.clientReq == row.clientReq { original = row }
                    case .entry, .onboarding: return
                    }
                    // Keep the entire text and request of an existing private draft.
                    // A syncable source must never acquire these bytes or change scope.
                    var draft = original ?? Self.localDraft(voice, id: BearyDraftStore.newDraftId(),
                                                            request: BearyDraftStore.newClientReq())
                    draft.voice = voice
                    draft.updatedAt = Date().timeIntervalSince1970
                    let kept = rows.filter { $0.draftId != original?.draftId }
                    guard !kept.contains(where: { Self.overlaps($0, draft) }) else { return }
                    var pending = marker
                    pending.pendingDraftId = draft.draftId
                    pending.pendingRequest = draft.clientReq
                    guard saveReference(kept + [draft], receipt: receipt, marker: url, pending: pending, valid: {
                        unchanged() && Stamp.read(url) == markerStamp && marker.isUnpublished(audio)
                    }) else {
                        // Only a definite failed install can reset our exact pending intent.
                        if unchanged(), let after = readDrafts(), !after.contains(where: { matches($0.voice) }),
                           let data = try? Self.localReferenceData(url),
                           (try? JSONDecoder().decode(Marker.self, from: data)) == pending {
                            try? marker.write(to: url)
                        }
                        return
                    }
                    guard let pendingStamp = Stamp.read(url), let data = try? Self.localReferenceData(url),
                          (try? JSONDecoder().decode(Marker.self, from: data)) == pending,
                          let after = readDrafts(), Self.confirmed(draft, in: after),
                          after.first(where: { $0.draftId == draft.draftId })?.content == draft.content else { return }
                    expectedStamp = pendingStamp
                }
                beforeInstall?(url)
                guard unchanged(), Stamp.read(url) == expectedStamp,
                      Marker.withdraw(voiceId, in: directory) else { return }
                _ = receipt.install(nil, at: url)
            }
        }
    }
}
