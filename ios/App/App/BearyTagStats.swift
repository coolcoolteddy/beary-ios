// BearyTagStats.swift
// Local tag projection: current primary source only, shared by existing
// drawer, editor, picker, and structural search without a new tag store.

import UIKit

enum BearyTagStats {
    /// Current primary rows only; a malformed or ambiguous record cannot
    /// contribute a tag name/count. No fallback to historical backup files.
    /// If the marker is absent/inconsistent, known visible rows remain partial.
    static func strictProjection(accountId: Int, proof: BearyEntrySyncStore.RowSnapshot) -> (entries: [Entry], complete: Bool)? {
        guard let result = strictProjection(accountId: accountId, proof: proof, quotaKeys: nil) else { return nil }
        return (result.entries, result.complete)
    }

    /// Only the picker requests quota. Reuse the strict primary read before visibility filtering.
    static func strictProjection(accountId: Int, proof: BearyEntrySyncStore.RowSnapshot,
                                 quotaKeys: Set<String>?) -> (entries: [Entry], complete: Bool, quota: BearyTagPath.CreationQuota?)? {
        guard !Thread.isMainThread, proof.current(),
              let raw = BearyEntrySyncStore.strictPeopleProjectionEntries(accountId: accountId,
                     expectedPublication: proof.publication),
              let trash = BearyTrashSyncStore.strictPeopleTrashIds(accountId: accountId,
                    expectedSequence: proof.trash, expectedPublication: proof.publication),
              let blocked = BearyTombstoneStore.strictPeopleBlockedIds(accountId: accountId),
              proof.current() else { return nil }
        let identities = raw.compactMap { $0.id }.filter { !$0.isEmpty }
        let unique = Set(identities)
        let marker = BearyEntrySyncStore.loadStrictLocalCompletionMarker(accountId: accountId)
        let complete = marker?.entryCount == raw.count && unique.count == raw.count
        guard proof.current() else { return nil }
        let visible = BearyPeopleExposurePolicy.visibleEntries(raw, blockedIds: trash.union(blocked)).map { rawEntry -> Entry in
            // Only after strict raw visibility and duplicate validation.
            // Local entries retain original author and references, but their
            // top-level display ownership uses the existing local diary rule.
            var entry = rawEntry
            entry.isMine = true
            return entry
        }
        var quota: BearyTagPath.CreationQuota?
        // Only the picker can admit a fresh local bucket. Keep the shared
        // completion flag unchanged for search, drawer and sync consumers.
        let freshEmpty = quotaKeys != nil && raw.isEmpty && marker == nil
            && BearyEntrySyncStore.strictlyEmptyTagBucket(
                primary: BearyEntrySyncStore.accountDir(accountId: accountId),
                backup: BearyEntrySyncStore.backupDir(accountId: accountId),
                staging: BearyEntrySyncStore.stagingDir(accountId: accountId))
        if complete || freshEmpty, let quotaKeys {
            var membership = BearyTagPath.CreationQuota(initialKeys: quotaKeys, requiresLocalScope: freshEmpty)
            // Locked and archived rows count, but must never feed presentation.
            for entry in raw { membership.include(entry.tags ?? [], trim: true) }
            // Preserve exact visible legacy spellings as well as trimmed quota keys.
            for entry in visible { membership.include(entry.tags ?? [], trim: false) }
            guard proof.current() else { return nil }
            quota = membership
        }
        return (visible, complete, quota)
    }


}
