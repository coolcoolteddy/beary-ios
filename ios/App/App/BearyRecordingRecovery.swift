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
