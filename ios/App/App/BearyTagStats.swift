// BearyTagStats.swift
// Local tag projection: current primary source only, shared by existing
// drawer, editor, picker, and structural search without a new tag store.

import UIKit

enum BearyTagStats {
    /// Current primary rows only; a malformed or ambiguous record cannot
    /// contribute a tag name/count. No fallback to historical backup files.
    /// If the marker is absent/inconsistent, known visible rows remain partial.
    static func strictProjection(accountId: Int, proof: BearyEntrySyncStore.RowSnapshot) -> (entries: [Entry], complete: Bool)? {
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
        return (visible, complete)
    }


}
