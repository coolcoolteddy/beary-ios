import Foundation
import CoreFoundation

/// Device grants are not server sessions. A write imports plain text into the
/// normal draft box; it never publishes or grants access to the draft box.
@MainActor
enum BearyMCPDeviceCommands {
    private typealias Object = [String: Any]
    private static let reads = DispatchQueue(label: "me.hibeary.mcp.device.read", qos: .userInitiated)

    nonisolated private static func failure(_ code: String) -> Object {
        ["ok": false, "error_code": code]
    }

    static func execute(id: String, type: String, payload: [String: Any], scope: String,
                        admitted: @escaping @MainActor () -> Bool,
                        completion: @escaping @MainActor ([String: Any]) -> Void) {
        let denied = failure("access_denied")
        guard admitted(), scope == "read" || scope == "write",
              id.utf8.count == 36, id.hasPrefix("cmd_"),
              id.utf8.dropFirst(4).allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              let owner = SessionManager.shared.handoffLocalOwner(), owner == SessionManager.localAccountId,
              let ticket = BearyLocalClearDurableState.captureLocalMutation() else { return completion(denied) }
        let identity = BearyBookmarkStore.currentOwner()
        let epoch = BearyCloudKitCheckpointStore.currentClearEpoch
        let purge = BearyEntrySync.shared.purgeGeneration(forAccountId: owner)
        let current = {
            admitted() && identity.accountId == owner && BearyBookmarkStore.currentOwner() == identity
                && SessionManager.shared.handoffLocalOwner() == owner
                && BearyCloudKitCheckpointStore.currentClearEpoch == epoch
                && BearyEntrySync.shared.purgeGeneration(forAccountId: owner) == purge
                && !BearyLocalClearDurableState.hasUnresolved
                && BearyLocalClearDurableState.acceptsLocalMutation(ticket)
                && !BearyPaths.restoreAdmission.blocked
        }
        guard current() else { return completion(denied) }
        if type == "create_diary_entry" {
            guard scope == "write" else { return completion(denied) }
            guard payload.count == 1, let text = payload["content"] as? String,
                  text.utf16.count <= 5_000, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !text.unicodeScalars.contains(where: { $0.value == 0 || $0.value == 0xfffc })
            else { return completion(failure("invalid_argument")) }
            let result = BearyLocalClearDurableState.withLocalMutation(ticket) {
                importDraft(id: id, text: text, owner: owner, current: current)
            }
            return completion(current() ? (result ?? denied) : denied)
        }

        guard let query = validated(type, payload),
              let proof = BearyEntrySyncStore.MCPResultProof.capture(accountId: owner, command: type)
        else { return completion(failure("invalid_or_unavailable")) }
        reads.async {
            let response = read(type, query, proof: proof)
            DispatchQueue.main.async {
                // The caller starts transport synchronously within submit. No
                // asynchronous handoff of the dictionary beyond this fence.
                guard current(), proof.submit({ completion(response); return true })
                else { return completion(denied) }
            }
        }
    }

    nonisolated private static func validated(_ type: String, _ payload: Object) -> Object? {
        let keys: Set<String>
        switch type {
        case "search_diary_entries":
            keys = ["keyword", "tag", "book_id", "date", "date_from", "date_to",
                    "pinned", "favorite", "limit", "cursor"]
        case "get_entry":
            guard payload["entry_id"] != nil else { return nil }
            keys = ["entry_id", "include_body"]
        default: return nil
        }
        var query = payload
        for (key, value) in payload {
            guard keys.contains(key) else { return nil }
            switch key {
            case "pinned", "favorite", "include_body":
                guard let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return nil }
            case "limit":
                guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
                      let limit = value as? Int, (1...50).contains(limit) else { return nil }
            case "cursor":
                guard let token = value as? String, token.utf8.count <= 9,
                      let offset = Int(token), offset >= 0, String(offset) == token else { return nil }
                query["offset"] = offset
            default:
                guard let text = value as? String, text.utf8.count <= 1024,
                      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                if key.hasPrefix("date"), !BearyEntrySyncStore.isDayKey(text) { return nil }
                if key == "entry_id", !BearyDiaryAttachmentStore.isValidSyncId(text) { return nil }
            }
        }
        return query
    }

    nonisolated private static func read(_ type: String, _ query: Object,
                                         proof: BearyEntrySyncStore.MCPResultProof) -> Object {
        let unavailable = failure("unavailable")
        guard let rows = proof.entries(),
              let reader = BearyMCPCommandExecutor.reader(type: type, payload: query, accountId: proof.accountId)
        else { return unavailable }
        // The shared proof already rejects trash, tombstones, samples, locks,
        // placeholders, archived and device-only rows. Do not infer authorship
        // from a physical bucket or search unrequested location metadata.
        let eligible = rows.compactMap { entry -> Entry? in
            guard entry.isMine == true, entry.authorId == proof.accountId, entry.isLocked != true,
                  (entry.archived ?? 0) == 0, (entry.faceLocked ?? 0) == 0,
                  let id = entry.id, BearyDiaryAttachmentStore.isValidSyncId(id) else { return nil }
            var copy = entry
            copy.locationName = nil
            return copy
        }
        let result = reader(eligible)
        guard result["ok"] as? Bool == true else { return failure("not_found") }
        func project(_ row: Object, body: Bool) -> Object {
            row.filter { ["id", "title", "date", "created_at", "updated_at"].contains($0.key)
                || (body && $0.key == "content") }
        }
        if type == "get_entry" {
            guard let entry = result["entry"] as? Object else { return unavailable }
            return ["ok": true, "entry": project(entry, body: query["include_body"] as? Bool == true)]
        }
        guard let page = result["entries"] as? [Object], let total = result["total"] as? Int,
              let offset = result["offset"] as? Int else { return unavailable }
        var response: Object = ["ok": true, "entries": page.map { project($0, body: false) },
                                "total": total, "offset": offset]
        if offset + page.count < total { response["next_cursor"] = String(offset + page.count) }
        return response
    }

    private static func importDraft(id: String, text: String, owner: Int, current: @escaping () -> Bool) -> Object {
        let unavailable = failure("draft_unavailable")
        // No contention wait or unbounded draft-box scan on the main actor.
        guard BearyDraftStore.currentAccountId == owner, BearyDraftStore.writeLock.try() else { return unavailable }
        defer { BearyDraftStore.writeLock.unlock() }
        guard let url = BearyDraftStore.fileURL(for: owner, createDirectory: false),
              let stamp = BearyEditorPreparedFile.stamp(url) else { return unavailable }
        if case .present(_, _, _, let bytes, _, _, _, _) = stamp, bytes > 1_048_576 { return unavailable }

        let digest = BearyCrypto.sha256Hex(Data(("beary.device.mcp:" + id).utf8))
        let key = "mcp_" + String(digest.prefix(48))
        let draft = BearyDraft(draftId: key, content: text, images: [], clientReq: key,
            updatedAt: Date().timeIntervalSince1970, weather: nil,
            recipientId: nil, recipientName: nil, recipientAvatar: nil,
            quoteId: nil, quoteAuthorName: nil, quoteAuthorAvatar: nil,
            quoteCreatedAt: nil, quoteContent: nil, quoteImages: [],
            quoteIsPublic: nil, quoteDeleted: false)
        guard let fingerprint = draft.publicationFingerprint,
              let existing = BearyDraftStore.completeExportDrafts(forAccount: owner, requireOwnedFile: true),
              !existing.contains(where: { $0.draftId == key || $0.clientReq == key }),
              BearyEditorPreparedFile.stamp(url) == stamp, current() else { return unavailable }

        // Reserve before touching the draft. Only an opaque command digest is
        // retained, never text. Lost ACK, process death, edits and deletion must
        // not authorize another insert. Ambiguous attempts stay closed.
        do {
            let manager = FileManager.default
            let root = try manager.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                       appropriateFor: nil, create: true)
            let dir = root.appendingPathComponent("MCPDeviceAttempts", isDirectory: true)
            try manager.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data([1]).write(to: dir.appendingPathComponent(digest),
                                options: [.withoutOverwriting, .completeFileProtection])
        } catch { return failure("attempt_unconfirmed") }

        // Use the editor's locked commit, not its replace-by-ID convenience
        // path: that path may normalize unrelated media or use cached drafts.
        // Check the original target and grant again at the actual swap.
        let files = BearyDraftStore.CommitFiles.live(owner)
        let saved = BearyDraftStore.saveAll(existing + [draft], files: files, affected: [draft],
            restore: { staged, destination in
                guard destination == url, BearyEditorPreparedFile.stamp(url) == stamp,
                      current() else { return false }
                do {
                    try FileManager.replaceItemOrMove(at: staged, to: destination)
                    return true
                } catch { return false }
            })
        guard saved else { return failure("attempt_unconfirmed") }
        files.localSave(key)
        guard let after = BearyDraftStore.completeExportDrafts(forAccount: owner, requireOwnedFile: true),
              after.count == existing.count + 1, after.filter({ $0.draftId == key }).count == 1,
              let stored = after.first(where: { $0.draftId == key }),
              stored.publicationFingerprint == fingerprint, stored.updatedAt == draft.updatedAt,
              !stored.sourcePublished, stored.committedReceipt == nil, current()
        else { return failure("attempt_unconfirmed") }
        return ["ok": false, "error_code": "confirmation_required", "draft_saved": true]
    }
}
