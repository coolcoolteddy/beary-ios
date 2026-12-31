import Foundation

/// An image key addresses bytes. The entry and ordinal identify the selected occurrence.
struct BearyProfilePhotoID: Hashable {
    let entryId: String
    let imageKey: String
    let occurrence: Int

    // Carry only the identity across dismissal. Ask the live source for its
    // current row *after* the transition, never a captured Entry or array.
    func resolve(request: Int, current: Int, sourceIsCurrent: Bool, lookup: () -> Entry?) -> Entry? {
        guard sourceIsCurrent, request == current, let entry = lookup(), entry.id == entryId,
              BearyProfilePhotoItem.items(in: [entry]).contains(where: { $0.id == self }) else { return nil }
        return entry
    }
}

/// The recoverable timeline is a cursor, never evidence for a photo. Read the
/// primary once per module load. Count all copies before filtering, including
/// hidden copies and rows without photos. Keep only eligible photo entries.
struct BearyProfilePhotoProof {
    // Only the original PDF ticket establishes a confirmed guest. A cold
    // loader has no account until the first session-change callback.
    static func admitsPDFImage(account: Int, loaderAccount: Int?, ticketCurrent: Bool) -> Bool {
        guard ticketCurrent else { return false }
        if account == BearyGuestLANIdentity.accountId {
            return loaderAccount == nil || loaderAccount == account
        }
        return account > 0 && loaderAccount == account
    }

    private let permitted: [String: Entry]
    // Constructed only for the annual presentation, never cached in the album.
    private(set) var annualRows: [Entry]?

    init(primary: [Entry], blocked: Set<String>) {
        var seen = Set<String>()
        var permitted: [String: Entry] = [:]
        for var row in primary {
            guard let id = row.id, !id.isEmpty else { continue }
            guard seen.insert(id).inserted else {
                permitted.removeValue(forKey: id)
                continue
            }
            guard !blocked.contains(id), row.isContentExposable,
                  row.images?.contains(where: { !$0.isEmpty }) == true else { continue }
            // Same owner normalization as loadDay for the local single bucket.
            row.isMine = true
            permitted[id] = row
        }
        self.permitted = permitted
    }

    static func read(accountId: Int, rows: BearyEntrySyncStore.RowSnapshot, annual: Bool = false) -> Self? {
        guard rows.current(),
              let primary = BearyEntrySyncStore.strictPeopleProjectionEntries(
                accountId: accountId, expectedPublication: rows.publication),
              let trash = BearyTrashSyncStore.strictPeopleTrashIds(accountId: accountId,
                expectedSequence: rows.trash, expectedPublication: rows.publication),
              let blocked = BearyTombstoneStore.strictPeopleBlockedIds(accountId: accountId),
              rows.current() else { return nil }
        var proof = Self(primary: primary, blocked: blocked.union(trash))
        if annual {
            guard let accepted = annualProjection(primary: primary, excluded: blocked.union(trash)),
                  rows.current() else { return nil }
            proof.annualRows = accepted
        }
        return proof
    }

    static func annualProjection(primary: [Entry], excluded: Set<String>) -> [Entry]? {
        var accepted: [Entry] = []
        var seen = Set<String>()
        for var row in primary {
            guard let id = row.id, !id.isEmpty, seen.insert(id).inserted else { return nil }
            guard !excluded.contains(id), row.isCountable else { continue }
            if row.isFaceLocked {
                var metadata = Entry()
                metadata.id = id
                metadata.createdAt = row.createdAt
                metadata.tzName = row.tzName
                metadata.faceLocked = 1
                accepted.append(metadata)
            } else if row.isContentExposable {
                row.isMine = true
                accepted.append(row)
            }
        }
        return accepted.sorted {
            if $0.createdAt != $1.createdAt { return ($0.createdAt ?? 0) > ($1.createdAt ?? 0) }
            return ($0.id ?? "") > ($1.id ?? "")
        }
    }

    // O(1) identity and occurrence proof from the strict opening primary read.
    // A shared hash never grants another row's photo, even in the same account.
    // AnnualAlbum uses the raw image-array index, unlike the photo wall's
    // per-key occurrence ordinal. Keep the two coordinate systems explicit.
    struct AnnualOccurrence: Equatable {
        let entryId: String
        let imageKey: String
        let imageIndex: Int
    }
    func permitsAnnualPhoto(_ id: AnnualOccurrence) -> Bool {
        guard annualRows != nil, let row = permitted[id.entryId], row.isMine == true,
              row.isCountable, row.isContentExposable, !row.isFaceLocked,
              let keys = row.images, keys.indices.contains(id.imageIndex), !id.imageKey.isEmpty
        else { return false }
        return keys[id.imageIndex] == id.imageKey
    }

    /// Return the primary body, date and live-media references. Neither a cache
    /// nor a later callback can replace them, even for identical image bytes.
    func entry(_ candidate: Entry) -> Entry? {
        guard candidate.isContentExposable, let id = candidate.id, let current = permitted[id],
              current.images == candidate.images, current.liveVideos == candidate.liveVideos else { return nil }
        return current
    }
}

struct BearyProfilePhotoItem {
    let entry: Entry
    let id: BearyProfilePhotoID
    var imageKey: String { id.imageKey }

    // A later server timestamp cannot authorize locally hidden or conflicting media.
    // Keep the row ID in the cursor set even when the row cannot produce a page.
    static func sourceRows(_ merged: [Entry], local: [Entry]) -> [Entry] {
        guard !local.isEmpty else { return merged }
        var byID: [String: Entry] = [:]
        var ambiguous = Set<String>()
        for row in local {
            guard let id = row.id else { continue }
            if byID.updateValue(row, forKey: id) != nil { ambiguous.insert(id) }
        }
        return merged.map { row in
            guard let id = row.id, let local = byID[id], row.isContentExposable else { return row }
            if ambiguous.contains(id) || !local.isContentExposable || local.images != row.images
                || local.liveVideos != row.liveVideos {
                var hidden = row
                hidden.images = []
                return hidden
            }
            return row
        }
    }

    // Keep the cursor order. A repeated row must not choose between different
    // media or visibility states just because it happened to arrive first.
    static func appendPage(_ page: [Entry], to entries: inout [Entry]) {
        var index: [String: Int] = [:]
        for (offset, row) in entries.enumerated() {
            if let id = row.id { index[id] = offset }
        }
        for row in page {
            guard let id = row.id, !id.isEmpty else { continue }
            if let offset = index[id] {
                if !row.isContentExposable || entries[offset].images != row.images
                    || entries[offset].liveVideos != row.liveVideos {
                    entries[offset].images = []
                }
            } else {
                index[id] = entries.count
                entries.append(row)
            }
        }
    }

    static func items(in entries: [Entry], checking all: [Entry]? = nil) -> [Self] {
        var seen = Set<String>()
        var ambiguous = Set<String>()
        for entry in all ?? entries {
            if let id = entry.id, !seen.insert(id).inserted { ambiguous.insert(id) }
        }
        var items: [Self] = []
        for entry in entries {
            guard let entryId = entry.id, !entryId.isEmpty, !ambiguous.contains(entryId),
                  entry.isContentExposable else { continue }
            var counts: [String: Int] = [:]
            for key in entry.images ?? [] where !key.isEmpty {
                let id = BearyProfilePhotoID(entryId: entryId, imageKey: key, occurrence: counts[key, default: 0])
                counts[key, default: 0] += 1
                items.append(Self(entry: entry, id: id))
            }
        }
        return items
    }
}

/// Lightweight viewer state. Never retains a diary as a fallback for a later tap.
struct BearyProfilePhotoPages: Equatable {
    let ids: [BearyProfilePhotoID]
    let liveKeys: [String?]
    let offsets: [BearyProfilePhotoID: Int]
    var imageKeys: [String] { ids.map(\.imageKey) }
    var entryIds: [String?] { ids.map { $0.entryId } }

    init(_ items: [BearyProfilePhotoItem]) {
        ids = items.map(\.id)
        // -1 is a permanent ambiguity marker, even with three identical candidates.
        offsets = Dictionary(ids.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { _, _ in -1 })
        liveKeys = items.map { $0.entry.liveVideos?[$0.imageKey] }
    }

    func index(of id: BearyProfilePhotoID) -> Int? {
        guard let index = offsets[id], index >= 0, ids.indices.contains(index), ids[index] == id else { return nil }
        return index
    }

    func matches(_ id: BearyProfilePhotoID, at index: Int) -> Bool {
        ids.indices.contains(index) && ids[index] == id && self.index(of: id) == index
    }

    func extends(_ old: Self) -> Bool {
        ids.starts(with: old.ids) && liveKeys.starts(with: old.liveKeys)
    }
}

/// Month headers, grid cells and viewer pages share this single ordering. A nil month sorts last.
struct BearyProfilePhotoSnapshot {
    struct Section: Equatable {
        let key: String
        let title: String
        let start: Int
        let count: Int
    }

    let sections: [Section]
    let items: [BearyProfilePhotoItem]
    let pages: BearyProfilePhotoPages

    init(_ source: [BearyProfilePhotoItem], title: (Entry) -> String = { _ in "" }) {
        var groups: [String: [BearyProfilePhotoItem]] = [:]
        for item in source {
            var key = ""
            if let ms = item.entry.createdAt, ms > 0 {
                let date = Date(timeIntervalSince1970: Double(ms) / 1000)
                let parts = item.entry.diaryCalendar.dateComponents([.year, .month], from: date)
                key = String(format: "%04d-%02d", parts.year ?? 0, parts.month ?? 0)
            }
            groups[key, default: []].append(item)
        }
        var ordered: [BearyProfilePhotoItem] = []
        var sections: [Section] = []
        for key in groups.keys.sorted(by: >) {
            guard let group = groups[key], let first = group.first else { continue }
            sections.append(Section(key: key, title: title(first.entry), start: ordered.count, count: group.count))
            ordered.append(contentsOf: group)
        }
        self.sections = sections
        items = ordered
        pages = BearyProfilePhotoPages(ordered)
    }

    func flatIndex(section: Int, item: Int) -> Int? {
        guard sections.indices.contains(section), (0..<sections[section].count).contains(item) else { return nil }
        return sections[section].start + item
    }

    func position(of index: Int) -> (section: Int, item: Int)? {
        guard items.indices.contains(index), let section = sections.lastIndex(where: { $0.start <= index }) else { return nil }
        return (section, index - sections[section].start)
    }

    func canInsertTail(after old: Self) -> Bool {
        guard sections.count == old.sections.count, pages.extends(old.pages) else { return false }
        return zip(sections, old.sections).allSatisfy { new, prior in
            new.key == prior.key && new.title == prior.title && new.start == prior.start && new.count >= prior.count
        }
    }
}
