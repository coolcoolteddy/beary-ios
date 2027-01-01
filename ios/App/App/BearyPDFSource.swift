import Foundation
import CryptoKit

enum PDFIssue: Error { case unavailable, photo, size }
private let invalid = PDFIssue.unavailable

// Only the store sees the day container. Skip scalar contents without building
// strings or nested objects. Only top-level field names and policy values decode.
private struct DayCursor {
    let data: Data
    var i = 0
    var next: UInt8 { i < data.count ? data[i] : 0 }
    mutating func spaces() {
        while next == 32 || next == 10 || next == 13 || next == 9 { i += 1 }
    }
    mutating func take(_ b: UInt8) -> Bool {
        spaces()
        guard next == b else { return false }
        i += 1
        return true
    }
    mutating func need(_ b: UInt8) throws {
        guard take(b) else { throw invalid }
    }
    mutating func string() throws {
        try need(34)
        while next != 34 {
            guard next >= 32 else { throw invalid }
            if next == 92 {
                i += 1
                if next == 117 {
                    for _ in 0..<4 {
                        i += 1
                        guard (48...57).contains(next) || (65...70).contains(next)
                            || (97...102).contains(next) else { throw invalid }
                    }
                } else if ![34,47,92,98,102,110,114,116].contains(next) { throw invalid }
            }
            i += 1
        }
        i += 1
    }
    mutating func digits() throws {
        guard (48...57).contains(next) else { throw invalid }
        repeat { i += 1 } while (48...57).contains(next)
    }
    mutating func value(_ depth: Int) throws {
        guard depth < 48 else { throw invalid }
        spaces()
        switch next {
        case 34: try string()
        case 91,123:
            let object = next == 123
            let end: UInt8 = object ? 125 : 93
            i += 1
            if take(end) { return }
            repeat {
                if object { try string(); try need(58) }
                try value(depth + 1)
            } while take(44)
            try need(end)
        case 110,116,102:
            let word = next == 110 ? "null" : next == 116 ? "true" : "false"
            for b in word.utf8 {
                guard next == b else { throw invalid }
                i += 1
            }
        default:
            if next == 45 { i += 1 }
            if next == 48 { i += 1 } else { try digits() }
            if next == 46 { i += 1; try digits() }
            if next == 69 || next == 101 {
                i += 1
                if next == 43 || next == 45 { i += 1 }
                try digits()
            }
        }
    }
    typealias Fields = [String:Range<Int>]
    mutating func fields() throws -> Fields {
        try need(123)
        var fields = Fields()
        repeat {
            spaces()
            let start = i
            try string()
            guard i-start <= 128, fields.count < 512 else { throw invalid }
            let key = try JSONDecoder().decode(String.self, from:data.subdata(in:start..<i))
            guard fields[key] == nil else { throw invalid }
            try need(58)
            spaces()
            let offset = i
            try value(0)
            fields[key] = offset..<i
        } while take(44)
        try need(125)
        return fields
    }
    func read<T: Decodable>(_ fields: Fields, _ key: String, _ type: T.Type) throws -> T? {
        guard let range = fields[key] else { return nil }
        guard range.count <= 512 else { throw invalid }
        return try JSONDecoder().decode(T?.self, from:data.subdata(in:range))
    }
    mutating func scan(_ visit: (DayCursor,Fields,Range<Int>) throws -> Void) throws {
        spaces()
        var end = data.count
        if next == 123 {
            let envelope = try fields()
            spaces()
            guard i == end, envelope.count == 2,
                  try read(envelope,"schemaVersion",Int.self) == BearyStoreSchema.currentVersion,
                  let rows = envelope["items"] else { throw invalid }
            i = rows.lowerBound
            end = rows.upperBound
        }
        try need(91)
        if !take(93) {
            repeat {
                try Task.checkCancellation()
                spaces()
                let start = i
                let row = try fields()
                try visit(self,row,start..<i)
            } while take(44)
            try need(93)
        }
        if end == data.count { spaces() }
        guard i == end else { throw invalid }
    }
}

extension BearyEntrySyncStore {
    struct PDFSource {
        struct Row: Identifiable {
            let id: String
            let date: String
            let time: Int
            let tzName: String?
            fileprivate(set) var bookName: String? = nil
            fileprivate let url: URL
            fileprivate let digest: SHA256.Digest
            fileprivate let range: Range<Int>
        }
        // Minted only while visiting the original admitted row range, not
        // from a URL, a second profile read or a caller-supplied image key.
        struct Photo {
            fileprivate init(hash: String, account: Int, current: @escaping () -> Bool) {
                self.hash = hash
                self.account = account
                self.current = current
            }
            let hash: String
            let account: Int
            let current: () -> Bool
        }
        private let account: Int
        let rows: [Row]
        let skipped: Int
        let includesMetadata: Bool
        let includesStickers: Bool
        private let stickerProof: BearyDiaryAttachmentStore.PDFStickerProof?
        let current: () -> Bool

        private static func bytes(_ url: URL) throws -> Data {
            // Callers supply physical primary/trash store URLs only. FileHandle
            // has no URLSession fallback; refuse any non-local-file scheme.
            guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost" else { throw invalid }
            let info = try url.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey])
            guard info.isRegularFile == true, info.isSymbolicLink != true,
                  let size = info.fileSize, size >= 0, size <= 64 << 20 else { throw invalid }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            // Read at most the verified size plus one; a growing or truncated
            // file cannot turn a failed read into a valid receipt.
            var data = Data()
            data.reserveCapacity(size)
            while data.count < size {
                guard let chunk = try handle.read(upToCount: min(size - data.count, 1 << 20)),
                      !chunk.isEmpty else { throw invalid }
                data.append(chunk)
            }
            guard data.count == size, (try handle.read(upToCount: 1) ?? Data()).isEmpty else { throw invalid }
            return data
        }

        static func open(account: Int, includeMetadata: Bool = true, includeStickers: Bool = true,
                         valid: @escaping () -> Bool) throws -> Self {
            guard valid(), let snapshot = RowSnapshot.capture(),
                  let clear = BearyLocalClearDurableState.captureLocalMutation() else { throw invalid }
            guard let claim = BearyPeoplePublicationFence.shared.voiceClaim() else { throw invalid }
            func live() -> Bool {
                valid() && snapshot.current() && claim == BearyPeoplePublicationFence.shared.voiceClaim()
                    && BearyLocalClearDurableState.acceptsLocalMutation(clear)
            }
            guard live(), let marker = loadStrictLocalCompletionMarker(accountId:account),
                  let dir = accountDir(accountId:account),
                  let records = BearyTombstoneStore.strictBackupVoiceTombstones(accountId:account),
                  let trash = BearyTrashSyncStore.fileURL(accountId:account),
                  let backup = BearyTrashSyncStore.backupFileURL(accountId:account) else { throw invalid }
            var blocked = BearyTombstoneStore.strictPeopleBlockedIds(in:records)
            do {
                var cursor = DayCursor(data:try bytes(trash))
                try cursor.scan { reader, fields, _ in
                    guard let id = try reader.read(fields,"id",String.self), !id.isEmpty else { throw invalid }
                    guard fields["entrySnapshot"] == nil else { throw invalid }
                    if let range = fields["entry_snapshot"], reader.data[range.lowerBound] != 110 {
                        var nested = reader
                        nested.i = range.lowerBound
                        let snapshot = try nested.fields()
                        guard nested.i == range.upperBound,
                              try nested.read(snapshot,"id",String.self) == id else { throw invalid }
                    }
                    blocked.insert(id)
                }
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                do { _ = try bytes(backup); throw invalid }
                catch let missing as CocoaError where missing.code == .fileReadNoSuchFile || missing.code == .fileNoSuchFile {}
            }
            var ids = Set<String>()
            var rows = [Row]()
            let formatter = DateFormatter()
            formatter.dateStyle = .medium
            formatter.timeStyle = .short
            for url in try FileManager.default.contentsOfDirectory(at:dir, includingPropertiesForKeys:nil)
                where url.pathExtension == "json" && isDayKey(url.deletingPathExtension().lastPathComponent) {
                guard live() else { throw invalid }
                var cursor = DayCursor(data:try bytes(url))
                let digest = SHA256.hash(data:cursor.data)
                try cursor.scan { reader, fields, range in
                    func int(_ key: String) throws -> Int? { try reader.read(fields,key,Int.self) }
                    guard let id = try reader.read(fields,"id",String.self), !id.isEmpty,
                          id == id.trimmingCharacters(in:.whitespacesAndNewlines),
                          ids.insert(id).inserted else { throw invalid }
                    // Entry's local writer omits nil flags. Require canonical snake_case
                    // so convertFromSnakeCase cannot resolve another spelling later.
                    guard !blocked.contains(id), !Entry.sampleEntryIds.contains(id),
                          fields.keys.allSatisfy({ key in
                              !key.isEmpty && !key.contains("__") && !key.hasPrefix("_") && !key.hasSuffix("_")
                                  && key.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 95 }
                          }),
                          fields["is_vaulted"] == nil, fields["is_archived"] == nil,
                          fields["is_face_locked"] == nil, fields["vault"] == nil,
                          try int("author_id") == account,
                          try reader.read(fields,"is_mine",Bool.self) != false,
                          try reader.read(fields,"placeholder",Bool.self) != true,
                          try reader.read(fields,"device_only",Bool.self) != true,
                          try int("face_locked") == (fields["face_locked"] == nil ? nil : 0), try int("face_locked_at") == nil,
                          try int("archived") == (fields["archived"] == nil ? nil : 0), try int("archived_at") == nil,
                          let ms = try int("created_at"), ms > 0 else { return }
                    let timezone = try reader.read(fields,"tz_name",String.self)
                    formatter.timeZone = BearyBeijingDay.timeZone(tzName:timezone)
                    let date = formatter.string(from:Date(timeIntervalSince1970:Double(ms)/1000))
                    rows.append(Row(id:id,date:date,time:ms,tzName:timezone,url:url,digest:digest,range:range))
                }
            }
            guard ids.count == marker.entryCount, live() else { throw invalid }
            let permitted = Set(rows.map(\.id))
            let bookReceipt: BearyDiaryBookStore.InboxAssignmentProof?
            if includeMetadata {
                guard let books = BearyDiaryBookStore.pdfBookNames(accountId:account,
                      entryIds:permitted,current:live) else { throw invalid }
                for i in rows.indices { rows[i].bookName = books.names[rows[i].id] }
                bookReceipt = books.receipt
            } else { bookReceipt = nil }
            let stickers: BearyDiaryAttachmentStore.PDFStickerProof?
            if includeStickers {
                guard live(), let proof = BearyDiaryAttachmentStore.capturePDFStickerProof(
                    account:account,admittedIDs:permitted), proof.current else { throw invalid }
                stickers = proof
            } else { stickers = nil }
            func admitted() -> Bool {
                live() && bookReceipt?.isCurrent != false && stickers?.current != false
            }
            guard admitted() else { throw invalid }
            return Self(account:account,rows:rows.sorted { ($0.time,$0.id) < ($1.time,$1.id) },
                        skipped:ids.count-rows.count,includesMetadata:includeMetadata,
                        includesStickers:includeStickers,stickerProof:stickers,current:admitted)
        }

        // Retain only one container inside the store for consecutive rows.
        // No raw day buffers escape into the renderer.
        func forEachEntry(_ selected: [Row],
                          visit: (Row,Entry,[Photo],[BearyDiaryAttachmentStore.PDFSticker]) throws -> Void) throws {
            var previous: URL?
            var data = Data()
            for row in selected {
                guard current(), !Task.isCancelled else { throw invalid }
                if previous != row.url {
                    data = try Self.bytes(row.url)
                    guard SHA256.hash(data:data) == row.digest else { throw invalid }
                    previous = row.url
                }
                try autoreleasepool {
                    guard current() else { throw invalid }
                    let entry = try BearyJSON.decoder.decode(Entry.self,from:data.subdata(in:row.range))
                    guard current(), entry.id == row.id, !entry.isArchived, !entry.isFaceLocked,
                          !entry.isPlaceholder, entry.deviceOnly != true else { throw invalid }
                    guard entry.authorId == account, entry.isMine != false else { throw invalid }
                    let photos = try (entry.images ?? []).map { key -> Photo in
                        guard BearyCloudKitSync.isCanonicalPrivateMediaHash(key) else { throw PDFIssue.photo }
                        return Photo(hash:key,account:account,current:current)
                    }
                    let stickers: [BearyDiaryAttachmentStore.PDFSticker]
                    if includesStickers {
                        guard let stickerProof, let originals = stickerProof.read(entryId:row.id,authorized:current)
                        else { throw PDFIssue.photo }
                        stickers = originals
                    } else { stickers = [] }
                    guard current() else { throw invalid }
                    try visit(row,entry,photos,stickers)
                }
            }
        }
    }
}
