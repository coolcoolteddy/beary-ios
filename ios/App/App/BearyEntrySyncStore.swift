import CryptoKit
import Darwin
import Foundation

/// Historical media migration is copy-only. Admission requires a regular file
/// or a fully equivalent directory tree, not simply an existing destination.
/// An unknown or conflicting target is never removed or overwritten.
enum BearyLegacyMediaProof {
    enum Phase: Equatable { case prepare, publish, receipt }
    enum Kind: Equatable { case regular, directory }
    private enum Probe {
        case absent, found(FileAttributeType), unknown
    }

    private static let fm = FileManager.default

    private static func probe(_ url: URL) -> Probe {
        do {
            let attrs = try fm.attributesOfItem(atPath: url.path)
            guard let type = attrs[.type] as? FileAttributeType else { return .unknown }
            return .found(type)
        } catch let error as NSError {
            if error.domain == NSCocoaErrorDomain,
               [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
                return .absent
            }
            return .unknown
        }
    }

    private static func stableAttributes(_ url: URL) -> [FileAttributeKey: Any]? {
        guard let attrs = try? fm.attributesOfItem(atPath: url.path),
              attrs[.systemNumber] != nil, attrs[.systemFileNumber] != nil,
              attrs[.size] != nil, attrs[.modificationDate] != nil else { return nil }
        return attrs
    }

    private static func unchanged(_ before: [FileAttributeKey: Any], at url: URL) -> Bool {
        guard let after = stableAttributes(url) else { return false }
        return [FileAttributeKey.type, .systemNumber, .systemFileNumber, .size, .modificationDate]
            .allSatisfy { key in
                guard let lhs = before[key] as? NSObject, let rhs = after[key] as? NSObject else { return false }
                return lhs.isEqual(rhs)
            }
    }

    enum SourceStamp: Equatable {
        case absent
        case present(FileAttributeType, UInt64, UInt64, UInt64, Date)
    }
    typealias SourceEvidence = [String: SourceStamp]

    private static func capture(_ url: URL, excluding: Set<String> = [],
                                into evidence: inout SourceEvidence) -> Bool {
        switch probe(url) {
        case .absent:
            evidence[url.path] = .absent
            return true
        case .found(.typeDirectory), .found(.typeRegular): break
        default: return false
        }
        guard let attrs = stableAttributes(url),
              let type = attrs[.type] as? FileAttributeType,
              let device = attrs[.systemNumber] as? NSNumber,
              let inode = attrs[.systemFileNumber] as? NSNumber,
              let size = attrs[.size] as? NSNumber,
              let modified = attrs[.modificationDate] as? Date else { return false }
        evidence[url.path] = .present(type, device.uint64Value, inode.uint64Value,
                                     size.uint64Value, modified)
        if type == .typeDirectory {
            guard let names = try? fm.contentsOfDirectory(atPath: url.path) else { return false }
            for name in names where !excluding.contains(name) {
                guard capture(url.appendingPathComponent(name), into: &evidence),
                      evidence[url.appendingPathComponent(name).path] != SourceStamp.absent else { return false }
            }
        } else if type != .typeRegular { return false }
        return unchanged(attrs, at: url)
    }

    /// Retain source identity across prepare/publication/receipt. A source
    /// disappearing after its first observation is not equivalent to no source.
    static func sourceEvidence(base: URL, sourceAccountId: Int,
                               excludingEntryIds: Set<String>) -> SourceEvidence? {
        guard case .found(.typeDirectory) = probe(base) else { return nil }
        var evidence: SourceEvidence = [:]
        let roots: [(String, Set<String>)] = [
            ("beary_entry_attachments_\(sourceAccountId)", excludingEntryIds),
            ("beary_draft_attachments_\(sourceAccountId)", []),
            ("beary_draft_images_\(sourceAccountId)", []),
            ("beary_own_media_\(sourceAccountId)", [])
        ]
        for (name, exclusions) in roots {
            guard capture(base.appendingPathComponent(name), excluding: exclusions, into: &evidence) else { return nil }
        }
        let prefix = "beary_snapshot_cache_\(sourceAccountId)_"
        guard let names = try? fm.contentsOfDirectory(atPath: base.path) else { return nil }
        for name in names where name.hasPrefix(prefix) {
            let url = base.appendingPathComponent(name)
            guard capture(url, into: &evidence), evidence[url.path] != SourceStamp.absent else { return nil }
        }
        guard let after = try? fm.contentsOfDirectory(atPath: base.path),
              Set(after.filter { $0.hasPrefix(prefix) }) == Set(names.filter { $0.hasPrefix(prefix) }) else { return nil }
        return evidence
    }

    /// No symlink, special file or unreadable subtree can constitute a receipt.
    private static func prove(_ source: URL, _ target: URL?, kind: Kind) -> Bool {
        guard case .found(.typeDirectory) = probe(source.deletingLastPathComponent()),
              let sourceBefore = stableAttributes(source) else { return false }
        if let target {
            guard case .found(.typeDirectory) = probe(target.deletingLastPathComponent()) else { return false }
        }
        let targetBefore = target.flatMap(stableAttributes)
        if target != nil && targetBefore == nil { return false }
        let expected: FileAttributeType = kind == .directory ? .typeDirectory : .typeRegular
        guard sourceBefore[.type] as? FileAttributeType == expected,
              target == nil || targetBefore?[.type] as? FileAttributeType == expected else { return false }
        if kind == .directory {
            guard let names = try? fm.contentsOfDirectory(atPath: source.path) else { return false }
            if let target {
                guard let other = try? fm.contentsOfDirectory(atPath: target.path),
                      Set(names) == Set(other) else { return false }
            }
            for name in names {
                let child = source.appendingPathComponent(name)
                let childKind: Kind
                switch probe(child) {
                case .found(.typeDirectory): childKind = .directory
                case .found(.typeRegular): childKind = .regular
                default: return false
                }
                guard prove(child, target?.appendingPathComponent(name), kind: childKind) else { return false }
            }
        } else {
            // Open even when the target is absent. No byte equality is
            // claimed until actual publication plus complete readback; avoid
            // a redundant full-file read on an absent-target preflight.
            guard let sourceRead = try? FileHandle(forReadingFrom: source) else { return false }
            defer { try? sourceRead.close() }
            if let target {
                guard let targetRead = try? FileHandle(forReadingFrom: target) else { return false }
                defer { try? targetRead.close() }
                do {
                    while true {
                        let lhs = try sourceRead.read(upToCount: 256 * 1024) ?? Data()
                        let rhs = try targetRead.read(upToCount: 256 * 1024) ?? Data()
                        guard lhs == rhs else { return false }
                        if lhs.isEmpty { break }
                    }
                } catch { return false }
            }
        }
        guard unchanged(sourceBefore, at: source) else { return false }
        if let target, let targetBefore { return unchanged(targetBefore, at: target) }
        return target == nil
    }

    // Darwin exclusive rename works for files AND directories and cannot
    // replace even a destination that appears after preflight. Source and
    // staged item are on separate paths; staging lives beside the target.
    private static func publishExclusive(_ staged: URL, to target: URL) -> Bool {
        staged.withUnsafeFileSystemRepresentation { src in
            target.withUnsafeFileSystemRepresentation { dst in
                guard let src, let dst else { return false }
                return renamex_np(src, dst, UInt32(RENAME_EXCL)) == 0
            }
        }
    }

    static func transfer(_ source: URL, to target: URL, kind: Kind, phase: Phase) -> Bool {
        switch probe(target.deletingLastPathComponent()) {
        case .absent, .found(.typeDirectory): break
        default: return false
        }
        switch probe(target) {
        case .found:
            return prove(source, target, kind: kind)
        case .unknown:
            return false
        case .absent:
            guard phase != .receipt, prove(source, nil, kind: kind) else { return false }
            if phase == .prepare { return true }
        }
        let parent = target.deletingLastPathComponent()
        let stage = parent.appendingPathComponent(".beary-legacy-copy-" + UUID().uuidString, isDirectory: true)
        let item = stage.appendingPathComponent("payload")
        do {
            if case .absent = probe(parent) {
                try fm.createDirectory(at: parent, withIntermediateDirectories: false)
            }
            guard case .found(.typeDirectory) = probe(parent) else { return false }
            try fm.createDirectory(at: stage, withIntermediateDirectories: false,
                                   attributes: [.posixPermissions: 0o700])
        } catch { return false }
        defer { try? fm.removeItem(at: stage) }
        do {
            try fm.copyItem(at: source, to: item)
        } catch { return false }
        guard prove(source, item, kind: kind) else { return false }
        if !publishExclusive(item, to: target) {
            // Another writer may have installed the exact same bytes. Never
            // delete its item on a failed publication.
            return prove(source, target, kind: kind)
        }
        return prove(source, target, kind: kind)
    }

    static func transferChildren(from source: URL, to target: URL, kind: Kind,
                                 excluding: Set<String> = [], phase: Phase) -> Bool {
        switch probe(source) {
        case .absent: return true
        case .found(.typeDirectory): break
        default: return false
        }
        switch probe(target) {
        case .absent, .found(.typeDirectory): break
        default: return false
        }
        guard let before = stableAttributes(source),
              let names = try? fm.contentsOfDirectory(atPath: source.path) else { return false }
        for name in names where !excluding.contains(name) {
            guard transfer(source.appendingPathComponent(name), to: target.appendingPathComponent(name),
                           kind: kind, phase: phase) else { return false }
        }
        return unchanged(before, at: source)
    }

    static func transferPrefixedFiles(in base: URL, from sourcePrefix: String, to targetPrefix: String,
                                      phase: Phase) -> Bool {
        guard case .found(.typeDirectory) = probe(base),
              let names = try? fm.contentsOfDirectory(atPath: base.path) else { return false }
        for name in names where name.hasPrefix(sourcePrefix) {
            let target = targetPrefix + String(name.dropFirst(sourcePrefix.count))
            guard transfer(base.appendingPathComponent(name), to: base.appendingPathComponent(target),
                           kind: .regular, phase: phase) else { return false }
        }
        // Target staging in this same root mutates its mtime, so verify the
        // actual source membership rather than the root's directory mtime.
        guard let after = try? fm.contentsOfDirectory(atPath: base.path) else { return false }
        return Set(after.filter { $0.hasPrefix(sourcePrefix) }) == Set(names.filter { $0.hasPrefix(sourcePrefix) })
    }
}

/// Durable retirement is distinct from importing records. A partial batch
/// must never replay old records on the next launch. The receipt survives the
/// backup's normal retention period and contains only fingerprints and paths.
enum BearyLegacyRetirement {
    struct Stamp: Codable, Equatable {
        let kind: String
        let device: UInt64
        let inode: UInt64
        let bytes: UInt64
        let modified: Date
        let digest: String?
    }

    struct Plan: Codable, Equatable {
        let version: Int
        let sourceId: Int
        let backupName: String
        var members: [String: [String: Stamp]]
        let defaults: [String: String]
        let expiryAllowed: Bool
        var importStarted: Bool
        var admittedForRetirement: Bool
        var completedAtMs: Int64?
        var backupRemoved: Bool
    }

    private static let fm = FileManager.default
    static let receiptPrefix = "beary_legacy_retirement_receipt_"
    static let backupPrefix = "beary_single_bucket_legacy_backup_"

    // The Settings clear worker already persists this exact key before
    // touching any local files. Unknown marker values also deny admission.
    static func clearPending() -> Bool {
        UserDefaults.standard.object(forKey: "beary_clear_local_data_inflight") != nil
    }

    private static func stamp(_ url: URL, digest: String? = nil) -> Stamp? {
        guard let attrs = try? fm.attributesOfItem(atPath: url.path),
              let type = attrs[.type] as? FileAttributeType,
              type == .typeDirectory || type == .typeRegular,
              let device = attrs[.systemNumber] as? NSNumber,
              let inode = attrs[.systemFileNumber] as? NSNumber,
              let size = attrs[.size] as? NSNumber,
              let date = attrs[.modificationDate] as? Date else { return nil }
        return Stamp(kind: type.rawValue, device: device.uint64Value, inode: inode.uint64Value,
                     bytes: size.uint64Value, modified: date, digest: digest)
    }

    static func absent(_ url: URL) -> Bool {
        do {
            _ = try fm.attributesOfItem(atPath: url.path)
            return false
        } catch let error as NSError {
            return error.domain == NSCocoaErrorDomain
                && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code)
        }
    }

    private static func digest(_ url: URL) -> String? {
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        var sha = SHA256()
        do {
            while let bytes = try file.read(upToCount: 256 * 1024), !bytes.isEmpty {
                sha.update(data: bytes)
            }
        } catch { return nil }
        return sha.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func capture(_ url: URL, relative: String, hashBytes: Bool,
                                into rows: inout [String: Stamp]) -> Bool {
        guard let before = stamp(url) else { return false }
        if before.kind == FileAttributeType.typeDirectory.rawValue {
            guard let names = try? fm.contentsOfDirectory(atPath: url.path) else { return false }
            for name in names {
                let path = relative.isEmpty ? name : relative + "/" + name
                guard capture(url.appendingPathComponent(name), relative: path, hashBytes: hashBytes, into: &rows) else { return false }
            }
            guard let after = try? fm.contentsOfDirectory(atPath: url.path), Set(names) == Set(after) else { return false }
            rows[relative] = before
        } else if hashBytes {
            guard let hash = digest(url), let result = stamp(url, digest: hash) else { return false }
            rows[relative] = result
        } else {
            rows[relative] = before
        }
        return stamp(url) == before
    }

    static func manifest(_ url: URL, hashBytes: Bool = true) -> [String: Stamp]? {
        var rows: [String: Stamp] = [:]
        return capture(url, relative: "", hashBytes: hashBytes, into: &rows) ? rows : nil
    }

    private static func metadataMatches(_ url: URL, proof: [String: Stamp]) -> Bool {
        let identity = proof.mapValues { value in
            Stamp(kind: value.kind, device: value.device, inode: value.inode, bytes: value.bytes,
                  modified: value.modified, digest: nil)
        }
        return manifest(url, hashBytes: false) == identity
    }

    static func expirySafeInputs(sourceId: Int, members: [String: [String: Stamp]],
                                 defaults: [String: String]) -> Bool {
        guard defaults.values.allSatisfy({ $0 == "absent" }) else { return false }
        // The original attachment migration excludes demo/sample entry dirs.
        // An excluded legacy subtree was not copied; never delete it on age.
        if let entries = members["beary_entry_attachments_\(sourceId)"] {
            return !entries.keys.contains { relative in
                guard let top = relative.split(separator: "/").first else { return false }
                return Entry.sampleEntryIds.contains(String(top))
            }
        }
        return true
    }

    static func exclusiveMove(_ source: URL, _ destination: URL) -> Bool {
        source.withUnsafeFileSystemRepresentation { src in
            destination.withUnsafeFileSystemRepresentation { dst in
                guard let src, let dst else { return false }
                return renamex_np(src, dst, UInt32(RENAME_EXCL)) == 0
            }
        }
    }

    static func receiptURL(base: URL, sourceId: Int) -> URL {
        base.appendingPathComponent(receiptPrefix + String(sourceId) + ".json")
    }

    private static func safeName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
    }

    static func load(base: URL, sourceId: Int) -> Plan? {
        let url = receiptURL(base: base, sourceId: sourceId)
        guard let before = stamp(url), before.kind == FileAttributeType.typeRegular.rawValue,
              let bytes = try? Data(contentsOf: url), stamp(url) == before,
              let plan = try? JSONDecoder().decode(Plan.self, from: bytes),
              plan.version == 1, plan.sourceId == sourceId, safeName(plan.backupName),
              plan.backupName.hasPrefix(backupPrefix + String(sourceId) + "_"),
              plan.members.keys.allSatisfy(safeName) else { return nil }
        return plan
    }

    private static func persist(_ plan: Plan, base: URL, previous: Plan?) -> Bool {
        let url = receiptURL(base: base, sourceId: plan.sourceId)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let bytes = try? encoder.encode(plan), !clearPending() else { return false }
        if let previous {
            guard load(base: base, sourceId: plan.sourceId) == previous else { return false }
            do { try bytes.writeAtomically(to: url) } catch { return false }
        } else {
            guard absent(url) else { return false }
            let stageDir = base.appendingPathComponent(backupPrefix + String(plan.sourceId) + "_stage-" + UUID().uuidString,
                                                       isDirectory: true)
            do {
                try fm.createDirectory(at: stageDir, withIntermediateDirectories: false,
                                       attributes: [.posixPermissions: 0o700])
            } catch { return false }
            defer { try? fm.removeItem(at: stageDir) }
            let stage = stageDir.appendingPathComponent("receipt")
            do { try bytes.write(to: stage, options: .withoutOverwriting) } catch { return false }
            guard (try? Data(contentsOf: stage)) == bytes, !clearPending(),
                  exclusiveMove(stage, url) else { return false }
        }
        return load(base: base, sourceId: plan.sourceId) == plan
    }

    static func prepare(base: URL, sourceId: Int, names: Set<String>, defaults: [String: String],
                        expiryAllowed: Bool, currentNames: () -> Set<String>?) -> Plan? {
        guard !clearPending(), names.allSatisfy(safeName),
              absent(receiptURL(base: base, sourceId: sourceId)) else { return nil }
        var members: [String: [String: Stamp]] = [:]
        for name in names {
            guard let proof = manifest(base.appendingPathComponent(name)) else { return nil }
            members[name] = proof
        }
        guard currentNames() == names else { return nil }
        let backupName = backupPrefix + String(sourceId) + "_" + String(Int(Date().timeIntervalSince1970))
            + "_" + UUID().uuidString
        let plan = Plan(version: 1, sourceId: sourceId, backupName: backupName, members: members,
                        defaults: defaults,
                        expiryAllowed: expiryAllowed && expirySafeInputs(sourceId: sourceId, members: members, defaults: defaults),
                        importStarted: false, admittedForRetirement: false, completedAtMs: nil, backupRemoved: false)
        guard persist(plan, base: base, previous: nil) else { return nil }
        return plan
    }

    /// A prepared plan has not started mutating the target. On restart it
    /// may still begin if every source byte matches the original manifest.
    /// The started phase is durable before calling any actual merge.
    static func beginImport(base: URL, plan: Plan, currentNames: () -> Set<String>?,
                            currentDefaults: () -> [String: String]?, freshlyPrepared: Bool = false) -> Plan? {
        guard !clearPending(), !plan.importStarted, !plan.admittedForRetirement,
              load(base: base, sourceId: plan.sourceId) == plan,
              currentNames() == Set(plan.members.keys), currentDefaults() == plan.defaults else { return nil }
        for (name, proof) in plan.members {
            let source = base.appendingPathComponent(name)
            let matches = freshlyPrepared ? metadataMatches(source, proof: proof) : manifest(source) == proof
            guard matches else { return nil }
        }
        guard currentNames() == Set(plan.members.keys), currentDefaults() == plan.defaults else { return nil }
        var started = plan
        started.importStarted = true
        return persist(started, base: base, previous: plan) ? started : nil
    }

    /// The plan is persisted before the old merge starts. If the process dies
    /// during import, no automatic retry can prove that replay is harmless.
    /// Keep the source and require the actual successful merge's admission.
    static func admitVerifiedImport(base: URL, plan: Plan, currentNames: () -> Set<String>?,
                                    currentDefaults: () -> [String: String]?) -> Plan? {
        guard !clearPending(), plan.importStarted, !plan.admittedForRetirement,
              currentNames() == Set(plan.members.keys), currentDefaults() == plan.defaults else { return nil }
        for (name, proof) in plan.members {
            guard manifest(base.appendingPathComponent(name)) == proof else { return nil }
        }
        guard currentNames() == Set(plan.members.keys), currentDefaults() == plan.defaults else { return nil }
        var admitted = plan
        admitted.admittedForRetirement = true
        return persist(admitted, base: base, previous: plan) ? admitted : nil
    }

    /// Reconcile only this already admitted plan. No overwrite, no replay,
    /// no guessing from an absent source or an existing target.
    static func finish(base: URL, plan: Plan, currentNames: () -> Set<String>?,
                       currentDefaults: () -> [String: String]?,
                       move: (URL, URL) -> Bool = BearyLegacyRetirement.exclusiveMove) -> Bool {
        let backup = base.appendingPathComponent(plan.backupName, isDirectory: true)
        let expected = Set(plan.members.keys)
        guard !clearPending(), plan.admittedForRetirement,
              load(base: base, sourceId: plan.sourceId) == plan,
              currentDefaults() == plan.defaults, let remaining = currentNames(),
              remaining.isSubset(of: expected) else { return false }
        if let _ = plan.completedAtMs {
            // A previously verified completed receipt outlives normal expiry
            // or an explicit user-authorized removal of the backup itself.
            guard remaining.isEmpty else { return false }
            // The completed receipt proves the historical rename. Rehash the
            // backup only when evaluating expiry, not on every app launch.
            if absent(backup), !plan.backupRemoved {
                return compactMissingBackup(base: base, plan: plan,
                    currentNames: currentNames, currentDefaults: currentDefaults)
            }
            return true
        }
        if absent(backup) {
            do { try fm.createDirectory(at: backup, withIntermediateDirectories: false) }
            catch { return false }
        }
        guard let backupType = stamp(backup), backupType.kind == FileAttributeType.typeDirectory.rawValue,
              let names = try? fm.contentsOfDirectory(atPath: backup.path),
              Set(names).isSubset(of: expected) else { return false }
        // Prove the whole partition before moving a single remaining member.
        for (name, proof) in plan.members {
            let source = base.appendingPathComponent(name)
            let destination = backup.appendingPathComponent(name)
            if remaining.contains(name) {
                guard absent(destination), manifest(source) == proof else { return false }
            } else {
                guard absent(source), manifest(destination) == proof else { return false }
            }
        }
        for name in remaining.sorted() {
            let source = base.appendingPathComponent(name)
            let destination = backup.appendingPathComponent(name)
            guard !clearPending(), currentDefaults() == plan.defaults, currentNames() != nil,
                  let proof = plan.members[name], metadataMatches(source, proof: proof),
                  absent(destination), move(source, destination),
                  absent(source), manifest(destination) == proof else { return false }
        }
        guard !clearPending(), currentNames()?.isEmpty == true,
              currentDefaults() == plan.defaults, backupMatches(base: base, plan: plan, hashBytes: false) else { return false }
        var completed = plan
        completed.completedAtMs = Int64(Date.nowMs)
        return persist(completed, base: base, previous: plan)
    }

    static func backupMatches(base: URL, plan: Plan, hashBytes: Bool = true) -> Bool {
        let backup = base.appendingPathComponent(plan.backupName, isDirectory: true)
        guard let backupType = stamp(backup), backupType.kind == FileAttributeType.typeDirectory.rawValue,
              let names = try? fm.contentsOfDirectory(atPath: backup.path),
              Set(names) == Set(plan.members.keys) else { return false }
        for (name, proof) in plan.members {
            let item = backup.appendingPathComponent(name)
            let matches = hashBytes ? manifest(item) == proof : metadataMatches(item, proof: proof)
            guard matches else { return false }
        }
        return stamp(backup) == backupType
    }

    // After the actual completed backup is gone, keep only the necessary
    // account/default fingerprints and completed deny receipt. Do not retain
    // per-entry filenames or media hashes indefinitely.
    @discardableResult
    static func compactMissingBackup(base: URL, plan: Plan, currentNames: () -> Set<String>?,
                                     currentDefaults: () -> [String: String]?) -> Bool {
        guard !clearPending(), plan.admittedForRetirement, plan.completedAtMs != nil,
              currentNames()?.isEmpty == true, currentDefaults() == plan.defaults,
              absent(base.appendingPathComponent(plan.backupName)) else { return false }
        if plan.backupRemoved { return true }
        var compacted = plan
        compacted.members = [:]
        compacted.backupRemoved = true
        return persist(compacted, base: base, previous: plan)
    }

    static func canExpire(base: URL, plan: Plan, cutoffMs: Int64, currentNames: () -> Set<String>?,
                          currentDefaults: () -> [String: String]?) -> Bool {
        guard !clearPending(), plan.admittedForRetirement, !plan.backupRemoved,
              plan.expiryAllowed, expirySafeInputs(sourceId: plan.sourceId, members: plan.members, defaults: plan.defaults),
              let completed = plan.completedAtMs, completed < cutoffMs,
              load(base: base, sourceId: plan.sourceId) == plan,
              currentNames()?.isEmpty == true, currentDefaults() == plan.defaults,
              backupMatches(base: base, plan: plan) else { return false }
        return !clearPending()
    }
}

// No-follow identities for sample installation and full-sync swaps.
// Sample installation also pins the original directory during staging.
fileprivate enum SampleNode: Equatable {
    case absent
    case directory(dev_t, ino_t)
    case file(dev_t, ino_t, off_t, Int, Int, Int, Int)

    static func read(_ url: URL) -> Self? {
        var st = stat()
        guard Darwin.lstat(url.path, &st) == 0 else { return errno == ENOENT ? .absent : nil }
        if st.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) { return .directory(st.st_dev, st.st_ino) }
        guard st.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else { return nil }
        return .file(st.st_dev, st.st_ino, st.st_size, Int(st.st_mtimespec.tv_sec),
                     Int(st.st_mtimespec.tv_nsec), Int(st.st_ctimespec.tv_sec), Int(st.st_ctimespec.tv_nsec))
    }
}

fileprivate final class SampleDirectory {
    let url: URL
    let fd: Int32
    let identity: SampleNode

    init?(_ url: URL, matching expected: SampleNode) {
        let descriptor = Darwin.open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        var st = stat()
        guard Darwin.fstat(descriptor, &st) == 0, expected == .directory(st.st_dev, st.st_ino),
              SampleNode.read(url) == expected else {
            Darwin.close(descriptor)
            return nil
        }
        self.url = url
        fd = descriptor
        identity = expected
    }

    var current: Bool { SampleNode.read(url) == identity }
    deinit { Darwin.close(fd) }
}

fileprivate struct SampleDestination {
    let directory: SampleDirectory
    let previous: SampleNode
    let backup: URL
    let prior: SampleNode
    let revision: URL
    let revisionNode: SampleNode
    var staging: URL? = nil
}

/// In-process exposure fence independent of persistent revision.marker and
/// sync CAS counters. A privacy projection cannot observe a primary/trash
/// publication in progress, even if its marker write subsequently fails.
final class BearyPeoplePublicationFence {
    private let lock = NSLock()
    private var generation = 0
    private var writers = 0
    private let onChange: () -> Void

    init(onChange: @escaping () -> Void = {}) { self.onChange = onChange }

    static let shared = BearyPeoplePublicationFence {
        DispatchQueue.main.async {
            BearyBroadcast.post(name: .bearyPeoplePrivacySourcesDidChange)
        }
    }

    // A lower bound for a just-committed row, never authority to read during a write.
    var committedRevisionFloor: Int { lock.withLock { generation } }

    func current() -> Int? { lock.withLock { !BearyPaths.restoreAdmission.blocked && writers == 0 ? generation : nil } }
    func restorePublication(_ journal: BearyRestoreJournal?) -> Int? {
        lock.withLock {
            guard BearyPaths.restoreAdmission.permitsPublication(journal?.publicationToken),
                  writers == 0 else { return nil }
            return generation
        }
    }

    // Recording recovery stages all bytes outside this lock. Admit only a
    // prepared renames or a marker unlink against the writer fence,
    // original owner and clear retirement. No callbacks under the fence.
    struct VoiceClaim: Equatable {
        let publication: Int
        let owner: UInt64
        let retirement: UInt64
    }

    func voiceClaim() -> VoiceClaim? {
        lock.withLock {
            guard !BearyPaths.restoreAdmission.blocked && writers == 0 else { return nil }
            return VoiceClaim(publication: generation, owner: ownerGeneration, retirement: retirement)
        }
    }

    // Stage and verify outside the lock. Auth/owner/clear retirement and
    // this single same-volume rename must have an unambiguous order.
    func installHistoricalMedia(staged: URL, destination: URL, expectedRetirement: UInt64) -> Bool {
        lock.withLock {
            guard retirement == expectedRetirement else { return false }
            // Keep the final migration rename out of a restore exchange.
            return BearyPaths.restoreAdmission.withAttachmentRead { _ in
                Darwin.rename(staged.path, destination.path) == 0
            } == true
        }
    }

    func installVoiceRecovery(_ claim: VoiceClaim, staged: URL?, destination: URL,
                              pending: (URL, URL)?) -> Bool {
        lock.withLock {
            guard !BearyPaths.restoreAdmission.blocked && writers == 0, generation == claim.publication, ownerGeneration == claim.owner,
                  retirement == claim.retirement else { return false }
            if let staged {
                if let pending, Darwin.rename(pending.0.path, pending.1.path) != 0 { return false }
                return Darwin.rename(staged.path, destination.path) == 0
            }
            guard destination.lastPathComponent.hasSuffix(".recording.json") else { return false }
            return Darwin.unlink(destination.path) == 0
        }
    }

    // Same lock as begin/end. A retirement races only the last permission
    // check, never blocks on staging, and is not itself an authorization.
    private var retirement: UInt64 = 0
    private var ownerGeneration: UInt64 = 0

    func retirePreparedRow(ownerChanged: Bool = false) {
        lock.withLock {
            retirement &+= 1
            if ownerChanged { ownerGeneration &+= 1 }
        }
    }

    var rowOwnerGeneration: UInt64 { lock.withLock { ownerGeneration } }
    fileprivate func submitExport(_ expected: Int, retirement checked: UInt64, _ send: () -> Void) -> Bool {
        lock.withLock {
            guard !BearyPaths.restoreAdmission.blocked && writers == 0, generation == expected, retirement == checked else { return false }
            send()
            return true
        }
    }

    fileprivate var beforeRowCheck: UInt64 { lock.withLock { retirement } }

    // Read-only observation at the same fence. This cannot authorize a later
    // disk write, and cannot be converted into an installation receipt.
    fileprivate func observesRow(publication: Int, checked: UInt64) -> Bool {
        lock.withLock { !BearyPaths.restoreAdmission.blocked && writers == 0 && generation == publication && retirement == checked }
    }

    // The full-sync swap enters begin() on this same lock. Never create
    // a replacement live directory in its recovery gap, even on EEXIST.
    fileprivate func createSampleDirectory(_ url: URL, parent: SampleDirectory, backup: URL?,
                                            publication: Int, checked: UInt64) -> (Int, SampleNode)? {
        lock.withLock {
            guard !BearyPaths.restoreAdmission.blocked && writers == 0, generation == publication, retirement == checked,
                  parent.current, url.deletingLastPathComponent().path == parent.url.path,
                  backup.map({ SampleNode.read($0) == .absent }) ?? true,
                  Darwin.mkdirat(parent.fd, url.lastPathComponent, mode_t(0o700)) == 0 else { return nil }
            generation &+= 1
            guard let node = SampleNode.read(url), case .directory = node, parent.current else { return nil }
            return (generation, node)
        }
    }

    fileprivate func installRow(staged: URL, primary: URL, publication: Int, checked: UInt64,
                                createOnly: Bool = false, target: SampleDestination? = nil,
                                restore: BearyEditorPreparedFile? = nil, journal: BearyRestoreJournal? = nil, dav: (DAVDayWriter,DAVDayWriter.Intent,SampleNode)? = nil) -> Int? {
        lock.withLock {
            guard BearyPaths.restoreAdmission.permitsPublication(journal?.publicationToken) && writers == 0, generation == publication, retirement == checked else { return nil }
            let status: Int32
            if let target {
                let dir = target.directory
                guard dir.current, primary.deletingLastPathComponent().path == dir.url.path,
                      SampleNode.read(target.backup) == target.prior,
                      SampleNode.read(target.revision) == target.revisionNode,
                      target.staging.map({ SampleNode.read($0) == .absent }) ?? true,
                      SampleNode.read(primary) == target.previous else { return nil }
                if let restore {
                    guard restore.target == primary, restore.source == staged,
                          restore.installRestore(isCurrent: { true }) else { return nil }
                    generation &+= 1
                    return generation
                }
                if let (writer,intent,verified) = dav {
                    guard SampleNode.read(staged) == verified else { return nil }
                    status = writer.rename(intent,to:dir.fd,name:primary.lastPathComponent,create:createOnly)
                } else {
                    status = createOnly
                        ? Darwin.linkat(AT_FDCWD, staged.path, dir.fd, primary.lastPathComponent, 0)
                        : Darwin.renameat(AT_FDCWD, staged.path, dir.fd, primary.lastPathComponent)
                }
            } else {
                guard restore == nil else { return nil }
                status = createOnly ? Darwin.link(staged.path, primary.path) : Darwin.rename(staged.path, primary.path)
            }
            guard status == 0 else { return nil }
            generation &+= 1
            return generation
        }
    }

    fileprivate func undoRestore(_ plan: BearyEditorPreparedFile, generation installed: Int, journal: BearyRestoreJournal?) -> Bool {
        lock.withLock {
            guard BearyPaths.restoreAdmission.permitsPublication(journal?.publicationToken) && writers == 0, generation == installed,
                  plan.finishRestore(commit: false) else { return false }
            generation &+= 1
            return true
        }
    }

    fileprivate func notifyInstalledRow() { onChange() }

    func installRefetch(source: BearyEntrySyncStore.RowSnapshot, authorized: () -> Bool,
                        install: () -> Bool) -> Bool {
        let checked = beforeRowCheck
        guard source.current(), authorized() else { return false }
        var installed = false
        _ = BearyTombstoneStore.performIfPeopleExposureCurrent(source.tombstones) {
            installed = lock.withLock {
                guard !BearyPaths.restoreAdmission.blocked && writers == 0, generation == source.publication, retirement == checked else { return false }
                return install()
            }
        }
        return installed
    }


    /// Atomically admit a short, nonblocking external submission against
    /// the same fence used by primary/trash writers. Never perform disk
    /// work or wait for the external callback inside this closure.
    func performIfCurrent(_ expected: Int, _ submission: () -> Void) -> Bool {
        lock.withLock {
            guard !BearyPaths.restoreAdmission.blocked && writers == 0, generation == expected else { return false }
            submission()
            return true
        }
    }

    // The destructive remote ACK must also match the original retirement
    // interval. A clear/auth retirement does not necessarily change row bytes.
    func performIfCurrent(_ expected: Int, retirement expectedRetirement: UInt64,
                          _ submission: () -> Bool) -> Bool {
        guard lock.try() else { return false }
        defer { lock.unlock() }
        guard !BearyPaths.restoreAdmission.blocked && writers == 0, generation == expected, retirement == expectedRetirement else { return false }
        return submission()
    }

    func begin() {
        let first = lock.withLock {
            generation &+= 1
            writers += 1
            return writers == 1
        }
        if first { onChange() }
    }

    func end() {
        let last = lock.withLock {
            generation &+= 1
            writers -= 1
            return writers == 0
        }
        if last { onChange() }
    }

    func withPublication<T>(_ work: () throws -> T) rethrows -> T {
        begin()
        defer { end() }
        return try work()
    }

    /// A maintenance publication may only enter when no other publication
    /// is already active (including a clear that has not yet bumped its
    /// epoch). This is admission, not an exclusive writer transaction:
    /// existing writers may still begin after admission.
    func withPublicationIfIdle<T>(_ work: () throws -> T) rethrows -> T? {
        let admitted = lock.withLock {
            guard !BearyPaths.restoreAdmission.blocked && writers == 0 else { return false }
            generation &+= 1
            writers += 1
            return true
        }
        guard admitted else { return nil }
        onChange()
        defer { end() }
        return try work()
    }
}

// ===== 登录后全量同步落盘：纯存储核 =====
//
// 第四轮审计 17：BearyEntrySyncStore / BearyTrashSyncStore 从
// BearyEntrySync.swift 原样移出——本文件只依赖 Foundation、
// BearyBeijingDay 与 BearyAPI 的模型（Entry / TrashItem），不碰
// SessionManager 与网络，便于编进 BearyCoreTests 直接测磁盘行为。
// 编排（翻页拉取、代际守卫、已同步标记）仍在 BearyEntrySync.swift。
//
// 第四轮审计 02：写盘一律报告成败——
//   - saveDay / saveAll 返回 Bool，编码、建目录、原子写任一步失败即 false；
//   - 写完直接回读主文件的完整字节；缓存、备份和仅匹配 ID 的旧内容
//     都不能充当写入回执。
//   - commitFullSync 只有全部日期写盘成功才清理旧日文件、才返回 true，
//     任一日失败时保旧盘（写失败的那几天仍在新集合里，不会被清掉，
//     其余已写好的日期照常保留），下次 kick 重跑即可对齐。
// 调用方（removeEntry / upsertEntry 等单日写透）不关心成败，用
// @discardableResult，不改它们的静默口径。

/// r17-C2 同步状态记录：最近一次全量同步的完成情况（不是数据的完整度——
/// 中断时盘上仍是上一份完整版本，状态记 partial 只是说明“最近一次同步
/// 没跑完”，供下次重跑/排障判断，不代表盘上数据损坏）。
/// status：complete = 最近一次全量同步分页到齐且写入校验成功并已发布；
/// partial = 最近一次尝试中断（分页失败/超限/游标缺失/写盘校验失败），
/// 盘上是上一份完整版本。
/// 名字说明：record 是落盘的状态文件内容（complete/partial 两态），
/// 不是内存里的同步状态快照。
struct BearySyncStateRecord: Codable {
    var status: String
    var updatedAt: TimeInterval
    var itemCount: Int
}

enum BearySyncStateStore {
    /// 复用 coder（B-P1-4）：JSONEncoder/Decoder 非线程安全；本 enum 静态入口的
    /// 调用方分属主线程、com.beary.entry-sync 同步队列与单测，不 confin 单一队列，
    /// 故共享实例以一把锁守住（锁只包住编解码调用本身，不跨 IO、不嵌套其他锁）。
    /// 策略与原来一致：默认（不设 key 策略），状态文件落盘仍为驼峰键。
    private static let coderLock = NSLock()
    private static let sharedEncoder = JSONEncoder()
    private static let sharedDecoder = JSONDecoder()

    private static func encodeShared<T: Encodable>(_ value: T) -> Data? {
        coderLock.lock()
        defer { coderLock.unlock() }
        return try? sharedEncoder.encode(value)
    }

    private static func decodeShared<T: Decodable>(_ type: T.Type, from data: Data) -> T? {
        coderLock.lock()
        defer { coderLock.unlock() }
        return try? sharedDecoder.decode(type, from: data)
    }

    /// schema 信封编码同样走锁内共享 encoder（R2 G-10：此前 save
    /// 直接把 sharedEncoder 交给 encodeObject，绕过 coderLock 与
    /// encodeShared 并发用同一非线程安全实例）。
    private static func encodeObjectShared<T: Encodable>(_ value: T) -> Data? {
        coderLock.lock()
        defer { coderLock.unlock() }
        return BearyStoreSchema.encodeObject(value, encoder: sharedEncoder)
    }

    static func save(stateURL: URL?, status: String, itemCount: Int) -> Bool {
        guard let url = stateURL else { return false }
        let state = BearySyncStateRecord(status: status, updatedAt: Date().timeIntervalSince1970, itemCount: itemCount)
        // D23：高版本状态文件只读不写，不剥未知字段覆盖。
        guard BearyStoreSchema.mayWrite(to: url),
              let data = encodeObjectShared(state) else { return false }
        do {
            try FileManager.ensureDirectory(at: url.deletingLastPathComponent())
            try data.writeAtomically(to: url)
            return true
        } catch {
            return false
        }
    }

    static func load(stateURL: URL?) -> BearySyncStateRecord? {
        guard let url = stateURL, let data = try? Data(contentsOf: url) else { return nil }
        return decodeShared(BearySyncStateRecord.self, from: data)
    }

    /// 状态文件读盘专用队列（只读，不与同步写盘串行——写盘走 BearyEntrySync.queue
    /// 原子写，读到写盘中途的旧文件即上一份完整状态，不谎报）。
    private static let loadQueue = DispatchQueue(label: "beary.syncState.load", qos: .utility)

    /// 异步版 load：读盘＋解码只在后台队列做，结果回主线程；读不出／解不出
    /// 回 nil（与同步版同口径：无确认过的同步时间）。文件在却解不出时记 NSLog
    /// （失败可见，不静默吞）；文件缺失是“从未同步”的正常态，不记日志。
    /// 第三轮 B 项：数据状态页原来在主线程同步读两腿状态文件，改走本函数。
    static func loadAsync(stateURL: URL?, completion: @escaping (BearySyncStateRecord?) -> Void) {
        loadQueue.async {
            guard let url = stateURL else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            guard let data = try? Data(contentsOf: url) else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            guard let record = try? JSONDecoder().decode(BearySyncStateRecord.self, from: data) else {
                NSLog("[BearySyncState] corrupt state file, ignored: \(url.lastPathComponent)")
                DispatchQueue.main.async { completion(nil) }
                return
            }
            DispatchQueue.main.async { completion(record) }
        }
    }
}

/// 时间线日缓存的磁盘持久层：单桶（2026-12-15 Li 定，日记不认账号）、按北京日归档。
/// 目录恒为 Application Support / beary_entry_sync_-1/（复用原游客桶），
/// 文件 <YYYY-MM-DD>.json（Entry 数组）。入参 accountId 只作调用方身份，
/// 不再决定落盘位置；存量账号桶由 migrateLegacyBucketsToSingleBucket 并入。
enum BearyEntrySyncStore {
    struct PaperPinReceipt: Equatable {
        let owner: BearyBookmarkProjection.Owner
        let id: String
        let pinned: Bool
        let version: UUID

        func matchesVisibleCell(id boundID: String?, pinned state: Bool?, visible: Bool, motion: Bool) -> Bool {
            visible && motion && boundID == id && state == pinned
        }

        func accepts(owner current: BearyBookmarkProjection.Owner, version latest: UUID?,
                     entry: Entry, authorized: Bool) -> Bool {
            authorized && owner == current && version == latest && entry.id == id &&
                entry.isPinned == pinned && !entry.isFaceLocked && !entry.isArchived &&
                !entry.isDeviceOnly && entry.isContentExposable
        }
    }

    static func entryFromTrashItem(_ item: TrashItem) -> Entry? {
        var dict: [String: Any] = ["id": item.id]
        if let content = item.content { dict["content"] = content }
        if let title = item.title { dict["title"] = title }
        if let imageKeys = item.imageKeys { dict["images"] = imageKeys }
        if let createdAt = item.createdAt { dict["created_at"] = createdAt }
        if let publishAt = item.publishAt { dict["publish_at"] = publishAt }
        if let tzName = item.tzName { dict["tz_name"] = tzName }
        if let visibility = item.visibility { dict["visibility"] = visibility }
        if let published = item.published { dict["is_public"] = published == 1 }
        if let data = try? JSONSerialization.data(withJSONObject: dict),
           let entry = try? BearyJSON.decoder.decode(Entry.self, from: data) {
            return entry
        }
        return nil
    }

    // Ordinary diary replicas use the existing CloudKit reference-only wire
    // shape: no embedded source body, author metadata or media keys. The
    // host's quoteId is an existing link field, not another diary payload.
    static func referenceOnlyLiveReplica(_ source: Entry) -> Entry {
        var row = source
        row.quote = nil
        return row
    }

    // Only retain an existing local snapshot on an identical host revision.
    // It is never taken from the remote, never written back onto the wire,
    // and a newer host or changed/cleared quoteId must not regain old content.
    static func preservingLocalQuoteProjection(_ source: Entry, local: Entry) -> Entry {
        guard source.quote == nil, local.quote != nil, let id = source.id, id == local.id,
              source.createdAt == local.createdAt,
              (source.updatedAt ?? source.createdAt) == (local.updatedAt ?? local.createdAt),
              source.quoteId == local.quoteId,
              local.quoteId == nil || local.quote?.id == nil || local.quote?.id == local.quoteId,
              source.authorId == nil || local.authorId == nil || source.authorId == local.authorId,
              local.isMine != false, !local.isSample, !local.isPlaceholder, !local.isDeviceOnly,
              source.isArchived == local.isArchived, source.isFaceLocked == local.isFaceLocked,
              source.isPinned == local.isPinned,
              contentFingerprint(source) == contentFingerprint(local) else { return source }
        var row = source
        row.quote = local.quote
        return row
    }

    // Only call on a current private CK or paired LAN reply, never disk reads.
    static func admittedReplica(_ source: Entry, account: Int) throws -> Entry {
        guard let id = source.id, BearyDiaryAttachmentStore.isValidSyncId(id), source.authorId == nil || source.authorId == account,
              source.isMine != false, source.isSyncable, !source.isSample,
              account > 0 || account == localBucketAccountId else { throw URLError(.badServerResponse) }
        var row = source
        row.authorId = account
        row.isMine = true
        return row
    }

    static func admittedTrash(_ source: TrashItem, account: Int) throws -> TrashItem {
        guard source.isSyncable, !source.isSample else { throw URLError(.badServerResponse) }
        // A masked legacy shell may be displayed but cannot grant deletion.
        if source.entrySnapshot == nil && !source.isContentVisible { return source }
        var result = source
        guard let snapshot = source.entrySnapshot ?? entryFromTrashItem(source) else { throw URLError(.badServerResponse) }
        var row = try admittedReplica(snapshot, account: account)
        guard row.id == source.id else { throw URLError(.badServerResponse) }
        if source.isVaulted { row.archived = 1 }
        if source.isFaceLocked { row.faceLocked = 1 }
        result.projectedLegacySnapshot = source.entrySnapshot == nil
        result.entrySnapshot = row
        return result
    }


    static let directoryPrefix = "beary_entry_sync"

    /// 游客/本地桶账号号，与 SessionManager.localAccountId 同值（本文件
    /// 故意不依赖 SessionManager 以便编进单测 target，改一处须改另一处）。
    /// 本地桶没有服务端同步轮次，完整性标记由 saveDay 自行维护（见下）。
    static let localBucketAccountId = -1

    /// 复用 coder（B-P1-4）：plain（默认）共享实例——旧版落盘与单测 legacy JSON
    /// 均为驼峰键，不可经 snake coder 重写（snake 口径已走 BearyJSON）；
    /// 锁只包住编解码调用本身，不跨 IO。
    private static let coderLock = NSLock()
    private static let sharedPlainEncoder = JSONEncoder()
    private static let sharedPlainDecoder = JSONDecoder()

    private static func encodePlain<T: Encodable>(_ value: T) -> Data? {
        coderLock.lock()
        defer { coderLock.unlock() }
        return try? sharedPlainEncoder.encode(value)
    }

    private static func decodePlain<T: Decodable>(_ type: T.Type, from data: Data) -> T? {
        coderLock.lock()
        defer { coderLock.unlock() }
        return try? sharedPlainDecoder.decode(type, from: data)
    }

    /// schema 信封编解码同样走锁内共享 coder（R2 G-10：此前多处
    /// 直接把 sharedPlainEncoder/Decoder 交给 encodeObject 等，
    /// 绕过 coderLock 并发用同一非线程安全实例）。锁只包编解码，
    /// 不跨 IO；调用方无人已持 coderLock（encodePlain 无调用方）。
    private static func encodeObjectPlain<T: Encodable>(_ value: T) -> Data? {
        coderLock.lock()
        defer { coderLock.unlock() }
        return BearyStoreSchema.encodeObject(value, encoder: sharedPlainEncoder)
    }

    private static func encodeArrayPlain<T: Encodable>(_ items: [T]) -> Data? {
        coderLock.lock()
        defer { coderLock.unlock() }
        return BearyStoreSchema.encodeArray(items, encoder: sharedPlainEncoder)
    }

    private static func decodeArrayPlain<T: Decodable>(
        _ type: T.Type, from data: Data
    ) -> BearyStoreSchema.DecodedArray<T>? {
        coderLock.lock()
        defer { coderLock.unlock() }
        return BearyStoreSchema.decodeArray(type, from: data, decoder: sharedPlainDecoder)
    }

    /// Before launch writers run, only an absent root under a readable parent,
    /// an empty root or a sole empty local bucket proves absence of history.
    /// Never decode entries, recover backups or create paths here.
    static func emptyInstallStore(root: URL?) -> Bool? {
        guard let root else { return nil }
        let fm = FileManager.default
        var info = stat()
        if Darwin.lstat(root.path, &info) != 0 {
            guard errno == ENOENT,
                  let siblings = try? fm.contentsOfDirectory(atPath: root.deletingLastPathComponent().path),
                  !siblings.contains(root.lastPathComponent) else { return nil }
            return true
        }
        guard info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
              let names = try? fm.contentsOfDirectory(atPath: root.path) else { return nil }
        if names.isEmpty { return true }
        let name = "\(directoryPrefix)_\(localBucketAccountId)"
        guard names == [name] else { return false }
        let bucket = root.appendingPathComponent(name, isDirectory: true)
        guard Darwin.lstat(bucket.path, &info) == 0,
              info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) else { return nil }
        return (try? fm.contentsOfDirectory(atPath: bucket.path))?.isEmpty
    }

    static func accountDir(accountId: Int) -> URL? {
        legacyAccountDir(accountId: localBucketAccountId)
    }

    /// 存量账号桶目录（迁移/测试播种用，日常读写不走这里）。
    static func legacyAccountDir(accountId: Int) -> URL? {
        guard let base = BearyPaths.restoredStoreRoot else { return nil }
        return base.appendingPathComponent("\(directoryPrefix)_\(accountId)", isDirectory: true)
    }

    static func legacyBackupDir(accountId: Int) -> URL? {
        guard let base = BearyPaths.restoredStoreRoot else { return nil }
        return base.appendingPathComponent("\(directoryPrefix)_\(accountId).bak", isDirectory: true)
    }

    static func dayFileURL(accountId: Int, dayKey: String) -> URL? {
        guard let dir = accountDir(accountId: accountId) else { return nil }
        return dir.appendingPathComponent("\(dayKey).json")
    }

    // MARK: - r17-C2：staging 换盘与上一份完整版本（.bak）
    //
    // 发布路径是 staging → 校验 → 换盘：新版本先写进 staging 桶并逐文件
    // 回读校验，任一写/校验失败即删 staging 返回 false，活盘（上一份完整
    // 版本）原样不动；校验全过才换盘（活盘 → .bak 保留上一份完整版本，
    // staging → 活盘）。换盘中途崩溃时活盘可能缺失，下次 commit/kick 先
    // recoverIfNeeded：活盘缺失且 .bak 存在即把 .bak 搬回活盘。
    // 空日约定（与回收站桶对齐）：旧活盘里有文件、当次同步里已无该日时，
    // staging 里写空数组文件（= 已同步、该日为空），不再删文件——文件缺失
    // 只代表从未同步/写盘失败，与确认空可区分。

    /// staging 桶：新版本先写这里，校验通过后才换盘成活盘。
    static func stagingDir(accountId: Int) -> URL? {
        guard let base = BearyPaths.restoredStoreRoot else { return nil }
        return base.appendingPathComponent("\(directoryPrefix)_\(localBucketAccountId).staging", isDirectory: true)
    }

    /// 上一份完整版本：换盘时活盘整个搬过来的备份（commitFullSync 成功后保留，
    /// 下次成功换盘时才被替换；loadDay 在活盘文件缺失/损坏时回落到这里）。
    static func backupDir(accountId: Int) -> URL? {
        guard let base = BearyPaths.restoredStoreRoot else { return nil }
        return base.appendingPathComponent("\(directoryPrefix)_\(localBucketAccountId).bak", isDirectory: true)
    }

    /// 同步状态文件（BearySyncStateRecord）：与日目录平行的单文件，不进日目录，
    /// 以免被当成日文件枚举。
    static func stateFileURL(accountId: Int) -> URL? {
        guard let base = BearyPaths.restoredStoreRoot else { return nil }
        return base.appendingPathComponent("\(directoryPrefix)_\(localBucketAccountId)_state.json")
    }

    /// 目录里的日文件键（只认 YYYY-MM-DD.json；进度文件等其他文件不动）。
    private static func dayKeys(in directory: URL) -> [String] {
        let names = FileManager.default.fileNames(in: directory)
        return names.filter { $0.hasSuffix(".json") }
            .map { $0.droppingJSONSuffix }
            .filter { isDayKey($0) }
    }

    private static func loadDayFile(dayKey: String, directory: URL?) -> [Entry]? {
        guard let dir = directory else { return nil }
        let url = dir.appendingPathComponent("\(dayKey).json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        // D23：逐条容错——一条坏记录只隔离该条原始 JSON
        // （同目录 .bad-<哈希>.json），其余照常读；全条皆坏
        // 才按整日损坏回 nil（调用方走 .bak 回落／修复口径）。
        guard let decoded = BearyStoreSchema.decodeArray(
            Entry.self, from: data, decoder: BearyJSON.decoder) else { return nil }
        if !decoded.badRawItems.isEmpty {
            BearyStoreSchema.quarantineBadItems(decoded.badRawItems, beside: url)
            if decoded.items.isEmpty { return nil }
        }
        return decoded.items
    }

    /// D23：活盘任一日文件（或完整性标记）版本高于当前版时整盘只读：
    /// 换盘／清理类整盘写一律拒绝，原文件原样保留等升级。
    private static func liveArchiveIsNewerSchema(accountId: Int) -> Bool {
        if let markerURL = completionMarkerURL(accountId: accountId),
           !BearyStoreSchema.mayWrite(to: markerURL) { return true }
        guard let dir = accountDir(accountId: accountId) else { return false }
        for dayKey in dayKeys(in: dir) {
            if !BearyStoreSchema.mayWrite(
                to: dir.appendingPathComponent("\(dayKey).json")) { return true }
        }
        return false
    }

    /// 读某日落盘：命中返回数组（含空数组文件），缺失/损坏返回 nil（调用方走网络）。
    /// r17-C2：活盘文件缺失/损坏时回落到上一份完整版本（.bak 桶里的同日文件）；
    /// 空数组文件仍是「已同步、该日为空」，只有活盘与 .bak 都无该日才算未同步。
    /// 日文件解码缓存（2026-12-23 性能：首页/回顾每次出现、同步完成、
    /// 日历与完整性判定都全量读日文件，此前每遍把全部日 JSON 在后台
    /// 重解码一遍，50 篇也要逐日开文件＋解码＋去重归一，同步轮次密时
    /// 后台队列与回主线程落表一起抖）。以活盘＋.bak 两文件
    /// (size, mtime) 为指纹：指纹未变直接回上次解码结果（值类型 COW），
    /// 任一文件被写（原子写必换 mtime/size）即失效重读，不钉旧数据。
    /// nil（缺失/损坏）同样缓存：损坏日不反复解码隔离，文件一变即重试。
    struct DayCacheKey: Hashable {
        let primaryDirectory: String?
        let backupDirectory: String?
        let dayKey: String
    }

    struct DayCacheEntry {
        let fingerprint: String
        let entries: [Entry]?
        fileprivate var lastAccess: UInt64
    }

    /// Called only under dayCacheLock in production; no I/O or other locks.
    /// Hits and replacement are constant-work dictionary accesses. A full
    /// insertion evicts one least-recently-used entry with a bounded scan.
    struct DayReadCache {
        private var records: [DayCacheKey: DayCacheEntry] = [:]
        private var clock: UInt64 = 0
        let capacity: Int

        init(capacity: Int = 512) {
            precondition(capacity > 0)
            self.capacity = capacity
        }

        var count: Int { records.count }

        mutating func lookup(_ key: DayCacheKey, fingerprint: String) -> DayCacheEntry? {
            guard var record = records[key], record.fingerprint == fingerprint else { return nil }
            clock &+= 1
            record.lastAccess = clock
            records[key] = record
            return record
        }

        mutating func store(_ key: DayCacheKey, fingerprint: String, entries: [Entry]?) {
            if records[key] == nil, records.count >= capacity,
               let oldest = records.min(by: { $0.value.lastAccess < $1.value.lastAccess })?.key {
                records.removeValue(forKey: oldest)
            }
            clock &+= 1
            records[key] = DayCacheEntry(fingerprint: fingerprint, entries: entries, lastAccess: clock)
        }
    }
    private static var dayCache = DayReadCache()
    private static let dayCacheLock = NSLock()

    /// Same file metadata check as loadDay. A freshly read UI snapshot may
    /// only skip another full loadDay if this fingerprint is still current.
    static func dayFileFingerprint(accountId: Int, dayKey: String) -> String {
        dayFileFingerprint(primary: accountDir(accountId: accountId),
                           backup: backupDir(accountId: accountId), dayKey: dayKey)
    }

    private static func dayFileFingerprint(primary: URL?, backup: URL?, dayKey: String) -> String {
        func part(_ directory: URL?) -> String {
            guard let directory else { return "-" }
            let url = directory.appendingPathComponent("\(dayKey).json")
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
            else { return "-" }
            let size = (attrs[.size] as? NSNumber)?.int64Value ?? -1
            let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? -1
            return "\(size)@\(mtime)"
        }
        return part(primary) + "|" + part(backup)
    }

    static func loadDay(accountId: Int, dayKey: String) -> [Entry]? {
        // 读后按 id 去重（2026-12-13 同类审计）：日文件里一旦落了同 id
        // 重复，整表直读的当日面板/游客日历会重复显示/多计；首个为准，
        // 无 id/空 id 保留。写侧 saveDay 同步去重，重复不再落盘。
        func deduped(_ entries: [Entry]?) -> [Entry]? {
            guard let entries = entries else { return nil }
            var seenIds: Set<String> = []
            return entries.filter { entry in
                guard let entryId = entry.id, !entryId.isEmpty else { return true }
                if seenIds.contains(entryId) { return false }
                seenIds.insert(entryId)
                return true
            }.map { entry in
                // 单桶归一（2026-12-22 详情评论／⋯ 消失）：本地桶只装
                // 自己的日记，桶来源即本人证明。存量篇 authorId 可能是
                // 旧账号正号、isMine 是旧会话相对值 nil／false，切号／
                // 游客下只比账号会把本人篇判成他人。顶层篇读出即归一
                // isMine=true（不改 authorId、不递归 quote，引用显式
                // false 原样保留）；落盘文件不回写，后续正常保存自然带上。
                // placeholder 同属服务端 viewer 相对旗（非作者私密占位）：
                // 本地桶里不成立，存量残留旗读出即清——否则引用选择页
                // 把没上锁的本人篇整行显成「上锁日记」不可点（真上锁
                // faceLocked 不动，仍被可见判定滤掉）。按来源清旗、
                // 不按正文有无判，照片／语音篇正文可空。
                var entry = entry
                entry.isMine = true
                entry.placeholder = nil
                return entry
            }
        }
        // Cache the physical source, not the logical account: the current diary
        // policy deliberately shares the -1 bucket. Fingerprint and read must
        // use the same captured pair of directories.
        let primary = accountDir(accountId: accountId)
        let backup = backupDir(accountId: accountId)
        let cacheKey = DayCacheKey(primaryDirectory: primary?.path,
                                   backupDirectory: backup?.path, dayKey: dayKey)
        let fingerprint = dayFileFingerprint(primary: primary, backup: backup, dayKey: dayKey)
        dayCacheLock.lock()
        if let cached = dayCache.lookup(cacheKey, fingerprint: fingerprint) {
            dayCacheLock.unlock()
            return cached.entries
        }
        dayCacheLock.unlock()
        let result: [Entry]?
        if let live = loadDayFile(dayKey: dayKey, directory: primary) {
            result = deduped(live)
        } else {
            result = deduped(loadDayFile(dayKey: dayKey, directory: backup))
        }
        dayCacheLock.lock()
        dayCache.store(cacheKey, fingerprint: fingerprint, entries: result)
        dayCacheLock.unlock()
        return result
    }

    /// 新一轮 06：本地已同步日记全量快照——读账号目录下全部 <YYYY-MM-DD>.json
    /// 日文件并合并，按服务端序重排（created_at DESC, id DESC），按 id 去重。
    /// 仅完整时返回：无标记、标记账号不符、任一日损坏、总数对不上时返回 nil，
    /// 调用方走网络（不认半截盘）；标记总数为 0 时返回空数组 = 已同步、本地无日记。
    /// 进度文件（beary_sync_progress.json）不是日文件，枚举时跳过。
    /// 同步读盘，调用方须在后台队列调。
    static func loadAllEntries(accountId: Int, requireComplete: Bool = false) -> [Entry]? {
        let marker: EntrySyncCompletion?
        if requireComplete {
            guard let url = completionMarkerURL(accountId: accountId),
                  let data = try? Data(contentsOf: url),
                  !BearyStoreSchema.isNewerThanSupported(data) else { return nil }
            marker = decodePlain(EntrySyncCompletion.self, from: data)
        } else {
            marker = loadCompletion(accountId: accountId)
        }
        guard let marker, let dir = accountDir(accountId: accountId) else { return nil }
        let names: [String]
        if requireComplete {
            guard let listed = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return nil }
            names = listed
        } else {
            names = FileManager.default.fileNames(in: dir)
        }
        var merged: [Entry] = []
        for name in names where name.hasSuffix(".json") {
            let dayKey = name.droppingJSONSuffix
            guard isDayKey(dayKey) else { continue }
            let entries: [Entry]
            if requireComplete {
                guard let data = try? Data(contentsOf: dir.appendingPathComponent(name)),
                      let strict = BearyStoreSchema.decodeArrayForCompleteExport(
                        Entry.self, from: data, decoder: BearyJSON.decoder) else { return nil }
                entries = strict.map {
                    var entry = $0
                    entry.isMine = true
                    entry.placeholder = nil
                    return entry
                }
            } else {
                guard let readable = loadDay(accountId: accountId, dayKey: dayKey) else { return nil }
                entries = readable
            }
            merged.append(contentsOf: entries)
        }
        merged.sort { (a, b) in
            if a.createdAt != b.createdAt { return (a.createdAt ?? 0) > (b.createdAt ?? 0) }
            return (a.id ?? "") > (b.id ?? "")
        }
        // 同 id 多份（改日期后同步收尾前旧日副本可能暂留）取
        // updatedAt 新者，不按 createdAt 序取首份——挪到更早
        // 日期时旧副本 createdAt 更大，按序取首会把旧日期读回来。
        var newestById: [String: Entry] = [:]
        for entry in merged {
            guard let id = entry.id, !id.isEmpty else { continue }
            if let existing = newestById[id],
               (existing.updatedAt ?? 0) >= (entry.updatedAt ?? 0) { continue }
            newestById[id] = entry
        }
        var seenIds = Set<String>()
        let deduped = merged.filter { entry in
            guard let id = entry.id, !id.isEmpty else { return true }
            guard !seenIds.contains(id),
                  newestById[id]?.updatedAt == entry.updatedAt,
                  newestById[id]?.createdAt == entry.createdAt else { return false }
            seenIds.insert(id)
            return true
        }
        guard deduped.count == marker.entryCount else { return nil }
        return deduped
    }

    /// A convenience quote needs the actual current live archive, unlike
    /// the recoverable timeline display. No fallback, repair, quarantine,
    /// cache, or second full read; a damaged/ambiguous archive omits the card.
    struct WelcomeBackArchive {
        let latestVisible: Entry?
    }

    static func loadWelcomeBackArchive(accountId: Int) -> WelcomeBackArchive? {
        guard let marker = loadCompletion(accountId: accountId),
              let dir = accountDir(accountId: accountId),
              let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return nil }
        var ids = Set<String>()
        var latestVisible: Entry?
        for name in names where name.hasSuffix(".json") && isDayKey(name.droppingJSONSuffix) {
            guard let data = try? Data(contentsOf: dir.appendingPathComponent(name)),
                  let entries = BearyStoreSchema.decodeArrayStrict(Entry.self, from: data,
                                                                  decoder: BearyJSON.decoder) else { return nil }
            for entry in entries {
                // Duplicate IDs can retain conflicting privacy states after
                // a partially completed move; do not pick a convenient copy.
                guard let id = entry.id, !id.isEmpty, ids.insert(id).inserted else { return nil }
                guard entry.isContentVisible else { continue }
                if let latest = latestVisible {
                    let created = entry.createdAt ?? 0
                    let oldCreated = latest.createdAt ?? 0
                    guard created > oldCreated || (created == oldCreated && id > (latest.id ?? "")) else { continue }
                }
                var normalized = entry
                normalized.isMine = true
                normalized.placeholder = nil
                latestVisible = normalized
            }
        }
        guard ids.count == marker.entryCount else { return nil }
        return WelcomeBackArchive(latestVisible: latestVisible)
    }

    /// Quote resolution requires the live, complete archive. Never let a
    /// recoverable display copy authorize another entry's private content.
    static func strictQuoteSource(accountId: Int, entryId: String) -> Entry? {
        guard !entryId.isEmpty, let markerURL = completionMarkerURL(accountId: accountId),
              let markerBytes = try? Data(contentsOf: markerURL),
              !BearyStoreSchema.isNewerThanSupported(markerBytes),
              let marker = decodePlain(EntrySyncCompletion.self, from: markerBytes),
              let dir = accountDir(accountId: accountId),
              let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return nil }
        var ids = Set<String>()
        var latest: Entry?
        var ambiguous = false
        for name in names where name.hasSuffix(".json") && isDayKey(name.droppingJSONSuffix) {
            guard let data = try? Data(contentsOf: dir.appendingPathComponent(name)),
                  let entries = BearyStoreSchema.decodeArrayForCompleteExport(
                    Entry.self, from: data, decoder: BearyJSON.decoder) else { return nil }
            for entry in entries {
                guard let id = entry.id, !id.isEmpty else { return nil }
                ids.insert(id)
                guard id == entryId else { continue }
                if let current = latest {
                    let stamp = entry.updatedAt ?? 0
                    let currentStamp = current.updatedAt ?? 0
                    if stamp < currentStamp { continue }
                    if stamp == currentStamp {
                        ambiguous = true
                        continue
                    }
                }
                latest = entry
                ambiguous = false
            }
        }
        guard ids.count == marker.entryCount, !ambiguous, var entry = latest,
              BearyQuoteSearchLogic.canPreview(entry) else { return nil }
        entry.isMine = true
        return entry
    }

    /// 本地是否完整（loadAllEntries 非 nil 的轻量版）：只数去重后
    /// 条数与标记比对，不合并排序、不保留全部 Entry；任一日损坏
    /// 或总数对不上回 false。同步读盘，调用方须在后台队列调。
    static func hasCompleteLocalEntries(accountId: Int) -> Bool {
        guard let marker = loadCompletion(accountId: accountId),
              let dir = accountDir(accountId: accountId) else { return false }
        let names = FileManager.default.fileNames(in: dir)
        var seenIds = Set<String>()
        var count = 0
        for name in names where name.hasSuffix(".json") {
            let dayKey = name.droppingJSONSuffix
            guard isDayKey(dayKey) else { continue }
            guard let entries = loadDay(accountId: accountId, dayKey: dayKey) else { return false }
            for entry in entries {
                if let id = entry.id {
                    if seenIds.insert(id).inserted { count += 1 }
                } else {
                    count += 1
                }
                if count > marker.entryCount { return false }
            }
        }
        return count == marker.entryCount
    }

    /// 按 id 取回日记：只读命中 id 所在的日文件（最新日优先、找齐即停），
    /// 不读全量、不排序、不去重——调用方（搜索）按 FTS 返回序取用。
    /// 任一日文件解码失败返回 nil（与 loadAllEntries 同款“不认半截盘”口径）。
    /// 注意：本函数不核对完整性标记，调用方须先确认存档完整。
    static func loadEntries(accountId: Int, byIds ids: Set<String>) -> [Entry]? {
        guard !ids.isEmpty else { return [] }
        guard let dir = accountDir(accountId: accountId) else { return nil }
        var found: [Entry] = []
        var remaining = ids
        for dayKey in dayKeys(in: dir).sorted().reversed() {
            guard let entries = loadDay(accountId: accountId, dayKey: dayKey) else { return nil }
            for entry in entries {
                guard let id = entry.id, remaining.contains(id) else { continue }
                found.append(entry)
                remaining.remove(id)
                if remaining.isEmpty { return found }
            }
        }
        return found
    }

    /// Receipt completion must not act on a display-only or backup copy.
    static func strictReceiptEntries(accountId: Int, matching ids: Set<String>) -> [Entry]? {
        guard let dir = accountDir(accountId: accountId) else { return nil }
        return strictReceiptEntries(in: dir, matching: ids, allowMissing: false)
    }

    /// Backup voice ownership cannot infer absence from a display projection,
    /// an interrupted directory swap, or a recoverable previous bucket.
    static func strictBackupVoiceOwners(accountId: Int, matching ids: Set<String>) -> [Entry]? {
        strictOwners(accountId: accountId, matching: ids, purgeDay: nil)
    }

    // Valid only inside one serialized diary write. Recovery copies cannot
    // be consumed as live rows or discarded as part of a peer purge.
    static func ownsPurgeRow(_ row: Entry, id: String, account: Int) -> Bool {
        // The display projection overwrites isMine in the shared bucket.
        // Local publication stamps -1 explicitly. A missing author is not -1.
        (account > 0 || account == localBucketAccountId) && row.id == id &&
            row.authorId == account && row.isMine == true && !row.isSample && !row.isPlaceholder
    }

    struct PurgeOwners {
        fileprivate let account: Int
        fileprivate let ids: Set<String>
        fileprivate let days: [(String, [Entry], Data)]
        let rows: [Entry]

        func unchanged() -> Bool {
            days.allSatisfy { day, _, digest in
                guard let url = BearyEntrySyncStore.dayFileURL(accountId: account, dayKey: day),
                      case .complete(_, let actual) = BearyEntrySyncStore.strictRepairDayRead(at: url)
                else { return false }
                return digest == actual
            }
        }

        func removeSyncable(_ targets: Set<String>, current: () -> Bool) -> Bool {
            guard current(), targets.isSubset(of: ids),
                  rows.allSatisfy({ row in
                      guard let id = row.id else { return false }
                      return !targets.contains(id) || (row.isSyncable &&
                          BearyEntrySyncStore.ownsPurgeRow(row, id: id, account: account))
                  }) else { return false }
            var changed = false
            for (day, original, digest) in days {
                let kept = original.filter { !targets.contains($0.id ?? "") }
                guard kept.count != original.count else { continue }
                guard current(), BearyEntrySyncStore.saveDay(
                    accountId: account, dayKey: day, entries: kept, admitsDay: { url in
                        guard let bytes = BearyEntrySyncStore.primaryDayBytes(at: url),
                              Data(SHA256.hash(data: bytes)) == digest else { return false }
                        return current()
                    }) else { return false }
                changed = true
            }
            return !changed || BearyEntrySyncStore.strictPurgeOwners(accountId: account, matching: targets)?.rows.isEmpty == true
        }
    }

    static func strictPurgeOwners(accountId: Int, matching ids: Set<String>) -> PurgeOwners? {
        var days: [(String, [Entry], Data)] = []
        guard let rows = strictOwners(accountId: accountId, matching: ids, purgeDay: { day, entries, digest in
            if entries.contains(where: { ids.contains($0.id ?? "") }) {
                days.append((day, entries, digest))
            }
        }) else { return nil }
        let all = days.flatMap { $0.1.compactMap { $0.id } }
        guard Set(all).count == all.count else { return nil }
        return PurgeOwners(account: accountId, ids: ids, days: days, rows: rows)
    }

    private static func strictOwners(accountId: Int, matching ids: Set<String>,
                                     purgeDay: ((String, [Entry], Data) -> Void)?) -> [Entry]? {
        // The local voice namespace is a sanitized stem and the filesystem
        // can be case insensitive. Read raw IDs rather than a deduplicated
        // projection so a different record cannot alias the requested stem.
        func stem(_ id: String) -> String { id.sanitizedFileStem(replacingWith: "-").precomposedStringWithCanonicalMapping.lowercased() }
        let stems = Set(ids.map(stem))
        guard purgeDay == nil || stems.count == ids.count else { return nil }
        func matchingStems(_ rows: [Entry], stems: Set<String>) -> [Entry]? {
            var matches: [Entry] = []
            for row in rows {
                guard let id = row.id, !id.isEmpty else { return nil }
                if stems.contains(stem(id)) {
                    guard ids.contains(id) else { return nil }
                    matches.append(row)
                }
            }
            return matches
        }
        guard let dir = accountDir(accountId: accountId),
              let previous = backupDir(accountId: accountId),
              let staging = stagingDir(accountId: accountId),
              let primary = strictReceiptEntries(in: dir, matching: nil, allowMissing: true, inspect: purgeDay),
              let rows = matchingStems(primary, stems: stems),
              let staged = strictReceiptEntries(in: staging, matching: nil, allowMissing: true),
              let stagedMatches = matchingStems(staged, stems: stems), stagedMatches.isEmpty else { return nil }
        let absent = ids.subtracting(rows.compactMap { $0.id })
        guard let recovery = strictReceiptEntries(in: previous, matching: nil, allowMissing: true),
              let recoveryMatches = matchingStems(recovery, stems: stems),
              purgeDay == nil || recoveryMatches.isEmpty,
              !recoveryMatches.contains(where: { $0.id.map { absent.contains($0) } == true }) else { return nil }
        return rows
    }

    /// People exposure uses only raw primary rows, preserving privacy and
    /// placeholder fields and duplicate evidence. Never fall back to a backup
    /// or the display-normalized archive. An unreadable day denies projection.
    static func strictPeopleProjectionEntries(accountId: Int, expectedPublication: Int) -> [Entry]? {
        guard BearyPeoplePublicationFence.shared.current() == expectedPublication,
              let dir = accountDir(accountId: accountId),
              let rows = strictReceiptEntries(in: dir, matching: nil, allowMissing: true),
              BearyPeoplePublicationFence.shared.current() == expectedPublication else { return nil }
        return rows
    }

    /// The deterministic id must not exist in either primary or backup. A
    /// missing directory is empty only on a conclusive no-such-file error;
    /// an unreadable day/directory is not proof of absence.
    static func localPublicationIdIsUnused(accountId: Int, entryId: String) -> Bool {
        guard !entryId.isEmpty,
              let dir = accountDir(accountId: accountId),
              let backup = backupDir(accountId: accountId),
              let current = strictReceiptEntries(in: dir, matching: [entryId], allowMissing: true),
              let previous = strictReceiptEntries(in: backup, matching: [entryId], allowMissing: true)
        else { return false }
        return current.isEmpty && previous.isEmpty
    }

    /// Sync ownership needs a physical primary, even for zero rows. A
    /// display projection may collapse two same-ID rows with opposite flags.
    static func strictSyncOwners(accountId: Int) -> [Entry]? {
        guard let marker = loadStrictLocalCompletionMarker(accountId: accountId),
              let dir = accountDir(accountId: accountId),
              let rows = strictReceiptEntries(in: dir, matching: nil, allowMissing: false),
              rows.count == marker.entryCount,
              rows.allSatisfy({ $0.id?.isEmpty == false }),
              Set(rows.compactMap { $0.id }).count == rows.count,
              let after = loadStrictLocalCompletionMarker(accountId: accountId),
              after.entryCount == marker.entryCount, after.syncedAtMs == marker.syncedAtMs
        else { return nil }
        return rows
    }

    // Quote permission index uses one exact primary census per publication.
    // Only IDs, flags, day keys and absent-source exclusions survive this read.
    struct QuoteSourceIndex {
        enum Permission: Equatable { case ordinary(day: String), locked, hidden }
        let permissions: [String: Permission]
        let unavailableIDs: Set<String>
        let absenceProven: Bool
        // Only explicitly owned, ordinary server-origin primary hosts may
        // justify an absent referenced ID leaving this device.
        let legacyReferenceByHost: [String: String]

        func permission(for id: String) -> Permission? {
            if unavailableIDs.contains(id) { return .hidden }
            if let permission = permissions[id] { return permission }
            return absenceProven ? nil : .hidden
        }
    }

    static func strictQuoteSourceIndex(accountId: Int, source: RowSnapshot) -> QuoteSourceIndex? {
        guard !Thread.isMainThread, source.current(),
              let rows = strictSyncOwners(accountId: accountId)
                ?? strictOrdinaryExportOwners(accountId: accountId, isCurrent: { source.current() }),
              let blocked = BearyTombstoneStore.strictPeopleBlockedIds(accountId: accountId),
              let trash = BearyTrashSyncStore.strictPeopleTrashIds(accountId: accountId,
                    expectedSequence: source.trash, expectedPublication: source.publication),
              let backup = backupDir(accountId: accountId),
              let staging = stagingDir(accountId: accountId) else { return nil }
        // A source absent from a complete primary may still be a recovery-only
        // or staged row. Such a source cannot revive a legacy embedded quote.
        let previous = strictReceiptEntries(in: backup, matching: nil, allowMissing: true)
        let staged = strictReceiptEntries(in: staging, matching: nil, allowMissing: true)
        guard source.current() else { return nil }
        var permissions: [String: QuoteSourceIndex.Permission] = [:]
        var legacyReferenceByHost: [String: String] = [:]
        let liveIDs = Set(rows.compactMap(\.id))
        var unavailable = blocked.union(trash)
        unavailable.formUnion((previous ?? []).compactMap(\.id).filter { !liveIDs.contains($0) })
        unavailable.formUnion((staged ?? []).compactMap(\.id))
        let absenceProven = previous != nil && staged != nil
            && (previous ?? []).allSatisfy { $0.id?.isEmpty == false }
            && (staged ?? []).allSatisfy { $0.id?.isEmpty == false }
        for row in rows {
            guard let id = row.id else { return nil }
            if row.isArchived || row.isSample || row.isPlaceholder || unavailable.contains(id) {
                permissions[id] = .hidden
            } else if row.isFaceLocked {
                let authorAllowed = row.authorId.map { $0 == -1 || ($0 > 0 && $0 == accountId) }
                    ?? (row.isMine == true)
                permissions[id] = !row.isDeviceOnly && row.isMine != false && authorAllowed
                    ? .locked : .hidden
            } else if let created = row.createdAt,
                      let day = BearyBeijingDay.dayKey(ofMs: created, tzName: row.tzName) {
                permissions[id] = .ordinary(day: day)
                if accountId > 0, row.authorId == accountId, row.isMine != false,
                   row.isContentVisible, !row.isDeviceOnly, !row.isLocalOrigin,
                   row.quote == nil, let quoteId = row.quoteId, !quoteId.isEmpty {
                    legacyReferenceByHost[id] = quoteId
                }
            } else {
                permissions[id] = .hidden
            }
        }
        return source.current() ? QuoteSourceIndex(permissions: permissions, unavailableIDs: unavailable,
                                                   absenceProven: absenceProven,
                                                   legacyReferenceByHost: legacyReferenceByHost) : nil
    }

    /// The ordinary quote body is read only from its admitted physical day,
    /// never from the loadDay display/backup recovery path.
    static func strictQuotePrimaryEntry(accountId: Int, id: String, day: String,
                                       source: RowSnapshot) -> Entry? {
        guard !Thread.isMainThread, source.current(), isDayKey(day),
              let url = dayFileURL(accountId: accountId, dayKey: day),
              case .complete(let rows, _) = strictRepairDayRead(at: url) else { return nil }
        let matches = rows.filter { $0.id == id }
        guard matches.count == 1, let row = matches.first,
              row.isContentVisible, !row.isSample, !row.isPlaceholder,
              let created = row.createdAt,
              BearyBeijingDay.dayKey(ofMs: created, tzName: row.tzName) == day,
              source.current() else { return nil }
        return row
    }

    // Ordinary export trusts local-bucket provenance, never a logical owner
    // stored in a legacy entry. The physical completion proof must be stable.
    static func strictOrdinaryExportOwners(accountId: Int, isCurrent: () -> Bool) -> [Entry]? {
        guard let dir = accountDir(accountId: accountId),
              let markerURL = completionMarkerURL(accountId: accountId) else { return nil }
        return strictOrdinaryExportOwners(in: dir, markerURL: markerURL, genuinelyEmpty: {
            BearyDiaryBookStore.completeExportEntries(accountId: accountId)?.isEmpty == true
        }, isCurrent: isCurrent)
    }

    // The injected directory also supports isolated native fixtures without
    // touching the app archive. Only a conclusively missing marker can use
    // the existing complete-export empty-archive evidence.
    static func strictOrdinaryExportOwners(in dir: URL, markerURL: URL,
                                          genuinelyEmpty: () -> Bool, isCurrent: () -> Bool) -> [Entry]? {
        guard isCurrent(), let stamp = BearyEditorPreparedFile.stamp(markerURL) else { return nil }
        if stamp == .absent {
            guard let rows = strictReceiptEntries(in: dir, matching: nil, allowMissing: true),
                  rows.isEmpty, genuinelyEmpty(), isCurrent(),
                  BearyEditorPreparedFile.stamp(markerURL) == .absent else { return nil }
            return []
        }
        guard let bytes = try? Data(contentsOf: markerURL),
              let marker = strictLocalCompletionMarker(from: bytes),
              BearyEditorPreparedFile.stamp(markerURL) == stamp,
              let rows = strictReceiptEntries(in: dir, matching: nil, allowMissing: false),
              rows.count == marker.entryCount,
              rows.allSatisfy({ $0.id?.isEmpty == false }),
              Set(rows.compactMap { $0.id }).count == rows.count,
              isCurrent(), let after = try? Data(contentsOf: markerURL),
              after == bytes, BearyEditorPreparedFile.stamp(markerURL) == stamp,
              isCurrent() else { return nil }
        return rows
    }

    private static func strictReceiptEntries(in dir: URL, matching ids: Set<String>?, allowMissing: Bool,
                                             inspect: ((String, [Entry], Data) -> Void)? = nil) -> [Entry]? {
        do {
            let attrs = try FileManager.default.attributesOfItem(atPath: dir.path)
            guard attrs[.type] as? FileAttributeType == .typeDirectory else { return nil }
        } catch let error as NSError where allowMissing && error.domain == NSCocoaErrorDomain
            && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
            return []
        } catch { return nil }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return nil }
        var matches: [Entry] = []
        for name in names where name.lowercased().hasSuffix(".json") && isDayKey(String(name.dropLast(5))) {
            guard name.hasSuffix(".json"),
                  case .complete(let entries, let digest) = strictRepairDayRead(at: dir.appendingPathComponent(name))
            else { return nil }
            inspect?(name.droppingJSONSuffix, entries, digest)
            if let ids {
                matches.append(contentsOf: entries.filter { $0.id.map { ids.contains($0) } == true })
            } else {
                matches.append(contentsOf: entries)
            }
        }
        return matches
    }

    // One read request spans seeding, cache I/O and the main-thread handoff.
    // The physical bucket is shared even across sign-out and sign-in.
    struct TimelineRead {
        struct Context: Equatable {
            let owner: BearyBookmarkProjection.Owner
            let load: UInt64
            let firstPage: Int
            let cache: UInt64
            let purge: Int
            let cloudClear: Int
            let rowOwner: UInt64
        }
        private let original: Context
        private let clear: BearyLocalClearDurableState.LocalMutationTicket

        init?(_ context: Context) {
            guard let ticket = BearyLocalClearDurableState.captureLocalMutation() else { return nil }
            original = context
            clear = ticket
        }

        func admits(_ current: Context) -> Bool {
            original == current && BearyLocalClearDurableState.acceptsLocalMutation(clear)
        }
    }

    /// One in-flight disk-to-timeline refresh; busy notifications coalesce
    /// into one trailing refresh. A retired owner/clear cannot release a
    /// newer request's token.
    struct TimelineSyncRefreshGate {
        private(set) var active: UUID?
        private(set) var pending = false
        private var mayResample = false
        private var idleRetry: UUID?
        private var idleRetryDelay: TimeInterval = 0.5

        /// Only one cheap settle probe, with capped backoff while the page is
        /// active. No archive work occurs until the caller observes idle UI.
        mutating func scheduleIdleRetry() -> (token: UUID, delay: TimeInterval)? {
            guard pending, active == nil, idleRetry == nil else { return nil }
            let token = UUID()
            idleRetry = token
            let delay = idleRetryDelay
            idleRetryDelay = min(delay * 2, 2)
            return (token, delay)
        }

        mutating func fireIdleRetry(_ token: UUID) -> Bool {
            guard idleRetry == token else { return false }
            idleRetry = nil
            return true
        }

        mutating func cancelIdleRetry() {
            idleRetry = nil
            idleRetryDelay = 0.5
        }

        mutating func noteSyncCompletion() { mayResample = true }

        mutating func request(blocked: Bool) -> UUID? {
            guard !blocked, active == nil else {
                pending = true
                return nil
            }
            pending = false
            cancelIdleRetry()
            let token = UUID()
            active = token
            return token
        }

        mutating func finish(_ token: UUID) -> Bool {
            guard active == token else { return false }
            active = nil
            return true
        }

        mutating func deferRefresh() { pending = true }

        /// At most one resample per actual sync notification, not a loop
        /// while an in-flight writer keeps changing the archive.
        mutating func deferUnstableReadOnce() {
            guard mayResample else { return }
            mayResample = false
            pending = true
        }

        mutating func retire() {
            active = nil
            pending = false
            mayResample = false
            cancelIdleRetry()
        }
    }

    /// Identity of a rendered diary occurrence; duplicates in pinned/day
    /// sections must not silently redirect the viewport to a different copy.
    struct TimelineSyncOccurrence {
        struct Section {
            let dayKey: String
            let ids: [String?]
        }
        let dayKey: String
        let ordinal: Int
        let count: Int
        let entryID: String

        static func capture(section: Int, row: Int, in sections: [Section]) -> Self? {
            guard sections.indices.contains(section), sections[section].ids.indices.contains(row),
                  let id = sections[section].ids[row], !id.isEmpty,
                  sections[section].ids.filter({ $0 == id }).count == 1 else { return nil }
            let day = sections[section].dayKey
            let ordinal = sections.prefix(section).filter { $0.dayKey == day }.count
            return Self(dayKey: day, ordinal: ordinal, count: sections.filter { $0.dayKey == day }.count,
                        entryID: id)
        }

        func resolve(in sections: [Section]) -> (section: Int, row: Int)? {
            let matches = sections.indices.filter { sections[$0].dayKey == dayKey }
            guard matches.count == count, matches.indices.contains(ordinal) else { return nil }
            let section = matches[ordinal]
            let rows = sections[section].ids.indices.filter { sections[section].ids[$0] == entryID }
            guard rows.count == 1, let row = rows.first else { return nil }
            return (section, row)
        }
    }

    // An absent completion marker says nothing about existing rows. Read only
    // complete primaries and keep their exact digests, including non-samples.
    private struct SampleInventory {
        var exists = false
        var ids = Set<String>()
        var days = [String: Data]()
        var marker: Data?
    }

    private static func sampleInventory(in directory: URL, force: Bool, backup: Bool = false,
                                        accepts: (Entry) -> Bool = { _ in true }) -> SampleInventory? {
        var result = SampleInventory()
        let names: [String]
        do {
            let attrs = try FileManager.default.attributesOfItem(atPath: directory.path)
            guard attrs[.type] as? FileAttributeType == .typeDirectory,
                  let listing = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return nil }
            names = listing
        } catch let error as NSError where error.domain == NSCocoaErrorDomain
            && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
            return result
        } catch { return nil }
        result.exists = true
        // ID maps and queued refetches share the directory but own no
        // diary rows. A live partial sync or unresolved recovery evidence
        // cannot establish a new local completion marker.
        let sidecars: Set<String> = ["lan_id_map.json", "webdav_id_map.json", publishRefetchFileName]
        for name in names {
            if sidecars.contains(name) { continue }
            guard !name.contains(".json."), !name.hasPrefix(completionMarkerName + ".") else { return nil }
            guard name.hasSuffix(".json") else { continue }
            let day = name.droppingJSONSuffix
            guard isDayKey(day),
                  case .complete(let entries, let digest) = strictRepairDayRead(at: directory.appendingPathComponent(name))
            else { return nil }
            for row in entries {
                guard let id = row.id, !id.isEmpty, !row.isPlaceholder, force || row.isSample,
                      let created = row.createdAt,
                      BearyBeijingDay.dayKey(ofMs: created, tzName: row.tzName) == day,
                      result.ids.insert(id).inserted, accepts(row) else { return nil }
            }
            result.days[day] = digest
        }
        if names.contains(completionMarkerName) {
            guard let bytes = primaryDayBytes(at: directory.appendingPathComponent(completionMarkerName)),
                  let marker = strictLocalCompletionMarker(from: bytes),
                  marker.entryCount <= result.ids.count,
                  marker.entryCount >= result.ids.subtracting(Entry.sampleEntryIds).count
            else { return nil }
            result.marker = bytes
        } else if !backup && !result.ids.isSubset(of: Entry.sampleEntryIds) {
            // A manual insert cannot certify an unmarked archive with real
            // rows. Empty/seed-only primaries may resume a partial first run.
            return nil
        }
        return result
    }

    // Insert one object into the original bare array or items envelope without
    // re-encoding any existing value. Verify the entire decoded day afterwards.
    private static func addingSample(_ sample: Entry, to bytes: Data?) -> Data? {
        guard var bytes else {
            guard let data = BearyStoreSchema.encodeArray([sample], encoder: BearyJSON.encoder),
                  let decoded = BearyStoreSchema.decodeArrayForCompleteExport(Entry.self, from: data, decoder: BearyJSON.decoder),
                  sameModels(decoded, [sample]) else { return nil }
            return data
        }
        guard var rows = BearyStoreSchema.decodeArrayForCompleteExport(Entry.self, from: bytes, decoder: BearyJSON.decoder),
              let start = bytes.firstIndex(of: UInt8(ascii: "[")),
              var encoded = try? BearyJSON.encoder.encode(sample) else { return nil }
        let index = rows.firstIndex {
            ($0.createdAt ?? 0, $0.id ?? "") < (sample.createdAt ?? 0, sample.id ?? "")
        } ?? rows.count
        var position = start + 1
        // Skip only top-level elements. Commas in nested arrays, objects and
        // escaped strings cannot select an insertion point.
        if index > 0 {
            var depth = 1, skipped = 0
            var quoted = false, escaped = false
            while position < bytes.endIndex {
                let byte = bytes[position]
                if escaped { escaped = false }
                else if quoted && byte == UInt8(ascii: "\\") { escaped = true }
                else if byte == UInt8(ascii: "\"") { quoted.toggle() }
                else if !quoted {
                    if byte == UInt8(ascii: "[") || byte == UInt8(ascii: "{") { depth += 1 }
                    if byte == UInt8(ascii: "]") || byte == UInt8(ascii: "}") { depth -= 1 }
                    if depth == 0 { break }
                    if depth == 1 && byte == UInt8(ascii: ",") {
                        skipped += 1
                        if skipped == index { position += 1; break }
                    }
                }
                position += 1
            }
        }
        if index < rows.count { encoded.append(UInt8(ascii: ",")) }
        else if index > 0 { encoded.insert(UInt8(ascii: ","), at: 0) }
        bytes.insert(contentsOf: encoded, at: position)
        rows.insert(sample, at: index)
        guard let decoded = BearyStoreSchema.decodeArrayForCompleteExport(Entry.self, from: bytes, decoder: BearyJSON.decoder),
              sameModels(decoded, rows) else { return nil }
        return bytes
    }

    // Clear starts on main and drains admitted mutations before sweeping.
    // Re-enter on main without yielding, using the request's original ticket.
    // The admission count, not a held lock, spans the defaults operation.
    static func finishSampleSeed(_ ticket: BearyLocalClearDurableState.LocalMutationTicket,
                                 defaults: UserDefaults = .standard, authorized: () -> Bool) -> Bool {
        guard Thread.isMainThread else { return false }
        return BearyLocalClearDurableState.withLocalMutation(ticket) {
            let key = sampleSeededKey
            guard authorized(), BearyLocalClearDurableState.acceptsLocalMutation(ticket) else { return false }
            defaults.set(true, forKey: key)
            return defaults.bool(forKey: key) && authorized() && BearyLocalClearDurableState.acceptsLocalMutation(ticket)
        } ?? false
    }

    static let sampleSeededKey = "beary.sampleDiaries.seeded"

    static func commitSamples(accountId: Int, samples: [Entry], force: Bool, source: RowSnapshot,
                              authorized: () -> Bool) -> Int? {
        var items = [TrashItem]()
        guard !Thread.isMainThread, force || accountId == localBucketAccountId, source.current(), authorized(),
              let directory = accountDir(accountId: accountId), let backup = backupDir(accountId: accountId),
              let records = BearyTombstoneStore.strictBackupVoiceTombstones(accountId: accountId),
              let trash = BearyTrashSyncStore.strictPeopleTrashIds(accountId: accountId,
                  expectedSequence: source.trash, expectedPublication: source.publication, rows: &items) else { return nil }
        let blocked = BearyTombstoneStore.strictPeopleBlockedIds(in: records).union(trash)
        return installSamples(in: directory, backup: backup, samples: samples, force: force,
            blocked: blocked, records: records, trash: items, source: source, fence: .shared,
            authorized: { authorized() && source.current(at: $0) },
            didInstall: {}, notify: {
                BearyBroadcast.post(name: .bearyLocalEntriesDidChange, object: nil, userInfo: ["accountId": accountId])
            })
    }

    // Explicitly configured DAV may initialize a proven empty local archive.
    // Reuse the existing physical create-only revision/completion publication.
    static func initializeDAVEmptyArchive(accountId: Int, source: RowSnapshot,
                                          authorized: () -> Bool) -> Bool {
        guard !Thread.isMainThread, source.current(), authorized() else { return false }
        if strictSyncOwners(accountId: accountId) != nil { return authorized() }
        guard accountId == localBucketAccountId,
              let directory = accountDir(accountId: accountId), let backup = backupDir(accountId: accountId),
              let marker = completionMarkerURL(accountId:accountId), SampleNode.read(marker) == .absent,
              SampleNode.read(backup) == .absent,
              let records = BearyTombstoneStore.strictBackupVoiceTombstones(accountId:accountId), records.isEmpty,
              let trash = BearyTrashSyncStore.completeExportItems(accountId:accountId), trash.isEmpty,
              let staging = stagingDir(accountId:accountId),SampleNode.read(staging) == .absent,
              let node = SampleNode.read(directory) else { return false }
        if node == .absent {
            guard BearyDiaryBookStore.completeExportEntries(accountId:accountId)?.isEmpty == true else { return false }
        } else {
            guard let pinned = SampleDirectory(directory,matching:node), pinned.current,
                  let names = try? FileManager.default.contentsOfDirectory(atPath:directory.path),
                  Set(names).isSubset(of:[revisionMarkerName]) else { return false }
            if names.isEmpty {
                guard BearyDiaryBookStore.completeExportEntries(accountId:accountId)?.isEmpty == true else { return false }
            } else {
                let revisionURL = directory.appendingPathComponent(revisionMarkerName)
                guard let bytes = primaryDayBytes(at:revisionURL), !BearyStoreSchema.isNewerThanSupported(bytes),
                      let record = decodePlain(ArchiveRevision.self,from:bytes),
                      record.revision >= 0,record.revision < Int.max,pinned.current,source.current(),authorized() else { return false }
            }
        }
        return installSamples(in:directory,backup:backup,samples:[],force:false,blocked:[],records:records,
            trash:trash,source:source,fence:.shared,authorized:{ authorized() && source.current(at:$0) },
            didInstall:{},notify:{ BearyBroadcast.post(name:.bearyLocalEntriesDidChange,object:nil,userInfo:["accountId":accountId]) },
            emptyOnly:true) != nil && strictSyncOwners(accountId:accountId)?.isEmpty == true && authorized()
    }

    private static func installSamples(in directory: URL, backup: URL, samples: [Entry], force: Bool,
                                       blocked: Set<String>, records: [String: BearyTombstoneStore.Kind], trash: [TrashItem],
                                       source: RowSnapshot, fence: BearyPeoplePublicationFence,
                                       authorized: (Int) -> Bool, didInstall: () -> Void, notify: () -> Void,
                                       beforeCreate: () -> Void = {}, beforeRevision: () -> Void = {}, emptyOnly: Bool = false) -> Int? {
        let ids: Set<String> = emptyOnly ? [] : Entry.sampleEntryIds
        let base = directory.deletingLastPathComponent()
        let originalParent = SampleNode.read(base)
        var publication = source.publication
        guard samples.count == ids.count, Set(samples.compactMap { $0.id }) == ids,
              samples.allSatisfy({ $0.authorId == localBucketAccountId && $0.isMine == true &&
                  $0.visibility == "private" && !$0.isPlaceholder && $0.createdAt != nil }),
              ids.isDisjoint(with: blocked), fence.current() == publication, authorized(publication),
              let initial = SampleNode.read(directory), let previousBackup = SampleNode.read(backup),
              initial != .absent || previousBackup == .absent else { return nil }
        let pinned = initial == .absent ? nil : SampleDirectory(directory, matching: initial)
        guard initial == .absent || pinned != nil,
              var live = sampleInventory(in: directory, force: force),
              live.exists == (initial != .absent),
              (!emptyOnly || (live.ids.isEmpty && live.days.isEmpty && previousBackup == .absent && records.isEmpty && trash.isEmpty)),
              live.ids.isDisjoint(with: blocked),
              records.allSatisfy({ $0.value != .restore || live.ids.contains($0.key) }) else { return nil }

        // A shared day, or a missing backup marker, cannot account for
        // another row. Check the pre-insert inventory, never our own writes.
        let original = live.ids
        let deleted = Dictionary(grouping: trash, by: { $0.id })
        func accountsFor(_ prior: Entry) -> Bool {
            guard let id = prior.id else { return false }
            if original.contains(id) { return true }
            guard !ids.contains(id), records[id] != .restore else { return false }
            if records[id] == .purge { return true }
            // A pending propagation intent or a trash ID alone isn't a
            // deletion receipt. Device-only deletes have no pending intent.
            guard let matches = deleted[id], matches.count == 1, let item = matches.first,
                  let when = item.deletedAt, when > 0, let snapshot = item.entrySnapshot,
                  !snapshot.isPlaceholder, snapshot.id == id, snapshot.createdAt == prior.createdAt,
                  snapshot.authorId == prior.authorId else { return false }
            // completeExportItems normalizes the display-only ownership
            // bit on snapshots. Compare the primary under the same rule.
            var normalized = prior
            normalized.isMine = true
            if sameModels([snapshot], [normalized]) { return true }
            guard let version = snapshot.updatedAt, let old = prior.updatedAt else { return false }
            return version > old && when >= version
        }
        guard let prior = sampleInventory(in: backup, force: true, backup: true, accepts: accountsFor),
              prior.exists == (previousBackup != .absent), live.exists || !prior.exists,
              fence.current() == publication, authorized(publication) else { return nil }

        func create(_ url: URL, parent: SampleDirectory, excluding other: URL?) -> SampleNode? {
            let checked = fence.beforeRowCheck
            guard authorized(publication) else { return nil }
            if other != nil { beforeCreate() }
            var result: (Int, SampleNode)?
            _ = BearyTombstoneStore.performIfPeopleExposureCurrent(source.tombstones) {
                result = fence.createSampleDirectory(url, parent: parent, backup: other,
                                                     publication: publication, checked: checked)
            }
            guard let result else { return nil }
            publication = result.0
            return result.1
        }

        var expected = initial
        if !live.exists {
            guard base.path == backup.deletingLastPathComponent().path,
                  var node = SampleNode.read(base), node == originalParent else { return nil }
            if node == .absent {
                // A clean install can lack Application Support, but never
                // manufacture its ancestors or accept an unrelated parent.
                let library = base.deletingLastPathComponent()
                guard base.path == BearyPaths.restoredStoreRoot?.path, library.path == BearyPaths.library?.path,
                      let root = SampleNode.read(library), let parent = SampleDirectory(library, matching: root),
                      let made = create(base, parent: parent, excluding: nil) else { return nil }
                node = made
            }
            guard let parent = SampleDirectory(base, matching: node),
                  let made = create(directory, parent: parent, excluding: backup) else { return nil }
            expected = made
        }
        guard let folder = pinned ?? SampleDirectory(directory, matching: expected), folder.current else { return nil }
        func current() -> Bool {
            folder.current && SampleNode.read(backup) == previousBackup &&
                fence.current() == publication && authorized(publication)
        }

        let revisionURL = directory.appendingPathComponent(revisionMarkerName)
        guard current(), let firstRevision = SampleNode.read(revisionURL) else { return nil }
        var revisionBytes = primaryDayBytes(at: revisionURL)
        var revisionNumber = 0
        if firstRevision != .absent {
            guard let bytes = revisionBytes, !BearyStoreSchema.isNewerThanSupported(bytes),
                  let record = decodePlain(ArchiveRevision.self, from: bytes),
                  record.revision >= 0, record.revision < Int.max else { return nil }
            revisionNumber = record.revision
        }
        guard SampleNode.read(revisionURL) == firstRevision else { return nil }
        var revisionNode = firstRevision

        func publish(_ data: Data, to url: URL, replacing old: Data?, revision: Bool = false) -> Bool {
            let staged = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: staged) }
            do { try data.writeAtomically(to: staged) } catch { return false }
            guard current(), let previous = SampleNode.read(url), (previous == .absent) == (old == nil),
                  !revision || previous == revisionNode,
                  primaryDayBytes(at: staged) == data, BearyStoreSchema.mayWrite(to: url),
                  old == nil || primaryDayBytes(at: url) == old else { return false }
            let target = SampleDestination(directory: folder, previous: previous, backup: backup,
                                           prior: previousBackup, revision: revisionURL, revisionNode: revisionNode)
            let checked = fence.beforeRowCheck
            guard authorized(publication) else { return false }
            if revision { beforeRevision() }
            var installed: Int?
            // No encoding, content reads, staging or callbacks under either lock.
            // Existing bumpRevision writers serialize on revisionLock too.
            // Keep the compared revision stable through day and marker CAS.
            revisionLock.lock()
            _ = BearyTombstoneStore.performIfPeopleExposureCurrent(source.tombstones) {
                installed = fence.installRow(staged: staged, primary: url, publication: publication,
                                             checked: checked, createOnly: old == nil, target: target)
            }
            revisionLock.unlock()
            guard let installed else { return false }
            publication = installed
            if !revision { didInstall() }
            return current() && primaryDayBytes(at: url) == data && current()
        }

        var revised = false
        func recordRevision() -> Bool {
            guard revisionNumber < Int.max - 1 else { return false }
            let next = max(revisionNumber + 1, Date.nowMs)
            guard let bytes = encodeObjectPlain(ArchiveRevision(revision: next)),
                  publish(bytes, to: revisionURL, replacing: revisionBytes, revision: true),
                  let stamp = SampleNode.read(revisionURL), stamp != .absent,
                  primaryDayBytes(at: revisionURL) == bytes, current() else { return false }
            revisionBytes = bytes
            revisionNode = stamp
            revisionNumber = next
            revised = true
            return true
        }

        func announce() -> Bool {
            func ready() -> Bool { current() && SampleNode.read(revisionURL) == revisionNode }
            guard ready() else { return false }
            fence.notifyInstalledRow()
            guard ready() else { return false }
            notify()
            return ready()
        }

        for input in samples {
            var sample = BearyClockClamp.entry(input)
            sample.placeholder = nil
            guard let id = sample.id, let created = sample.createdAt,
                  let day = BearyBeijingDay.dayKey(ofMs: created, tzName: sample.tzName), isDayKey(day) else { return nil }
            if live.ids.contains(id) { continue }
            let url = directory.appendingPathComponent(day + ".json")
            let old = primaryDayBytes(at: url)
            guard old.map({ Data(SHA256.hash(data: $0)) }) == live.days[day],
                  let data = addingSample(sample, to: old), publish(data, to: url, replacing: old),
                  recordRevision(), announce() else { return nil }
            live.ids.insert(id)
            live.days[day] = Data(SHA256.hash(data: data))
        }
        // A partial attempt keeps installed rows. A retry reads them as
        // existing and never rolls back a user's edit or another writer.
        guard let checkedBackup = sampleInventory(in: backup, force: true, backup: true, accepts: accountsFor),
              checkedBackup.exists == prior.exists, checkedBackup.days == prior.days, checkedBackup.marker == prior.marker,
              let actual = sampleInventory(in: directory, force: force),
              actual.ids == live.ids, actual.days == live.days, actual.marker == live.marker,
              ids.isSubset(of: actual.ids), fence.current() == publication, authorized(publication) else { return nil }
        let marker = directory.appendingPathComponent(completionMarkerName)
        var expectedMarker = actual.marker
        let needsMarker = actual.marker.flatMap({ strictLocalCompletionMarker(from: $0) })?.entryCount != actual.ids.count
        // A previous run may have installed its last row but failed to
        // publish a revision. Repair before certifying, even on a row-free retry.
        if !revised && (needsMarker || revisionBytes == nil) {
            guard recordRevision() else { return nil }
        }
        if needsMarker {
            let value = EntrySyncCompletion(accountId: localBucketAccountId, entryCount: actual.ids.count, syncedAtMs: Date.nowMs)
            guard let data = encodeObjectPlain(value), publish(data, to: marker, replacing: actual.marker) else { return nil }
            expectedMarker = data
        }
        if needsMarker || (revised && firstRevision == .absent) {
            guard announce() else { return nil }
        }
        guard current(), let revisionBytes, SampleNode.read(revisionURL) == revisionNode,
              primaryDayBytes(at: revisionURL) == revisionBytes,
              let proof = primaryDayBytes(at: marker), proof == expectedMarker,
              strictLocalCompletionMarker(from: proof)?.entryCount == actual.ids.count,
              fence.current() == publication, authorized(publication) else { return nil }
        return publication
    }

    #if DEBUG
    static func testSamples(in directory: URL, backup: URL, samples: [Entry], force: Bool,
                            blocked: Set<String>, records: [String: BearyTombstoneStore.Kind] = [:], trash: [TrashItem] = [],
                            source: RowSnapshot, fence: BearyPeoplePublicationFence,
                            authorized: (Int) -> Bool, didInstall: () -> Void, notify: () -> Void = {},
                            beforeCreate: () -> Void = {}, beforeRevision: () -> Void = {}, emptyOnly: Bool = false) -> Int? {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path
        guard [directory, backup].allSatisfy({ $0.resolvingSymlinksInPath().path.hasPrefix(root + "/") }),
              fence !== BearyPeoplePublicationFence.shared else { return nil }
        return installSamples(in: directory, backup: backup, samples: samples, force: force,
                              blocked: blocked.union(trash.map { $0.id }).union(BearyTombstoneStore.strictPeopleBlockedIds(in: records)),
                              records: records, trash: trash, source: source, fence: fence,
                              authorized: authorized, didInstall: didInstall, notify: notify,
                              beforeCreate: beforeCreate, beforeRevision: beforeRevision,emptyOnly:emptyOnly)
    }
    #endif


    /// 部分归档快照（离线搜索部分态）：逐日解码，只取可读日——活盘损坏时
    /// .bak 回落仍算可读，仍不可恢复的坏日跳过，不参与计数、不进索引。
    /// 与 loadAllEntries 的区别：不复用「总数对不上即整体 nil」的口径——
    /// 任一日不可恢复／总数对不上标记时，loadAllEntries 返回 nil，本函数
    /// 仍返回其余可读日的并集（与 loadAllEntries 同款排序去重）。
    /// nil 只在三种情形下返回：无标记／标记账号不符／无可读日——账号正确
    /// 且至少一日可读是部分态的前提；无标记时不认部分态（fail-closed，
    /// 调用方走服务端兜底）。标记总数为 0 且无日文件时同样返回 nil
    /// （无可读日），与“已同步、本地无日记”的完整空档区分——完整空档
    /// 走 loadAllEntries 的空数组路径，不进部分态。
    /// 判定口径与 readableDataSummary 同款（按日解码、损坏日不计），只
    /// 多两点：标记账号校验，以及 .bak 可恢复的日算可读（与 loadAllEntries
    /// 经 loadDay 的回落口径一致；readableDataSummary 只读活盘，供
    /// markDiaryPartial 的状态计数用，不复用）。
    /// 同步读盘，调用方须在后台队列调。
    /// requireCompletionMarker=false 只供只读投影（搜索/修复重建）显式
    /// opt-in：标记缺失/账号不符时仍读本账号目录的可读日（目录本身按
    /// accountId 分，不串号），调用方必须按部分归档呈现、不得据此写
    /// 标记或当全量用。默认 true，存量调用方语义不变。
    static func loadReadableEntries(accountId: Int, requireCompletionMarker: Bool = true) -> [Entry]? {
        if requireCompletionMarker {
            guard loadCompletion(accountId: accountId) != nil else { return nil }
        }
        guard let dir = accountDir(accountId: accountId) else { return nil }
        var merged: [Entry] = []
        var anyReadable = false
        for dayKey in dayKeys(in: dir) {
            guard let entries = loadDay(accountId: accountId, dayKey: dayKey) else { continue }
            anyReadable = true
            merged.append(contentsOf: entries)
        }
        guard anyReadable else { return nil }
        merged.sort { (a, b) in
            if a.createdAt != b.createdAt { return (a.createdAt ?? 0) > (b.createdAt ?? 0) }
            return (a.id ?? "") > (b.id ?? "")
        }
        // 同 id 多份（改日期后同步收尾前旧日副本可能暂留）取
        // updatedAt 新者，不按 createdAt 序取首份——挪到更早
        // 日期时旧副本 createdAt 更大，按序取首会把旧日期读回来。
        var newestById: [String: Entry] = [:]
        for entry in merged {
            guard let id = entry.id, !id.isEmpty else { continue }
            if let existing = newestById[id],
               (existing.updatedAt ?? 0) >= (entry.updatedAt ?? 0) { continue }
            newestById[id] = entry
        }
        var seenIds = Set<String>()
        let deduped = merged.filter { entry in
            guard let id = entry.id, !id.isEmpty else { return true }
            guard !seenIds.contains(id),
                  newestById[id]?.updatedAt == entry.updatedAt,
                  newestById[id]?.createdAt == entry.createdAt else { return false }
            seenIds.insert(id)
            return true
        }
        return deduped
    }

    /// 按 id 取回日记（部分态）：只读命中 id 所在的日文件（最新日优先、找齐即停），
    /// 不读全量、不排序、不去重——调用方（搜索）按 FTS 返回序取用。
    /// 与 loadEntries 的区别：不可恢复的坏日跳过不判 nil（loadEntries 任一日
    /// 坏即整体 nil）；无可读日时返回空数组（调用方按无命中处理）。
    /// 注意：本函数不核对完整性标记，调用方须先确认是部分态（索引即按
    /// loadReadableEntries 的可读日快照所建，坏日里的 id 本就不在索引里）。
    static func loadReadableEntries(accountId: Int, byIds ids: Set<String>) -> [Entry]? {
        guard !ids.isEmpty else { return [] }
        guard let dir = accountDir(accountId: accountId) else { return nil }
        var found: [Entry] = []
        var remaining = ids
        for dayKey in dayKeys(in: dir).sorted().reversed() {
            guard let entries = loadDay(accountId: accountId, dayKey: dayKey) else { continue }
            for entry in entries {
                guard let id = entry.id, remaining.contains(id) else { continue }
                found.append(entry)
                remaining.remove(id)
                if remaining.isEmpty { return found }
            }
        }
        return found
    }

    /// 最近可见篇（引用选择页专用）：日文件按日倒序读，凑够 limit 篇
    /// 可见（滤暗格/上锁/排除 id）后再多读 2 天（篇时区不同日界可差
    /// 一天多，防漏掉旧日文件里 createdAt 更新的篇）即停，不再全量
    /// 解码全部日文件。坏日跳过；无本地存档回空数组（调用方空态）。
    /// 同步读盘，调用方须在后台队列调。
    static func loadRecentVisibleEntries(accountId: Int, limit: Int, excludingId: String? = nil) -> [Entry] {
        guard limit > 0, let dir = accountDir(accountId: accountId) else { return [] }
        var collected: [Entry] = []
        var seenIds = Set<String>()
        var extraDays = 0
        for dayKey in dayKeys(in: dir).sorted().reversed() {
            if collected.count >= limit {
                extraDays += 1
                if extraDays > 2 { break }
            }
            guard let entries = loadDay(accountId: accountId, dayKey: dayKey) else { continue }
            for entry in entries where entry.isContentVisible {
                if let excludingId, entry.id == excludingId { continue }
                // 去重纳入计数：重复篇不占 limit 名额，防凑够后去重不足。
                if let id = entry.id, !seenIds.insert(id).inserted { continue }
                collected.append(entry)
            }
        }
        collected.sort { (a, b) in
            if a.createdAt != b.createdAt { return (a.createdAt ?? 0) > (b.createdAt ?? 0) }
            return (a.id ?? "") > (b.id ?? "")
        }
        return Array(collected.prefix(limit))
    }

    /// 本地存档是否有「文件在、却读不出来」的证据（暗格/收藏失败态判定）：
    /// 完整性标记文件或任一日文件存在，但标记解码失败/账号不符、标记篇数
    /// 大于 0 却无日文件、或任一日活盘与 .bak 都解码失败，均为读盘失败；
    /// 目录/标记/日文件全不存在是真空（从未同步），不算失败。
    /// 同步读盘，调用方须在后台队列调。
    static func hasUnreadableLocalArchive(accountId: Int, includeMissingMarker: Bool = false) -> Bool {
        guard let dir = accountDir(accountId: accountId) else { return true }
        let keys = dayKeys(in: dir)
        let markerExists = completionMarkerURL(accountId: accountId)
            .map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        if markerExists == false && keys.isEmpty { return false }
        if markerExists {
            guard let marker = loadCompletion(accountId: accountId) else { return true }
            if marker.entryCount > 0 && keys.isEmpty { return true }
        }
        for dayKey in keys {
            if loadDay(accountId: accountId, dayKey: dayKey) == nil { return true }
        }
        // 日文件都在且可读、唯独标记缺失：完整性无法确认、读侧不认这份
        // 存档（loadAllEntries/loadReadableEntries 双 nil），同样是读不出来；
        // 按 id 取篇不看标记（收藏页），该情形不算失败，由调用方决定。
        return includeMissingMarker && markerExists == false
    }

    /// 「修复数据」第一步的结果（设置页存储与数据组，2026-12-12 Li 定）：
    /// repairedEntryCount = 从 .bak 恢复回活盘的篇数；
    /// unrecoverableDayCount = 活盘与 .bak 都读不出的天数（文件原样保留，
    /// 不删——同步回来还能覆盖，删了就真丢了）；
    /// markerHealed = 完整性标记计数与活盘实际篇数对齐过；
    /// archiveIncomplete = 标记缺失/账号不符且本机无权补写（登录账号的
    /// 标记只认整批同步收尾，本地补写会把半截盘误认完整），等同步恢复。
    struct LocalArchiveRepairResult {
        var repairedEntryCount = 0
        var unrecoverableDayCount = 0
        var markerHealed = false
        var archiveIncomplete = false
        // The strict scan had no readable day or primary completion evidence. This
        // is not a verified empty index and cannot authorize clearing one.
        var noVerifiableIndexSource = false
    }

    /// Repair evidence is deliberately stricter than the display loader:
    /// read-only, no quarantine, no cache/backup normalization and no partial
    /// success. Existing bytes that cannot be fully decoded are not absence.
    enum RepairDayRead {
        case missing
        case complete([Entry], digest: Data)
        case unknown
    }

    static func strictRepairDayRead(at url: URL) -> RepairDayRead {
        do {
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            guard attrs[.type] as? FileAttributeType == .typeRegular else { return .unknown }
            guard let bytes = try? Data(contentsOf: url) else { return .unknown }
            guard let entries = BearyStoreSchema.decodeArrayForCompleteExport(
                Entry.self, from: bytes, decoder: BearyJSON.decoder) else { return .unknown }
            return .complete(entries, digest: Data(SHA256.hash(data: bytes)))
        } catch let error as NSError where error.domain == NSCocoaErrorDomain
            && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
            // Only the stat can throw this branch; a subsequent read
            // failure above is unknown rather than absence.
            return .missing
        } catch {
            return .unknown
        }
    }

    /// This uses the canonical exact-byte physical writer, but creates only
    /// a previously absent destination. A sibling staging inode is complete
    /// before the no-replace hard link; a new primary is never overwritten.
    /// No ordinary saveDay merge/quarantine or interim completion healing.
    static func writeVerifiedMissingRepairDayFile(entries: [Entry], to url: URL,
                                                  mayPublish: () -> Bool = { true }) -> DayWriteReceipt? {
        guard mayPublish(), case .missing = strictRepairDayRead(at: url) else { return nil }
        return writeVerifiedDayFile(entries: entries, to: url, write: { data, destination in
            guard mayPublish() else { throw CocoaError(.fileWriteUnknown) }
            let temporary = destination.deletingLastPathComponent()
                .appendingPathComponent(".repair-\(UUID().uuidString).tmp")
            defer { try? FileManager.default.removeItem(at: temporary) }
            try data.writeAtomically(to: temporary)
            guard mayPublish() else { throw CocoaError(.fileWriteUnknown) }
            try FileManager.default.linkItem(at: temporary, to: destination)
        })
    }

    static func repairLocalArchive(accountId: Int, shouldContinue: () -> Bool,
                                   mayPublish: () -> Bool) -> LocalArchiveRepairResult {
        var result = LocalArchiveRepairResult()
        // Missing directories can represent a fresh empty archive; all
        // other enumeration failures are unknown, never a healthy empty set.
        func repairDayKeys(_ directory: URL?) -> [String]? {
            guard let directory else { return nil }
            do {
                let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
                guard attributes[.type] as? FileAttributeType == .typeDirectory else { return nil }
                guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return nil }
                return names.filter { $0.hasSuffix(".json") }
                    .map { $0.droppingJSONSuffix }
                    .filter { isDayKey($0) }
            } catch let error as NSError where error.domain == NSCocoaErrorDomain
                && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
                return []
            } catch { return nil }
        }
        guard shouldContinue(),
              let liveDir = accountDir(accountId: accountId),
              let backup = backupDir(accountId: accountId),
              let liveKeys = repairDayKeys(liveDir),
              let backupKeys = repairDayKeys(backup) else {
            result.archiveIncomplete = true
            return result
        }
        let keys = Set(liveKeys).union(backupKeys)
        var backupReceipts: [String: Data] = [:]
        // Preflight *all* days before the first write. A partially damaged
        // live day might contain newer unique rows; never overwrite it with
        // an old backup or allow another day's restore to heal its marker.
        for dayKey in keys.sorted() {
            guard shouldContinue() else { result.archiveIncomplete = true; return result }
            let name = dayKey + ".json"
            switch strictRepairDayRead(at: liveDir.appendingPathComponent(name)) {
            case .complete:
                continue
            case .unknown:
                result.unrecoverableDayCount += 1
            case .missing:
                // A name just observed in liveKeys then vanished is a race,
                // not authority to resurrect a backup.
                guard !liveKeys.contains(dayKey),
                      case .complete(_, let digest) = strictRepairDayRead(at: backup.appendingPathComponent(name)) else {
                    result.unrecoverableDayCount += 1
                    continue
                }
                backupReceipts[dayKey] = digest
            }
        }
        guard result.unrecoverableDayCount == 0, shouldContinue(),
              let markerURL = completionMarkerURL(accountId: accountId) else {
            result.archiveIncomplete = true
            return result
        }
        // A malformed/unsupported marker is not a missing marker.
        func markerEvidence(at url: URL) -> (marker: EntrySyncCompletion?, digest: Data?)? {
            do {
                let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
                guard attrs[.type] as? FileAttributeType == .typeRegular else { return nil }
            } catch let error as NSError where error.domain == NSCocoaErrorDomain
                && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
                return (nil, nil)
            } catch { return nil }
            guard let bytes = try? Data(contentsOf: url),
                  let marker = strictLocalCompletionMarker(from: bytes) else { return nil }
            return (marker, Data(SHA256.hash(data: bytes)))
        }
        guard let originalMarker = markerEvidence(at: markerURL) else {
            result.archiveIncomplete = true
            return result
        }
        var expectedMinimum = originalMarker.marker?.entryCount ?? 0
        if originalMarker.marker == nil {
            // When the primary is absent, the backup's known nonempty
            // marker remains evidence against declaring an empty archive.
            guard let backupMarker = markerEvidence(at: backup.appendingPathComponent(completionMarkerName)) else {
                result.archiveIncomplete = true
                return result
            }
            expectedMinimum = backupMarker.marker?.entryCount ?? 0
        }
        // Restore only proved-missing primary files from the exact readable
        // backup. Do not move the backup directory or write a partial marker.
        for dayKey in backupReceipts.keys.sorted() {
            guard shouldContinue(),
                  let expected = backupReceipts[dayKey],
                  case .complete(let restored, let actual) = strictRepairDayRead(at: backup.appendingPathComponent(dayKey + ".json")),
                  actual == expected,
                  case .missing = strictRepairDayRead(at: liveDir.appendingPathComponent(dayKey + ".json")),
                  shouldContinue() else {
                result.archiveIncomplete = true
                return result
            }
            let saved = BearyPeoplePublicationFence.shared.withPublicationIfIdle { () -> Bool in
                guard mayPublish(),
                      writeVerifiedMissingRepairDayFile(entries: restored,
                        to: liveDir.appendingPathComponent(dayKey + ".json"),
                        mayPublish: mayPublish) != nil,
                      mayPublish() else { return false }
                bumpRevision(accountId: accountId)
                return true
            }
            guard saved == true, shouldContinue() else {
                result.archiveIncomplete = true
                result.unrecoverableDayCount += 1
                return result
            }
            result.repairedEntryCount += restored.count
        }
        guard shouldContinue(), let finalKeys = repairDayKeys(liveDir), Set(finalKeys) == keys else {
            result.archiveIncomplete = true
            return result
        }
        var seenIds = Set<String>()
        var total = 0
        for dayKey in finalKeys {
            guard shouldContinue(),
                  case .complete(let entries, _) = strictRepairDayRead(at: liveDir.appendingPathComponent(dayKey + ".json")) else {
                result.archiveIncomplete = true
                return result
            }
            for entry in entries {
                // Match loadAllEntries: only nonempty IDs identify the
                // same diary. Empty and absent legacy IDs each count.
                if let id = entry.id, !id.isEmpty {
                    if seenIds.contains(id) { continue }
                    seenIds.insert(id)
                }
                total += 1
            }
        }
        // Never heal away evidence of missing data, or overwrite a marker
        // that changed after the repair started.
        guard shouldContinue(), total >= expectedMinimum,
              let currentMarker = markerEvidence(at: markerURL),
              currentMarker.digest == originalMarker.digest else {
            result.archiveIncomplete = true
            return result
        }
        if originalMarker.marker?.entryCount != total
            && (originalMarker.marker != nil || total > 0 || !keys.isEmpty) {
            let written = BearyPeoplePublicationFence.shared.withPublicationIfIdle { () -> Bool in
                // Another publication may have completed after the outside
                // check but before admission. Re-read the exact marker
                // within the admitted phase before replacing it.
                guard mayPublish(), let admittedMarker = markerEvidence(at: markerURL),
                      admittedMarker.digest == originalMarker.digest,
                      mayPublish() else { return false }
                return writeCompletion(accountId: accountId, entryCount: total)
            }
            result.markerHealed = written == true && shouldContinue()
                && loadStrictLocalCompletionMarker(accountId: accountId)?.entryCount == total
            result.archiveIncomplete = !result.markerHealed
        }
        if !shouldContinue() { result.archiveIncomplete = true }
        result.noVerifiableIndexSource = !result.archiveIncomplete
            && originalMarker.marker == nil && keys.isEmpty
        return result
    }

    /// Metadata read back for a local edit with no recording item or new
    /// removal action. This is not a sync tombstone or a cleanup permission.
    struct LocalVoicePreservation {
        let entryId: String
        let sourceDay: String
        let key: String?
        let duration: Int?
        let fileExtension: String?

        init?(entry: Entry) {
            guard let id = entry.id, !id.isEmpty, let created = entry.createdAt,
                  let day = BearyBeijingDay.dayKey(ofMs: created, tzName: entry.tzName) else { return nil }
            entryId = id
            sourceDay = day
            key = entry.voiceKey
            duration = entry.voiceDuration
            fileExtension = entry.voiceFileExtension
        }

        func matches(_ entry: Entry) -> Bool {
            entry.id == entryId && entry.voiceKey == key
                && entry.voiceDuration == duration && entry.voiceFileExtension == fileExtension
        }

        func applying(to entry: Entry) -> Entry {
            var result = entry
            result.voiceKey = key
            result.voiceDuration = duration
            result.voiceFileExtension = fileExtension
            return result
        }
    }

    /// An unreadable primary or duplicate ID cannot supply a recording proof.
    private static func primaryVoiceRows(accountId: Int, dayKey: String, entryId: String) -> [Entry]? {
        guard let url = dayFileURL(accountId: accountId, dayKey: dayKey),
              let bytes = primaryDayBytes(at: url),
              let rows = BearyStoreSchema.decodeArrayForCompleteExport(
                Entry.self, from: bytes, decoder: BearyJSON.decoder) else { return nil }
        return rows.filter { $0.id == entryId }
    }

    /// Same-day local editor's prepared sidecar owns exact replacement.
    /// This is not mutation admission: original editor clear ticket required.
    /// Every ordinary/remote caller retains the existing stem sweep.
    struct EditorVoiceReplacement {
        let entryId: String
        let dayKey: String
        let voiceHash: String

        func matches(_ entry: Entry, dayKey: String) -> Bool {
            self.dayKey == dayKey && entry.id == entryId
                && entry.voiceKey?.lowercased() == voiceHash.lowercased()
        }
    }

    /// 写某日落盘（单日写透：时间线日拉取/预取成功、发布/编辑 upsert 均走这里）。
    /// 返回写盘是否成功：任一步失败或回读校验不过均为 false。
    @discardableResult
    static func saveDay(accountId: Int, dayKey: String, entries: [Entry], localVoicePreservation: LocalVoicePreservation? = nil,
                        admitsDay: (URL) -> Bool = { _ in true },
                        admitsEditBeforePublication: () -> Bool = { true },
                        primaryWriteAttempt: (() -> Void)? = nil,
                        primaryVerifiedRows: (([Entry]) -> Void)? = nil,
                        primaryPreparedRows: (([Entry]) -> Bool)? = nil,
                        editorVoiceReplacement: EditorVoiceReplacement? = nil,
                        inboxDay: MCPInboxDay? = nil, resumedMoveID: String? = nil) -> Bool {
        guard let targetURL = dayFileURL(accountId: accountId, dayKey: dayKey) else { return false }
        // D23：该日文件是高版本写的只读不写（未知字段不剥、不覆盖）。
        guard BearyStoreSchema.mayWrite(to: targetURL) else { return false }
        let oldEntries = inboxDay != nil ? inboxDay?.displayedRows : loadDay(accountId: accountId, dayKey: dayKey)
        if let localVoicePreservation {
            guard dayKey == localVoicePreservation.sourceDay,
                  let matches = primaryVoiceRows(accountId: accountId, dayKey: dayKey,
                    entryId: localVoicePreservation.entryId), matches.count == 1,
                  localVoicePreservation.matches(matches[0]) else { return false }
        }
        let oldCount = oldEntries?.count ?? 0
        // 只留本机是纯本地标记（服务端没有这列）：入盘版 deviceOnly 为 nil
        // 即“调用方没带这个标记”，沿用旧盘同篇的值；显式 true/false 才覆盖。
        // 否则一次服务端同步就会把标记洗掉、这篇下次又被同步出去。
        // 本方法是全部日文件写盘的收口（mergeDayPage／upsertEntry／
        // commitFullSync 都走这里），一处守住即全覆盖。
        // 写前按 id 去重（2026-12-13 同类审计）：重复落盘后 upsert 只替
        // 第一份、第二份永远留在盘上，finalize 篇数校验恒失败。首个为准，
        // 无 id/空 id 保留；计数 delta 按去重后篇数算（见下方）。
        var seenResolvedIds: Set<String> = []
        var resolved = entries.filter { entry in
            guard let entryId = entry.id, !entryId.isEmpty else { return true }
            if seenResolvedIds.contains(entryId) { return false }
            seenResolvedIds.insert(entryId)
            return true
        }
        // Song synchronization is a transport envelope, never a second
        // durable copy in a day file. Only the exact sync receipt installs it.
        for index in resolved.indices { resolved[index].songMetadata = nil }
        var voiceFilesToDelete: [String] = []
        if let old = oldEntries {
            var oldById: [String: Entry] = [:]
            for entry in old { if let id = entry.id { oldById[id] = entry } }
            // .bak 同日版（142 补漏，见下方叠加处）：只在有入盘篇
            // 缺哈希图时才读，读不到按无 .bak 处理。
            var backupEntryById: [String: Entry] = [:]
            if resolved.contains(where: { !(($0.images ?? []).contains(where: { isContentHashMediaKey($0) })) }),
               let backupEntries = loadDayFile(dayKey: dayKey, directory: backupDir(accountId: accountId)) {
                for entry in backupEntries { if let id = entry.id { backupEntryById[id] = entry } }
            }
            for index in resolved.indices {
                guard let id = resolved[index].id, let old = oldById[id] else { continue }
                // 只留本机篇整篇以本地为准：远端已有副本在删除传播完成前
                // 还会被拉回来（对端甚至可能刚改过），入盘版只要没带显式
                // deviceOnly=true（本地编辑／隐私页的副本都带），就整篇
                // 沿用旧盘——只保标记与媒体字段不够，正文／标题会被远端
                // 版盖回去，「只留在这台手机」名存实亡。
                if old.isDeviceOnly, resolved[index].deviceOnly != true {
                    resolved[index] = old
                    continue
                }
                if resolved[index].deviceOnly == nil {
                    resolved[index].deviceOnly = old.deviceOnly
                }
                // 本地独有标记同款：入盘版 localOrigin 为 nil 即
                // “调用方没带这个标记”，沿用旧盘同篇的值；显式
                // true／false 才覆盖（服务端拉回路径显式写 false
                // 清除，见 mergeDayPage）。否则一次本地编辑回写
                // 就会把标记洗掉、这篇下轮收尾被当已删清掉。
                if resolved[index].localOrigin == nil {
                    resolved[index].localOrigin = old.localOrigin
                }
                // MCP 止血基线同款保值：入盘版没带基线（服务端回包／
                // 同步拉回恒 nil）时沿用旧盘，显式带值才覆盖——否则
                // 一次整日替换就把分叉判定依据洗掉、本地版恒胜或恒输。
                if resolved[index].serverBaselineFingerprint == nil {
                    resolved[index].serverBaselineFingerprint = old.serverBaselineFingerprint
                }
                // 媒体哈希引用保值（140 照片全加载失败止血）：旧盘已是
                // 本地哈希版、入盘版还带着服务端旧 key（服务端副本可能
                // 已被历史迁移删掉）时，媒体字段以旧盘为准，不被盖回
                // 旧 key。入盘版严格更新（真编辑／对端新版）才放行，
                // 口径见 overlayingLocalHashMedia。本方法是全部日文件
                // 写盘的收口，一处守住即全覆盖（mergeDayPage 的 LWW
                // 是第一道，这里是其余写盘路的第二道）。
                resolved[index] = overlayingLocalHashMedia(resolved[index], local: old)
                // 142 旧图仍全失败同类补漏：活盘旧版已被剥空/旧 key
                // 盖回时，上面拿活盘比叠不出哈希版——.bak 里若还留着
                // 同篇哈希版，再拿 .bak 叠一次（口径同 overlay 守卫，
                // 真新版严格更新仍不叠）。只在入盘版仍无哈希图时读
                // .bak 这一日，正常写盘不增读盘。
                if !(resolved[index].images ?? []).contains(where: { isContentHashMediaKey($0) }),
                   let backupEntry = backupEntryById[id] {
                    resolved[index] = overlayingLocalHashMedia(resolved[index], local: backupEntry)
                }
            }
            // 上锁是纯本地＋同步标记（服务端没有这列）：入盘版 faceLocked 为 nil
            // 即“调用方没带这个标记”，沿用旧盘同篇的值；显式 0/1 才覆盖。
            // 否则一次服务端同步就会把锁洗掉、上锁的日记又能直接点开。
            for index in resolved.indices {
                if let id = resolved[index].id, resolved[index].faceLocked == nil {
                    resolved[index].faceLocked = oldById[id]?.faceLocked
                    resolved[index].faceLockedAt = oldById[id]?.faceLockedAt
                }
            }
            // 语音转录是本地独立字段（服务端暂无此列）：入盘版
            // transcriptText 为 nil 即“调用方没带”，沿用旧盘同篇的值；
            // 显式非 nil 才覆盖。否则一次服务端同步就把转录洗掉、
            // 本地搜索也跟着搜不到。
            for index in resolved.indices {
                if let id = resolved[index].id, resolved[index].transcriptText == nil {
                    resolved[index].transcriptText = oldById[id]?.transcriptText
                }
            }
            // 置顶／小熊回应保值（摆设审计第 3 条）：入盘版为 nil
            // 即“调用方没带”（旧版对端／服务端回包），沿用旧盘；
            // 显式 0／空列表才覆盖（取消置顶／取消回应靠显式值
            // 传播）。否则旧版设备整篇推回就把置顶与回应洗掉。
            for index in resolved.indices {
                guard let id = resolved[index].id, let old = oldById[id] else { continue }
                if resolved[index].pinned == nil {
                    resolved[index].pinned = old.pinned
                    resolved[index].pinnedAt = old.pinnedAt
                } else if resolved[index].pinned == 0 {
                    // 显式取消置顶原子清时刻，不残留旧 pinnedAt。
                    resolved[index].pinnedAt = nil
                }
                if resolved[index].emotes == nil {
                    resolved[index].emotes = old.emotes
                }
            }
            // 语音哈希引用保值＋删除传播（本地化批4支16）：入盘版
            // voiceKey 为 nil 且不比旧盘严格更新（服务端回包／旧
            // 路条目没带本字段）时沿用旧盘，不洗掉引用；严格更新
            // 的入盘版 voiceKey 为 nil 即对端已移除语音，记下待删
            // 本地语音文件（写盘成功后删，见下方）。换了新
            // voiceKey 同样删旧 entryId 文件，播放按新哈希物化。
            for index in resolved.indices {
                if let localVoicePreservation, resolved[index].id == localVoicePreservation.entryId {
                    resolved[index] = localVoicePreservation.applying(to: resolved[index])
                    continue
                }
                guard let id = resolved[index].id, let old = oldById[id],
                      old.voiceKey != nil else { continue }
                let incomingMs = resolved[index].updatedAt ?? resolved[index].createdAt ?? 0
                let oldMs = old.updatedAt ?? old.createdAt ?? 0
                if resolved[index].voiceKey == nil, incomingMs <= oldMs {
                    resolved[index].voiceKey = old.voiceKey
                    resolved[index].voiceDuration = old.voiceDuration
                    resolved[index].voiceFileExtension = old.voiceFileExtension
                } else if resolved[index].voiceKey != old.voiceKey, incomingMs > oldMs {
                    if editorVoiceReplacement?.matches(resolved[index], dayKey: dayKey) != true {
                        voiceFilesToDelete.append(id)
                    }
                }
            }
        }
        if let localVoicePreservation {
            let matches = resolved.filter { $0.id == localVoicePreservation.entryId }
            guard matches.count == 1, localVoicePreservation.matches(matches[0]) else { return false }
        }
        // Ordinary callers retain their existing full publication path. MCP
        // uses the same fence's exact file CAS, after the same model resolution.
        let resumedDay = resumedMoveID.flatMap { _ in
            accountDir(accountId: accountId).flatMap { MoveDay($0, dayKey) }
        }
        guard admitsEditBeforePublication(), resumedMoveID == nil || resumedDay != nil else { return false }
        if let primaryPreparedRows {
            guard primaryPreparedRows(resolved), admitsEditBeforePublication() else { return false }
        }
        if inboxDay == nil { BearyPeoplePublicationFence.shared.begin() }
        defer { if inboxDay == nil { BearyPeoplePublicationFence.shared.end() } }
        if let inboxDay {
            guard inboxDay.url == targetURL, inboxDay.install(resolved) else { return false }
        } else if let id = resumedMoveID {
            // A retry may include a new text or media edit. Preserve every
            // other raw JSON element when replacing the destination row.
            guard let day = resumedDay, day.url == targetURL,
                  let replacement = resolved.first(where: { $0.id == id }),
                  let data = day.editing(id, replacement: replacement),
                  admitsDay(targetURL), day.unchanged else { return false }
            primaryWriteAttempt?()
            do { try data.writeAtomically(to: targetURL) } catch { return false }
            guard primaryDayBytes(at: targetURL) == data else { return false }
        } else {
            // The receipt proves the exact resolved primary bytes, not a cached
            // or backup projection with the same IDs.
            guard saveDayToDirectory(dayKey: dayKey, entries: resolved,
                                     directory: accountDir(accountId: accountId),
                                     admitsDay: admitsDay, willWrite: primaryWriteAttempt) != nil else { return false }
        }
        primaryVerifiedRows?(resolved)
        // 完整性标记计数随该日新旧篇数差维护（无标记时不建标记）。
        // 例外：游客/本地桶没有同步轮次来写标记，无标记时读侧
        // （loadAllEntries/loadReadableEntries）恒 nil，本地日记在合集/
        // 记忆/搜索里全看不到——本地桶每次写盘成功后全量重扫对齐标记
        // （存量数据下一次任意 saveDay 即恢复可读；不走增量计数，免
        // 跨日重复 id 等情形下计数漂移后无人重写），口径见 heal 函数。
        // 增量化（10 主要 1）：该日 id 集与无 id 篇数未变且标记
        // 已在时，全库去重总数必然不变，跳过全量重扫解码；
        // 新增/删除/挪日/标记缺失才全扫自愈。
        let oldIds = Set((oldEntries ?? []).compactMap { $0.id })
        let newIds = Set(resolved.compactMap { $0.id })
        let oldNilCount = (oldEntries ?? []).filter { $0.id == nil }.count
        let newNilCount = resolved.filter { $0.id == nil }.count
        if oldEntries == nil || oldIds != newIds
            || oldNilCount != newNilCount
            || loadCompletion(accountId: accountId) == nil {
            healLocalBucketCompletion(accountId: accountId)
        }
        _ = oldCount
        // 语音删除传播落点：写盘成功后删本地语音库里该篇文件
        // （按约定在此按路径删，不引 BearyVoiceStore——它不在
        // 测试 target，见 mergeLocalVoiceSidecars 同款口径）。
        // 媒体缓存里的哈希字节不删（内容寻址，可能被别篇引用）。
        for entryId in voiceFilesToDelete {
            deleteLocalVoiceFile(accountId: accountId, entryId: entryId)
        }
        // 活盘内容变了：记一次修订号（搜索侧按修订号快查，免全量读盘）。
        bumpRevision(accountId: accountId)
        return inboxDay?.verified(resolved) ?? true
    }

    /// 删语音库里某篇的录音文件（<sanitized entryId>.*，扩展名
    /// 跟来源走）；消毒口径与 BearyVoiceStore.sanitizedId 同款。
    private static func deleteLocalVoiceFile(accountId: Int, entryId: String) {
        guard let base = BearyPaths.restoredStoreRoot else { return }
        let dir = base.appendingPathComponent("beary_voice_\(localBucketAccountId)", isDirectory: true)
        let stem = entryId.sanitizedFileStem(replacingWith: "-")
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
        for name in names where name.hasPrefix(stem + ".") {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
        }
    }

    /// The receipt is specific to one physical destination and its precise
    /// encoded bytes. It is not an account lease or an entry-version CAS.
    struct DayWriteReceipt {
        fileprivate let path: String
        fileprivate let byteCount: Int
        fileprivate let digest: Data
    }

    private static func primaryDayBytes(at url: URL) -> Data? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular else { return nil }
        return try? Data(contentsOf: url)
    }

    // Capture before any source read. The clear ticket is retired on the
    // same publication fence. Only the synchronous start runs inside it.
    struct MCPResultProof {
        let accountId: Int
        private let source: BearyEntrySyncStore.RowSnapshot
        private let retirement: UInt64

        private enum Auxiliary {
            case rowsOnly
            case books(BearyDiaryBookStore.InboxAssignmentProof)
            case comments(BearyProfileAssetsStore.CardRevision)

            func submit(_ start: () -> Bool) -> Bool {
                switch self {
                case .rowsOnly: return start()
                case .books(let receipt): return receipt.submitIfCurrent(start)
                case .comments(let revision): return BearyProfileAssetsStore.submitIfCardCurrent(revision, start)
                }
            }
        }
        private let auxiliary: Auxiliary

        static func capture(accountId: Int, command: String? = nil) -> Self? {
            let retirement = BearyEntrySyncStore.RowSnapshot.exportRetirement
            guard let source = BearyEntrySyncStore.RowSnapshot.capture() else { return nil }
            let auxiliary: Auxiliary
            switch command {
            case "search", "search_diary_entries", "get", "get_entry", "list_books", "stats",
                 "update", "update_entry", "restore", "restore_entry":
                guard let receipt = BearyDiaryBookStore.captureMCPBooks() else { return nil }
                auxiliary = .books(receipt)
            case "list_comments", "add_comment":
                guard let revision = BearyProfileAssetsStore.cardRevision() else { return nil }
                auxiliary = .comments(revision)
            case nil, "list_tags", "delete", "delete_entry", "delete_comment":
                auxiliary = .rowsOnly
            default: return nil
            }
            return Self(accountId: accountId, source: source, retirement: retirement, auxiliary: auxiliary)
        }

        private func current() -> Bool {
            source.current() && retirement == BearyEntrySyncStore.RowSnapshot.exportRetirement
        }

        func entries() -> [Entry]? {
            guard let raw = BearyEntrySyncStore.strictOrdinaryExportOwners(accountId: accountId, isCurrent: current),
                  let trash = BearyTrashSyncStore.strictPeopleTrashIds(accountId: accountId,
                      expectedSequence: source.trash, expectedPublication: source.publication),
                  let blocked = BearyTombstoneStore.strictPeopleBlockedIds(accountId: accountId),
                  current() else { return nil }
            return Self.eligible(raw, excluding: trash.union(blocked))
        }

        static func eligible(_ rows: [Entry], excluding blocked: Set<String>) -> [Entry] {
            BearyMCPEntryVisibility.visibleEntries(from: rows.filter { row in
                guard let id = row.id, !id.isEmpty else { return false }
                return !blocked.contains(id)
            }, sampleEntryIds: Entry.sampleEntryIds)
        }

        func submit(_ start: () -> Bool) -> Bool {
            var started = false
            // Tombstone → publication → book OR assets → evidence → session/grant.
            // Nested acquisitions are try-only. Payload and credentials are already staged.
            let admitted = source.submitExport({ started = auxiliary.submit(start) }, retirement: retirement, onBusy: {})
            return admitted && started
        }
    }

    /// Captured before reading the list. A stale page can be reloaded,
    /// but a queued tap cannot acquire a new snapshot or a new clear ticket.
    struct RowSnapshot {
        let publication: Int
        let trash: Int
        let tombstones: Int

        static func capture() -> Self? {
            guard let publication = BearyPeoplePublicationFence.shared.current() else { return nil }
            return Self(publication: publication, trash: BearyTrashSyncStore.currentWriteSequence(),
                        tombstones: BearyTombstoneStore.currentPeopleExposureRevision())
        }

        static var exportRetirement: UInt64 { BearyPeoplePublicationFence.shared.beforeRowCheck }

        func submitExport(_ send: () -> Void) -> Bool {
            submitExport(send, retirement: Self.exportRetirement, onBusy: {})
        }

        func submitExport(_ send: () -> Void, retirement: UInt64, onBusy: () -> Void) -> Bool {
            guard current() else { return false }
            var sent = false
            let admitted = BearyTombstoneStore.performIfPeopleExposureCurrent(tombstones, onBusy: onBusy) {
                sent = BearyPeoplePublicationFence.shared.submitExport(publication, retirement: retirement, send)
            }
            return admitted && sent
        }

        func admitsCommentCallback(_ permitted: () -> Bool) -> Bool {
            let fence = BearyPeoplePublicationFence.shared
            let checked = fence.beforeRowCheck
            guard current(), permitted() else { return false }
            var accepted = false
            _ = BearyTombstoneStore.performIfPeopleExposureCurrent(tombstones) {
                accepted = fence.observesRow(publication: publication, checked: checked)
            }
            return accepted
        }

        func current(at installed: Int? = nil, journal: BearyRestoreJournal? = nil) -> Bool {
            BearyTrashSyncStore.currentWriteSequence() == trash
                && BearyTombstoneStore.currentPeopleExposureRevision() == tombstones
                && BearyPeoplePublicationFence.shared.restorePublication(journal) == (installed ?? publication)
        }
    }

    // Read-only validation for asynchronous user input. Never use a backup,
    // a display cache, or a same-ID row from another source day.
    static func matchesCommentSource(_ original: Entry, accountId: Int, source: RowSnapshot) -> Bool {
        guard !Thread.isMainThread, source.current(), let id = original.id,
              let directory = accountDir(accountId: accountId),
              let blocked = BearyTombstoneStore.strictPeopleBlockedIds(accountId: accountId),
              !blocked.contains(id),
              let trash = BearyTrashSyncStore.strictPeopleTrashIds(accountId: accountId,
                  expectedSequence: source.trash, expectedPublication: source.publication),
              !trash.contains(id), matchesCommentPrimary(original, in: directory)
        else { return false }
        return source.current()
    }

    private static func matchesCommentPrimary(_ original: Entry, in directory: URL) -> Bool {
        guard !original.isPlaceholder, let id = original.id, !id.isEmpty,
              let created = original.createdAt,
              let day = BearyBeijingDay.dayKey(ofMs: created, tzName: original.tzName), isDayKey(day),
              strictReceiptEntries(in: directory, matching: [id], allowMissing: false)?.count == 1,
              let bytes = primaryDayBytes(at: directory.appendingPathComponent(day + ".json")),
              let rows = BearyStoreSchema.decodeArrayForCompleteExport(Entry.self, from: bytes, decoder: BearyJSON.decoder),
              var displayed = rows.first(where: { $0.id == id }), !displayed.isPlaceholder else { return false }
        displayed.isMine = true
        displayed.placeholder = nil
        return sameModels([displayed], [original])
    }

    #if DEBUG
    static func testCommentPrimary(_ original: Entry, in directory: URL) -> Bool {
        matchesCommentPrimary(original, in: directory)
    }

    static func testCommentFence(_ fence: BearyPeoplePublicationFence, publication: Int,
                                 interleave: () -> Void) -> Bool {
        let checked = fence.beforeRowCheck
        interleave()
        return fence.observesRow(publication: publication, checked: checked)
    }
    #endif

    struct RowReceipt {
        let entry: Entry
        let publication: Int
    }

    // Called on the existing diary queue under the original local mutation claim.
    static func commitUnarchive(accountId: Int, original: Entry, source: RowSnapshot,
                                authorized: () -> Bool) -> RowReceipt? {
        guard let directory = admittedDirectory(accountId: accountId, original: original,
                                                source: source, authorized: authorized) else { return nil }
        return installUnarchive(in: directory, original: original, source: source, fence: .shared,
            authorized: { authorized() && source.current() },
            didInstall: { bumpRevision(accountId: accountId) })
    }

    static func commitResponse(accountId: Int, original: Entry, source: RowSnapshot,
                               mine: String?, authorized: () -> Bool) -> RowReceipt? {
        guard let directory = admittedDirectory(accountId: accountId, original: original,
                                                source: source, authorized: authorized) else { return nil }
        return installChange(.response(mine), in: directory, original: original, source: source, fence: .shared,
            authorized: { authorized() && source.current() },
            didInstall: { bumpRevision(accountId: accountId) })
    }

    // Only the existing diary writer may call this, under the pre-conversion clear ticket.
    static func commitHistoricalMedia(accountId: Int, original: Entry, replacements: [String: String],
                                      source: RowSnapshot, authorized: () -> Bool) -> RowReceipt? {
        guard !Thread.isMainThread, accountId > 0, original.authorId == accountId,
              let directory = admittedDirectory(accountId: accountId, original: original,
                                                source: source, authorized: authorized) else { return nil }
        return installChange(.historicalMedia(replacements), in: directory, original: original,
                             source: source, fence: .shared, authorized: { authorized() && source.current() },
                             didInstall: { bumpRevision(accountId: accountId) })
    }

    static func commitUnlock(accountId: Int, original: Entry, source: RowSnapshot,
                               authorized: () -> Bool) -> RowReceipt? {
        guard let directory = admittedDirectory(accountId: accountId, original: original,
                                                source: source, authorized: authorized) else { return nil }
        return installChange(.unlock, in: directory, original: original, source: source, fence: .shared,
            authorized: { authorized() && source.current() },
            didInstall: { bumpRevision(accountId: accountId) })
    }

    enum BatchFieldChange {
        case tags([String]?)
        case pin(Int?, Int?)
        case archive(Int?, Int?)
    }

    // The edit writer already owns the diary queue and durable clear claim.
    // Read only unique, current primary data; never revive a backup or tombstone.
    static func currentEditSource(accountId: Int, original: Entry, source: RowSnapshot,
                                  authorized: () -> Bool) -> Entry? {
        guard !Thread.isMainThread, let id = original.id,
              let directory = admittedDirectory(accountId: accountId, original: original,
                                                source: source, authorized: authorized),
              let rows = strictReceiptEntries(in: directory, matching: [id], allowMissing: false),
              rows.count == 1, source.current(), authorized() else { return nil }
        var current = rows[0]
        guard current.isMine != false, !current.isPlaceholder, !current.isSample else { return nil }
        current.isMine = true
        current.placeholder = nil
        return current
    }

    static func conflictCopyEntry(proposed: Entry, original: Entry, current: Entry, id: String) -> Entry? {
        guard let originalID = original.id, !originalID.isEmpty,
              proposed.id == originalID, current.id == originalID, !id.isEmpty, id != originalID,
              original.authorId == current.authorId, !current.isSample, !current.isPlaceholder else { return nil }
        var copy = proposed
        copy.id = id
        copy.isMine = true
        copy.placeholder = nil
        copy.isPublic = false
        copy.visibility = "private"
        copy.isLocked = original.isLocked == true || current.isLocked == true
        copy.deviceOnly = true
        copy.localOrigin = true
        copy.serverBaselineFingerprint = nil
        copy.archived = original.isArchived || current.isArchived ? 1 : 0
        copy.archivedAt = copy.isArchived ? (current.archivedAt ?? original.archivedAt ?? Date.nowMs) : nil
        copy.faceLocked = original.isFaceLocked || current.isFaceLocked ? 1 : 0
        copy.faceLockedAt = copy.isFaceLocked ? (current.faceLockedAt ?? original.faceLockedAt ?? Date.nowMs) : nil
        copy.pinned = nil
        copy.pinnedAt = nil
        copy.updatedAt = Date.nowMs
        return copy
    }

    static func editSourceStamp(_ original: Entry) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(original) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // currentEditSource canonicalizes these display-only values; record the
    // planned row with exactly that same normalization.
    static func editPrimaryReceiptStamp(_ entry: Entry) -> String? {
        var canonical = entry
        canonical.isMine = true
        canonical.placeholder = nil
        return editSourceStamp(canonical)
    }

    // Bind the two persisted rows. A fresh editor receipt is needed to
    // finish the move, but discarding an editor does not discard its proof.
    struct EditDayMove: Codable, Equatable {
        let account: Int
        let id, from, to, oldStamp, newStamp, oldRow, newRow: String
        let nonce: UUID
    }

    private struct MoveDay {
        let url: URL
        let node: SampleNode
        let bytes: Data?
        let rows: [Entry]

        init?(_ dir: URL, _ day: String) {
            guard isDayKey(day) else { return nil }
            let path = dir.appendingPathComponent(day + ".json")
            guard let before = SampleNode.read(path), BearyStoreSchema.mayWrite(to: path) else { return nil }
            url = path
            node = before
            if before == .absent { bytes = nil; rows = []; return }
            guard case .file = before, let raw = primaryDayBytes(at: path),
                  let decoded = BearyStoreSchema.decodeArrayForCompleteExport(Entry.self, from: raw, decoder: BearyJSON.decoder),
                  SampleNode.read(path) == before else { return nil }
            bytes = raw
            rows = decoded
        }

        // Locate the single raw array element. Ignore commas in strings and
        // nested objects. Validate the decoded survivors before publication.
        func editing(_ id: String, replacement: Entry? = nil) -> Data? {
            guard let bytes, let index = rows.firstIndex(where: { $0.id == id }),
                  rows.filter({ $0.id == id }).count == 1,
                  let start = bytes.firstIndex(of: 91) else { return nil }
            var depth = 1, quoted = false, escaped = false
            var cuts = [start]
            for i in (start + 1)..<bytes.endIndex {
                let byte = bytes[i]
                if escaped { escaped = false; continue }
                if quoted && byte == 92 { escaped = true; continue }
                if byte == 34 { quoted.toggle(); continue }
                if quoted { continue }
                if byte == 91 || byte == 123 { depth += 1 }
                if depth == 1 && byte == 44 { cuts.append(i) }
                if byte == 93 || byte == 125 { depth -= 1 }
                if depth == 0 { cuts.append(i); break }
            }
            guard depth == 0, cuts.count == rows.count + 1 else { return nil }
            let lower = cuts[index] + (index == 0 ? 1 : 0)
            let upper = cuts[index + 1] + (index == 0 && rows.count > 1 ? 1 : 0)
            var result = bytes
            var expected = rows
            if let replacement {
                guard replacement.id == id, let encoded = try? BearyJSON.encoder.encode(replacement) else { return nil }
                result.replaceSubrange((cuts[index] + 1)..<cuts[index + 1], with: encoded)
                expected[index] = replacement
            } else {
                result.removeSubrange(lower..<upper)
                expected.remove(at: index)
            }
            guard let decoded = BearyStoreSchema.decodeArrayForCompleteExport(
                Entry.self, from: result, decoder: BearyJSON.decoder),
                sameModels(decoded, expected) else { return nil }
            return result
        }

        static func rowDigest(_ data: Data, id: String) -> String? {
            guard let root = try? JSONSerialization.jsonObject(with: data),
                  let items = (root as? [[String: Any]]) ?? (root as? [String: Any])?["items"] as? [[String: Any]]
            else { return nil }
            let matches = items.filter { ($0["id"] as? String) == id }
            guard matches.count == 1,
                  let canonical = try? JSONSerialization.data(withJSONObject: matches[0], options: [.sortedKeys])
            else { return nil }
            return BearyCrypto.sha256Hex(canonical)
        }

        var unchanged: Bool {
            SampleNode.read(url) == node && (node == .absent || primaryDayBytes(at: url) == bytes)
        }
    }

    private static func moveDayKey(_ entry: Entry) -> String? {
        guard let ms = entry.createdAt else { return nil }
        return BearyBeijingDay.dayKey(ofMs: ms, tzName: entry.tzName)
    }

    private static func moveOwner(_ row: Entry, id: String, account: Int, day: String) -> Bool {
        (account > 0 || account == localBucketAccountId) && !id.isEmpty && row.id == id &&
            (row.authorId == nil || row.authorId == account) && row.isMine != false &&
            !row.isSample && !row.isPlaceholder && moveDayKey(row) == day
    }

    private static func moveInventory(_ dir: URL, account: Int, id: String, count: Int) -> Bool {
        guard let staging = stagingDir(accountId: account), SampleNode.read(staging) == .absent,
              let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path),
              !names.contains(where: { $0.contains(".json.bad-") }),
              let hits = strictReceiptEntries(in: dir, matching: [id], allowMissing: false)
        else { return false }
        return hits.count == count
    }

    // SampleDestination's companion slot pins the OTHER live day under
    // the same publication lock as the rename, including absent -> created.
    private static func installMoveDay(_ day: MoveDay, paired: MoveDay, data: Data,
                                       move: EditDayMove, receipt: BearyDraftStore.EditCheckpointReadReceipt,
                                       source: RowSnapshot, authorized: () -> Bool) -> Bool {
        let dir = day.url.deletingLastPathComponent()
        let revision = dir.appendingPathComponent(revisionMarkerName)
        guard let identity = SampleNode.read(dir), let directory = SampleDirectory(dir, matching: identity),
              let revisionNode = SampleNode.read(revision), BearyStoreSchema.mayWrite(to: revision),
              let value = TagMarkerIdentity.capture(revision)?.verifiedRevision(revision),
              value < Int.max - 1, let staging = stagingDir(accountId: move.account)
        else { return false }
        let target = SampleDestination(directory: directory, previous: day.node, backup: paired.url,
            prior: paired.node, revision: revision, revisionNode: revisionNode, staging: staging)
        let staged = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: staged) }
        do { try data.writeAtomically(to: staged) } catch { return false }
        let fence = BearyPeoplePublicationFence.shared
        let checked = fence.beforeRowCheck
        guard primaryDayBytes(at: staged) == data, day.unchanged, paired.unchanged,
              source.current(), authorized() else { return false }
        var installed: Int?
        guard BearyDraftStore.withCurrentMoveReceipt(receipt, move: move, install: {
            guard authorized(), source.current() else { return false }
            _ = BearyTombstoneStore.performIfPeopleExposureCurrent(source.tombstones) {
                installed = fence.installRow(staged: staged, primary: day.url, publication: source.publication,
                    checked: checked, createOnly: day.node == .absent, target: target)
            }
            return installed != nil
        }), let generation = installed else { return false }
        // The first rename is provisional. Do not broadcast a completed
        // edit while both rows are live.
        return source.current(at: generation) && primaryDayBytes(at: day.url) == data &&
            paired.unchanged && authorized()
    }

    // Read-only for the recovery prompt. Only a Save on the serialized diary
    // writer may retire the old row. Re-capture both files after unrelated edits.
    static func checkedMoveDestination(account: Int, original: Entry,
                                       receipt: BearyDraftStore.EditCheckpointReadReceipt,
                                       finish: Bool, expected: EditDayMove? = nil,
                                       keepOriginal: Bool = false, authorized: () -> Bool) -> Entry? {
        guard !Thread.isMainThread, let move = BearyDraftStore.pendingMove(receipt),
              expected == nil || expected == move,
              move.account == account, move.id == original.id, move.from != move.to,
              let source = RowSnapshot.capture(),
              let dir = admittedDirectory(accountId: account, original: original, source: source, authorized: authorized),
              moveInventory(dir, account: account, id: move.id, count: 2),
              let old = MoveDay(dir, move.from), let new = MoveDay(dir, move.to),
              let before = old.bytes, let after = new.bytes,
              MoveDay.rowDigest(before, id: move.id) == move.oldRow,
              MoveDay.rowDigest(after, id: move.id) == move.newRow,
              let prior = old.rows.first(where: { $0.id == move.id }),
              let next = new.rows.first(where: { $0.id == move.id }),
              moveOwner(prior, id: move.id, account: account, day: move.from),
              moveOwner(next, id: move.id, account: account, day: move.to),
              editSourceStamp(prior) == move.oldStamp, editPrimaryReceiptStamp(next) == move.newStamp,
              prior.authorId == next.authorId, original.authorId == prior.authorId,
              original.isMine != false, !original.isPlaceholder, !original.isSample,
              prior.deviceOnly == next.deviceOnly, prior.archived == next.archived,
              prior.archivedAt == next.archivedAt, prior.faceLocked == next.faceLocked,
              prior.faceLockedAt == next.faceLockedAt, prior.isLocked == next.isLocked,
              let display = editPrimaryReceiptStamp(original),
              display == editPrimaryReceiptStamp(prior) || display == move.newStamp,
              let stamp = next.updatedAt, stamp > (prior.updatedAt ?? prior.createdAt ?? 0),
              prior.tzName == next.tzName, old.unchanged, new.unchanged, source.current(), authorized(),
              BearyDraftStore.editCheckpointReceiptIsCurrent(receipt) else { return nil }
        if keepOriginal {
            guard expected == move, display == editPrimaryReceiptStamp(prior),
                  let draft = BearyDraftStore.ownedMoveCheckpoint(receipt),
                  draft.pendingMoveNonce == move.nonce, draft.pendingPrimaryStamp == move.newStamp,
                  draft.diaryDate == nil, draft.originalEntryStamp == editSourceStamp(original),
                  draft.originalEntryStamp != nil else { return nil }
        }
        let retained = keepOriginal ? original : next
        if !finish { return retained }
        let removeDay = keepOriginal ? new : old
        let retainDay = keepOriginal ? old : new
        guard let kept = removeDay.editing(move.id),
              installMoveDay(removeDay, paired: retainDay, data: kept, move: move, receipt: receipt,
                             source: source, authorized: authorized),
              let proof = RowSnapshot.capture(),
              let unique = currentEditSource(accountId: account, original: retained, source: proof, authorized: authorized),
              editPrimaryReceiptStamp(unique) == (keepOriginal ? display : move.newStamp) else { return nil }
        healLocalBucketCompletion(accountId: account)
        bumpRevision(accountId: account)
        BearyPeoplePublicationFence.shared.notifyInstalledRow()
        BearyDraftStore.retireMove(receipt, move: move)
        return unique
    }

    static func commitDayMove(account: Int, current: Entry, proposal: Entry, source: RowSnapshot,
                              willWrite: () -> Void, verified: ([Entry]) -> Void,
                              record: (EditDayMove) -> BearyDraftStore.EditCheckpointReadReceipt?,
                              authorized: () -> Bool) -> Bool {
        var next = BearyClockClamp.entry(proposal)
        next.placeholder = nil
        next.songMetadata = nil
        guard !Thread.isMainThread, let id = current.id,
              let from = moveDayKey(current), let to = moveDayKey(next), from != to, to == moveDayKey(proposal),
              moveOwner(current, id: id, account: account, day: from),
              moveOwner(next, id: id, account: account, day: to),
              current.tzName == next.tzName, let stamp = next.updatedAt,
              stamp > (current.updatedAt ?? current.createdAt ?? 0),
              let dir = admittedDirectory(accountId: account, original: current, source: source, authorized: authorized),
              moveInventory(dir, account: account, id: id, count: 1),
              let old = MoveDay(dir, from), let new = MoveDay(dir, to),
              let prior = old.rows.first(where: { $0.id == id }),
              moveOwner(prior, id: id, account: account, day: from),
              prior.authorId == current.authorId, current.authorId == next.authorId,
              let originalStamp = editPrimaryReceiptStamp(prior), originalStamp == editPrimaryReceiptStamp(current),
              prior.deviceOnly == next.deviceOnly, prior.archived == next.archived,
              prior.archivedAt == next.archivedAt, prior.faceLocked == next.faceLocked,
              prior.faceLockedAt == next.faceLockedAt, prior.isLocked == next.isLocked,
              let before = old.bytes, let backup = backupDir(accountId: account),
              new.node != .absent || SampleNode.read(backup.appendingPathComponent(to + ".json")) == .absent,
              old.editing(id) != nil,
              let after = addingSample(next, to: new.bytes),
              let persisted = BearyStoreSchema.decodeArrayForCompleteExport(Entry.self, from: after,
                    decoder: BearyJSON.decoder)?.first(where: { $0.id == id }),
              sameModels([next], [persisted]),
              let oldStamp = editSourceStamp(prior), let newStamp = editPrimaryReceiptStamp(persisted),
              let oldRow = MoveDay.rowDigest(before, id: id), let newRow = MoveDay.rowDigest(after, id: id),
              old.unchanged, new.unchanged, source.current(), authorized() else { return false }
        let move = EditDayMove(account: account, id: id, from: from, to: to, oldStamp: oldStamp,
            newStamp: newStamp, oldRow: oldRow, newRow: newRow, nonce: UUID())
        guard let receipt = record(move) else { return false }
        willWrite()
        guard installMoveDay(new, paired: old, data: after, move: move, receipt: receipt,
                             source: source, authorized: authorized) else { return false }
        verified([persisted])
        return checkedMoveDestination(account: account, original: current, receipt: receipt,
                                      finish: true, authorized: authorized) != nil
    }

    // Three-way merge of editor-owned fields. Any conflicting field rejects
    // the save, so the original edit checkpoint and the newer diary survive.
    static func mergeEditProposal(original: Entry, proposal: Entry, current: Entry) -> Entry? {
        guard let id = original.id, !id.isEmpty, proposal.id == id, current.id == id,
              original.authorId == current.authorId, !current.isPlaceholder, !current.isSample,
              current.isMine != false, current.createdAt == original.createdAt,
              current.tzName == original.tzName,
              current.archived == original.archived, current.archivedAt == original.archivedAt,
              current.faceLocked == original.faceLocked, current.faceLockedAt == original.faceLockedAt,
              current.deviceOnly == original.deviceOnly, current.isLocked == original.isLocked,
              let revision = current.updatedAt ?? current.createdAt, revision < Int.max,
              revision >= (original.updatedAt ?? original.createdAt ?? 0) else { return nil }
        if revision == (original.updatedAt ?? original.createdAt ?? 0),
           !sameDisplayedRow(original, current) { return nil }
        var merged = current
        func apply<T: Equatable>(_ path: WritableKeyPath<Entry, T>) -> Bool {
            let old = original[keyPath: path], new = proposal[keyPath: path], live = current[keyPath: path]
            guard new != old else { return true }
            guard live == old || live == new else { return false }
            merged[keyPath: path] = new
            return true
        }
        guard apply(\.content), apply(\.title), apply(\.createdAt), apply(\.images),
              apply(\.liveVideos), apply(\.imgDims), apply(\.videoKey), apply(\.videoPosterKey),
              apply(\.videoDuration), apply(\.videoUrl), apply(\.videoPosterUrl),
              apply(\.voiceKey), apply(\.voiceDuration), apply(\.voiceFileExtension),
              apply(\.weather), apply(\.tags), apply(\.temperatureC), apply(\.locationName),
              apply(\.locationDistrict), apply(\.locationLatitude), apply(\.locationLongitude),
              apply(\.locationCountry), apply(\.locationRegion), apply(\.locationCity),
              apply(\.locationStreet), apply(\.quoteId), apply(\.deviceOnly) else { return nil }
        if merged.quoteId != current.quoteId { merged.quote = nil }
        if proposal.isLocalOrigin { merged.localOrigin = true }
        if merged.serverBaselineFingerprint == nil, proposal.serverBaselineFingerprint != nil {
            merged.serverBaselineFingerprint = contentFingerprint(current)
        }
        merged.updatedAt = max(Date.nowMs, revision + 1)
        return merged
    }

    static func commitBatchField(accountId: Int, original: Entry, source: RowSnapshot,
                                 field: BatchFieldChange, authorized: () -> Bool) -> RowReceipt? {
        guard !Thread.isMainThread, !original.isPlaceholder, !original.isSample,
              let directory = admittedDirectory(accountId: accountId, original: original,
                                                source: source, authorized: authorized) else { return nil }
        return installChange(.batch(field), in: directory, original: original, source: source,
                             fence: .shared, authorized: { authorized() && source.current() },
                             didInstall: { bumpRevision(accountId: accountId) })
    }

    private static func admittedDirectory(accountId: Int, original: Entry, source: RowSnapshot,
                                          authorized: () -> Bool) -> URL? {
        guard let directory = accountDir(accountId: accountId), let id = original.id, !id.isEmpty,
              source.current(), authorized(),
              let blocked = BearyTombstoneStore.strictPeopleBlockedIds(accountId: accountId),
              !blocked.contains(id),
              let trash = BearyTrashSyncStore.strictPeopleTrashIds(accountId: accountId,
                  expectedSequence: source.trash, expectedPublication: source.publication),
              !trash.contains(id) else { return nil }
        return directory
    }

    // Created synchronously from the full model feeding this occurrence.
    // A sealed cell may retain these digests, never the original body or media.
    struct LockCardProof {
        private let day: String
        private let version: Data
        private let sealed: Data
        private let row: Int
        private let generation: Int

        private static func digest(_ entry: Entry) -> Data? {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            guard let bytes = try? encoder.encode(entry) else { return nil }
            return Data(SHA256.hash(data: bytes))
        }

        init?(_ original: Entry, binding: Entry, row: Int, generation: Int) {
            guard original.isFaceLocked, !original.isPlaceholder,
                  let id = original.id, !id.isEmpty, binding.id == id,
                  binding.faceLocked == original.faceLocked, binding.faceLockedAt == original.faceLockedAt,
                  binding.createdAt == original.createdAt, binding.tzName == original.tzName,
                  binding.authorId == original.authorId, binding.isMine == original.isMine,
                  let created = original.createdAt,
                  let key = BearyBeijingDay.dayKey(ofMs: created, tzName: original.tzName),
                  BearyEntrySyncStore.isDayKey(key),
                  let full = Self.digest(original), let sparse = Self.digest(binding) else { return nil }
            day = key
            version = full
            sealed = sparse
            self.row = row
            self.generation = generation
        }

        func resolve(_ rows: [Entry], at index: Int, generation current: Int, callback: Entry) -> Entry? {
            guard generation == current, index == row, rows.indices.contains(index),
                  let event = Self.digest(callback), event == sealed || event == version else { return nil }
            let candidate = rows[index]
            guard let created = candidate.createdAt,
                  BearyBeijingDay.dayKey(ofMs: created, tzName: candidate.tzName) == day,
                  Self.digest(candidate) == version else { return nil }
            return candidate
        }
    }

    static func sameDisplayedRow(_ lhs: Entry, _ rhs: Entry) -> Bool {
        sameModels([lhs], [rhs])
    }

    private static func sameModels(_ lhs: [Entry], _ rhs: [Entry]) -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let left = try? encoder.encode(lhs), let right = try? encoder.encode(rhs) else { return false }
        return left == right
    }

    private enum RowChange {
        case unarchive
        case response(String?)
        case historicalMedia([String: String])
        case unlock
        case batch(BatchFieldChange)
    }

    // Apply only references that still belong to the verified primary. Two old
    // image keys must not silently collapse different dimension or Live Photo rows.
    private static func migrateMedia(_ replacements: [String: String], row: inout Entry) -> Bool {
        guard row.isContentExposable, !row.isDeviceOnly, row.isLocked != true,
              row.isMine != false, !replacements.isEmpty else { return false }
        var keys = Set(row.images ?? [])
        if let live = row.liveVideos { keys.formUnion(live.values) }
        if let video = row.videoKey { keys.insert(video) }
        if let poster = row.videoPosterKey { keys.insert(poster) }
        guard replacements.allSatisfy({ key, hash in
            !key.isEmpty && keys.contains(key) && !isContentHashMediaKey(key) && isContentHashMediaKey(hash)
        }) else { return false }
        func mapped(_ key: String) -> String { replacements[key] ?? key }
        if let images = row.images { row.images = images.map(mapped) }
        if let dims = row.imgDims {
            var result: [String: [Int]] = [:]
            for (key, size) in dims {
                guard result.updateValue(size, forKey: mapped(key)) == nil else { return false }
            }
            row.imgDims = result
        }
        if let live = row.liveVideos {
            var result: [String: String] = [:]
            for (key, video) in live {
                guard result.updateValue(mapped(video), forKey: mapped(key)) == nil else { return false }
            }
            row.liveVideos = result
        }
        if let key = row.videoKey, let hash = replacements[key] {
            row.videoKey = hash
            row.videoUrl = nil
        }
        if let key = row.videoPosterKey, let hash = replacements[key] {
            row.videoPosterKey = hash
            row.videoPosterUrl = nil
        }
        row.localOrigin = true
        return true
    }

    // Keep the original envelope, sibling rows and unknown fields.
    // Only edit the requested fields. In particular, retain raw non-mine
    // response objects including keys unknown to this version of the app.
    private static func changedBytes(_ bytes: Data, index: Int, expected: [Entry],
                                     change: RowChange, original: Entry) -> Data? {
        guard let object = try? JSONSerialization.jsonObject(with: bytes) else { return nil }
        var envelope = object as? [String: Any]
        guard var items = (envelope?["items"] ?? object) as? [[String: Any]],
              items.count == expected.count, items[index]["updatedAt"] == nil,
              let updated = expected[index].updatedAt else { return nil }
        switch change {
        case .historicalMedia:
            let row = expected[index]
            guard ["imgDims", "liveVideos", "videoKey", "videoPosterKey", "videoUrl", "videoPosterUrl",
                   "localOrigin"].allSatisfy({ items[index][$0] == nil }) else { return nil }
            if row.images != original.images { items[index]["images"] = row.images }
            if row.imgDims != original.imgDims { items[index]["img_dims"] = row.imgDims }
            if row.liveVideos != original.liveVideos { items[index]["live_videos"] = row.liveVideos }
            if row.videoKey != original.videoKey {
                items[index]["video_key"] = row.videoKey
                items[index].removeValue(forKey: "video_url")
            }
            if row.videoPosterKey != original.videoPosterKey {
                items[index]["video_poster_key"] = row.videoPosterKey
                items[index].removeValue(forKey: "video_poster_url")
            }
            items[index]["local_origin"] = true
        case .unarchive:
            guard items[index]["archivedAt"] == nil else { return nil }
            items[index]["archived"] = 0
            items[index].removeValue(forKey: "archived_at")
        case .response(let mine):
            guard items[index]["archivedAt"] == nil else { return nil }
            let prior = original.emotes ?? []
            let raw = items[index]["emotes"]
            guard raw == nil || raw is NSNull || raw is [[String: Any]] else { return nil }
            let objects = (raw as? [[String: Any]]) ?? []
            guard objects.count == prior.count else { return nil }
            var kept = objects.indices.filter { prior[$0].mine != true }.map { objects[$0] }
            if let mine { kept.append(["emote": mine, "count": 1, "mine": true]) }
            items[index]["emotes"] = kept
        case .batch(let field):
            switch field {
            case .tags(let tags): items[index]["tags"] = tags
            case .pin(let value, let time):
                guard items[index]["pinnedAt"] == nil else { return nil }
                items[index]["pinned"] = value
                items[index]["pinned_at"] = time
            case .archive(let value, let time):
                guard items[index]["archivedAt"] == nil else { return nil }
                items[index]["archived"] = value
                items[index]["archived_at"] = time
            }
        case .unlock:
            guard items[index]["faceLocked"] == nil, items[index]["faceLockedAt"] == nil,
                  items[index]["face_locked"] as? Int == 1 else { return nil }
            items[index]["face_locked"] = 0
            items[index].removeValue(forKey: "face_locked_at")
        }
        items[index]["updated_at"] = updated
        envelope?["items"] = items
        let result: Any
        if let envelope { result = envelope } else { result = items }
        guard let data = try? JSONSerialization.data(withJSONObject: result),
              let rows = BearyStoreSchema.decodeArrayForCompleteExport(Entry.self, from: data, decoder: BearyJSON.decoder),
              sameModels(rows, expected) else { return nil }
        return data
    }

    static func applyBatchField(_ field: BatchFieldChange, to row: inout Entry) -> Bool {
        guard !row.isPlaceholder, !row.isSample, !row.isFaceLocked,
              row.isMine != false else { return false }
        switch field {
        case .tags(let tags):
            guard !row.isArchived else { return false }
            row.tags = tags
        case .pin(let value, let time):
            guard !row.isArchived else { return false }
            row.pinned = value
            row.pinnedAt = time
        case .archive(let value, let time):
            row.archived = value
            row.archivedAt = time
        }
        return true
    }

    private static func installUnarchive(in directory: URL, original: Entry, source: RowSnapshot,
                                         fence: BearyPeoplePublicationFence, authorized: () -> Bool,
                                         didInstall: () -> Void) -> RowReceipt? {
        guard original.isArchived else { return nil }
        return installChange(.unarchive, in: directory, original: original, source: source,
                             fence: fence, authorized: authorized, didInstall: didInstall)
    }

    private static func installChange(_ change: RowChange, in directory: URL, original: Entry,
                                      source: RowSnapshot, fence: BearyPeoplePublicationFence,
                                      authorized: () -> Bool, didInstall: () -> Void) -> RowReceipt? {
        guard !original.isPlaceholder, let id = original.id, !id.isEmpty,
              let created = original.createdAt,
              let day = BearyBeijingDay.dayKey(ofMs: created, tzName: original.tzName), isDayKey(day),
              fence.current() == source.publication,
              strictReceiptEntries(in: directory, matching: [id], allowMissing: false)?.count == 1
        else { return nil }
        let primary = directory.appendingPathComponent(day + ".json")
        guard let bytes = primaryDayBytes(at: primary), BearyStoreSchema.mayWrite(to: primary),
              var rows = BearyStoreSchema.decodeArrayForCompleteExport(Entry.self, from: bytes, decoder: BearyJSON.decoder),
              let index = rows.firstIndex(where: { $0.id == id }) else { return nil }
        // Exactly the two viewer-only normalizations in loadDay. Persist
        // neither normalization, including on legacy guest/offline rows.
        var displayed = rows[index]
        displayed.isMine = true
        displayed.placeholder = nil
        let revision = displayed.updatedAt ?? created
        guard sameModels([displayed], [original]), revision < Int.max else { return nil }
        switch change {
        case .historicalMedia(let replacements):
            guard migrateMedia(replacements, row: &rows[index]) else { return nil }
        case .unarchive:
            rows[index].archived = 0
            rows[index].archivedAt = nil
        case .response(let mine):
            var kept = (rows[index].emotes ?? []).filter { $0.mine != true }
            if let mine {
                guard !mine.isEmpty else { return nil }
                kept.append(EmoteCount(emote: mine, count: 1, mine: true))
            }
            rows[index].emotes = kept
        case .batch(let field):
            guard applyBatchField(field, to: &rows[index]) else { return nil }
        case .unlock:
            guard original.isFaceLocked, rows[index].isFaceLocked else { return nil }
            rows[index].faceLocked = 0
            rows[index].faceLockedAt = nil
        }
        rows[index].updatedAt = max(Date.nowMs, revision + 1)
        guard let intended = changedBytes(bytes, index: index, expected: rows,
                                          change: change, original: original) else { return nil }
        // The temp file is outside live, backup and sync staging. No
        // directory creation, fallback reconstruction or quarantine.
        let staged = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: staged) }
        do { try intended.writeAtomically(to: staged) } catch { return nil }
        guard primaryDayBytes(at: staged) == intended, primaryDayBytes(at: primary) == bytes else { return nil }

        // Store checks may take locks. Never run them under the publication
        // lock. Each authority retires this comparison before changing state.
        let checked = fence.beforeRowCheck
        guard authorized() else { return nil }
        var installed: Int?
        _ = BearyTombstoneStore.performIfPeopleExposureCurrent(source.tombstones) {
            installed = fence.installRow(staged: staged, primary: primary, publication: source.publication, checked: checked)
        }
        guard let installed else { return nil }
        fence.notifyInstalledRow()
        didInstall()
        guard let actual = primaryDayBytes(at: primary), actual == intended,
              let readback = BearyStoreSchema.decodeArrayForCompleteExport(Entry.self, from: actual, decoder: BearyJSON.decoder),
              sameModels(readback, rows), fence.current() == installed else { return nil }
        var result = readback[index]
        result.isMine = true
        result.placeholder = nil
        return RowReceipt(entry: result, publication: installed)
    }

    #if DEBUG
    // The core test target compiles this file directly, without the UI.
    static func testBatchField(in directory: URL, original: Entry, field: BatchFieldChange,
                               source: RowSnapshot, fence: BearyPeoplePublicationFence,
                               authorized: () -> Bool) -> RowReceipt? {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path
        guard directory.resolvingSymlinksInPath().path.hasPrefix(root + "/"),
              fence !== BearyPeoplePublicationFence.shared else { return nil }
        return installChange(.batch(field), in: directory, original: original, source: source,
                             fence: fence, authorized: authorized, didInstall: {})
    }

    static func testHistoricalMedia(in directory: URL, original: Entry, replacements: [String: String],
                                    source: RowSnapshot, fence: BearyPeoplePublicationFence,
                                    authorized: () -> Bool) -> RowReceipt? {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path
        guard directory.resolvingSymlinksInPath().path.hasPrefix(root + "/"),
              fence !== BearyPeoplePublicationFence.shared else { return nil }
        return installChange(.historicalMedia(replacements), in: directory, original: original, source: source,
                             fence: fence, authorized: authorized, didInstall: {})
    }

    static func testUnarchive(in directory: URL, original: Entry, source: RowSnapshot,
                              fence: BearyPeoplePublicationFence, authorized: () -> Bool,
                              didInstall: () -> Void) -> RowReceipt? {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path
        guard directory.resolvingSymlinksInPath().path.hasPrefix(root + "/"),
              fence !== BearyPeoplePublicationFence.shared else { return nil }
        return installUnarchive(in: directory, original: original, source: source, fence: fence,
                                authorized: authorized, didInstall: didInstall)
    }

    static func testResponse(in directory: URL, original: Entry, source: RowSnapshot, mine: String?,
                             fence: BearyPeoplePublicationFence, authorized: () -> Bool,
                             didInstall: () -> Void) -> RowReceipt? {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path
        guard directory.resolvingSymlinksInPath().path.hasPrefix(root + "/"),
              fence !== BearyPeoplePublicationFence.shared else { return nil }
        return installChange(.response(mine), in: directory, original: original, source: source,
                             fence: fence, authorized: authorized, didInstall: didInstall)
    }

    static func testUnlock(in directory: URL, original: Entry, source: RowSnapshot,
                           fence: BearyPeoplePublicationFence, authorized: () -> Bool,
                           didInstall: () -> Void) -> RowReceipt? {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path
        guard directory.resolvingSymlinksInPath().path.hasPrefix(root + "/"),
              fence !== BearyPeoplePublicationFence.shared else { return nil }
        return installChange(.unlock, in: directory, original: original, source: source,
                             fence: fence, authorized: authorized, didInstall: didInstall)
    }
    #endif

    /// Single-file publication receipt, also used by the staging writer.
    /// The injected writer is restricted to synthetic tests; production
    /// uses the original atomic file replacement.
    static func writeVerifiedDayFile(entries: [Entry], to url: URL,
                                     admitsDay: (URL) -> Bool = { _ in true },
                                     willWrite: (() -> Void)? = nil,
                                     write: (Data, URL) throws -> Void = { try $0.writeAtomically(to: $1) }) -> DayWriteReceipt? {
        // A viewer-specific placeholder is never persisted in a diary day.
        var persisted = entries
        for index in persisted.indices { persisted[index].placeholder = nil }
        guard let intended = BearyStoreSchema.encodeArray(persisted, encoder: BearyJSON.encoder) else { return nil }
        do {
            try FileManager.ensureDirectory(at: url.deletingLastPathComponent())
            willWrite?()
            guard admitsDay(url) else { return nil }
            try write(intended, url)
        } catch { return nil }
        guard let actual = primaryDayBytes(at: url), actual == intended,
              BearyStoreSchema.decodeArrayForCompleteExport(Entry.self, from: actual,
                                                           decoder: BearyJSON.decoder) != nil else { return nil }
        return DayWriteReceipt(path: url.standardizedFileURL.path, byteCount: actual.count,
                               digest: Data(SHA256.hash(data: actual)))
    }

    /// 往指定目录写一日文件（活盘与 staging 共用；不碰完整性标记）。
    private static func saveDayToDirectory(dayKey: String, entries: [Entry],
                                           directory: URL?, admitsDay: (URL) -> Bool = { _ in true },
                                           willWrite: (() -> Void)? = nil) -> DayWriteReceipt? {
        guard isDayKey(dayKey), let dir = directory else { return nil }
        return writeVerifiedDayFile(entries: entries, to: dir.appendingPathComponent("\(dayKey).json"),
                                    admitsDay: admitsDay, willWrite: willWrite)
    }

    /// Verify the exact set and individual receipts immediately before a
    /// staged archive is published. Keep only a hash and length per day,
    /// rather than retaining all encoded diary bytes in memory.
    static func verifyStagedDayReceipts(directory: URL, receipts: [String: DayWriteReceipt]) -> Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: directory.path),
              attributes[.type] as? FileAttributeType == .typeDirectory,
              let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path),
              receipts.keys.allSatisfy(isDayKey),
              Set(names) == Set(receipts.keys.map { $0 + ".json" }) else { return false }
        for (day, receipt) in receipts {
            let url = directory.appendingPathComponent(day + ".json")
            guard url.standardizedFileURL.path == receipt.path,
                  let actual = primaryDayBytes(at: url), actual.count == receipt.byteCount,
                  Data(SHA256.hash(data: actual)) == receipt.digest else { return false }
        }
        return true
    }

    /// 崩溃恢复：活盘缺失且 .bak 存在时把上一份完整版本搬回活盘。
    /// commit 前与 kick 时调用；读盘（loadDay）本身另有 .bak 回落，不依赖本恢复。
    static func recoverIfNeeded(accountId: Int) {
        guard let liveDir = accountDir(accountId: accountId),
              let backup = backupDir(accountId: accountId) else { return }
        guard !FileManager.default.fileExists(atPath: liveDir.path),
              FileManager.default.fileExists(atPath: backup.path) else { return }
        BearyPeoplePublicationFence.shared.withPublication {
            try? FileManager.default.moveItem(at: backup, to: liveDir)
        }
    }

    /// 仍有可读数据（任一日文件能解码）——中断时状态记 partial 的前提；
    /// 无可读数据时不记状态（无物可标，下次 kick 从头跑）。
    static func hasReadableData(accountId: Int) -> Bool {
        guard let liveDir = accountDir(accountId: accountId) else { return false }
        for dayKey in dayKeys(in: liveDir) {
            if loadDayFile(dayKey: dayKey, directory: liveDir) != nil { return true }
        }
        return false
    }

    /// 可读篇数（状态文件里的 itemCount；损坏文件不计）。
    static func readableItemCount(accountId: Int) -> Int {
        guard let liveDir = accountDir(accountId: accountId) else { return 0 }
        var count = 0
        for dayKey in dayKeys(in: liveDir) {
            count += loadDayFile(dayKey: dayKey, directory: liveDir)?.count ?? 0
        }
        return count
    }

    /// 一次解码复用：可读篇数，nil = 无可读数据。markDiaryPartial 单次调用，
    /// 免得 hasReadableData 与 readableItemCount 各扫全盘解码一遍。
    static func readableDataSummary(accountId: Int) -> Int? {
        guard let liveDir = accountDir(accountId: accountId) else { return nil }
        var count = 0
        var anyReadable = false
        for dayKey in dayKeys(in: liveDir) {
            guard let entries = loadDayFile(dayKey: dayKey, directory: liveDir) else { continue }
            anyReadable = true
            count += entries.count
        }
        return anyReadable ? count : nil
    }

    // MARK: - 存档完整性标记（C3 门控；C2 完整度工作的消费侧）
    //
    // 完整性标记是“本次存档是一次成功全量同步的完整快照”的唯一凭证：
    //   - 只在整批写盘全部成功后写（commitFullSync，或分批收尾 finishDiaryRun
    //     经 verifyDiaryFinalState 校验通过后写；任一步失败即删标记，不写）；
    //   - 标记含账号与总篇数；读存档时逐日解码并核对总数，对不上即视为不完整；
    //   - upsert/remove/单日写透经 saveDay 的计数差自动维护标记计数；
    //   - 退出/401 清盘（purgeAccount 整目录删）时标记随目录消失。
    // 没有标记、标记账号不符、任一日损坏、总数对不上——一律不认存档完整，
    // 调用方回落网络拉取，绝不把缺页/写盘失败当成“确实只有这些日记”。
    // r17-C2（#1069）已合入：状态文件（BearySyncStateStore，complete/partial）
    // 与本标记并存——标记是“存档完整可读”的读侧凭证，状态文件是“最近一次
    // 同步跑完没有”的排障记录；两者口径一致（complete 当且仅当标记在）。
    static let completionMarkerName = "complete.marker"

    /// 完整性标记内容（JSON，单文件原子写）。
    struct EntrySyncCompletion: Codable {
        var accountId: Int
        var entryCount: Int
        var syncedAtMs: Int
    }

    static func completionMarkerURL(accountId: Int) -> URL? {
        guard let dir = accountDir(accountId: accountId) else { return nil }
        return dir.appendingPathComponent(completionMarkerName)
    }

    static func loadCompletion(accountId: Int) -> EntrySyncCompletion? {
        guard let url = completionMarkerURL(accountId: accountId),
              let data = try? Data(contentsOf: url) else { return nil }
        return decodePlain(EntrySyncCompletion.self, from: data)
    }

    /// Exposure proof for the single physical diary archive. A logical
    /// signed-in account never changes the marker's physical bucket ID.
    /// An unsupported schema cannot authorize content exposure.
    static func strictLocalCompletionMarker(from data: Data) -> EntrySyncCompletion? {
        guard !BearyStoreSchema.isNewerThanSupported(data),
              let marker = decodePlain(EntrySyncCompletion.self, from: data),
              marker.accountId == localBucketAccountId, marker.entryCount >= 0 else { return nil }
        return marker
    }

    static func loadStrictLocalCompletionMarker(accountId: Int) -> EntrySyncCompletion? {
        guard let url = completionMarkerURL(accountId: accountId),
              let bytes = try? Data(contentsOf: url) else { return nil }
        return strictLocalCompletionMarker(from: bytes)
    }

    /// 存档是否可确认为完整：标记存在且账号相符（篇数核对在 loadAllEntries 里做）。
    static func isArchiveComplete(accountId: Int) -> Bool {
        loadCompletion(accountId: accountId) != nil
    }

    /// 写完整性标记（分批收尾 finishDiaryRun 校验通过后调；commitFullSync 内调）。
    /// 返回标记是否真正落盘：编码、建目录、写盘任一步失败均为 false——调用方
    /// 须把失败当收尾失败处理（磁盘满时标记落不了盘却记 complete，会让读档方
    /// 拒绝使用归档、本次启动又跳过自动同步）。
    @discardableResult
    static func writeCompletion(accountId: Int, entryCount: Int) -> Bool {
        guard let url = completionMarkerURL(accountId: accountId) else { return false }
        let marker = EntrySyncCompletion(
            accountId: localBucketAccountId,
            entryCount: entryCount,
            syncedAtMs: Date.nowMs
        )
        guard BearyStoreSchema.mayWrite(to: url),
              let data = encodeObjectPlain(marker) else { return false }
        do {
            try FileManager.ensureDirectory(at: url.deletingLastPathComponent())
            try data.writeAtomically(to: url)
            return true
        } catch {
            return false
        }
    }

    /// 删完整性标记（收尾任一步失败时调；半截盘不认完整）。
    static func removeCompletion(accountId: Int) {
        guard let url = completionMarkerURL(accountId: accountId) else { return }
        // D23：高版本标记不删（只读不写含删除）。
        guard BearyStoreSchema.mayWrite(to: url) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// 标记计数增量维护（saveDay 的日计数差、删帖空日文件的减数都走这里）：
    /// 无标记时不建标记（不完整存档不因局部写盘变成“完整”）；写回失败时
    /// 计数可能滞后，读侧的总数核对会挡下，不会误认完整。
    private static func adjustCompletionCount(accountId: Int, delta: Int) {
        guard var marker = loadCompletion(accountId: accountId), delta != 0 else { return }
        marker.entryCount = max(0, marker.entryCount + delta)
        marker.syncedAtMs = Date.nowMs
        guard let url = completionMarkerURL(accountId: accountId),
              BearyStoreSchema.mayWrite(to: url),
              let data = encodeObjectPlain(marker) else { return }
        do {
            try data.writeAtomically(to: url)
        } catch {
            NSLog("[BearyEntrySync] adjustCompletionCount write failed: error=%@", String(describing: error))
        }
    }

    /// 游客/本地桶完整性标记自愈：本地桶的全部内容就是本机写进去的
    /// 日文件，没有「同步没跑完的半截盘」一说——全部日文件可读时，
    /// 按 loadAllEntries 同口径（按 id 去重、nil id 全计）算总数写标记；
    /// 任一日不可读则不建标记（fail-closed，下次 saveDay 再试），
    /// 不把坏盘误认完整。saveDay/finalizeDay 空日删/cleanup 写盘成功后调。
    private static func healLocalBucketCompletion(accountId: Int) {
        guard let dir = accountDir(accountId: accountId) else { return }
        var seenIds = Set<String>()
        var total = 0
        for dayKey in dayKeys(in: dir) {
            guard let entries = loadDay(accountId: accountId, dayKey: dayKey) else { return }
            for entry in entries {
                if let id = entry.id {
                    if seenIds.contains(id) { continue }
                    seenIds.insert(id)
                }
                total += 1
            }
        }
        _ = writeCompletion(accountId: accountId, entryCount: total)
    }

    // MARK: - 归档修订号（搜索增量更新的快查门）
    //
    // 活盘日内容每变一次 +1：saveDay 写透、commitFullSync 换盘、
    // finalizeDay 删空日文件、cleanupDaysNotIn 清旧日文件——搜索只读
    // 修订号就能判断存档变没变，不必每查都读全量、算全量指纹。
    // 修订号文件放活盘目录内（revision.marker，与 complete.marker 同款
    // 命名）：换盘时随活盘走——staging 里没有，换盘后读不到即 0，下一次
    // 搜索重建；.bak 恢复时带回旧修订号，与恢复的内容一致。文件名不以
    // .json 结尾，loadAllEntries / dayKeys / cleanup 的日文件枚举都
    // 碰不到它。老存档（本改动前建的）没有该文件，读不到按 0 计，首次
    // 搜索即重建，此后正常递增。写盘失败不记修订号；计数只增不减，
    // 读-改-写进同一把锁，防并发写盘丢计数。
    static let revisionMarkerName = "revision.marker"

    /// 归档修订号内容（JSON，单文件原子写）。
    struct ArchiveRevision: Codable {
        var revision: Int
    }

    static func revisionMarkerURL(accountId: Int) -> URL? {
        guard let dir = accountDir(accountId: accountId) else { return nil }
        return dir.appendingPathComponent(revisionMarkerName)
    }

    /// 读归档修订号：无文件/损坏按 0 计（老存档与换盘后的新活盘都从 0 起，
    /// 调用方按“与上次见到的不一致即重建”处理，不会误认未变）。
    static func archiveRevision(accountId: Int) -> Int {
        guard let url = revisionMarkerURL(accountId: accountId),
              let data = try? Data(contentsOf: url),
              let record = decodePlain(ArchiveRevision.self, from: data) else { return 0 }
        return max(0, record.revision)
    }

    // revision.marker is replaced atomically. A decoded revision belongs only
    // to this file, or to the containing directory for a legacy missing marker.
    struct TagMarkerIdentity: Equatable {
        fileprivate let directory: SampleNode?
        fileprivate let marker: SampleNode

        static func capture(_ url: URL) -> Self? {
            guard let marker = SampleNode.read(url) else { return nil }
            if case .file = marker { return Self(directory: nil, marker: marker) }
            guard marker == .absent,
                  let directory = SampleNode.read(url.deletingLastPathComponent()) else { return nil }
            switch directory {
            case .directory, .absent: return Self(directory: directory, marker: marker)
            case .file: return nil
            }
        }

        func verifiedRevision(_ url: URL) -> Int? {
            guard !Thread.isMainThread, Self.capture(url) == self else { return nil }
            if marker == .absent { return 0 }
            guard let data = try? Data(contentsOf: url),
                  let value = BearyEntrySyncStore.decodePlain(ArchiveRevision.self, from: data),
                  value.revision >= 0, Self.capture(url) == self else { return nil }
            return value.revision
        }
    }

    private static let revisionLock = NSLock()

    /// 活盘日内容变化后记一次修订号（只增不减；写失败记诊断日志——修订号滞后
    /// 时搜索侧指纹门仍会挡下，不会误认未变）。
    /// 修订号取 max(旧值+1, 当前毫秒)：换盘/恢复 .bak 时标记文件随活盘
    /// 走、读不到按 0 计，旧口径 +1 会把修订号重置回小值，可能与搜索
    /// 索引里存的旧修订号撞等，索引凭“相等”跳过重建、查 stale 表恒空
    /// （2026-12-16 搜索恒空）。毫秒底保证重置后也严格大于任何旧值。
    private static func bumpRevision(accountId: Int) {
        revisionLock.lock()
        let next = max(archiveRevision(accountId: accountId) + 1, Date.nowMs)
        if let url = revisionMarkerURL(accountId: accountId),
           BearyStoreSchema.mayWrite(to: url),
           let data = encodeObjectPlain(
               ArchiveRevision(revision: next)) {
            try? FileManager.ensureDirectory(at: url.deletingLastPathComponent())
            do {
                try data.writeAtomically(to: url)
            } catch {
                NSLog("[BearyEntrySync] bumpRevision write failed: revision=%d error=%@", next, String(describing: error))
            }
        }
        revisionLock.unlock()
        // 活盘已变才走到这里（标记写失败也算变了）：解锁后广播，
        // 手表／小组件合并刷新（接收方去抖，全量写盘不逐次刷）。
        BearyBroadcast.post(
            name: .bearyLocalEntriesDidChange, object: nil,
            userInfo: ["accountId": accountId])
    }

    /// 按北京日分组的结果。skippedCount = 无法归日的条目数（缺 createdAt、
    /// 缺 id、或时间戳算不出北京日）——第四轮增量 04：有跳过即数据异常，
    /// 编排层据此终止带删除行为的收尾（不重写精确集合、不清旧日文件、
    /// 不记已同步），只保留已落盘的有效页。
    struct GroupedDays {
        var grouped: [String: [Entry]] = [:]
        var skippedCount: Int = 0
    }

    /// 按篇时区日分组（2026-11-21 v20 §二：每篇按其自身时区定日组；无法归日的条目跳过并计数，不静默丢弃）。
    /// 组内按服务端序重排：created_at DESC, id DESC。
    static func groupByDay(_ entries: [Entry]) -> GroupedDays {
        var result = GroupedDays()
        // D24：分组前钳未来时间戳，条目落钳后日期文件；
        // 分页游标在调用方取原页末条原始值，不受影响。
        for entry in entries.map({ BearyClockClamp.entry($0) }) {
            guard let createdAt = entry.createdAt, entry.id != nil,
                  let dayKey = BearyBeijingDay.dayKey(ofMs: createdAt, tzName: entry.tzName) else {
                // 5-30：静默丢条改记一条日志——若服务端某天漏发或改名字段，
                // 联调时能从日志发现，而不是无声少篇。
                BearyLog.debug(tag: "BearyEntrySync", "groupByDay dropped entry without createdAt or id: id=%@", entry.id ?? "-")
                result.skippedCount += 1
                continue
            }
            result.grouped[dayKey, default: []].append(entry)
        }
        for key in result.grouped.keys {
            result.grouped[key]?.sort { (a, b) in
                if a.createdAt != b.createdAt { return (a.createdAt ?? 0) > (b.createdAt ?? 0) }
                return (a.id ?? "") > (b.id ?? "")
            }
        }
        return result
    }

    /// 全量同步提交：仅在整批翻页成功后调用。发布路径是 staging → 校验 → 换盘：
    /// 新版本先写进 staging 桶并逐文件回读校验，任一写/校验失败即删 staging
    /// 返回 false，活盘（上一份完整版本）原样不动；校验全过才换盘
    /// （活盘 → .bak 保留上一份完整版本，staging → 活盘）。
    /// 空日约定（与回收站桶对齐）：旧活盘里有文件、当次同步里已无该日时，
    /// staging 里写空数组文件（= 已同步、该日为空），不再删文件——文件缺失
    /// 只代表从未同步/写盘失败，与确认空可区分。
    /// 换盘中途崩溃时活盘可能缺失，下次 commit/kick 先 recoverIfNeeded：
    /// 活盘缺失且 .bak 存在即把 .bak 搬回活盘。
    /// 返回 false 时调用方不记已同步、状态记 partial，下次 kick 重跑。
    /// r17-C2 契约变更（相对第四轮审计 02）：全有或全无——任一日写盘失败
    /// 时好日期也不发布（活盘原样不动），而不是“好日期照常落盘”；完整性
    /// 标记只在换盘成功后写（总数 = 本批总篇数），失败时删标记。
    @discardableResult
    static func commitFullSync(accountId: Int, grouped: [String: [Entry]]) -> Bool {
        guard let liveDir = accountDir(accountId: accountId),
              let staging = stagingDir(accountId: accountId),
              let backup = backupDir(accountId: accountId),
              SampleNode.read(liveDir) != nil, SampleNode.read(backup) != nil else { return false }
        recoverIfNeeded(accountId: accountId)
        guard let liveNode = SampleNode.read(liveDir), let backupNode = SampleNode.read(backup) else { return false }
        // A blocker is not a replacement archive. Keep both paths if recovery
        // could not restore a missing live directory or a file blocks it.
        if backupNode != .absent {
            guard case .directory = liveNode else { return false }
        }
        // D23：活盘是高版本写的整盘只读，不换盘、不删标记。
        guard !liveArchiveIsNewerSchema(accountId: accountId) else { return false }
        // 旧 staging 是上次中断的残留，先清掉。
        try? FileManager.default.removeItem(at: staging)
        do {
            try FileManager.ensureDirectory(at: staging)
        } catch {
            removeCompletion(accountId: accountId)
            return false
        }
        // 旧活盘里有、当次无的日 = 本次同步已确认为空，写空数组文件保留约定。
        let oldKeys = dayKeys(in: liveDir)
        // 142 旧图仍全失败同类补漏：本方法直写 staging，不经 saveDay
        // 的媒体保值（saveDay 注释称本方法走它，实则没有）——拉回的
        // 剥空/旧 key 版整表换盘会把活盘哈希版盖掉、再轮换一次连
        // .bak 里的哈希版一起灭失。写 staging 前逐篇拿旧活盘、再拿
        // .bak 叠哈希媒体，口径同 overlayingLocalHashMedia。
        var grouped = grouped
        for dayKey in Array(grouped.keys) {
            guard var entries = grouped[dayKey] else { continue }
            var oldById: [String: Entry] = [:]
            for entry in loadDayFile(dayKey: dayKey, directory: liveDir) ?? [] {
                if let id = entry.id { oldById[id] = entry }
            }
            var backupById: [String: Entry] = [:]
            for entry in loadDayFile(dayKey: dayKey, directory: backup) ?? [] {
                if let id = entry.id { backupById[id] = entry }
            }
            for index in entries.indices {
                entries[index].songMetadata = nil
                guard let id = entries[index].id else { continue }
                if let old = oldById[id] {
                    entries[index] = preservingLocalQuoteProjection(entries[index], local: old)
                    entries[index] = overlayingLocalHashMedia(entries[index], local: old)
                }
                if !(entries[index].images ?? []).contains(where: { isContentHashMediaKey($0) }),
                   let backupEntry = backupById[id] {
                    entries[index] = overlayingLocalHashMedia(entries[index], local: backupEntry)
                }
            }
            grouped[dayKey] = entries
        }
        // MCP 止血：整批换盘是同步清理的一种——本地独有／收藏／
        // 上锁／暗格副本不在本批集合里也不删，并回 staging；
        // 同 id 按版本指纹基线判定（本地已编辑胜／服务端已更新胜，
        // 见 mergingLocalOnlyEntries），不恒以本批版覆盖。
        let protected = protectedLocalEntries(accountId: accountId)
        if !protected.isEmpty {
            var groupedIds = Set(grouped.values.flatMap { $0 }.compactMap { $0.id })
            for entry in protected {
                guard let entryId = entry.id, !entryId.isEmpty,
                      let createdAt = entry.createdAt,
                      let dayKey = BearyBeijingDay.dayKey(ofMs: createdAt, tzName: entry.tzName)
                else { continue }
                if groupedIds.contains(entryId) {
                    if let index = grouped[dayKey]?.firstIndex(where: { $0.id == entryId }),
                       let incoming = grouped[dayKey]?[index] {
                        grouped[dayKey]?[index] = mergingLocalOnlyEntries(
                            into: [incoming], existing: [entry]).first ?? incoming
                    }
                } else {
                    grouped[dayKey, default: []].append(entry)
                    groupedIds.insert(entryId)
                }
            }
        }
        var receipts: [String: DayWriteReceipt] = [:]
        for (dayKey, entries) in grouped {
            guard let receipt = saveDayToDirectory(dayKey: dayKey, entries: entries, directory: staging) else {
                try? FileManager.default.removeItem(at: staging)
                removeCompletion(accountId: accountId)
                return false
            }
            receipts[dayKey] = receipt
        }
        for dayKey in oldKeys where grouped[dayKey] == nil {
            guard let receipt = saveDayToDirectory(dayKey: dayKey, entries: [], directory: staging) else {
                try? FileManager.default.removeItem(at: staging)
                removeCompletion(accountId: accountId)
                return false
            }
            receipts[dayKey] = receipt
        }
        // No count-only proof or tolerant fallback may publish staging.
        guard verifyStagedDayReceipts(directory: staging, receipts: receipts) else {
            try? FileManager.default.removeItem(at: staging)
            removeCompletion(accountId: accountId)
            return false
        }
        // 换盘：活盘 → .bak（保留上一份完整版本），staging → 活盘。
        BearyPeoplePublicationFence.shared.begin()
        defer { BearyPeoplePublicationFence.shared.end() }
        guard stagePendingRefetch(from: liveDir, to: staging),
              SampleNode.read(liveDir) == liveNode, SampleNode.read(backup) == backupNode else {
            try? FileManager.default.removeItem(at: staging)
            if case .directory = liveNode, SampleNode.read(liveDir) == liveNode {
                removeCompletion(accountId: accountId)
            }
            return false
        }
        let liveExists = liveNode != .absent
        do {
            if backupNode != .absent { try FileManager.default.removeItem(at: backup) }
            if liveExists { try FileManager.default.moveItem(at: liveDir, to: backup) }
        } catch {
            try? FileManager.default.removeItem(at: staging)
            removeCompletion(accountId: accountId)
            return false
        }
        do {
            try FileManager.default.moveItem(at: staging, to: liveDir)
        } catch {
            // 换盘第二步失败：尽量把 .bak 搬回活盘，旧版本仍可读。
            if liveExists {
                try? FileManager.default.moveItem(at: backup, to: liveDir)
            }
            removeCompletion(accountId: accountId)
            return false
        }
        // 换盘成功：活盘整批换新，记一次修订号（staging 里没有修订号文件，
        // 换盘后的活盘读不到即 0，本次 +1 即 1；下一次搜索重建索引）。
        bumpRevision(accountId: accountId)
        // 整批写盘全部成功：写完整性标记（总数 = 本批总篇数）；标记落盘失败
        // 同样算提交失败（半截盘不认完整，下次重跑再对齐）。
        let total = grouped.values.reduce(0) { $0 + $1.count }
        guard writeCompletion(accountId: accountId, entryCount: total) else {
            removeCompletion(accountId: accountId)
            return false
        }
        return true
    }

    /// 媒体 key 是不是本地内容哈希（sha256 十六进制 64 位，与
    /// BearyCloudKitSync.isContentHash 同口径；本文件编进单测 target、
    /// 不引 CloudKit 文件，故在此自带一份，改口径须两处同改）。
    static func isContentHashMediaKey(_ key: String) -> Bool {
        guard key.count == 64 else { return false }
        return key.allSatisfy { $0.isHexDigit }
    }

    /// 本地哈希媒体叠加（140 照片全加载失败止血）：entry 是服务端回包
    /// ／拉回版（媒体还引用服务端旧 key，副本可能已被历史迁移删掉），
    /// local 是本机日文件版（媒体已转本地哈希引用、字节在内容缓存）。
    /// local 确为哈希版且不比 entry 旧（或带本地独有／只留本机标记）
    /// 时，把媒体字段整组换成本地版；其余情形原样返回 entry。
    /// 判定从严，防误伤真编辑：
    ///   - 图片：local 至少一张哈希、entry 里的哈希 key 都是 local 的
    ///     子集（entry 没带另一套哈希媒体）、两边图片组不相等。
    ///     不要求张数相等（141 旧图仍全失败真因）：服务端删副本时
    ///     把 key 从服务端行剥掉，回包／拉回版图片组是空或子集，
    ///     张数相等条件把读侧叠加、saveDay 保值、.bak 恢复三道
    ///     防线一起打穿，哈希版明明在本机却叠不回去；
    ///   - 视频／封面：local 是哈希、entry 是服务端 key 或为空；
    ///   - entry 严格更新（updatedAt 更大）即真新版，不叠（对端改图
    ///     ／删图后 updatedAt 必更大，由历史迁移再转一轮）；local 带
    ///     localOrigin／deviceOnly 时本地版权威，不看 updatedAt。
    /// saveDay 保值、读侧回包叠加（BearyDiaryLock）、.bak 恢复共用。
    static func overlayingLocalHashMedia(_ entry: Entry, local: Entry) -> Entry {
        let localAuthoritative = local.isLocalOnly
        guard localAuthoritative
                || (local.updatedAt ?? 0) >= (entry.updatedAt ?? 0) else { return entry }
        var result = entry
        let localImages = local.images ?? []
        let entryImages = entry.images ?? []
        if !localImages.isEmpty,
           localImages.contains(where: { isContentHashMediaKey($0) }),
           localImages != entryImages,
           Set(localImages) != Set(entryImages),
           entryImages.count <= localImages.count,
           entryImages.allSatisfy({ !isContentHashMediaKey($0) || localImages.contains($0) }) {
            result.images = local.images
            result.imgDims = local.imgDims
            result.liveVideos = local.liveVideos
        } else if let localLive = local.liveVideos, !localLive.isEmpty,
                  localLive.values.contains(where: { isContentHashMediaKey($0) }),
                  localLive != entry.liveVideos,
                  (entry.liveVideos ?? [:]).values.allSatisfy({ !isContentHashMediaKey($0) }) {
            // 图片组已是哈希版、实况组还停在旧 key（服务端剥 key 时
            // live_videos 一并剥）：单独把实况组叠回去。
            result.liveVideos = local.liveVideos
        }
        if let localVideo = local.videoKey, isContentHashMediaKey(localVideo),
           entry.videoKey.map({ !isContentHashMediaKey($0) }) ?? true {
            result.videoKey = local.videoKey
            result.videoUrl = local.videoUrl
        }
        if let localPoster = local.videoPosterKey, isContentHashMediaKey(localPoster),
           entry.videoPosterKey.map({ !isContentHashMediaKey($0) }) ?? true {
            result.videoPosterKey = local.videoPosterKey
            result.videoPosterUrl = local.videoPosterUrl
        }
        return result
    }

    /// 媒体恢复路（140 照片全加载失败止血）：历史迁移转好的哈希版
    /// 条目被旧服务端版盖回后，活盘只剩服务端旧 key，但上一份完整
    /// 版本（.bak 桶）里可能还留着哈希版——逐日扫 .bak，把哈希媒体
    /// 恢复回活盘同 id 条目（字节在 Caches/icloud-media 内容缓存，
    /// 靠哈希引用找回），恢复篇置 localOrigin 并 bump updatedAt，
    /// 随 iCloud／局域网／WebDAV 同步路把哈希版带出去、不再被旧版
    /// 盖回。只恢复媒体字段，不动正文等其余字段；活盘版严格更新
    /// 的篇不恢复（真编辑优先，口径见 overlayingLocalHashMedia）。
    /// 返回恢复篇数。同步读盘，调用方须在后台队列调，且写盘须与
    /// 同步轮次串行（迁移扫经 runDiaryDiskWrite 调本函数）。
    @discardableResult
    static func recoverHashMediaFromBackup(accountId: Int, authorized: () -> Bool = { true }) -> Int {
        guard let backup = backupDir(accountId: accountId),
              let live = accountDir(accountId: accountId) else { return 0 }
        var restored = 0
        for dayKey in dayKeys(in: backup) {
            guard let backupEntries = loadDayFile(dayKey: dayKey, directory: backup),
                  var liveEntries = loadDayFile(dayKey: dayKey, directory: live) else { continue }
            var backupById: [String: Entry] = [:]
            for entry in backupEntries {
                if let id = entry.id { backupById[id] = entry }
            }
            var changed = false
            for index in liveEntries.indices {
                guard let id = liveEntries[index].id,
                      let backupEntry = backupById[id] else { continue }
                let recovered = overlayingLocalHashMedia(liveEntries[index], local: backupEntry)
                guard recovered.images != liveEntries[index].images
                        || recovered.liveVideos != liveEntries[index].liveVideos
                        || recovered.videoKey != liveEntries[index].videoKey
                        || recovered.videoPosterKey != liveEntries[index].videoPosterKey
                else { continue }
                var entry = recovered
                entry.localOrigin = true
                entry.updatedAt = max(Date.nowMs, (liveEntries[index].updatedAt ?? 0) + 1)
                liveEntries[index] = entry
                changed = true
                restored += 1
            }
            if changed {
                guard authorized() else { break }
                _ = saveDay(accountId: accountId, dayKey: dayKey, entries: liveEntries)
            }
        }
        return restored
    }

    /// 孤儿字节找回（142 旧图仍全失败）：活盘与 .bak 的哈希引用都
    /// 已被剥空版盖掉时，字节还以孤儿形态躺在媒体缓存里，条目上只
    /// 剩 imgDims（服务端剥 key 不剥 img_dims，张数与每张尺寸还在）。
    /// 调用方扫缓存给出全部哈希文件尺寸（hash -> [宽, 高]），本方法
    /// 扣掉活盘/.bak 仍引用的哈希，剩下的是孤儿；坏篇 = 图片组为空
    /// 或全是旧 key、且 imgDims 非空。自动挂回只认全局唯一解：该篇
    /// 尺寸多重集所需的每种尺寸，孤儿池里恰好只有所需张数、且没有
    /// 其他坏篇也需要这种尺寸——同尺寸撞车一律不挂（挂错篇是隐私
    /// 与内容错误，宁缺毋滥；对不上的留给人工认领，字节由调用方
    /// 先保全到非 Caches 区）。挂回整组、置 localOrigin 并 bump
    /// updatedAt，与 .bak 恢复同口径。返回 (挂回篇数, 坏篇数, 孤儿数)
    /// 供调用方记诊断计数。同步读盘，调用方须在后台队列调，且写盘
    /// 须与同步轮次串行（迁移扫经 runDiaryDiskWrite 调本函数）。
    @discardableResult
    static func rescueOrphanHashMedia(
        accountId: Int, cacheHashDims: [String: [Int]], authorized: () -> Bool = { true }
    ) -> (reattached: Int, broken: Int, orphans: Int) {
        guard let live = accountDir(accountId: accountId) else { return (0, 0, 0) }
        // 仍被引用的哈希（活盘 + .bak 全日）：不是孤儿。
        var referenced: Set<String> = []
        var liveByDay: [String: [Entry]] = [:]
        for dayKey in dayKeys(in: live) {
            let entries = loadDayFile(dayKey: dayKey, directory: live) ?? []
            liveByDay[dayKey] = entries
            for entry in entries {
                for key in entry.images ?? [] where isContentHashMediaKey(key) { referenced.insert(key) }
                for key in (entry.liveVideos ?? [:]).values where isContentHashMediaKey(key) { referenced.insert(key) }
                if let key = entry.videoKey, isContentHashMediaKey(key) { referenced.insert(key) }
                if let key = entry.videoPosterKey, isContentHashMediaKey(key) { referenced.insert(key) }
            }
        }
        if let backup = backupDir(accountId: accountId) {
            for dayKey in dayKeys(in: backup) {
                for entry in loadDayFile(dayKey: dayKey, directory: backup) ?? [] {
                    for key in entry.images ?? [] where isContentHashMediaKey(key) { referenced.insert(key) }
                }
            }
        }
        let orphanDims = cacheHashDims.filter { !referenced.contains($0.key) && $0.value.count == 2 }
        // 坏篇清单：(dayKey, index, 尺寸多重集)。
        struct Broken { let dayKey: String; let index: Int; let dims: [[Int]] }
        var broken: [Broken] = []
        for (dayKey, entries) in liveByDay {
            for (index, entry) in entries.enumerated() {
                let images = entry.images ?? []
                guard !images.contains(where: { isContentHashMediaKey($0) }),
                      let imgDims = entry.imgDims, !imgDims.isEmpty else { continue }
                let dims = imgDims.values.filter { $0.count == 2 }
                guard dims.count == imgDims.count else { continue }
                broken.append(Broken(dayKey: dayKey, index: index, dims: dims))
            }
        }
        guard !broken.isEmpty, !orphanDims.isEmpty else {
            return (0, broken.count, orphanDims.count)
        }
        // 每种尺寸：孤儿张数、需要它的坏篇集合。
        func dimKey(_ dims: [Int]) -> String { "\(dims[0])x\(dims[1])" }
        var orphansByDim: [String: [String]] = [:]
        for (hash, dims) in orphanDims { orphansByDim[dimKey(dims), default: []].append(hash) }
        var needersByDim: [String: Set<Int>] = [:]
        for (brokenIndex, item) in broken.enumerated() {
            for dims in item.dims { needersByDim[dimKey(dims), default: []].insert(brokenIndex) }
        }
        var reattached = 0
        var changedDays: Set<String> = []
        for (brokenIndex, item) in broken.enumerated() {
            // 全局唯一解：每种所需尺寸只有本篇需要、孤儿恰好够张数。
            var neededByDim: [String: Int] = [:]
            for dims in item.dims { neededByDim[dimKey(dims), default: 0] += 1 }
            var hashes: [String] = []
            var unique = true
            for (key, needed) in neededByDim {
                guard needersByDim[key] == [brokenIndex],
                      let pool = orphansByDim[key], pool.count == needed else {
                    unique = false
                    break
                }
                hashes.append(contentsOf: pool.sorted())
            }
            guard unique, hashes.count == item.dims.count else { continue }
            guard let dayEntries = liveByDay[item.dayKey], dayEntries.indices.contains(item.index) else { continue }
            var entry = dayEntries[item.index]
            entry.images = hashes
            // imgDims 改按新哈希键重建（尺寸多重集与挂回组同源）。
            var newDims: [String: [Int]] = [:]
            for hash in hashes { newDims[hash] = orphanDims[hash] }
            entry.imgDims = newDims
            entry.localOrigin = true
            entry.updatedAt = max(Date.nowMs, (entry.updatedAt ?? 0) + 1)
            liveByDay[item.dayKey]?[item.index] = entry
            changedDays.insert(item.dayKey)
            reattached += 1
        }
        for dayKey in changedDays {
            guard authorized() else { break }
            _ = saveDay(accountId: accountId, dayKey: dayKey, entries: liveByDay[dayKey] ?? [])
        }
        return (reattached, broken.count, orphanDims.count)
    }

    /// 第四轮增量 01：分批持久化——把一页已分组的日记按 id 并入落盘日文件
    /// （同 id 按 updatedAt 最新者胜，见下 LWW），只做 additive 合并，绝不删任何旧条目
    /// （删帖/失效条目由收尾的 finalizeDay 清理）。任一日写盘失败即返回
    /// false（已并入的日照常保留，下次重跑再对齐）；返回 true 不代表本轮
    /// 已同步（收尾与完整性校验在编排层另做）。
    @discardableResult
    /// Identical physical owner and created-time, not just an ID shared
    /// with an ineligible display row. The metadata remains on the sidecar.
    private static func sameSongParent(_ row: Entry, _ primary: Entry, accountId: Int) -> Bool {
        BearyDiarySongSync.admits(row, accountId: accountId)
            && BearyDiarySongSync.admits(primary, accountId: accountId)
            && row.id == primary.id && row.createdAt == primary.createdAt
            && row.authorId == primary.authorId
    }

    static func cloudSongParents(accountId: Int, ids: Set<String>) -> [Entry]? {
        guard !ids.isEmpty else { return [] }
        guard let dir = accountDir(accountId: accountId) else { return nil }
        return strictReceiptEntries(in: dir, matching: ids, allowMissing: true)
    }

    static func songSyncRows(_ entries: [Entry], accountId: Int,
                             forCloudPage: Bool = false) -> [Entry]? {
        let manager = SessionManager.shared
        let session = manager.currentSessionGeneration
        let auth = manager.currentAuthEpoch
        let ownerGeneration = BearyPeoplePublicationFence.shared.rowOwnerGeneration
        let lanEpoch = BearySyncRouter.lanEpoch
        let stripped = entries.map { row -> Entry in var value = row; value.songMetadata = nil; return value }
        guard let recordIDs = BearyPublishedSongStore.syncRecordIDs() else { return nil }
        let counts = Dictionary(grouping: stripped.compactMap { $0.id }, by: { $0 })
        let candidates = stripped.filter {
            BearyDiarySongSync.admits($0, accountId: accountId)
                && recordIDs.contains($0.id ?? "") && counts[$0.id ?? ""]?.count == 1
        }
        guard !candidates.isEmpty else { return stripped }
        // iCloud pushes before finishDiaryRun writes its completion marker.
        // Use the same exact physical rows as inbound song receipts.
        func parents() -> [Entry]? {
            if forCloudPage {
                return strictReceiptEntries(accountId: accountId, matching: Set(candidates.compactMap(\.id)))
            }
            return strictSyncOwners(accountId: accountId)
        }
        guard let owner = BearyTombstonePropagation.CleanupAdmission.capture(accountId, scope: .transport),
              let source = RowSnapshot.capture(),
              let live = parents(),
              let blocked = BearyTombstoneStore.strictPeopleBlockedIds(accountId: accountId),
              let trash = BearyTrashSyncStore.strictPeopleTrashIds(accountId: accountId,
                    expectedSequence: source.trash, expectedPublication: source.publication) else { return nil }
        let ticket = owner.ticket
        let byID = Dictionary(grouping: live.compactMap { row -> (String, Entry)? in
            guard let id = row.id else { return nil }; return (id, row)
        }, by: { $0.0 })
        let admitted = candidates.compactMap { row -> Entry? in
            guard let id = row.id, !blocked.contains(id), !trash.contains(id),
                  let matches = byID[id], matches.count == 1,
                  sameSongParent(row, matches[0].1, accountId: accountId) else { return nil }
            return matches[0].1
        }
        guard !admitted.isEmpty else { return stripped }
        let legacy = songPurgeNamespaceEvidence() == .verified
        let ownerCurrent = {
            BearyLocalClearDurableState.acceptsLocalMutation(ticket)
                && session == manager.currentSessionGeneration
                && auth == manager.currentAuthEpoch
                && ownerGeneration == BearyPeoplePublicationFence.shared.rowOwnerGeneration
                && lanEpoch == BearySyncRouter.lanEpoch
        }
        guard owner.valid(accountId), ownerCurrent(), source.current(),
              let accepted = BearyLocalClearDurableState.withLocalMutation(ticket, {
                  BearyPublishedSongStore.syncRows(admitted, accountId: accountId,
                      allowLegacyBinding: legacy, ownerCurrent: ownerCurrent)
              }) ?? nil,
              owner.valid(accountId), ownerCurrent(), source.current() else { return nil }
        let acceptedByID = Dictionary(grouping: accepted.compactMap { row -> (String, Entry)? in
            guard let id = row.id, row.songMetadata != nil else { return nil }; return (id, row)
        }, by: { $0.0 })
        return stripped.map { row in
            var copy = row
            if let id = row.id, counts[id]?.count == 1,
               let matches = acceptedByID[id], matches.count == 1,
               sameSongParent(row, matches[0].1, accountId: accountId) {
                copy.songMetadata = matches[0].1.songMetadata
            }
            return copy
        }
    }

    static func mergeDayPage(accountId: Int, grouped: [String: [Entry]],
                             onSongCollision: (() -> Void)? = nil,
                             songAdmission: (() -> Bool)? = nil) -> Bool {
        // 本地墓碑拦复活（批1止血支3）：已删进本地回收站／已彻底
        // 删除的篇，远端旧副本拉回时整篇跳过——删除先写本地墓碑、
        // 传播在后，窗口期内任何一路拉取都不能把篇带回来。恢复
        // 先清桶再落盘，恢复篇不在墓碑集合里，照常合并。
        let tombstonedIds = Set((BearyTrashSyncStore.loadAll(accountId: accountId) ?? []).map { $0.id })
            .union(BearyTombstoneStore.ids(.purge, accountId: accountId))
        let songCounts = songAdmission == nil ? [:] : Dictionary(
            grouping: grouped.values.flatMap { $0.compactMap(\.id) }, by: { $0 })
        var committedSongs: [Entry] = []
        for (dayKey, entries) in grouped {
            let existing = loadDay(accountId: accountId, dayKey: dayKey) ?? []
            var byId: [String: Entry] = [:]
            for entry in existing { if let id = entry.id { byId[id] = entry } }
            var incomingSongs: [String: Entry] = [:]
            for raw in entries {
                var entry = raw
                entry.songMetadata = nil
                guard let id = entry.id else { continue }
                if tombstonedIds.contains(id) { continue }
                if songAdmission != nil, songCounts[id]?.count == 1,
                   BearyDiarySongSync.admits(raw, accountId: accountId),
                   let metadata = raw.songMetadata, metadata.isValid {
                    incomingSongs[id] = raw
                }
                if let local = byId[id] {
                    if entry.authorId == accountId, let prior = local.authorId, prior != accountId { return false }
                    // LWW（140 照片全加载失败止血）：本地版严格更新时
                    // 整篇保留本地，不被拉回的旧版盖回——历史迁移转好
                    // 的哈希版 bump 了 updatedAt，服务端／iCloud／LAN
                    // 旧副本（服务端旧 key）拉回不得覆盖；本地独有标记
                    // 也随之保留，等推阶段把新版带出去、拉回同版
                    // （updatedAt 相等且内容指纹相同）时才清除。同毫秒
                    // 内容不同按 BearySyncTieBreak 内容指纹字典序定
                    // 胜负（四路统一）：本地指纹大保留本地、拉回指纹
                    // 大以拉回版为准，两台设备必收敛同一版。
                    if BearySyncTieBreak.candidateWins(
                        candidateStamp: local.updatedAt ?? 0,
                        candidateKey: [contentFingerprint(local)],
                        existingStamp: entry.updatedAt ?? 0,
                        existingKey: [contentFingerprint(entry)]) {
                        continue
                    }
                    preserveConflictSnapshotIfNeeded(accountId: accountId, entryId: id, local: local, server: entry)
                }
                // 本页是远端（服务端／iCloud／LAN）拉回的集合：
                // 同 id 篇已在远端存在，本地独有标记显式清除
                // （saveDay 的 nil 沿用只给没带标记的本地回写）。
                // deviceOnly 篇整篇以本地为准的保护在 saveDay 里，
                // 不受此处影响。
                var pulled = entry
                pulled.localOrigin = false
                // visibility／isPublic 不随 iCloud 同步（映射不带），
                // 拉回版恒 nil：以本地为准保留，不被整篇覆盖洗掉。
                if let local = byId[id] {
                    pulled = preservingLocalQuoteProjection(pulled, local: local)
                    if pulled.visibility == nil { pulled.visibility = local.visibility }
                    if pulled.isPublic == nil { pulled.isPublic = local.isPublic }
                }
                byId[id] = pulled
            }
            var merged = Array(byId.values)
            // 无 id 的旧条目（历史写盘遗留）原样保留，不参与去重。
            merged.append(contentsOf: existing.filter { $0.id == nil })
            merged.sort { (a, b) in
                if a.createdAt != b.createdAt { return (a.createdAt ?? 0) > (b.createdAt ?? 0) }
                return (a.id ?? "") > (b.id ?? "")
            }
            if !saveDay(accountId: accountId, dayKey: dayKey, entries: merged,
                        primaryVerifiedRows: { rows in
                committedSongs.append(contentsOf: rows.compactMap { row in
                    guard let id = row.id, let incoming = incomingSongs[id],
                          sameSongParent(incoming, row, accountId: accountId) else { return nil }
                    var admitted = row
                    admitted.songMetadata = incoming.songMetadata
                    return admitted
                })
            }) { return false }
        }
        // One strict primary census for this page, after day receipts; a
        // duplicate on another day cannot inherit a song from the wire.
        if let songAdmission, !committedSongs.isEmpty {
            guard songAdmission(),
                  let owner = BearyTombstonePropagation.CleanupAdmission.capture(accountId, scope: .transport),
                  let source = RowSnapshot.capture(),
                  let live = strictReceiptEntries(accountId: accountId,
                      matching: Set(committedSongs.compactMap(\.id))),
                  let blocked = BearyTombstoneStore.strictPeopleBlockedIds(accountId: accountId),
                  let trash = BearyTrashSyncStore.strictPeopleTrashIds(accountId: accountId,
                        expectedSequence: source.trash, expectedPublication: source.publication) else { return false }
            let ticket = owner.ticket
            let byID = Dictionary(grouping: live.compactMap { row -> (String, Entry)? in
                guard let id = row.id else { return nil }; return (id, row)
            }, by: { $0.0 })
            let admitted = committedSongs.filter { row in
                guard let id = row.id, !blocked.contains(id), !trash.contains(id),
                      let matches = byID[id], matches.count == 1 else { return false }
                return sameSongParent(row, matches[0].1, accountId: accountId)
            }
            if !admitted.isEmpty {
                let manager = SessionManager.shared
                let session = manager.currentSessionGeneration
                let auth = manager.currentAuthEpoch
                let ownerGeneration = BearyPeoplePublicationFence.shared.rowOwnerGeneration
                let lanEpoch = BearySyncRouter.lanEpoch
                let legacy = songPurgeNamespaceEvidence() == .verified
                let ownerCurrent = {
                    BearyLocalClearDurableState.acceptsLocalMutation(ticket)
                        && session == manager.currentSessionGeneration && auth == manager.currentAuthEpoch
                        && ownerGeneration == BearyPeoplePublicationFence.shared.rowOwnerGeneration
                        && lanEpoch == BearySyncRouter.lanEpoch
                }
                guard songAdmission(), owner.valid(accountId), source.current(), ownerCurrent(),
                      BearyLocalClearDurableState.withLocalMutation(ticket, {
                          BearyPublishedSongStore.mergeSync(admitted, accountId: accountId,
                              onSongCollision: onSongCollision,
                              allowLegacyBinding: legacy, ownerCurrent: ownerCurrent)
                      }) == true, songAdmission(), owner.valid(accountId), source.current(), ownerCurrent() else { return false }
            }
        }
        return true
    }

    /// 同步冲突处理（Li 定：最新者胜，输掉的本地版先存快照、再被覆盖，绝不静默丢）：
    /// 服务端版胜（updatedAt 更大，或同毫秒内容指纹字典序胜）、且本机有未提交的本地编辑（编辑检查点）时，才是真冲突——
    /// 检查点里的文字与服务端版、本机落盘版的文字都不同，才把检查点版存为冲突快照。
    /// 纯快进（无检查点、或检查点文字与服务端一致、或服务端不更新）不建快照。
    /// 快照落盘失败不拦合并（检查点本身仍在，编辑器下次打开仍会提示恢复）。
    /// 注意：本机未提交编辑没有其他可查标记（本地归档只存服务端回显，见
    /// BearySearchViewController.mergedMine），检查点是唯一标记。
    private static func preserveConflictSnapshotIfNeeded(accountId: Int, entryId: String, local: Entry, server: Entry) {
        // 暗格／上锁／只留本机篇不进快照（2026-12-09 白名单，上锁与
        // 只留本机同口径）：输掉的本地版是隐私内容，不另存冲突快照副本。
        guard BearySyncConflictSnapshotStore.allowsDiarySnapshot(local, server) else { return }
        // 服务端严格更新，或同毫秒 tie-break 服务端指纹胜（本地版
        // 即将被覆盖）：两种都走下面的冲突快照判定，不静默丢。
        guard BearySyncTieBreak.candidateWins(
            candidateStamp: server.updatedAt ?? 0,
            candidateKey: [contentFingerprint(server)],
            existingStamp: local.updatedAt ?? 0,
            existingKey: [contentFingerprint(local)]) else { return }
        // 元操作（上锁／归档／置顶）与正文编辑共用 updatedAt 整篇胜负：
        // 对端只改了元标记、却带着旧正文整篇覆盖时，本机正文会被静默
        // 冲掉。元标记与正文同时不同即存本机版快照，不静默丢。
        // MCP 止血：本地版已偏离服务端基线（本地编辑过）、拉回版
        // 也偏离基线且更新——真双改，本地版存冲突快照再被覆盖，
        // 不静默丢（快照按正文＋标题指纹去重，重复合并幂等）。
        if let baseline = local.serverBaselineFingerprint,
           contentFingerprint(local) != baseline,
           contentFingerprint(server) != baseline,
           (local.content ?? "") != (server.content ?? "")
            || (local.title ?? "") != (server.title ?? "") {
            _ = BearySyncConflictSnapshotStore.saveConflictSnapshot(
                accountId: accountId, entryId: entryId,
                content: local.content ?? "", title: local.title)
            return
        }
        let metaDiffers = local.isArchived != server.isArchived
            || local.isFaceLocked != server.isFaceLocked
            || local.isPinned != server.isPinned
        let bodyDiffers = (local.content ?? "") != (server.content ?? "")
            || (local.title ?? "") != (server.title ?? "")
        if metaDiffers && bodyDiffers {
            _ = BearySyncConflictSnapshotStore.saveConflictSnapshot(
                accountId: accountId, entryId: entryId,
                content: local.content ?? "", title: local.title)
            return
        }
        guard let checkpoint = BearyDraftStore.loadEditCheckpoint(entryId: entryId, forAccount: accountId) else { return }
        let serverContent = server.content ?? ""
        let serverTitle = server.title ?? ""
        guard checkpoint.content != serverContent || (checkpoint.title ?? "") != serverTitle else { return }
        let localContent = local.content ?? ""
        let localTitle = local.title ?? ""
        guard checkpoint.content != localContent || (checkpoint.title ?? "") != localTitle else { return }
        let saved = BearySyncConflictSnapshotStore.saveConflictSnapshot(
            accountId: accountId, entryId: entryId, content: checkpoint.content, title: checkpoint.title)
        if !saved {
            BearyLog.debug(tag: "BearyEntrySync", "conflict snapshot save failed account=%d entry=%@", accountId, entryId)
        }
    }

    /// 收尾：把某日文件重写为本次同步拉到的精确集合（清掉服务端已删的旧条目）。
    /// preservedIds 是本地独有篇（deviceOnly／localOrigin／LAN 篇，见
    /// finishDiaryRun 的捞出口径）：不在拉到集合里也保留，不当已删清掉；
    /// 集合为空且无保留篇时删掉该日文件。写盘失败或文件里缺拉到的 id
    /// 时返回 false（编排层据此不记已同步、下次重跑）。
    @discardableResult
    static func finalizeDay(accountId: Int, dayKey: String, entryIds: Set<String>, preservedIds: Set<String> = []) -> Bool {
        guard let url = dayFileURL(accountId: accountId, dayKey: dayKey) else { return false }
        if entryIds.isEmpty && preservedIds.isEmpty {
            // D23：高版本日文件不删。
            guard BearyStoreSchema.mayWrite(to: url) else { return false }
            if FileManager.default.fileExists(atPath: url.path) {
                BearyPeoplePublicationFence.shared.begin()
                defer { BearyPeoplePublicationFence.shared.end() }
                do { try FileManager.default.removeItem(at: url) } catch { return false }
                // 空日文件删了：活盘内容变了，记一次修订号。
                bumpRevision(accountId: accountId)
                // 本地桶标记靠全量重扫对齐（见 saveDay），删文件不走
                // saveDay，这里补一次，免标记计数偏大。
                healLocalBucketCompletion(accountId: accountId)
            }
            return true
        }
        guard var entries = loadDay(accountId: accountId, dayKey: dayKey) else { return false }
        entries = entries.filter { entry in
            guard let id = entry.id else { return false }
            return entryIds.contains(id) || preservedIds.contains(id)
        }
        // 拉到的 id 须全在；保留篇是额外项，不计入此核对。
        let fetchedPresent = entries.filter { entry in
            guard let id = entry.id else { return false }
            return entryIds.contains(id)
        }
        guard fetchedPresent.count == entryIds.count else { return false }
        return saveDay(accountId: accountId, dayKey: dayKey, entries: entries)
    }

    /// 收尾清理：删掉不在本次同步拉到集合里的旧日文件（只认 YYYY-MM-DD.json
    /// 文件名，进度文件等其他文件不动）。未见日里有保留篇
    /// （preservedIds）时不删整日，只把该日重写为保留篇集合；未见日
    /// 文件读不出来时不删（里面可能有保留篇，删了真丢数据），记失败
    /// 下次重跑。任一删除／重写失败即返回 false。
    /// 账号桶不存在（本轮零日记）即无可清理，返回 true。
    @discardableResult
    static func cleanupDaysNotIn(accountId: Int, seenDayKeys: Set<String>, preservedIds: Set<String> = []) -> Bool {
        guard let dir = accountDir(accountId: accountId) else { return false }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { return true }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return false }
        BearyPeoplePublicationFence.shared.begin()
        defer { BearyPeoplePublicationFence.shared.end() }
        var ok = true
        var removedAny = false
        for name in names {
            guard name.hasSuffix(".json") else { continue }
            let dayKey = name.droppingJSONSuffix
            guard isDayKey(dayKey), !seenDayKeys.contains(dayKey) else { continue }
            if !preservedIds.isEmpty {
                guard let entries = loadDay(accountId: accountId, dayKey: dayKey) else {
                    // 读不出来：不删，保留篇可能在里面。
                    ok = false
                    continue
                }
                let kept = entries.filter { entry in
                    guard let id = entry.id else { return false }
                    return preservedIds.contains(id)
                }
                if !kept.isEmpty {
                    if kept.count != entries.count {
                        if !saveDay(accountId: accountId, dayKey: dayKey, entries: kept) { ok = false }
                    }
                    continue
                }
            }
            // D23：高版本日文件不删，记失败下次重跑（等升级）。
            guard BearyStoreSchema.mayWrite(to: dir.appendingPathComponent(name)) else {
                ok = false
                continue
            }
            do {
                try FileManager.default.removeItem(at: dir.appendingPathComponent(name))
                removedAny = true
            } catch { ok = false }
        }
        // 清掉旧日文件即活盘内容变了，记一次修订号（一次清理只记一次）。
        if removedAny {
            bumpRevision(accountId: accountId)
            healLocalBucketCompletion(accountId: accountId)
        }
        return ok
    }

    /// 桶内全部本地独有篇（deviceOnly／localOrigin）：直接逐日读日文件
    /// （不要求完整性标记——没完成过同步的本机也有本地独有篇；
    /// loadAllEntries 在无标记时回 nil，捞不到）。坏日跳过：收尾的
    /// cleanup 对读不出的未见日不删、finalize 对读不出的见日判失败，
    /// 坏日里的保留篇不会被本轮收尾删掉。
    static func localOnlyEntries(accountId: Int) -> [Entry] {
        guard let dir = accountDir(accountId: accountId) else { return [] }
        var out: [Entry] = []
        for dayKey in dayKeys(in: dir) {
            guard let entries = loadDay(accountId: accountId, dayKey: dayKey) else { continue }
            out.append(contentsOf: entries.filter { $0.isLocalOnlyEntry })
        }
        return out
    }

    /// 同步清理保留集（MCP 止血）：本地独有篇之外，已收藏／已上锁／
    /// 已进暗格的本地副本同样保留——MCP 篇只在服务端库、时间线直读，
    /// 本地副本是收藏列表／上锁遮罩／暗格列表的唯一数据源，同步路
    /// （iCloud／WebDAV／LAN）拉回集合里没有它不等于已删，收尾清理
    /// 删掉即收藏看不到、上锁失效、暗格消失。只收盘上真实存在的篇
    /// （收藏表里有 id 但盘上无副本的不计，免完整性标记计数虚高）。
    /// 坏日跳过同 localOnlyEntries 口径。
    static func protectedLocalEntries(accountId: Int) -> [Entry] {
        guard let dir = accountDir(accountId: accountId) else { return [] }
        let bookmarkedIds = Set(BearyBookmarkSyncStore.bookmarks(accountId: accountId).keys)
        var out: [Entry] = []
        var seenIds: Set<String> = []
        for dayKey in dayKeys(in: dir) {
            guard let entries = loadDay(accountId: accountId, dayKey: dayKey) else { continue }
            for entry in entries {
                guard entry.isLocalOnlyEntry || entry.isFaceLocked || entry.isArchived
                        || (entry.id.map { bookmarkedIds.contains($0) } ?? false)
                else { continue }
                if let entryId = entry.id, !entryId.isEmpty {
                    guard !seenIds.contains(entryId) else { continue }
                    seenIds.insert(entryId)
                }
                out.append(entry)
            }
        }
        return out
    }

    // MARK: - MCP 止血：版本指纹基线判定

    /// 内容指纹：只算同步往返保得住的内容字段（正文／标题／媒体
    /// 引用／标签／天气／位置／引用），不算 visibility／isPublic、
    /// updatedAt 与置顶／暗格／上锁／
    /// localOrigin 等元标记——上锁、收藏落本地只动元标记，指纹
    /// 不变，服务端之后真更新仍能判出。标签排序后算（编辑器回写
    /// 顺序漂移不算改内容），图片顺序即内容、原样算。字段带长度
    /// 前缀防分隔符撞车，SHA256 十六进制。
    static func contentFingerprint(_ entry: Entry) -> String {
        func num(_ value: Double?) -> String {
            value.map { String(format: "%.7f", $0) } ?? ""
        }
        let live = (entry.liveVideos ?? [:])
            .map { "\($0.key)=\($0.value)" }.sorted().joined(separator: ",")
        let fields: [String] = [
            entry.content ?? "",
            entry.title ?? "",
            (entry.images ?? []).joined(separator: ","),
            live,
            entry.videoKey ?? "",
            entry.videoPosterKey ?? "",
            entry.videoDuration.map(String.init) ?? "",
            (entry.tags ?? []).sorted().joined(separator: ","),
            entry.weather ?? "",
            entry.temperatureC.map(String.init) ?? "",
            entry.locationName ?? "",
            entry.locationDistrict ?? "",
            num(entry.locationLatitude),
            num(entry.locationLongitude),
            entry.locationCountry ?? "",
            entry.locationRegion ?? "",
            entry.locationCity ?? "",
            entry.locationStreet ?? "",
            entry.quoteId ?? "",
            // visibility／isPublic 不进指纹：iCloud 映射不写不读
            // 这两项（服务端旧字段），本地存量篇 visibility 非空、
            // 拉回版恒 nil，指纹恒不同会让同 updatedAt 的篇约
            // 一半本地胜、localOrigin 永不清、推判定相等不重推，
            // 待同步计数死锁不变（2026-12-21 真机）。指纹只算
            // 同步往返保得住的字段。
        ]
        let canonical = fields.map { "\($0.count):\($0)" }.joined(separator: "|")
        return SHA256.hash(data: Data(canonical.utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    /// 同 id 本地副本与服务端版的合并裁决（MCP 止血）。
    enum LocalServerMergeDecision: Equatable {
        /// 服务端版胜（本地没改过、或两版内容相同）。
        case server
        /// 本地版胜（只有本地改过、或无基线老分叉默认本地胜）。
        case local
        /// 真双改冲突，本地版更新、本地胜，服务端版存冲突快照。
        case conflictLocalWins
        /// 真双改冲突，服务端版更新、服务端胜，本地版存冲突快照。
        case conflictServerWins
    }

    /// 基线判定，不恒胜：本地副本须是 localOrigin（或 deviceOnly，
    /// 只留本机整篇本地权威）才有资格胜；普通同步副本同 id 一律
    /// 服务端版为准（收藏／上锁副本靠元标记叠加与清理保留，不靠
    /// 内容恒胜）。两版指纹相同取服务端版（元数据更新鲜）。
    /// 有基线：只有一边偏离基线即改过的那一边胜；两边都偏离且
    /// 互不相同是真双改，按 updatedAt 新者胜（与同步 LWW 同口径）。
    /// 无基线老分叉（本支之前本地编辑置 localOrigin 没记基线）：
    /// 默认本地胜，调用方合并时补记基线为当前服务端指纹，之后
    /// 服务端再改能判出双改。
    static func mergeDecision(local: Entry, server: Entry) -> LocalServerMergeDecision {
        if local.isDeviceOnly { return .local }
        guard local.isLocalOrigin else { return .server }
        let localFingerprint = contentFingerprint(local)
        let serverFingerprint = contentFingerprint(server)
        if localFingerprint == serverFingerprint { return .server }
        guard let baseline = local.serverBaselineFingerprint else { return .local }
        let localChanged = localFingerprint != baseline
        let serverChanged = serverFingerprint != baseline
        switch (localChanged, serverChanged) {
        case (true, false):
            return .local
        case (false, true), (false, false):
            return .server
        case (true, true):
            // 同毫秒双改按内容指纹字典序定胜负（BearySyncTieBreak
            // 四路统一）：不再本地恒胜，两台设备互换视角选同一版。
            return BearySyncTieBreak.candidateWins(
                candidateStamp: local.updatedAt ?? 0, candidateKey: [localFingerprint],
                existingStamp: server.updatedAt ?? 0, existingKey: [serverFingerprint])
                ? .conflictLocalWins : .conflictServerWins
        }
    }

    /// 收藏／上锁强制先落本地（MCP 止血）：盘上无此篇时把当前
    /// 显示版落成本地副本（localOrigin＋基线＝显示版指纹），收藏
    /// 列表读得到、上锁写得进、同步清理凭保留集不删；不发服务端
    /// PUT、不删服务器。盘上已有副本时不覆盖本地编辑——只有本地
    /// 指纹仍等于基线（没本地改过）且显示版已更新时才刷新副本
    /// 内容（保 localOrigin／上锁／暗格标记，基线推进到显示版）。
    /// 他人篇不落（authorId 与账号不符；游客桶不拦）。同步读盘
    /// 写盘，调用方须在后台／同步队列调（菜单收藏同上锁的同步
    /// 落盘口径除外，单日文件读写）。
    // Final page admission: all ACK IDs must still name unique physical
    // current rows; a stale/unknown/trashed row cannot authorize remote loss.
    struct MCPInboxReceipt {
        fileprivate let source: RowSnapshot
        fileprivate let retirement: UInt64
        func current() -> Bool {
            source.current() && BearyPeoplePublicationFence.shared.observesRow(
                publication: source.publication, checked: retirement)
        }
        func submitIfCurrent(_ start: () -> Bool) -> Bool {
            guard current() else { return false }
            var submitted = false
            let admitted = BearyTombstoneStore.performIfPeopleExposureCurrent(source.tombstones) {
                submitted = BearyPeoplePublicationFence.shared.performIfCurrent(source.publication,
                    retirement: retirement, start)
            }
            return admitted && submitted
        }
    }

    static func mcpInboxReceipt(accountId: Int, ids: Set<String>) -> MCPInboxReceipt? {
        let checked = BearyPeoplePublicationFence.shared.beforeRowCheck
        guard !Thread.isMainThread, !ids.isEmpty, let source = RowSnapshot.capture(),
              let blocked = BearyTombstoneStore.strictPeopleBlockedIds(accountId: accountId),
              blocked.isDisjoint(with: ids),
              let trash = BearyTrashSyncStore.strictPeopleTrashIds(accountId: accountId,
                  expectedSequence: source.trash, expectedPublication: source.publication),
              trash.isDisjoint(with: ids),
              let rows = strictReceiptEntries(accountId: accountId, matching: ids),
              rows.count == ids.count, Set(rows.compactMap(\.id)) == ids,
              rows.allSatisfy({ !$0.isPlaceholder && ($0.authorId == nil || $0.authorId == accountId) }), source.current() else { return nil }
        let receipt = MCPInboxReceipt(source: source, retirement: checked)
        return receipt.current() ? receipt : nil
    }

    // One strict MCP day read/installation using the existing publication
    // fence and its pinned physical destination. No display recovery is proof.
    // Only the single missing completion-count increment belonging to a
    // verified day rename is recoverable. No display or last-good projection.
    static func recoverDAVCount(_ journal:DAVRestoreJournal,entry:Entry,authorized:() -> Bool) -> Bool {
        let account = journal.binding.marker.account
        guard journal.phase == .prepared,let n = journal.beforeCount,n < Int.max,
              let marker = loadStrictLocalCompletionMarker(accountId:account),marker.entryCount == n,
              let dir = accountDir(accountId:account),let source = RowSnapshot.capture(),
              let all = strictReceiptEntries(in:dir,matching:nil,allowMissing:false),all.count == n+1,
              Set(all.compactMap(\.id)).count == all.count,
              sameModels(all.filter { $0.id == entry.id },[entry]),source.current(),authorized(),
              writeCompletion(accountId:account,entryCount:all.count) else { return false }
        return strictSyncOwners(accountId:account)?.count == all.count && authorized()
    }

    static func recoverDAVDay(_ days:DAVDayWriter,authorized:() -> Bool) -> Bool {
        do {
            guard let intent = try days.state().day else { return authorized() }
            let day = String(intent.primary.dropLast(5))
            guard isDayKey(day),day+".json" == intent.primary,let url = dayFileURL(accountId:days.account,dayKey:day),
                  let dir = accountDir(accountId:days.account),authorized() else { return false }
            try days.recover(primary:url) { old,new in
                guard authorized(),let marker = loadStrictLocalCompletionMarker(accountId:days.account),
                      marker.entryCount == old || marker.entryCount == new,
                      let actual = strictReceiptEntries(in:dir,matching:nil,allowMissing:false),actual.count == new,
                      Set(actual.compactMap(\.id)).count == new else { return false }
                if marker.entryCount != new {
                    guard authorized(),writeCompletion(accountId:days.account,entryCount:new) else { return false }
                }
                guard let markerURL = completionMarkerURL(accountId:days.account),DAVRestoreJournal.syncFile(markerURL) else { return false }
                return authorized() && strictSyncOwners(accountId:days.account)?.count == new
            }
            return authorized()
        } catch { return false }
    }
    static func restoreDAV(_ entry:Entry,days:DAVDayWriter,proof:DAVRestore,authorized:@escaping () -> Bool) -> Bool {
        let id = proof.marker.id,account = proof.marker.account
        guard let journal = proof.journal,journal.binding.marker == proof.marker,
              journal.matches(proof.expected,entry),
              proof.matches(account:account,id:id),entry.id == id,BearyWebDAV.owns(entry.authorId,account:account),
              entry.isContentExposable,!entry.isDeviceOnly,entry.isLocked != true,
              proof.source.current(),authorized(),
              let born = entry.createdAt,let day = BearyBeijingDay.dayKey(ofMs:born,tzName:entry.tzName),
              let url = dayFileURL(accountId:account,dayKey:day) else { return false }
        var live = strictSyncOwners(accountId:account)
        if live == nil {
            guard BearyTrashSyncStore.withDAVRestore(proof,finish:false,authorized:authorized,action:{
                recoverDAVCount(journal,entry:entry,authorized:authorized)
            }) else { return false }
            live = strictSyncOwners(accountId:account)
        }
        guard let rows = live else { return false }
        let found = rows.filter { $0.id == id }
        if journal.phase == nil {
            guard found.isEmpty,proof.source.current(),journal.advance(.prepared,count:rows.count,authorized:authorized) else { return false }
        }
        func verify() -> Bool {
            guard authorized(),let matches = strictReceiptEntries(accountId:account,matching:[id]) else { return false }
            return sameModels(matches,[entry]) && readCommittedEntry(accountId:account,candidate:entry)?.id == id
        }
        if found.isEmpty {
            guard let trash = BearyTrashSyncStore.completeExportItems(accountId:account) else { return false }
            if !trash.contains(where:{ $0.id == id }) || journal.phase != .prepared {
                _ = BearyTrashSyncStore.compensateDAVTrash(proof,entry:entry,authorized:authorized)
                return false // fresh row snapshot and remote proof required on the next attempt
            }
            guard journal.phase == .prepared,compareDAVDay(days:days,account:account,id:id,prior:nil,next:entry,restore:proof,authorized:authorized) else { return false }
        }
        guard verify(),DAVRestoreJournal.syncFile(url),let completion = completionMarkerURL(accountId:account),
              DAVRestoreJournal.syncFile(completion) else { return false }
        #if DEBUG
        if journal.stop?(.completionWrite) == true { return false }
        #endif
        guard journal.advance(.day,authorized:authorized) else { return false }
        return BearyTrashSyncStore.withDAVRestore(proof,finish:true,authorized:authorized,action:verify)
    }
    struct DAVRestore {
        let marker:BearyTombstoneStore.DAVDelete
        let expected:TrashItem
        let source:RowSnapshot
        var journal:DAVRestoreJournal? = nil
        let admit:(_ publication:() -> Bool) -> Bool
        func matches(account:Int,id:String) -> Bool {
            guard let snapshot = expected.entrySnapshot else { return false }
            return marker.account == account && marker.id == id && expected.id == id && expected.isContentExposable && expected.isSyncable &&
                snapshot.id == id && BearyWebDAV.owns(snapshot.authorId,account:account) &&
                snapshot.isContentExposable && snapshot.isSyncable
        }
    }
    struct MCPInboxDay {
        fileprivate let url: URL
        fileprivate let bytes: Data?
        fileprivate let target: SampleDestination
        fileprivate let source: RowSnapshot
        fileprivate let displayedRows: [Entry]
        fileprivate let authorized: () -> Bool
        fileprivate let restore:DAVRestore?

        final class Installation {
            var published = false
            var davID:String?
            var dav:DAVDayWriter?
            var count = 0
            var journal: BearyRestoreJournal?
            var restoring = false
        }
        let installation = Installation()

        fileprivate func install(_ rows: [Entry]) -> Bool {
            let staged:URL
            var dav:(DAVDayWriter,DAVDayWriter.Intent,SampleNode)?
            if let writer = installation.dav {
                var persisted = rows
                for i in persisted.indices { persisted[i].placeholder = nil }
                guard authorized(),target.directory.current,
                      let id = installation.davID,let data = BearyEntrySyncStore.davDayBytes(bytes,rows:persisted,id:id),
                      let intent = try? writer.prepare(primary:url,previous:bytes,bytes:data,count:installation.count,
                            nextCount:installation.count-displayedRows.count+rows.count) else { return false }
                staged = writer.dir.appendingPathComponent(intent.name)
                guard let node = SampleNode.read(staged),case .file = node else { return false }
                dav = (writer,intent,node)
            } else {
                staged = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            }
            defer { if dav == nil { try? FileManager.default.removeItem(at:staged) } }
            guard dav != nil || BearyEntrySyncStore.writeVerifiedDayFile(entries:rows,to:staged) != nil,
                  let intended = BearyEntrySyncStore.primaryDayBytes(at:staged),
                  dav.map({ BearyWebDAV.hash(intended) == $0.1.digest && SampleNode.read(staged) == $0.2 }) ?? true,
                  source.current(),authorized(),BearyEntrySyncStore.primaryDayBytes(at:url) == bytes,
                  SampleNode.read(url) == target.previous else { return false }
            var restore: BearyEditorPreparedFile?
            if installation.restoring {
                guard let plan = BearyEditorPreparedFile.prepareRestore(
                    source: staged, target: url, forceSwap: installation.journal != nil, isCurrent: authorized),
                      plan.hash == BearyCrypto.sha256Hex(intended) else { return false }
                if let journal = installation.journal {
                    guard journal.begin(plan, current: authorized) else { return false }
                }
                restore = plan
            }
            let fence = BearyPeoplePublicationFence.shared
            let checked = fence.beforeRowCheck
            let journal = installation.journal
            guard source.current(journal: journal), authorized() else { return false }
            var generation: Int?
            func publish() -> Bool {
                generation = fence.installRow(staged: staged, primary: url, publication: source.publication,
                                              checked: checked, createOnly: bytes == nil, target: target, restore: restore, journal: journal,dav:dav)
                #if DEBUG
                if generation != nil,dav?.0.pass(.renamed) == false { generation = nil }
                if generation != nil,self.restore?.journal?.stop?(.dayRename) == true { generation = nil }
                #endif
                return generation != nil
            }
            if let restore = self.restore {
                guard BearyTrashSyncStore.withDAVRestore(restore,finish:false,authorized:authorized,action:{
                    guard source.current(),authorized() else { return false }
                    return restore.admit(publish)
                }) else { return false }
            } else {
                _ = BearyTombstoneStore.performIfPeopleExposureCurrent(source.tombstones) { _ = publish() }
            }
            guard let generation else { return false }
            installation.published = true
            if let restore {
                defer { fence.notifyInstalledRow() }
                guard authorized(), source.current(at: generation, journal: journal), restore.restoreIntact,
                      BearyEntrySyncStore.primaryDayBytes(at: url) == intended, authorized() else {
                    if fence.undoRestore(restore, generation: generation, journal: journal) { installation.published = false }
                    return false
                }
                guard restore.finishRestore(commit: true) else { return false }
                // The exact primary and attachment index are now published.
                // Release before ordinary completion repair and revision bump.
                journal?.finish(true)
                return !BearyPaths.restoreAdmission.blocked
            }
            fence.notifyInstalledRow()
            return authorized() && fence.current() == generation &&
                BearyEntrySyncStore.primaryDayBytes(at: url) == intended
        }

        fileprivate func verified(_ rows: [Entry]) -> Bool {
            var expected = rows
            for i in expected.indices { expected[i].placeholder = nil }
            guard authorized(), let data = BearyEntrySyncStore.primaryDayBytes(at: url),
                  let actual = BearyStoreSchema.decodeArrayForCompleteExport(Entry.self, from: data, decoder: BearyJSON.decoder)
            else { return false }
            return BearyEntrySyncStore.sameModels(expected, actual) && authorized()
        }
    }

    static func restoreRevision(updated: Int?, created: Int?, existing: Bool, latest: Int) -> Int? {
        guard let raw = updated ?? (existing ? nil : created), raw > 0, raw <= latest else { return nil }
        return raw
    }

    // Only the validated package mapping or a verified persistent local copy
    // can supply a visual reference. Never fall back after a failed import.
    static func acceptsRestoreMedia(key: String, referenceCount: Int, installed: String?,
                                    localCopyVerified: @autoclosure () -> Bool) -> Bool {
        if referenceCount == 0 { return isContentHashMediaKey(key) && localCopyVerified() }
        guard referenceCount == 1, let installed, isContentHashMediaKey(installed) else { return false }
        return !isContentHashMediaKey(key) || key.lowercased() == installed
    }

    // A private trash snapshot must never become an ordinary item through
    // a newer deletion date, including when there is no voice to reconcile.
    static func permitsTrashRestore(_ incoming: TrashItem, replacing current: TrashItem?) -> Bool {
        guard !incoming.id.isEmpty, !incoming.isDeviceOnly, !incoming.isVaulted,
              !incoming.isSample else { return false }
        if let row = incoming.entrySnapshot {
            guard row.id == incoming.id, !row.isDeviceOnly, !row.isArchived,
                  !row.isPlaceholder, row.isFaceLocked == incoming.isFaceLocked,
                  row.faceLocked == nil || row.faceLocked == 0 || row.faceLocked == 1
            else { return false }
        }
        guard let current else { return true }
        guard current.id == incoming.id, !current.isVaulted, !current.isFaceLocked,
              !current.isDeviceOnly else { return false }
        if let row = current.entrySnapshot {
            guard row.id == current.id, !row.isDeviceOnly, !row.isArchived, !row.isFaceLocked,
                  incoming.entrySnapshot != nil else { return false }
        }
        return true
    }

    static func matchesRestoreOrigin(_ actual: Entry?, _ original: Entry?) -> Bool {
        switch (actual, original) {
        case (nil, nil): return true
        case let (.some(row), .some(prior)): return sameDisplayedRow(row, prior)
        default: return false
        }
    }

    // A backup revision is not permission to export a local-only row, or
    // to unlock a diary. Apply this regardless of whether it has audio.
    static func permitsBackupReplacement(_ current: Entry, with incoming: Entry) -> Bool {
        guard let id = current.id, !id.isEmpty, incoming.id == id,
              !current.isArchived, !current.isDeviceOnly, !current.isPlaceholder, !current.isSample,
              !incoming.isArchived, !incoming.isDeviceOnly, !incoming.isPlaceholder, !incoming.isSample,
              current.faceLocked == nil || current.faceLocked == 0 || current.faceLocked == 1,
              incoming.faceLocked == nil || incoming.faceLocked == 0 || incoming.faceLocked == 1
        else { return false }
        // Missing lock metadata is not proof of a locked backup.
        return !current.isFaceLocked || incoming.isFaceLocked
    }

    // Reuse the primary writer's exact day, retirement and tombstone CAS.
    // Its capture rejects a matching ID on a different day.
    static func captureRestoreDay(accountId: Int, incoming: Entry, expected: Entry?,
                                  authorized: @escaping () -> Bool) -> MCPInboxDay? {
        guard !incoming.isDeviceOnly, !incoming.isArchived, !incoming.isSample, !incoming.isPlaceholder,
              incoming.faceLocked == nil || incoming.faceLocked == 0 || incoming.faceLocked == 1,
              let id = incoming.id, !id.isEmpty, let created = BearyClockClamp.entry(incoming).createdAt,
              let day = BearyBeijingDay.dayKey(ofMs: created, tzName: incoming.tzName),
              let captured = captureMCPInboxDay(accountId: accountId, dayKey: day,
                                                entryId: id, authorized: authorized) else { return nil }
        let rows = captured.displayedRows.filter { $0.id == id }
        if let expected {
            guard rows.count == 1, let current = rows.first,
                  current.updatedAt == expected.updatedAt, current.createdAt == expected.createdAt,
                  current.authorId == expected.authorId, !current.isArchived, !current.isSample,
                  current.faceLocked == expected.faceLocked,
                  current.faceLockedAt == expected.faceLockedAt,
                  current.isDeviceOnly == expected.isDeviceOnly,
                  permitsBackupReplacement(current, with: incoming)
            else { return nil }
        } else if !rows.isEmpty { return nil }
        captured.installation.restoring = true
        return captured
    }

    // The caller is serialized by runDiaryDiskWriteSync. The slot rechecks the
    // physical day node, revision, publication and tombstone generation on install.
    static func compareDAVDay(days:DAVDayWriter,account:Int,id:String,prior:Entry?,next:Entry?,
                              restore:DAVRestore? = nil,authorized:@escaping () -> Bool) -> Bool {
        guard restore == nil || (next != nil && prior == nil && restore?.matches(account:account,id:id) == true && restore?.source.current() == true) else { return false }
        guard authorized(),let all = strictSyncOwners(accountId:account) else { return false }
        let found = all.filter { $0.id == id }
        guard found.count <= 1 else { return false }
        if sameModels(found,next.map { [$0] } ?? []) { return authorized() }
        guard sameModels(found,prior.map { [$0] } ?? []),let row = next ?? prior,
              row.id == id,let day = DAVGeneration.entryDay(row),
              [prior,next].compactMap({ $0 }).allSatisfy({ $0.id == id && BearyWebDAV.owns($0.authorId,account:account) &&
                  (($0.isContentExposable && !$0.isDeviceOnly) || ($0.isDeviceOnly && $0.isArchived && prior?.isDeviceOnly == false && prior?.isContentExposable == true)) && $0.isLocked != true &&
                  DAVGeneration.entryDay($0) == day }),
              let slot = captureMCPInboxDay(accountId:account,dayKey:day,entryId:id,removing:next == nil,restore:restore,authorized:authorized) else { return false }
        var rows = [Entry]()
        if let bytes = slot.bytes {
            guard let decoded = BearyStoreSchema.decodeArrayForCompleteExport(Entry.self,from:bytes,decoder:BearyJSON.decoder) else { return false }
            rows = decoded
        }
        guard sameModels(rows.filter { $0.id == id },found) else { return false }
        if let index = rows.firstIndex(where:{ $0.id == id }) {
            if let next { rows[index] = next } else { rows.remove(at:index) }
        } else if let next { rows.append(next) } else { return false }
        guard days.account == account,let authority = try? days.state(),authority.day == nil else { return false }
        slot.installation.davID = id;slot.installation.dav = days;slot.installation.count = all.count
        guard authorized(),saveDay(accountId:account,dayKey:day,entries:rows,inboxDay:slot),recoverDAVDay(days,authorized:authorized) else { return false }
        guard let actual = strictSyncOwners(accountId:account),sameModels(actual.filter { $0.id == id },next.map { [$0] } ?? []) else { return false }
        return authorized()
    }

    private static func captureMCPInboxDay(accountId: Int, dayKey: String, entryId: String,
                                          removing:Bool = false,restore:DAVRestore? = nil, authorized: @escaping () -> Bool) -> MCPInboxDay? {
        guard !Thread.isMainThread, isDayKey(dayKey), authorized(), var source = restore?.source ?? RowSnapshot.capture(),
              let dir = accountDir(accountId: accountId), let backup = backupDir(accountId: accountId),
              let staging = stagingDir(accountId: accountId),
              let blocked = BearyTombstoneStore.strictPeopleBlockedIds(accountId: accountId),
              (removing || (restore == nil ? !blocked.contains(entryId) : blocked.contains(entryId))),
              let trash = BearyTrashSyncStore.strictPeopleTrashIds(accountId: accountId,
                  expectedSequence: source.trash, expectedPublication: source.publication),
              (removing || (restore == nil ? !trash.contains(entryId) : trash.contains(entryId))),source.current(),
              let backupNode = SampleNode.read(backup), SampleNode.read(staging) == .absent,
              var directoryNode = SampleNode.read(dir) else { return nil }
        if let restore {
            guard restore.matches(account:accountId,id:entryId),
                  BearyTrashSyncStore.withDAVRestore(restore,finish:false,authorized:authorized,action:{ source.current() }) else { return nil }
        }
        let fence = BearyPeoplePublicationFence.shared
        // Clean first-use only. A missing live archive alongside recovery
        // evidence is not a blank diary. Existing fenced mkdir is reused.
        if directoryNode == .absent {
            guard backupNode == .absent else { return nil }
            func create(_ url: URL, parent: SampleDirectory, excluding other: URL?) -> SampleNode? {
                let checked = fence.beforeRowCheck
                guard source.current(), authorized() else { return nil }
                var made: (Int, SampleNode)?
                _ = BearyTombstoneStore.performIfPeopleExposureCurrent(source.tombstones) {
                    made = fence.createSampleDirectory(url, parent: parent, backup: other,
                                                      publication: source.publication, checked: checked)
                }
                guard let made else { return nil }
                source = RowSnapshot(publication: made.0, trash: source.trash, tombstones: source.tombstones)
                fence.notifyInstalledRow()
                return made.1
            }
            let parentURL = dir.deletingLastPathComponent()
            guard var parentNode = SampleNode.read(parentURL) else { return nil }
            if parentNode == .absent {
                let library = parentURL.deletingLastPathComponent()
                guard parentURL.path == BearyPaths.restoredStoreRoot?.path, library.path == BearyPaths.library?.path,
                      let root = SampleNode.read(library), let parent = SampleDirectory(library, matching: root),
                      let made = create(parentURL, parent: parent, excluding: nil) else { return nil }
                parentNode = made
            }
            guard let parent = SampleDirectory(parentURL, matching: parentNode),
                  let made = create(dir, parent: parent, excluding: backup) else { return nil }
            directoryNode = made
        }
        guard let directory = SampleDirectory(dir, matching: directoryNode),
              let matches = strictReceiptEntries(in: dir, matching: [entryId], allowMissing: false),
              matches.count <= 1, matches.allSatisfy({ $0.authorId == nil || $0.authorId == accountId }) else { return nil }
        let url = dir.appendingPathComponent(dayKey + ".json")
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path),
              !names.contains(where: { $0.hasPrefix(url.lastPathComponent + ".bad-") }) else { return nil }
        let revision = dir.appendingPathComponent(revisionMarkerName)
        guard let previous = SampleNode.read(url), let revisionNode = SampleNode.read(revision),
              BearyStoreSchema.mayWrite(to: url) else { return nil }
        if revisionNode != .absent {
            guard let bytes = primaryDayBytes(at: revision), !BearyStoreSchema.isNewerThanSupported(bytes),
                  let marker = decodePlain(ArchiveRevision.self, from: bytes),
                  marker.revision >= 0, marker.revision < Int.max else { return nil }
        }
        if matches.isEmpty {
            // An undecodable quarantined row may be the same ID in another day.
            guard !names.contains(where: { $0.contains(".json.bad-") }) else { return nil }
            if backupNode != .absent {
                guard let priorNames = try? FileManager.default.contentsOfDirectory(atPath: backup.path),
                      !priorNames.contains(where: { $0.contains(".json.bad-") }) else { return nil }
            }
        }
        let bytes = primaryDayBytes(at: url)
        let raw: [Entry]
        if previous == .absent {
            guard bytes == nil, matches.isEmpty,
                  SampleNode.read(backup.appendingPathComponent(dayKey + ".json")) == .absent,
                  strictReceiptEntries(in: backup, matching: [entryId], allowMissing: true)?.isEmpty == true else { return nil }
            raw = []
        } else {
            guard let bytes,
                  let rows = BearyStoreSchema.decodeArrayForCompleteExport(Entry.self, from: bytes, decoder: BearyJSON.decoder),
                  rows.filter({ $0.id == entryId }).count == matches.count else { return nil }
            if matches.isEmpty {
                guard strictReceiptEntries(in: backup, matching: [entryId], allowMissing: true)?.isEmpty == true else { return nil }
            }
            raw = rows
        }
        // Reject raw duplicate IDs, partial recovery rows, and noncanonical
        // namespace ambiguity before saveDay's compatibility deduplication.
        let ids = raw.compactMap(\.id).filter { !$0.isEmpty }
        guard Set(ids).count == ids.count,
              raw.allSatisfy({ !$0.isPlaceholder }), source.current(), authorized(),
              directory.current, SampleNode.read(url) == previous,
              SampleNode.read(backup) == backupNode, SampleNode.read(staging) == .absent,
              SampleNode.read(revision) == revisionNode else { return nil }
        let displayed = raw.map { row -> Entry in
            var row = row; row.isMine = true; row.placeholder = nil; return row
        }
        return MCPInboxDay(url: url, bytes: bytes,
            target: SampleDestination(directory: directory, previous: previous, backup: backup,
                                      prior: backupNode, revision: revision, revisionNode: revisionNode, staging: staging),
            source: source, displayedRows: displayed, authorized: authorized,restore:restore)
    }

    @discardableResult
    static func seedLocalCopyIfAbsent(accountId: Int, entry: Entry,
                                      requirePrimaryReceipt: Bool = false,
                                      inboxAuthorized: @escaping () -> Bool = { true }) -> Bool {
        // D24：显示版落本地副本前钳未来时间戳。
        let entry = BearyClockClamp.entry(entry)
        guard let entryId = entry.id, !entryId.isEmpty,
              let createdAt = entry.createdAt,
              let dayKey = BearyBeijingDay.dayKey(ofMs: createdAt, tzName: entry.tzName)
        else { return false }
        guard !requirePrimaryReceipt || entry.authorId == nil || entry.authorId == accountId else { return false }
        let inboxDay = requirePrimaryReceipt ? captureMCPInboxDay(accountId: accountId, dayKey: dayKey,
            entryId: entryId, authorized: inboxAuthorized) : nil
        guard !requirePrimaryReceipt || inboxDay != nil else { return false }
        var dayEntries = inboxDay?.displayedRows ?? loadDay(accountId: accountId, dayKey: dayKey) ?? []
        if let index = dayEntries.firstIndex(where: { $0.id == entryId }) {
            let existing = dayEntries[index]
            guard existing.isLocalOrigin,
                  let baseline = existing.serverBaselineFingerprint,
                  contentFingerprint(existing) == baseline,
                  contentFingerprint(entry) != baseline
            else {
                guard requirePrimaryReceipt else { return true }
                guard let inboxDay, inboxDay.source.current(), inboxAuthorized() else { return false }
                // MCP 收件箱的 ACK 会删除服务端原件。显示读侧可能命中
                // 缓存或 .bak，只有当前日主文件中的同一完整、唯一行
                // 才能确认免写的既有本机胜者。
                guard let url = dayFileURL(accountId: accountId, dayKey: dayKey),
                      let data = primaryDayBytes(at: url),
                      let rows = BearyStoreSchema.decodeArrayForCompleteExport(Entry.self, from: data,
                                                                               decoder: BearyJSON.decoder)
                else { return false }
                let matches = rows.filter { $0.id == entryId }
                guard matches.count == 1, var verified = matches.first else { return false }
                // 与 loadDay 的顶层来源归一相同，不改物理内容。
                verified.isMine = true
                verified.placeholder = nil
                return sameModels([existing], [verified]) && inboxDay.source.current() && inboxAuthorized()
            }
            var refreshed = entry
            refreshed.localOrigin = true
            refreshed.faceLocked = existing.faceLocked
            refreshed.faceLockedAt = existing.faceLockedAt
            refreshed.archived = existing.archived
            refreshed.archivedAt = existing.archivedAt
            refreshed.serverBaselineFingerprint = contentFingerprint(entry)
            dayEntries[index] = refreshed
            return saveDay(accountId: accountId, dayKey: dayKey, entries: dayEntries, inboxDay: inboxDay)
        }
        var copy = entry
        copy.isMine = true
        copy.localOrigin = true
        // 显示版已是本地编辑版却没基线（老分叉）：不把本地版指纹
        // 冒充基线，留空走无基线默认本地胜、合并时再补记。
        if copy.serverBaselineFingerprint == nil, !entry.isLocalOrigin {
            copy.serverBaselineFingerprint = contentFingerprint(entry)
        }
        dayEntries.append(copy)
        dayEntries.sort { (a, b) in
            if a.createdAt != b.createdAt { return (a.createdAt ?? 0) > (b.createdAt ?? 0) }
            return (a.id ?? "") > (b.id ?? "")
        }
        return saveDay(accountId: accountId, dayKey: dayKey, entries: dayEntries, inboxDay: inboxDay)
    }

    /// 读侧合并（140 新发日记不见止血＋MCP 止血）：服务端列表
    /// 缺席的本地独有篇并回显示；同 id 不再恒以服务端旧版为准——
    /// 本地已编辑版按版本指纹基线判定胜负（见 mergeDecision），
    /// 本地胜时整篇换本地版（无基线老分叉顺手补记基线、双改
    /// 本地胜时基线推进到服务端指纹，冲突快照由带账号的调用方
    /// 存，见 saveDayPreservingLocalOnly 与 BearyDiaryLock 叠加）；
    /// 服务端胜时叠回本地上锁／暗格元标记，本地没改过而服务端
    /// 已更新时返回的服务端版带 localOrigin＋新基线，写盘路径
    /// 落盘即刷新本地副本、收藏列表不显旧版。非本地独有的缺席
    /// 篇不并（服务端已删的旧篇照常消失），按 createdAt DESC、
    /// id DESC 重排。纯函数，显示合并与写盘合并共用；删帖／
    /// 同步收尾的 intentional 删除不走本合并（saveDay 全局语义
    /// 不变，finalizeDay 照常清、保留集见 protectedLocalEntries）。
    static func mergingLocalOnlyEntries(into incoming: [Entry], existing: [Entry]) -> [Entry] {
        var existingById: [String: Entry] = [:]
        for entry in existing {
            if let entryId = entry.id, !entryId.isEmpty, existingById[entryId] == nil {
                existingById[entryId] = entry
            }
        }
        var changed = false
        var merged = incoming.map { server -> Entry in
            guard let entryId = server.id, !entryId.isEmpty,
                  let local = existingById[entryId],
                  local.isLocalOnlyEntry
            else { return server }
            switch mergeDecision(local: local, server: server) {
            case .local, .conflictLocalWins:
                var winner = local
                // 基线推进到当前服务端指纹：无基线老分叉补记、
                // 双改本地胜认下服务端版已存快照，之后服务端
                // 再改能判出新一轮双改，不恒胜。
                if !local.isDeviceOnly {
                    winner.serverBaselineFingerprint = contentFingerprint(server)
                }
                if contentFingerprint(winner) != contentFingerprint(server)
                    || winner.serverBaselineFingerprint != server.serverBaselineFingerprint {
                    changed = true
                }
                return winner
            case .server, .conflictServerWins:
                var winner = server
                // 上锁／暗格是本地元标记：服务端版不带或带旧值时
                // 叠回本地标记，刷新后遮罩／暗格不消失。暗格只在
                // 本地标记不旧于服务端版时叠（对端移出暗格且更新
                // 时以对端为准）。
                if local.isFaceLocked, !winner.isFaceLocked {
                    winner.faceLocked = local.faceLocked
                    winner.faceLockedAt = local.faceLockedAt
                    changed = true
                }
                if local.isArchived, !winner.isArchived,
                   (local.updatedAt ?? 0) >= (server.updatedAt ?? 0) {
                    winner.archived = local.archived
                    winner.archivedAt = local.archivedAt
                    changed = true
                }
                // 本地没改过、服务端已更新：写盘路径凭此刷新本地
                // 副本（localOrigin 与基线一并带上）；双改服务端
                // 胜同理认下新基线，本地输家版已由调用方存快照。
                if local.isLocalOrigin {
                    winner.localOrigin = true
                    winner.serverBaselineFingerprint = contentFingerprint(server)
                    if server.localOrigin != true
                        || server.serverBaselineFingerprint != winner.serverBaselineFingerprint {
                        changed = true
                    }
                }
                return winner
            }
        }
        var seenIds = Set(incoming.compactMap { $0.id })
        for entry in existing where entry.isLocalOnlyEntry {
            guard let entryId = entry.id, !entryId.isEmpty, !seenIds.contains(entryId) else { continue }
            seenIds.insert(entryId)
            merged.append(entry)
            changed = true
        }
        guard changed else { return incoming }
        merged.sort { (a, b) in
            if a.createdAt != b.createdAt { return (a.createdAt ?? 0) > (b.createdAt ?? 0) }
            return (a.id ?? "") > (b.id ?? "")
        }
        return merged
    }

    /// 离线翻页一页（本地化批3支9）：服务端翻页失败时，按当前尾条游标
    /// （createdAt + id，与服务端 before/before_id 同序：created_at DESC、
    /// id DESC，严格更旧才入页）从本地存档切一页。完整存档优先、半截盘
    /// 用可读日并集，两者都取不到回 nil（调用方走原失败态）。
    /// 无完整标记时退到可读日并集（requireCompletionMarker=false 的只读
    /// 投影口径：目录按账号分、不串号，只呈现不写标记，exhausted 恒假）。
    /// seenIds 为模型里已显示的 id（在线页与本地页重叠时去重，本地页不
    /// 重复出已显示篇）；include 由调用方按页面口径过滤（时间线/标签滤
    /// 暗格、标签再滤标签，上锁篇留行走卡片遮罩与在线口径一致）。
    /// exhaustedArchive 只在完整存档且游标之后无更多匹配篇时为 true——
    /// 半截盘切完不算到底（服务端可能还有没同步下来的篇，hasMore 保留，
    /// 联网后下一次翻页仍走服务端续拉、按 id 去重合并）。
    /// 同步读盘，调用方须在后台队列调。
    struct LocalArchivePage {
        var entries: [Entry]
        var exhaustedArchive: Bool
    }

    struct PaperPage {
        let days: [String: [Entry]]
        let entries: [Entry]
        let exhaustedArchive: Bool
    }

    private struct PaperPinFlag: Decodable {
        let pinned: Int?
        let id: String?
        let createdAt: Int?
        let tzName: String?
        let placeholder: Bool?
        let archived: Int?
    }

    static func paperDayContainsPin(_ bytes: Data, key: String, ids: inout Set<String>,
                                    blocked: Set<String>, trash: Set<String>) -> Bool? {
        guard let flags = BearyStoreSchema.decodeArrayForCompleteExport(
            PaperPinFlag.self, from: bytes, decoder: BearyJSON.decoder) else { return nil }
        var pinned = false
        for row in flags {
            guard let id = row.id, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  ids.insert(id).inserted, row.placeholder != true, let stamp = row.createdAt,
                  stamp > 0, BearyBeijingDay.dayKey(ofMs: stamp, tzName: row.tzName) == key else { return nil }
            if row.pinned == 1 && row.archived != 1 && !blocked.contains(id) && !trash.contains(id) {
                pinned = true
            }
        }
        return pinned
    }

    // There is no persistent global pin index. Inspect flags off the UI queue,
    // then open only matching primary days and previously pinned days as rows.
    static func paperPinDays(accountId: Int, proof: RowSnapshot, previous: Set<String>,
                             active: () -> Bool) -> [String: [Entry]]? {
        guard !Thread.isMainThread, proof.current(), active(), let marker = loadStrictLocalCompletionMarker(accountId: accountId),
              let directory = accountDir(accountId: accountId),
              let files = try? FileManager.default.contentsOfDirectory(atPath: directory.path),
              let blocked = BearyTombstoneStore.strictPeopleBlockedIds(accountId: accountId),
              let trash = BearyTrashSyncStore.strictPeopleTrashIds(accountId: accountId,
                  expectedSequence: proof.trash, expectedPublication: proof.publication) else { return nil }
        var keys = previous
        var ids = Set<String>()
        for name in files where name.hasSuffix(".json") {
            let key = String(name.dropLast(5))
            guard isDayKey(key) else { continue }
            let url = directory.appendingPathComponent(name)
            guard active(), proof.current(),
                  let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                  attrs[.type] as? FileAttributeType == .typeRegular,
                  let bytes = try? Data(contentsOf: url),
                  let pinned = paperDayContainsPin(bytes, key: key, ids: &ids, blocked: blocked, trash: trash)
            else { return nil }
            if pinned { keys.insert(key) }
        }
        guard active(), proof.current(), ids.count == marker.entryCount,
              let end = loadStrictLocalCompletionMarker(accountId: accountId),
              end.entryCount == marker.entryCount, end.syncedAtMs == marker.syncedAtMs else { return nil }
        return paperDayRows(directory: directory, supplemental: keys, proof: proof, blocked: blocked, trash: trash)
    }

    private static func paperDayRows(directory: URL, supplemental: Set<String>, proof: RowSnapshot,
                                     blocked: Set<String>, trash: Set<String>) -> [String: [Entry]]? {
        var daysByKey: [String: [Entry]] = [:]
        for key in supplemental {
            guard isDayKey(key), proof.current() else { return nil }
            switch strictRepairDayRead(at: directory.appendingPathComponent(key + ".json")) {
            case .unknown: return nil
            case .missing: daysByKey[key] = []
            case .complete(let rows, _):
                daysByKey[key] = rows.compactMap { original -> Entry? in
                    guard !original.isArchived, !original.isPlaceholder,
                          let id = original.id, !id.isEmpty, !blocked.contains(id), !trash.contains(id),
                          let time = original.createdAt,
                          BearyBeijingDay.dayKey(ofMs: time, tzName: original.tzName) == key else { return nil }
                    var row = original
                    row.isMine = true
                    return row
                }
            }
        }
        return proof.current() ? daysByKey : nil
    }

    // Civil date is the section key. Decode only buckets intersecting this
    // page, with one eligible row of lookahead. Never repair or read backups.
    static func oldestPaperPage(accountId: Int, proof: RowSnapshot, after: Entry?,
                                seenIds: Set<String>, limit: Int, supplemental: Set<String>) -> PaperPage? {
        guard proof.current(), limit > 0, loadStrictLocalCompletionMarker(accountId: accountId) != nil,
              let directory = accountDir(accountId: accountId),
              let files = try? FileManager.default.contentsOfDirectory(atPath: directory.path),
              let blocked = BearyTombstoneStore.strictPeopleBlockedIds(accountId: accountId),
              let trash = BearyTrashSyncStore.strictPeopleTrashIds(accountId: accountId,
                  expectedSequence: proof.trash, expectedPublication: proof.publication)
        else { return nil }
        let cursor = after.flatMap { row in
            row.createdAt.flatMap { BearyBeijingDay.dayKey(ofMs: $0, tzName: row.tzName) }
        }
        guard after == nil || cursor != nil else { return nil }
        var daysByKey: [String: [Entry]] = [:]
        if after == nil {
            guard let result = paperPinDays(accountId: accountId, proof: proof,
                                             previous: supplemental, active: { true }) else { return nil }
            daysByKey = result
        }
        var seen = seenIds
        var page: [Entry] = []
        let days = files.filter { $0.hasSuffix(".json") && isDayKey(String($0.dropLast(5))) }.sorted()
        for name in days {
            let key = String(name.dropLast(5))
            if let cursor, key < cursor { continue }
            guard proof.current(), case .complete(let rows, _) =
                strictRepairDayRead(at: directory.appendingPathComponent(name)) else { return nil }
            let ordered = rows.sorted { a, b in
                if a.createdAt == b.createdAt { return (a.id ?? "") < (b.id ?? "") }
                return (a.createdAt ?? 0) < (b.createdAt ?? 0)
            }
            for var row in ordered {
                guard !row.isArchived, !row.isPlaceholder,
                      let id = row.id, !id.isEmpty, !blocked.contains(id), !trash.contains(id),
                      let stamp = row.createdAt, !seen.contains(id) else { continue }
                guard BearyBeijingDay.dayKey(ofMs: stamp, tzName: row.tzName) == key else { return nil }
                if key == cursor, let previous = after, let time = previous.createdAt,
                   stamp < time || (stamp == time && id <= (previous.id ?? "")) { continue }
                if page.count == limit { return PaperPage(days: daysByKey, entries: page, exhaustedArchive: false) }
                row.isMine = true
                seen.insert(id)
                page.append(row)
            }
        }
        if after != nil {
            guard paperPinDays(accountId: accountId, proof: proof, previous: [], active: { true }) != nil
            else { return nil }
        }
        guard proof.current() else { return nil }
        return PaperPage(days: daysByKey, entries: page, exhaustedArchive: true)
    }

    /// The complete/readable archive readers already return the same cursor
    /// order and newest-per-ID resolution. Select one page without re-sorting
    /// or retaining a cross-page corpus. Archived rows remain excluded; a
    /// locked ordinary row is still rendered with the existing card mask.
    static func retiredTimelinePage(orderedArchive: [Entry], beforeCreatedAt: Int,
                                    beforeId: String, limit: Int, seenIds: Set<String>) -> LocalArchivePage {
        var rows: [Entry] = []
        for entry in orderedArchive {
            guard !entry.isArchived, let createdAt = entry.createdAt, let entryId = entry.id,
                  !seenIds.contains(entryId),
                  createdAt < beforeCreatedAt || (createdAt == beforeCreatedAt && entryId < beforeId) else { continue }
            if rows.count == limit { return LocalArchivePage(entries: rows, exhaustedArchive: false) }
            rows.append(entry)
        }
        return LocalArchivePage(entries: rows, exhaustedArchive: true)
    }

    static func localArchivePage(
        accountId: Int,
        beforeCreatedAt: Int,
        beforeId: String,
        limit: Int,
        seenIds: Set<String>,
        include: (Entry) -> Bool
    ) -> LocalArchivePage? {
        guard limit > 0 else { return LocalArchivePage(entries: [], exhaustedArchive: false) }
        let complete = loadAllEntries(accountId: accountId)
        guard let archive = complete ?? loadReadableEntries(accountId: accountId)
            ?? loadReadableEntries(accountId: accountId, requireCompletionMarker: false) else { return nil }
        var seen = seenIds
        var matching: [Entry] = []
        for entry in archive {
            guard let entryId = entry.id, !entryId.isEmpty,
                  let createdAt = entry.createdAt,
                  !seen.contains(entryId),
                  include(entry) else { continue }
            let isOlder = createdAt < beforeCreatedAt
                || (createdAt == beforeCreatedAt && entryId < beforeId)
            guard isOlder else { continue }
            seen.insert(entryId)
            matching.append(entry)
        }
        // 存档本身已是服务端序，此处重排只防半截盘/旧盘顺序漂移，
        // 切页游标与展示顺序必须同序。
        matching.sort { (a, b) in
            if a.createdAt != b.createdAt { return (a.createdAt ?? 0) > (b.createdAt ?? 0) }
            return (a.id ?? "") > (b.id ?? "")
        }
        return LocalArchivePage(
            entries: Array(matching.prefix(limit)),
            exhaustedArchive: complete != nil && matching.count <= limit)
    }

    /// 地图存档合并（本地化批3支10）：登录账号存档/网络结果与游客
    /// -1 桶残留篇（登录并入未完成/失败保留的源篇）按 id 去重合并，
    /// primary 同 id 胜（账号版已改归属/更新），guest 缺席篇并入，
    /// 按 createdAt DESC、id DESC 重排。示例篇不并（登录并入同口径，
    /// 示例只属于游客首开）；无 id 篇无法去重归属，不并。
    /// 纯函数，不读盘不写盘。
    static func mergingArchiveEntries(into primary: [Entry], guest: [Entry]) -> [Entry] {
        var seenIds = Set(primary.compactMap { $0.id })
        var merged = primary
        for entry in guest {
            guard let id = entry.id, !id.isEmpty,
                  !Entry.sampleEntryIds.contains(id),
                  !seenIds.contains(id) else { continue }
            seenIds.insert(id)
            merged.append(entry)
        }
        guard merged.count != primary.count else { return primary }
        merged.sort { (a, b) in
            if a.createdAt != b.createdAt { return (a.createdAt ?? 0) > (b.createdAt ?? 0) }
            return (a.id ?? "") > (b.id ?? "")
        }
        return merged
    }

    /// 时间线日缓存写盘专用入口：写盘前把盘上缺席于入盘集合的
    /// 本地独有篇并回再 saveDay，服务端旧列表整日替换不再删新篇；
    /// 同 id 按基线判定（mergingLocalOnlyEntries），真双改先把
    /// 输家版存冲突快照（暗格／上锁／只留本机不进快照的隐私
    /// 白名单同 preserveConflictSnapshotIfNeeded——快照存不下时
    /// 本地输家版保留在盘上不被整日替换盖掉，显示仍以服务端
    /// 胜者为准、下一轮合并再判）。只给时间线缓存路径用——
    /// 删帖（removeEntry）与同步收尾（finalizeDay／
    /// cleanupDaysNotIn）仍走 saveDay 原语义，intentional 删除
    /// 不受影响。调用方须在日记落盘串行队列上调，读盘合并与
    /// 写盘才与发布 upsert／删帖互斥。
    @discardableResult
    static func saveDayPreservingLocalOnly(accountId: Int, dayKey: String, entries: [Entry]) -> Bool {
        let existing = loadDay(accountId: accountId, dayKey: dayKey) ?? []
        var merged = mergingLocalOnlyEntries(into: entries, existing: existing)
        var existingById: [String: Entry] = [:]
        for entry in existing {
            if let entryId = entry.id, !entryId.isEmpty { existingById[entryId] = entry }
        }
        for server in entries {
            guard let entryId = server.id, !entryId.isEmpty,
                  let local = existingById[entryId], local.isLocalOnlyEntry
            else { continue }
            let decision = mergeDecision(local: local, server: server)
            guard decision == .conflictLocalWins || decision == .conflictServerWins
            else { continue }
            let loser = decision == .conflictLocalWins ? server : local
            let snapshotAllowed = BearySyncConflictSnapshotStore.allowsDiarySnapshot(local, server)
            let saved = snapshotAllowed && BearySyncConflictSnapshotStore.saveConflictSnapshot(
                accountId: accountId, entryId: entryId,
                content: loser.content ?? "", title: loser.title)
            if !saved, decision == .conflictServerWins,
               let index = merged.firstIndex(where: { $0.id == entryId }) {
                // 快照存不下（隐私白名单／写盘失败）：本地输家版
                // 原样留盘，不被服务端胜者整日替换盖掉真丢。
                merged[index] = local
            }
        }
        return saveDay(accountId: accountId, dayKey: dayKey, entries: merged)
    }

    /// 文件名是不是 YYYY-MM-DD 形的日文件。
    static func isDayKey(_ key: String) -> Bool {
        guard key.count == 10 else { return false }
        let chars = Array(key)
        return chars[4] == "-" && chars[7] == "-"
            && key.prefix(4).allSatisfy({ $0.isNumber })
            && key.dropFirst(5).prefix(2).allSatisfy({ $0.isNumber })
            && key.suffix(2).allSatisfy({ $0.isNumber })
    }

    // MARK: - 分批同步进度（第四轮增量 01：可恢复分页游标）

    /// 日记分批进度文件名（放账号桶内；cleanupDaysNotIn 只认 YYYY-MM-DD.json，
    /// 不会误删；commitFullSync 的旧文件清理仍会删它——删了只丢续跑游标，
    /// 下次 kick 从头重跑即可，不丢日记数据）。
    private static let diaryProgressFileName = "beary_sync_progress.json"

    private static func diaryProgressURL(accountId: Int) -> URL? {
        accountDir(accountId: accountId)?.appendingPathComponent(diaryProgressFileName)
    }

    /// 读日记分批进度（无文件/损坏返回 nil——损坏按从头重跑处理，不拦同步）。
    static func loadDiaryProgress(accountId: Int) -> DiarySyncProgress? {
        guard let url = diaryProgressURL(accountId: accountId),
              let data = try? Data(contentsOf: url) else { return nil }
        return decodePlain(DiarySyncProgress.self, from: data)
    }

    /// 存日记分批进度（写失败返回 false；编排层只记日志、不因此失败同步——
    /// 下次 kick 从头重跑即可，数据安全不受影响）。
    @discardableResult
    static func saveDiaryProgress(accountId: Int, progress: DiarySyncProgress) -> Bool {
        guard let url = diaryProgressURL(accountId: accountId),
              BearyStoreSchema.mayWrite(to: url),
              let data = encodeObjectPlain(progress) else { return false }
        do {
            try FileManager.ensureDirectory(at: url.deletingLastPathComponent())
            try data.writeAtomically(to: url)
            return true
        } catch { return false }
    }

    static func clearDiaryProgress(accountId: Int) {
        guard let url = diaryProgressURL(accountId: accountId),
              BearyStoreSchema.mayWrite(to: url) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: - 发布后补拉待办（第三批体验检查第 1 项）
    //
    // 单桶内的发布后 GET 待办。全量换盘原样携带队列与隔离文件。
    // 不能从 404、失败次数、全量列表或无法解码的队列推导已落盘。

    /// 发布后补拉待办单条：entryId + 入队时北京日 + 入队毫秒戳 + 已失败次数。
    struct PendingPublishRefetch: Codable, Equatable {
        var entryId: String
        var dayKey: String
        var enqueuedAtMs: Int
        var attempts: Int
    }

    /// 单条最多重拉次数：触顶后仅显式强制 kick 再试。
    /// 口径见 BearyRetryPolicy.refetchMaxAttempts；10 次无退避是刻意的——
    /// attempts 每 kick 最多 +1，不存在紧循环（详见 BearyRetryPolicy）。
    static let publishRefetchMaxAttempts = BearyRetryPolicy.refetchMaxAttempts

    private static let publishRefetchFileName = "beary_publish_refetch.json"

    private static func publishRefetchURL(accountId: Int) -> URL? {
        accountDir(accountId: accountId)?.appendingPathComponent(publishRefetchFileName)
    }

    #if DEBUG
    /// 旧测试的容错读口径。生产读写只认下方完整快照。
    static func loadPendingPublishRefetch(accountId: Int) -> [PendingPublishRefetch] {
        guard let url = publishRefetchURL(accountId: accountId),
              let data = try? Data(contentsOf: url),
              let decoded = decodeArrayPlain(
                PendingPublishRefetch.self, from: data)
        else { return [] }
        guard decoded.badRawItems.isEmpty else { return [] }
        return decoded.items
    }

    static func savePendingPublishRefetch(accountId: Int, items: [PendingPublishRefetch]) -> Bool {
        guard let source = pendingFile(accountId: accountId, creating: true) else { return false }
        return source.replace(items, commit: { $0() }) != nil
    }

    static func removePendingPublishRefetch(accountId: Int, entryId: String) -> Bool {
        guard let source = pendingFile(accountId: accountId) else { return false }
        return source.replace(source.items.filter { $0.entryId != entryId }, commit: { $0() }) != nil
    }

    static func addPendingPublishRefetch(accountId: Int, entryId: String, dayKey: String) -> Bool {
        pendingFile(accountId: accountId, creating: true)?
            .enqueue(id: entryId, day: dayKey, now: Date.nowMs, commit: { $0() }) != nil
    }
    #endif

    // Read the physical primary once per batch. Unreadable or quarantined days,
    // anonymous records and ambiguous IDs cannot supply an original version.
    static func refetchOriginals(in directory: URL, ids: Set<String>) -> [Entry]? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return nil }
        var found: [Entry] = []
        for name in names {
            if name.contains(".json.bad-"), isDayKey(String(name.prefix(10))) { return nil }
            guard name.hasSuffix(".json"), isDayKey(name.droppingJSONSuffix) else { continue }
            guard case .complete(let entries, _) = strictRepairDayRead(at: directory.appendingPathComponent(name))
            else { return nil }
            for entry in entries {
                guard let id = entry.id, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                if ids.contains(id) { found.append(entry) }
            }
        }
        return found
    }

    static func matchesRefetch(_ item: PendingPublishRefetch, original: Entry, primary: Entry?,
                               result: Result<Entry, APIError>, kind: BearySyncTransportKind) -> Bool {
        guard case .success(let fetched) = result, let primary,
              !item.entryId.isEmpty, original.id == item.entryId, fetched.id == original.id,
              !original.isPlaceholder, !fetched.isPlaceholder,
              let created = original.createdAt, created > 0, fetched.createdAt == created,
              let version = original.updatedAt, version > 0, fetched.updatedAt == version,
              sameModels([original], [primary]) else { return false }
        guard BearyEntrySync.RefetchRoad.permitsPending(original, kind: kind) else { return false }
        if kind == .iCloud {
            return sameModels([BearyCloudKitRecord.refetchProjection(original)],
                              [BearyCloudKitRecord.refetchDefaults(fetched)])
        }
        var expected = original
        if kind == .local {
            expected.isMine = true
            expected.placeholder = nil
        }
        return sameModels([expected], [fetched])
    }

    static func pendingFile(accountId: Int, creating: Bool = false) -> PendingFile? {
        guard let url = publishRefetchURL(accountId: accountId) else { return nil }
        if creating {
            do { try FileManager.ensureDirectory(at: url.deletingLastPathComponent()) }
            catch { return nil }
        }
        return PendingFile.read(url)
    }

    /// Keep the original inode open through the GET. Atomic replacement, even with
    /// identical bytes, invalidates this process-local attempt. Only the sync queue
    /// writes this file. This is not an interprocess or crash-durable CAS.
    struct PendingFile {
        let items: [PendingPublishRefetch]
        private let url: URL
        private let handle: FileHandle?
        private let bytes: Data?

        // Foundation dictionaries collapse duplicate keys. Count raw object
        // members too, ignoring escaped strings and colons inside identifiers.
        private static func memberCount(_ data: Data) -> Int {
            var quoted = false, escaped = false, count = 0
            for byte in data {
                if escaped { escaped = false }
                else if quoted && byte == 92 { escaped = true }
                else if byte == 34 { quoted.toggle() }
                else if !quoted && byte == 58 { count += 1 }
            }
            return count
        }

        private static func validDay(_ key: String) -> Bool {
            guard key.count == 10, BearyBeijingDay.isDayKey(key),
                  let day = BearyBeijingDay.parseDayKey(key) else { return false }
            return DateComponents(calendar: Calendar(identifier: .gregorian), year: day.year,
                                  month: day.month, day: day.day).isValidDate
        }

        private static func decode(_ data: Data) -> [PendingPublishRefetch]? {
            guard let rows = BearyStoreSchema.decodeArrayForCompleteExport(
                PendingPublishRefetch.self, from: data, decoder: JSONDecoder()),
                  let root = try? JSONSerialization.jsonObject(with: data),
                  Set(rows.map(\.entryId)).count == rows.count,
                  rows.allSatisfy({ !$0.entryId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                      && validDay($0.dayKey) && $0.enqueuedAtMs > 0 && $0.attempts >= 0 })
            else { return nil }
            // Reject unknown fields and non-current envelopes before re-encoding.
            let encoded = root is [Any] ? (try? JSONEncoder().encode(rows)) : encodeArrayPlain(rows)
            guard let encoded, memberCount(data) == memberCount(encoded),
                  let expected = try? JSONSerialization.jsonObject(with: encoded),
                  let canonical = try? JSONSerialization.data(withJSONObject: expected, options: .sortedKeys),
                  canonical == (try? JSONSerialization.data(withJSONObject: root, options: .sortedKeys))
            else { return nil }
            return rows
        }

        static func read(_ url: URL) -> Self? {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path),
                  !names.contains(where: { $0.hasPrefix(url.lastPathComponent + ".bad-") }) else { return nil }
            var info = stat()
            if lstat(url.path, &info) != 0 {
                guard errno == ENOENT else { return nil }
                return Self(items: [], url: url, handle: nil, bytes: nil)
            }
            guard (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG), let handle = try? FileHandle(forReadingFrom: url),
                  let data = try? handle.readToEnd(), let items = decode(data) else { return nil }
            let source = Self(items: items, url: url, handle: handle, bytes: data)
            return source.sameFile() ? source : nil
        }

        private func sameFile() -> Bool {
            var live = stat(), held = stat()
            guard let handle else { return lstat(url.path, &live) != 0 && errno == ENOENT }
            return fstat(handle.fileDescriptor, &held) == 0 && lstat(url.path, &live) == 0
                && held.st_dev == live.st_dev && held.st_ino == live.st_ino
        }

        func enqueue(id: String, day: String, now: Int, commit: (() -> Bool) -> Bool) -> Self? {
            var next = items
            var row = PendingPublishRefetch(entryId: id, dayKey: day, enqueuedAtMs: now, attempts: 0)
            if let index = next.firstIndex(where: { $0.entryId == id }) {
                guard next[index].enqueuedAtMs < Int.max else { return nil }
                row.enqueuedAtMs = max(now, next[index].enqueuedAtMs + 1)
                next[index] = row
            } else {
                next.append(row)
            }
            return replace(next, commit: commit)
        }

        func settle(_ item: PendingPublishRefetch, original: Entry, primary: Entry?,
                    result: Result<Entry, APIError>, kind: BearySyncTransportKind,
                    commit: (() -> Bool) -> Bool) -> Self? {
            guard let index = items.firstIndex(of: item), original.id == item.entryId,
                  BearyEntrySync.RefetchRoad.permitsPending(original, kind: kind),
                  let primary, sameModels([original], [primary]) else { return nil }
            var next = items
            if matchesRefetch(item, original: original, primary: primary, result: result, kind: kind) {
                next.remove(at: index)
            } else {
                guard item.attempts < publishRefetchMaxAttempts else {
                    // Forced retry at the cap still needs a live batch to advance.
                    guard let current = Self.read(url), current.bytes == bytes, sameFile(),
                          commit({ sameFile() }) else { return nil }
                    return self
                }
                next[index].attempts += 1
            }
            return replace(next, commit: commit)
        }

        fileprivate func replace(_ rows: [PendingPublishRefetch], commit: (() -> Bool) -> Bool) -> Self? {
            let staged = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: staged) }
            guard let data = encodeArrayPlain(rows), Self.decode(data) == rows else { return nil }
            do { try data.writeAtomically(to: staged) } catch { return nil }
            guard (try? Data(contentsOf: staged)) == data, let current = Self.read(url),
                  current.bytes == bytes, sameFile(),
                  commit({ sameFile() && Darwin.rename(staged.path, url.path) == 0 }),
                  let result = Self.read(url), result.bytes == data else { return nil }
            return result
        }
    }

    static func stagePendingRefetch(from live: URL, to staging: URL) -> Bool {
        // Only an absent leaf (ENOENT) or a regular file has no child queue.
        // Never infer either from a failed directory listing or sidecar read.
        guard let node = SampleNode.read(live) else { return false }
        switch node {
        case .absent, .file: return true
        case .directory: break
        }
        do {
            let names = try FileManager.default.contentsOfDirectory(atPath: live.path)
            for name in names where name == publishRefetchFileName || name.hasPrefix(publishRefetchFileName + ".bad-") {
                let source = live.appendingPathComponent(name), target = staging.appendingPathComponent(name)
                let attrs = try FileManager.default.attributesOfItem(atPath: source.path)
                guard attrs[.type] as? FileAttributeType == .typeRegular else { return false }
                try FileManager.default.copyItem(at: source, to: target)
                guard try Data(contentsOf: source) == Data(contentsOf: target) else { return false }
            }
            return true
        } catch { return false }
    }

    /// 审计 P2-22：退出/注销时清该账号全部日记落盘（活盘 + staging + .bak +
    /// 状态文件全清；草稿桶不在此列，见 signOutLocally）。
    static func purgeAccount(accountId: Int) {
        BearyPeoplePublicationFence.shared.begin()
        defer { BearyPeoplePublicationFence.shared.end() }
        if let dir = accountDir(accountId: accountId) {
            try? FileManager.default.removeItem(at: dir)
        }
        if let staging = stagingDir(accountId: accountId) {
            try? FileManager.default.removeItem(at: staging)
        }
        if let backup = backupDir(accountId: accountId) {
            try? FileManager.default.removeItem(at: backup)
        }
        if let stateURL = stateFileURL(accountId: accountId) {
            try? FileManager.default.removeItem(at: stateURL)
        }
        // outbox 脏表与状态文件同为桶外平行文件，清账号一并删，
        // 不留旧账号的待推登记给下个登录者（本地化批2支5）。
        BearySyncOutbox.purge(accountId: accountId)
        // iCloud 检查点镜像含日记记录，清单桶一并清，不留
        // 已清数据的镜像副本（只有 -1 单桶才清，见 store）。
        BearyCloudKitCheckpointStore.purge(accountId: accountId)
    }

    /// 删帖：从全部落盘日里清除该 id。空了的日写空数组文件（= 已同步、该日为空），
    /// 不再删文件——文件缺失与确认空可区分（见 commitFullSync 的空日约定）。
    /// 返回 false 仅当应写未写成（写盘失败）；无匹配文件/无匹配条目返回 true。
    @discardableResult
    static func removeEntry(accountId: Int, entryId: String) -> Bool {
        guard let dir = accountDir(accountId: accountId) else { return false }
        let names = FileManager.default.fileNames(in: dir)
        var ok = true
        for name in names where name.hasSuffix(".json") {
            let dayKey = name.droppingJSONSuffix
            guard var entries = loadDay(accountId: accountId, dayKey: dayKey) else { continue }
            let beforeCount = entries.count
            entries.removeAll { $0.id == entryId }
            guard entries.count != beforeCount else { continue }
            if !saveDay(accountId: accountId, dayKey: dayKey, entries: entries) { ok = false }
        }
        return ok
    }

    /// Verify the actual source bytes of a privacy write. A successful storage
    /// call may still preserve an older privacy state; do not treat that as
    /// confirmation of the caller's proposal.
    static func verifyPrivacyCommit(_ proposal: Entry, write: (Entry) -> Bool,
                                    read: () -> Entry?) -> Bool {
        guard write(proposal), let saved = read(), saved.id == proposal.id,
              saved.isDeviceOnly == proposal.isDeviceOnly,
              saved.isArchived == proposal.isArchived,
              saved.isFaceLocked == proposal.isFaceLocked,
              saved.createdAt == proposal.createdAt,
              saved.updatedAt == proposal.updatedAt,
              saved.voiceKey == proposal.voiceKey,
              contentFingerprint(saved) == contentFingerprint(proposal)
        else { return false }
        return true
    }

    static func commitPrivacyEntry(accountId: Int, proposal: Entry) -> Bool {
        verifyPrivacyCommit(proposal, write: { upsertEntry(accountId: accountId, entry: $0) }, read: {
            readCommittedEntry(accountId: accountId, candidate: proposal)
        })
    }

    /// Read actual live bytes, not the cached or previous backup projection.
    static func readCommittedEntry(accountId: Int, candidate: Entry) -> Entry? {
        guard let id = candidate.id, let created = candidate.createdAt,
              let day = BearyBeijingDay.dayKey(ofMs: created, tzName: candidate.tzName),
              let url = dayFileURL(accountId: accountId, dayKey: day),
              let data = try? Data(contentsOf: url),
              let entries = BearyStoreSchema.decodeArrayForCompleteExport(Entry.self, from: data, decoder: BearyJSON.decoder)
        else { return nil }
        return entries.first { $0.id == id }
    }

    /// 置顶字段补丁落盘：按 id 在日文件里只改 pinned/pinnedAt，
    /// 不整篇 upsert（防覆盖操作期间的编辑、防复活已删篇）。
    /// 盘上无此篇回 false，调用方回落 upsertEntry。
    @discardableResult
    static func patchPinned(accountId: Int, entryId: String, pinned: Int?, pinnedAt: Int?) -> Bool {
        guard let dir = accountDir(accountId: accountId) else { return false }
        let names = FileManager.default.fileNames(in: dir)
        for name in names where name.hasSuffix(".json") {
            let dayKey = name.droppingJSONSuffix
            guard var entries = loadDay(accountId: accountId, dayKey: dayKey) else { continue }
            guard entries.contains(where: { $0.id == entryId }) else { continue }
            for index in entries.indices where entries[index].id == entryId {
                entries[index].pinned = pinned
                entries[index].pinnedAt = pinnedAt
                // 置顶是本地写：bump updatedAt 让同步路与时间线后台
                // 合并认本地版为新，不被服务器旧版盖回。
                entries[index].updatedAt = max(Date.nowMs, (entries[index].updatedAt ?? 0) + 1)
            }
            return saveDay(accountId: accountId, dayKey: dayKey, entries: entries)
        }
        return false
    }

    /// User pin intent: compare the last visible pin, preserve the actual
    /// primary row, and publish only that row's two pin fields. A missing or
    /// changed row is not permission to recreate it from a stale card.
    static func commitPinIntent(accountId: Int, expected: Entry, pinning: Bool, maxPinned: Int?,
                                admits: () -> Bool) -> Entry? {
        guard admits(), let source = RowSnapshot.capture(), let id = expected.id, !id.isEmpty,
              let dir = accountDir(accountId: accountId),
              BearyTombstoneStore.publicationTombstonesAreClear(entryIds: [id],
                    accountId: accountId, allowRestored: true),
              let trash = BearyTrashSyncStore.completeExportItems(accountId: accountId),
              !trash.contains(where: { $0.id == id }) else { return nil }
        var target: (String, [Entry], Data)?
        var pinned = Set<String>()
        let trashIDs = Set(trash.map(\.id))
        guard let blocked = BearyTombstoneStore.strictPeopleBlockedIds(accountId: accountId),
              let matches = strictReceiptEntries(in: dir, matching: [id], allowMissing: false,
             inspect: { day, rows, digest in
                 if rows.contains(where: { $0.id == id }) { target = (day, rows, digest) }
                 for row in rows where row.isPinned && !row.isArchived && !row.isSample && !row.isPlaceholder {
                     if let other = row.id, !other.isEmpty, other != id,
                        !blocked.contains(other), !trashIDs.contains(other) { pinned.insert(other) }
                 }
             }), matches.count == 1, let (day, rows, digest) = target,
              let index = rows.firstIndex(where: { $0.id == id }),
              !pinning || maxPinned.map({ pinned.count < $0 }) != false else { return nil }
        let current = rows[index]
        guard !current.isSample, !current.isPlaceholder,
              current.authorId == expected.authorId,
              current.isArchived == expected.isArchived,
              current.isDeviceOnly == expected.isDeviceOnly,
              current.isFaceLocked == expected.isFaceLocked,
              current.isPinned == expected.isPinned,
              current.pinnedAt == expected.pinnedAt,
              current.isPinned != pinning else { return nil }
        var updated = rows
        updated[index].pinned = pinning ? 1 : 0
        updated[index].pinnedAt = pinning ? Date.nowMs : nil
        let oldStamp = current.updatedAt ?? 0
        guard oldStamp < Int.max else { return nil }
        updated[index].updatedAt = max(Date.nowMs, oldStamp + 1)
        var committed: Entry?
        guard saveDay(accountId: accountId, dayKey: day, entries: updated, admitsDay: { url in
            guard admits(), let bytes = primaryDayBytes(at: url),
                  Data(SHA256.hash(data: bytes)) == digest else { return false }
            return BearyTombstoneStore.publicationTombstonesAreClear(entryIds: [id],
                       accountId: accountId, allowRestored: true)
        }, admitsEditBeforePublication: { admits() && source.current() }, primaryVerifiedRows: { rows in
            committed = rows.first { $0.id == id }
        }), let committed, committed.isPinned == pinning,
            committed.pinnedAt == updated[index].pinnedAt else { return nil }
        return committed
    }

    /// Interim local admission only. There is no durable cross-day
    /// recording transaction yet. With no item and no explicit removal,
    /// ordinary known-absent recording edits can use the established date
    /// move; uncertain original/target audio must remain in the checkpoint.
    /// This reads only the two relevant physical primary and backup days.
    static func dateMoveHasConfirmedAbsentVoice(accountId: Int, original: Entry,
                                                 destinationMs: Int, recoveredUnknown: Bool) -> Bool {
        func hasVoiceEvidence(_ entry: Entry) -> Bool {
            entry.voiceKey?.nonBlank != nil || entry.voiceDuration != nil || entry.voiceFileExtension?.nonBlank != nil
        }
        guard !recoveredUnknown, !hasVoiceEvidence(original),
              let id = original.id, !id.isEmpty, let created = original.createdAt,
              let sourceDay = BearyBeijingDay.dayKey(ofMs: created, tzName: original.tzName),
              let targetDay = BearyBeijingDay.dayKey(ofMs: destinationMs, tzName: original.tzName),
              let dir = accountDir(accountId: accountId), let backup = backupDir(accountId: accountId),
              legacyVoiceFileIsConfirmedAbsent(entryId: id),
              BearyTombstoneStore.publicationTombstonesAreClear(
                entryIds: [id], accountId: accountId, allowRestored: true) else { return false }
        func relevantRows(in root: URL, day: String) -> [Entry]? {
            let url = root.appendingPathComponent(day + ".json")
            do {
                let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
                guard attrs[.type] as? FileAttributeType == .typeRegular,
                      let data = primaryDayBytes(at: url),
                      let rows = BearyStoreSchema.decodeArrayForCompleteExport(
                        Entry.self, from: data, decoder: BearyJSON.decoder) else { return nil }
                return rows.filter { $0.id == id }
            } catch let error as NSError where error.domain == NSCocoaErrorDomain
                && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
                return []
            } catch { return nil }
        }
        var currentRows = 0
        for day in Set([sourceDay, targetDay]) {
            guard let primary = relevantRows(in: dir, day: day), primary.count <= 1,
                  let previous = relevantRows(in: backup, day: day), previous.count <= 1,
                  !primary.contains(where: hasVoiceEvidence),
                  !previous.contains(where: hasVoiceEvidence) else { return false }
            for row in primary {
                guard let ms = row.createdAt,
                      BearyBeijingDay.dayKey(ofMs: ms, tzName: row.tzName) == day else { return false }
            }
            currentRows += primary.count
        }
        // The actual source or a partially committed destination must exist.
        // Backup-only evidence is not authority to resurrect an entry.
        return currentRows > 0
    }

    /// Metadata can be absent for older local recordings. A failed refill
    /// (e.g. AV duration unavailable) is not proof the actual stem is absent.
    /// Inspect names only, never create the voice directory or read audio.
    private static func legacyVoiceFileIsConfirmedAbsent(entryId: String) -> Bool {
        guard let dir = BearyVoiceFileNaming.directory else { return false }
        let stem = BearyVoiceFileNaming.sanitizedId(entryId).lowercased() + "."
        let attrs: [FileAttributeKey: Any]
        do {
            attrs = try FileManager.default.attributesOfItem(atPath: dir.path)
        } catch let error as NSError where error.domain == NSCocoaErrorDomain
            && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
            return true
        } catch { return false }
        guard attrs[.type] as? FileAttributeType == .typeDirectory else { return false }
        do {
            let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            return !names.contains { name in
                name.lowercased().hasPrefix(stem)
                    && BearyVoiceFileNaming.supportedExtensions.contains((name as NSString).pathExtension.lowercased())
            }
        } catch { return false }
    }

    /// Same-day unknown local recording refill only. Date migration has its
    /// own existing writer/retry behavior; do not introduce a new cross-day
    /// transaction or a duplicate-source admission requirement here.
    static func commitLocalVoicePreservation(accountId: Int, proposal: Entry,
                                             admitsEdit: () -> Bool = { true },
                                             primaryPreparedRows: (([Entry]) -> Bool)? = nil,
                                             resumedMoveID: String? = nil) -> Entry? {
        guard let id = proposal.id, let created = proposal.createdAt,
              let day = BearyBeijingDay.dayKey(ofMs: created, tzName: proposal.tzName),
              let before = primaryVoiceRows(accountId: accountId, dayKey: day, entryId: id),
              before.count == 1, let preservation = LocalVoicePreservation(entry: before[0]),
              preservation.sourceDay == day else { return nil }
        let intended = preservation.applying(to: proposal)
        let clamped = BearyClockClamp.entry(intended)
        guard let committedMs = clamped.createdAt,
              BearyBeijingDay.dayKey(ofMs: committedMs, tzName: clamped.tzName) == day,
              upsertEntry(accountId: accountId, entry: intended, localVoicePreservation: preservation, admitsEdit: admitsEdit,
                          primaryPreparedRows: primaryPreparedRows, resumedMoveID: resumedMoveID),
              let rows = primaryVoiceRows(accountId: accountId, dayKey: day, entryId: id),
              rows.count == 1, preservation.matches(rows[0]) else { return nil }
        // The actual resolved primary includes other existing overlay policy.
        return rows[0]
    }

    /// 发布/编辑 upsert：按篇时区定日，日文件内同 id 替换、否则追加并按服务端序重排。
    /// 编辑可改日期（createdAt 挪日）：先写新日、成功后再摘其他
    /// 日文件的同 id 旧副本——顺序反过来时新日写盘失败会把篇
    /// 删没（DeepSeek 复核必须修）；摘旧失败返回 false 让调用方
    /// 保留检查点重试，期间读侧去重取 updatedAt 新者不显两份。
    /// 返回 false 仅当无法归日或写盘失败。
    @discardableResult
    static func upsertEntry(accountId: Int, entry: Entry, removeFromOtherDays: Bool = false, localVoicePreservation: LocalVoicePreservation? = nil,
                             admitsEdit: () -> Bool = { true },
                             primaryWriteAttempt: (() -> Void)? = nil,
                             primaryVerifiedRows: (([Entry]) -> Void)? = nil,
                             primaryPreparedRows: (([Entry]) -> Bool)? = nil,
                        editorVoiceReplacement: EditorVoiceReplacement? = nil,
                        restoreDay: MCPInboxDay? = nil, resumedMoveID: String? = nil) -> Bool {
        // D24：单篇入库前钳未来时间戳，落钳后日期文件。
        let entry = BearyClockClamp.entry(entry)
        guard let createdAt = entry.createdAt, let dayKey = BearyBeijingDay.dayKey(ofMs: createdAt, tzName: entry.tzName) else { return false }
        if let localVoicePreservation {
            guard !removeFromOtherDays, dayKey == localVoicePreservation.sourceDay else { return false }
        }
        if let editorVoiceReplacement {
            guard !removeFromOtherDays, editorVoiceReplacement.matches(entry, dayKey: dayKey),
                  isContentHashMediaKey(editorVoiceReplacement.voiceHash) else { return false }
        }
        var entries = restoreDay?.displayedRows ?? loadDay(accountId: accountId, dayKey: dayKey) ?? []
        // 同 id 旧副本全摘再插（2026-12-13 同类审计）：只替 firstIndex
        // 会让第二份重复永远留在盘上。无 id/空 id 不按 id 匹配（nil==nil
        // 会误替别人的无 id 篇），直接追加。
        if let entryId = entry.id, !entryId.isEmpty {
            entries.removeAll { $0.id == entryId }
        }
        entries.append(entry)
        entries.sort { (a, b) in
            if a.createdAt != b.createdAt { return (a.createdAt ?? 0) > (b.createdAt ?? 0) }
            return (a.id ?? "") > (b.id ?? "")
        }
        guard saveDay(accountId: accountId, dayKey: dayKey, entries: entries, localVoicePreservation: localVoicePreservation,
                      admitsEditBeforePublication: admitsEdit, primaryWriteAttempt: primaryWriteAttempt, primaryVerifiedRows: primaryVerifiedRows,
                      primaryPreparedRows: primaryPreparedRows, editorVoiceReplacement: editorVoiceReplacement, inboxDay: restoreDay,
                      resumedMoveID: resumedMoveID) else { return false }
        // 跨日摘旧副本要逐日读盘，只在改日期的编辑保存时开
        // （removeFromOtherDays），批量导入／同步补拉等同日
        // upsert 不付这个价。
        if restoreDay == nil, removeFromOtherDays, let entryId = entry.id, !entryId.isEmpty,
           let dir = accountDir(accountId: accountId) {
            for otherDayKey in dayKeys(in: dir) where otherDayKey != dayKey {
                guard var otherEntries = loadDay(accountId: accountId, dayKey: otherDayKey),
                      otherEntries.contains(where: { $0.id == entryId }) else { continue }
                otherEntries.removeAll { $0.id == entryId }
                if !saveDay(accountId: accountId, dayKey: otherDayKey, entries: otherEntries) {
                    return false
                }
            }
        }
        return true
    }

    // MARK: - 片5：登录后本地桶（-1）条目并入账号桶
    //
    // 草稿腿已由 BearyDraftStore.setAccount 并入，本处只补已发布条目
    // 及其附属映射（日记本／语音／附件 sidecar）。语义（Li 定口径）：
    // 本地并入账号桶、不自动上传服务端——并入篇打 localOrigin 标记，
    // 随 iCloud／LAN 同步路走，同步收尾凭标记保留不删。
    // 调用方须在同步串行队列上调（与 kick／收尾同队互斥，见
    // BearyEntrySync.mergeLocalBucketThenKick）；本函数同步执行，
    // 逐日直读源桶（不认完整性标记，坏日保留源、下次登录重试，
    // 其余日照常并），按日批量 saveDay 写目标（千篇量级不逐篇重写）。

    // 示例篇不并入真实账号，随清源一并清掉（id 集合唯一定义在
    // Entry.sampleEntryIds，收口 2026-12-20）。

    /// 并入结果：mergedEntryCount = 本轮新写入／替换进目标桶的篇数
    /// （去重与冲突落败不计）；failedDayKeys = 源坏日或写目标失败的
    /// 源日（源保留重试）；sidecarsFailed = 附属映射有一项没并成
    /// （源 sidecar 保留重试）；aborted = shouldContinue 中途变假
    /// （切号／退出）或目标桶有读不出的日文件（fail-closed 不写）。
    struct LocalBucketMergeOutcome {
        var mergedEntryCount = 0
        var failedDayKeys: [String] = []
        var sidecarsFailed = false
        var aborted = false
        var legacyMediaEvidence: BearyLegacyMediaProof.SourceEvidence?
        var fullySucceeded: Bool { !aborted && failedDayKeys.isEmpty && !sidecarsFailed }
    }

    /// 把本地桶（-1）条目并入目标账号桶。authorName／authorHandle
    /// 为当前登录用户（并入篇作者改写为目标账号）；shouldContinue
    /// 每处理一日／写一日之前复核（捕获 uid 防切号串桶：变假即中止，
    /// 已写进捕获桶的日保留、源不清除，下次登录重试去重续并）。
    /// 幂等：源清空后重复调用为空操作（附属映射同理）。
    static func mergeLocalBucket(into targetAccountId: Int, authorName: String?, authorHandle: String?, shouldContinue: () -> Bool) -> LocalBucketMergeOutcome {
        // 单桶后登录不再认领游客桶（-1 即活桶，自并自清会删活数据）；
        // 存量账号桶由 migrateLegacyBucketsToSingleBucket 在启动时并入。
        return LocalBucketMergeOutcome()
        var outcome = LocalBucketMergeOutcome()
        guard targetAccountId != localBucketAccountId,
              let targetDir = accountDir(accountId: targetAccountId),
              let sourceDir = accountDir(accountId: localBucketAccountId) else {
            outcome.aborted = true
            return outcome
        }
        // 源桶与 sidecar 全空时直接返回：冷启动已登录每次都触发
        // 并入，源空还全量扫目标桶解码是白费电。
        if !hasLocalBucketContent(sourceDir: sourceDir) {
            return outcome
        }
        // 源日枚举：活盘与 .bak 并集（loadDay 本就回落 .bak，只枚举
        // 活盘会漏掉只在 .bak 里的日）。
        var sourceDayKeySet = Set(dayKeys(in: sourceDir))
        if let backup = backupDir(accountId: localBucketAccountId) {
            sourceDayKeySet.formUnion(dayKeys(in: backup))
        }
        let sourceDayKeys = sourceDayKeySet.sorted()
        // 目标桶全量索引（同 id 冲突裁决与跨日去重都要）：任一目标日
        // 读不出来即整体中止——往读不全的桶里写会重复或覆盖，源保留
        // 下次登录重试（目标桶同步收尾自会修复或继续失败，不在此猜）。
        // 无源条目日时不扫目标桶（只剩 sidecar 要并，草稿语音等源
        // 文件不清、每次冷启动都会触发到这里，扫全桶是白费电）。
        var targetDays: [String: [Entry]] = [:]
        var targetIndex: [String: (dayKey: String, entry: Entry)] = [:]
        if !sourceDayKeys.isEmpty {
            for dayKey in dayKeys(in: targetDir) {
                guard let entries = loadDay(accountId: targetAccountId, dayKey: dayKey) else {
                    BearyLog.debug(tag: "BearyEntrySync", "local bucket merge aborted, target day unreadable account=%d day=%@", targetAccountId, dayKey)
                    outcome.aborted = true
                    return outcome
                }
                targetDays[dayKey] = entries
                for entry in entries {
                    if let id = entry.id { targetIndex[id] = (dayKey, entry) }
                }
            }
        }
        var dirtyTargetDays = Set<String>()
        var failedSourceDays = Set<String>()
        var sourceDayTargetDays: [String: Set<String>] = [:]
        var mergedEntryIds = Set<String>()
        for sourceDayKey in sourceDayKeys {
            if !shouldContinue() {
                outcome.aborted = true
                break
            }
            guard let sourceEntries = loadDay(accountId: localBucketAccountId, dayKey: sourceDayKey) else {
                // 坏日：不动、源保留、记诊断，其余日照常并。
                BearyLog.debug(tag: "BearyEntrySync", "local bucket merge source day unreadable, retained day=%@", sourceDayKey)
                failedSourceDays.insert(sourceDayKey)
                continue
            }
            for sourceEntry in sourceEntries {
                guard let id = sourceEntry.id, !id.isEmpty else {
                    // 无 id 篇无法去重／归属，整日保留重试，不静默丢。
                    failedSourceDays.insert(sourceDayKey)
                    continue
                }
                if Entry.sampleEntryIds.contains(id) { continue }
                var incoming = sourceEntry
                incoming.authorId = targetAccountId
                if let authorName = authorName { incoming.authorName = authorName }
                if let authorHandle = authorHandle { incoming.authorHandle = authorHandle }
                incoming.isMine = true
                // 并入篇一律本地独有（含存量无标记游客篇）；deviceOnly／
                // archived／faceLocked 原样带，不洗标记。
                incoming.localOrigin = true
                if let existing = targetIndex[id] {
                    let incomingStamp = max(incoming.updatedAt ?? 0, incoming.createdAt ?? 0)
                    let existingStamp = max(existing.entry.updatedAt ?? 0, existing.entry.createdAt ?? 0)
                    let textDiffers = (incoming.content ?? "") != (existing.entry.content ?? "")
                        || (incoming.title ?? "") != (existing.entry.title ?? "")
                    if BearySyncTieBreak.candidateWins(
                        candidateStamp: incomingStamp,
                        candidateKey: [contentFingerprint(incoming)],
                        existingStamp: existingStamp,
                        existingKey: [contentFingerprint(existing.entry)]) {
                        // 源更新胜（同戳指纹字典序胜同理）：输家若为本地版且非暗格，先存冲突快照。
                        if existing.entry.isLocalOnlyEntry, !existing.entry.isArchived, textDiffers,
                           !BearySyncConflictSnapshotStore.saveConflictSnapshot(
                               accountId: targetAccountId, entryId: id,
                               content: existing.entry.content ?? "", title: existing.entry.title) {
                            failedSourceDays.insert(sourceDayKey)
                            continue
                        }
                        if var dayEntries = targetDays[existing.dayKey],
                           let index = dayEntries.firstIndex(where: { $0.id == id }) {
                            dayEntries[index] = incoming
                            targetDays[existing.dayKey] = dayEntries
                        }
                        targetIndex[id] = (existing.dayKey, incoming)
                        dirtyTargetDays.insert(existing.dayKey)
                        sourceDayTargetDays[sourceDayKey, default: []].insert(existing.dayKey)
                        mergedEntryIds.insert(id)
                        outcome.mergedEntryCount += 1
                    } else {
                        // 目标更新或同戳指纹胜／同版：源版落败，非暗格且文字不同存快照。
                        if !incoming.isArchived, textDiffers,
                           !BearySyncConflictSnapshotStore.saveConflictSnapshot(
                               accountId: targetAccountId, entryId: id,
                               content: incoming.content ?? "", title: incoming.title) {
                            failedSourceDays.insert(sourceDayKey)
                            continue
                        }
                        // 存量半截并入留下的目标篇（作者仍是 -1）：就地
                        // 改归属并补本地独有标记，免收尾误删。
                        if existing.entry.authorId == localBucketAccountId {
                            var patched = existing.entry
                            patched.authorId = targetAccountId
                            if let authorName = authorName { patched.authorName = authorName }
                            if let authorHandle = authorHandle { patched.authorHandle = authorHandle }
                            patched.isMine = true
                            patched.localOrigin = true
                            if var dayEntries = targetDays[existing.dayKey],
                               let index = dayEntries.firstIndex(where: { $0.id == id }) {
                                dayEntries[index] = patched
                                targetDays[existing.dayKey] = dayEntries
                            }
                            targetIndex[id] = (existing.dayKey, patched)
                            dirtyTargetDays.insert(existing.dayKey)
                            sourceDayTargetDays[sourceDayKey, default: []].insert(existing.dayKey)
                        }
                        mergedEntryIds.insert(id)
                    }
                } else {
                    guard let createdAt = incoming.createdAt,
                          let dayKey = BearyBeijingDay.dayKey(ofMs: createdAt, tzName: incoming.tzName) else {
                        failedSourceDays.insert(sourceDayKey)
                        continue
                    }
                    targetDays[dayKey, default: []].append(incoming)
                    targetIndex[id] = (dayKey, incoming)
                    dirtyTargetDays.insert(dayKey)
                    sourceDayTargetDays[sourceDayKey, default: []].insert(dayKey)
                    mergedEntryIds.insert(id)
                    outcome.mergedEntryCount += 1
                }
            }
        }
        if outcome.aborted {
            outcome.failedDayKeys = sourceDayKeys.filter { failedSourceDays.contains($0) }
            return outcome
        }
        // 按日批量写目标：任一日写失败，碰过该日的源日全部保留重试
        // （已写成的目标日不回滚，重试时同 id 去重）。
        var failedTargetDays = Set<String>()
        for dayKey in dirtyTargetDays.sorted() {
            if !shouldContinue() {
                outcome.aborted = true
                break
            }
            var entries = targetDays[dayKey] ?? []
            entries.sort { (a, b) in
                if a.createdAt != b.createdAt { return (a.createdAt ?? 0) > (b.createdAt ?? 0) }
                return (a.id ?? "") > (b.id ?? "")
            }
            if !saveDay(accountId: targetAccountId, dayKey: dayKey, entries: entries) {
                failedTargetDays.insert(dayKey)
            }
        }
        if outcome.aborted {
            outcome.failedDayKeys = sourceDayKeys.filter { failedSourceDays.contains($0) }
            return outcome
        }
        for (sourceDayKey, touched) in sourceDayTargetDays where !touched.isDisjoint(with: failedTargetDays) {
            failedSourceDays.insert(sourceDayKey)
        }
        outcome.failedDayKeys = sourceDayKeys.filter { failedSourceDays.contains($0) }
        // 附属映射：日记本（books＋assignments＋封面）、语音、附件。
        // 拷贝式并入（目标已有优先），源原件只在全部成功后清，失败
        // 保留重试；重试时条目可能已清源，故三项都按源目录全量扫，
        // 不依赖本轮 mergedEntryIds（语音清源除外，见下）。
        let booksOk = BearyDiaryBookStore.mergeLocalBucket(into: targetAccountId, excludingEntryIds: Entry.sampleEntryIds)
        let voiceOk = mergeLocalVoiceSidecars(into: targetAccountId)
        let attachmentsOk = BearyDiaryAttachmentStore.mergeLocalBucket(into: targetAccountId, excludingEntryIds: Entry.sampleEntryIds)
        // 收藏／回收站／自定义模板／编辑检查点／冲突快照同为游客
        // 本地实体，此前漏并（登录后游客收藏与回收站整桶消失在
        // -1 桶里）；各自并集＋冲突保留，失败保留源重试。
        let bookmarksOk = BearyBookmarkSyncStore.mergeGuestBookmarks(into: targetAccountId)
        let trashOk = BearyTrashSyncStore.mergeGuestTrash(into: targetAccountId)
        let templatesOk = BearyDiaryTemplateStore.mergeGuestTemplates(
            into: targetAccountId, guestAccountId: localBucketAccountId)
        let checkpointsOk = mergeLocalEditCheckpoints(into: targetAccountId)
        let snapshotsOk = BearySyncConflictSnapshotStore.mergeGuestSnapshots(into: targetAccountId)
        outcome.sidecarsFailed = !(booksOk && voiceOk && attachmentsOk
            && bookmarksOk && trashOk && templatesOk && checkpointsOk && snapshotsOk)
        // 清源：成功的源日逐日删（活盘＋.bak 同日文件）；全部成功才
        // 整桶清（标记／状态／staging／.bak）并清 sidecar 源原件。
        // 部分失败只清成功日，失败日与 sidecar 源保留下次登录重试。
        let successfulSourceDays = sourceDayKeys.filter { !failedSourceDays.contains($0) }
        if outcome.fullySucceeded {
            purgeAccount(accountId: localBucketAccountId)
            BearyDiaryBookStore.clearLocalBucketSource()
            clearLocalVoiceSidecars(entryIds: mergedEntryIds)
            BearyDiaryAttachmentStore.clearLocalBucketSource()
        } else {
            BearyPeoplePublicationFence.shared.begin()
            defer { BearyPeoplePublicationFence.shared.end() }
            for dayKey in successfulSourceDays {
                if let url = dayFileURL(accountId: localBucketAccountId, dayKey: dayKey) {
                    try? FileManager.default.removeItem(at: url)
                }
                if let backup = backupDir(accountId: localBucketAccountId) {
                    try? FileManager.default.removeItem(at: backup.appendingPathComponent("\(dayKey).json"))
                }
            }
            if !successfulSourceDays.isEmpty {
                healLocalBucketCompletion(accountId: localBucketAccountId)
            }
        }
        return outcome
    }

    /// 本地桶是否有待并内容：条目日文件（活盘／.bak）、日记本状态
    /// 文件、语音目录、附件目录、收藏表、回收站文件、模板文件、
    /// 编辑检查点、冲突快照目录任一有即有。只看存在性不解码
    /// （收藏表看非空）——只有收藏没有条目时也不能早退漏并。
    private static func hasLocalBucketContent(sourceDir: URL) -> Bool {
        if !dayKeys(in: sourceDir).isEmpty { return true }
        if let backup = backupDir(accountId: localBucketAccountId), !dayKeys(in: backup).isEmpty {
            return true
        }
        if let booksURL = BearyDiaryBookStore.fileURL(accountId: localBucketAccountId),
           FileManager.default.fileExists(atPath: booksURL.path) {
            return true
        }
        if !BearyBookmarkSyncStore.allRecords(accountId: localBucketAccountId).isEmpty {
            return true
        }
        if let trashURL = BearyTrashSyncStore.fileURL(accountId: localBucketAccountId),
           FileManager.default.fileExists(atPath: trashURL.path) {
            return true
        }
        if let templatesURL = BearyDiaryTemplateStore.fileURL(accountId: localBucketAccountId),
           FileManager.default.fileExists(atPath: templatesURL.path) {
            return true
        }
        guard let base = BearyPaths.restoredStoreRoot else { return false }
        if let names = try? FileManager.default.contentsOfDirectory(atPath: base.path),
           names.contains(where: { $0.hasPrefix("beary_edit_checkpoint_\(localBucketAccountId)_") }) {
            return true
        }
        let snapshotDir = base.appendingPathComponent(
            "\(BearySyncConflictSnapshotStore.directoryPrefix)_\(localBucketAccountId)", isDirectory: true)
        if let names = try? FileManager.default.contentsOfDirectory(atPath: snapshotDir.path),
           !names.isEmpty {
            return true
        }
        for name in ["beary_voice_\(localBucketAccountId)",
                     "beary_entry_attachments_\(localBucketAccountId)",
                     "beary_draft_attachments_\(localBucketAccountId)"] {
            let dir = base.appendingPathComponent(name, isDirectory: true)
            if let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path), !names.isEmpty {
                return true
            }
        }
        return false
    }

    /// 编辑检查点并入：游客编辑本地篇留下的检查点
    /// （beary_edit_checkpoint_-1_<entryId>.json）改 accountId
    /// 字段后写入目标桶同名文件——load 时校验字段与桶一致，
    /// 只改文件名读不出来。同 entry 目标已有时 updatedAt 新者
    /// 为主，输家正文存冲突快照；检查点无暗格字段，存快照前
    /// 先查目标／游客桶条目与回收站的暗格／上锁标记，命中
    /// 即不存（与条目冲突暗格跳过快照同口径，宁丢输家版不
    /// 让暗格正文进快照列表）。解码失败保留源并计失败，不删
    /// 未提交修改的唯一副本。成功逐个删源，幂等。
    private static func mergeLocalEditCheckpoints(into targetAccountId: Int) -> Bool {
        guard let base = BearyPaths.restoredStoreRoot else { return false }
        let prefix = "beary_edit_checkpoint_\(localBucketAccountId)_"
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: base.path) else {
            return true
        }
        var ok = true
        for name in names where name.hasPrefix(prefix) && name.hasSuffix(".json") {
            let sourceURL = base.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: sourceURL),
                  var checkpoint = try? JSONDecoder().decode(
                    BearyDraftStore.BearyEditCheckpoint.self, from: data) else {
                ok = false
                continue
            }
            if Entry.sampleEntryIds.contains(checkpoint.entryId) {
                try? FileManager.default.removeItem(at: sourceURL)
                continue
            }
            let targetName = "beary_edit_checkpoint_\(targetAccountId)_"
                + String(name.dropFirst(prefix.count))
            let targetURL = base.appendingPathComponent(targetName)
            if FileManager.default.fileExists(atPath: targetURL.path) {
                guard let targetData = try? Data(contentsOf: targetURL),
                      let existing = try? JSONDecoder().decode(
                        BearyDraftStore.BearyEditCheckpoint.self, from: targetData) else {
                    // 目标检查点损坏：不覆盖、源保留重试。
                    ok = false
                    continue
                }
                var existingBody = existing
                var checkpointBody = checkpoint
                existingBody.accountId = 0
                checkpointBody.accountId = 0
                existingBody.updatedAt = 0
                checkpointBody.updatedAt = 0
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                if let existingData = try? encoder.encode(existingBody),
                   let checkpointData = try? encoder.encode(checkpointBody),
                   existingData == checkpointData {
                    try? FileManager.default.removeItem(at: sourceURL)
                    continue
                }
                let loser = checkpoint.updatedAt > existing.updatedAt ? existing : checkpoint
                let masked = [targetAccountId, localBucketAccountId].contains { accountId in
                    let entry = (loadEntries(accountId: accountId, byIds: [checkpoint.entryId])
                        ?? loadReadableEntries(accountId: accountId, byIds: [checkpoint.entryId]))?
                        .first(where: { $0.id == checkpoint.entryId })
                    if entry?.isContentVisible == false {
                        return true
                    }
                    let trashItem = BearyTrashSyncStore.loadAll(accountId: accountId)?
                        .first(where: { $0.id == checkpoint.entryId })
                    return trashItem?.isContentVisible == false
                }
                if !masked && !BearySyncConflictSnapshotStore.saveConflictSnapshot(
                    accountId: targetAccountId, entryId: checkpoint.entryId,
                    content: loser.content, title: loser.title) {
                    ok = false
                    continue
                }
                if checkpoint.updatedAt <= existing.updatedAt {
                    try? FileManager.default.removeItem(at: sourceURL)
                    continue
                }
            }
            checkpoint.accountId = targetAccountId
            guard BearyStoreSchema.mayWrite(to: targetURL),
                  let encoded = BearyStoreSchema.encodeObject(checkpoint, encoder: JSONEncoder()) else {
                ok = false
                continue
            }
            do {
                try encoded.writeAtomically(to: targetURL)
            } catch {
                ok = false
                continue
            }
            try? FileManager.default.removeItem(at: sourceURL)
        }
        return ok
    }

    /// 语音 sidecar 并入：beary_voice_-1/ 全量拷贝到目标语音目录
    /// （目标同名优先不覆盖；示例篇录音不并）。目录命名与文件形态
    /// 见 BearyVoiceStore（该文件不在测试 target 里，故按约定在此
    /// 复一份最小搬运；改语音目录名须两处同步改）。草稿期录音
    /// （voiceId 命名）一并拷贝——草稿腿只搬草稿与图片，不搬语音，
    /// 不拷则并入账号的草稿丢录音；源原件不清（草稿腿成败独立，
    /// 源草稿若还在 -1 桶，录音须跟着留），已发布篇录音的清源见
    /// clearLocalVoiceSidecars。任一文件拷贝失败返回 false。
    private static func mergeLocalVoiceSidecars(into targetAccountId: Int) -> Bool {
        guard let base = BearyPaths.restoredStoreRoot else { return false }
        let sourceDir = base.appendingPathComponent("beary_voice_\(localBucketAccountId)", isDirectory: true)
        guard FileManager.default.fileExists(atPath: sourceDir.path) else { return true }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: sourceDir.path) else { return false }
        let targetDir = base.appendingPathComponent("beary_voice_\(targetAccountId)", isDirectory: true)
        var ok = true
        for name in names {
            let stem = (name as NSString).deletingPathExtension
            if Entry.sampleEntryIds.contains(stem) { continue }
            let destination = targetDir.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: destination.path) { continue }
            do {
                try FileManager.ensureDirectory(at: targetDir)
                try FileManager.default.copyItem(at: sourceDir.appendingPathComponent(name), to: destination)
            } catch {
                ok = false
            }
        }
        return ok
    }

    /// 并入全部成功后清源已发布篇录音（<sanitizedEntryId>.<ext>，
    /// 消毒口径与 BearyVoiceStore.sanitizedId 同款）；草稿期录音
    /// 不在此清（见 mergeLocalVoiceSidecars）。
    private static func clearLocalVoiceSidecars(entryIds: Set<String>) {
        guard let base = BearyPaths.restoredStoreRoot else { return }
        let sourceDir = base.appendingPathComponent("beary_voice_\(localBucketAccountId)", isDirectory: true)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: sourceDir.path) else { return }
        let stems = Set(entryIds.map { $0.sanitizedFileStem(replacingWith: "-") })
        for name in names where stems.contains((name as NSString).deletingPathExtension) {
            try? FileManager.default.removeItem(at: sourceDir.appendingPathComponent(name))
        }
    }
    // MARK: - 单桶迁移（2026-12-15 Li 定）
    //
    // 日记不认账号：存量账号桶在升级后首次启动、进主界面前并入单桶
    // （-1）。合并以不丢为准：同 id 同内容留一条，不同内容新者为正文、
    // 输家存冲突副本（暗格/上锁/deviceOnly 输家不进冲突副本）；收藏取
    // 并集；日记本同名合并/冲突改名；草稿留最新、输家进冲突副本；
    // 快照随日记走。任一源桶失败：源不动、下次启动重试（幂等去重）。
    // 全部成功并校验后，源文件整组改名进
    // beary_single_bucket_legacy_backup_<id>_<ts>/ 留 30 天，到期自动清，
    // 数据管理可手动提前清（清除本机数据一并清）。备份不进同步目录。

    struct SingleBucketMigrationReport: Codable {
        var mergedEntryCount: Int = 0
        var sourceAccountIds: [Int] = []
        var failedSourceAccountIds: [Int] = []
        var completedAtMs: Int64 = 0
        var scanIncomplete: Bool?
        var retiredAwaitingSemanticProof: [Int]?
        var unverifiedHistoricalSources: [Int]?
        var interruptedImportSources: [Int]?
    }

    private static let singleBucketDoneKey = "beary.singleBucket.migration.v1.done"
    private static let singleBucketReportKey = "beary.singleBucket.migration.v1.report"
    static let singleBucketBackupPrefix = BearyLegacyRetirement.backupPrefix

    static func singleBucketMigrationReport() -> SingleBucketMigrationReport? {
        guard let data = UserDefaults.standard.data(forKey: singleBucketReportKey) else { return nil }
        return try? JSONDecoder().decode(SingleBucketMigrationReport.self, from: data)
    }

    private static let legacyScanPrefixes = [
        "beary_entry_sync_", "beary_trash_sync_", "beary_sync_conflict_snapshots_", "beary_draft_v3_",
        "beary_diary_books_", "beary_diary_templates_", "beary_voice_", "beary_entry_attachments_",
        "beary_draft_attachments_", "beary_draft_images_", "beary_diary_book_covers_", "beary_own_media_",
        "beary_edit_checkpoint_", "beary_snapshot_cache_"
    ]
    private static let legacyDefaultPrefixes = ["beary.v2.bookmarks.", "beary.v2.bookmarks.removed.",
                                                 "beary.v2.profileAssets."]

    private static func legacyId(_ name: String, prefix: String) -> Int? {
        guard name.hasPrefix(prefix) else { return nil }
        let digits = String(name.dropFirst(prefix.count).prefix { $0.isASCII && $0.isNumber })
        guard let id = Int(digits), id > 0 else { return nil }
        return id
    }

    private static let legacyControlFilePrefixes = ["beary_book_sync_", "beary_draft_sync_"]
    private static let legacyControlDefaultPrefixes = ["beary.tombstone.pending."]

    static func unresolvedLegacyControlIds(fileNames: [String], defaultKeys: [String]) -> Set<Int> {
        var ids = Set<Int>()
        for name in fileNames {
            for prefix in legacyControlFilePrefixes {
                if let id = legacyId(name, prefix: prefix) { ids.insert(id) }
            }
        }
        for key in defaultKeys {
            for prefix in legacyControlDefaultPrefixes {
                if let id = legacyId(key, prefix: prefix) { ids.insert(id) }
            }
        }
        return ids
    }

    static func discoveredLegacyAccountIds(fileNames: [String], defaultKeys: [String]) -> [Int]? {
        var ids = unresolvedLegacyControlIds(fileNames: fileNames, defaultKeys: defaultKeys)
        for name in fileNames {
            for prefix in [BearyLegacyRetirement.receiptPrefix, singleBucketBackupPrefix]
                where name.hasPrefix(prefix) && legacyId(name, prefix: prefix) == nil {
                return nil
            }
            for prefix in legacyScanPrefixes + [BearyLegacyRetirement.receiptPrefix, singleBucketBackupPrefix] {
                if let id = legacyId(name, prefix: prefix) { ids.insert(id) }
            }
        }
        for key in defaultKeys {
            for prefix in legacyDefaultPrefixes {
                if let id = legacyId(key, prefix: prefix) { ids.insert(id) }
            }
        }
        return ids.sorted()
    }

    private static func strictLegacyAccountIds(base: URL) -> [Int]? {
        let names: [String]
        if BearyLegacyRetirement.absent(base) { names = [] }
        else if let listed = try? FileManager.default.contentsOfDirectory(atPath: base.path) { names = listed }
        else { return nil }
        return discoveredLegacyAccountIds(fileNames: names,
            defaultKeys: Array(UserDefaults.standard.dictionaryRepresentation().keys))
    }

    static func legacyAccountIds() -> [Int] {
        guard let base = BearyPaths.restoredStoreRoot else { return [] }
        return strictLegacyAccountIds(base: base) ?? []
    }

    enum SongPurgeEvidence: Equatable {
        case verified
        case ambiguous
        case retry
    }

    /// Only conclusively absent legacy sources can authorize removal from the
    /// shared raw-ID song bucket. An inaccessible source is not historical
    /// ambiguity: retain the existing terminal cleanup ticket and recheck.
    static func songPurgeNamespaceEvidence() -> SongPurgeEvidence {
        guard let base = BearyPaths.restoredStoreRoot else { return .retry }
        let names: [String]
        let exists: Bool
        do {
            guard try FileManager.default.attributesOfItem(atPath: base.path)[.type] as? FileAttributeType == .typeDirectory else { return .ambiguous }
            exists = true
        } catch let error as NSError where error.domain == NSCocoaErrorDomain
            && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
            exists = false
        } catch { return .retry }
        if exists {
            // A disappeared or unreadable directory after stat is retryable.
            guard let listed = try? FileManager.default.contentsOfDirectory(atPath: base.path) else { return .retry }
            names = listed
        } else { names = [] }
        guard let legacy = discoveredLegacyAccountIds(fileNames: names,
            defaultKeys: Array(UserDefaults.standard.dictionaryRepresentation().keys)),
            legacy.isEmpty else { return .ambiguous }
        guard UserDefaults.standard.object(forKey: singleBucketReportKey) != nil else { return .verified }
        guard let report = singleBucketMigrationReport(), report.scanIncomplete != true,
              report.failedSourceAccountIds.isEmpty,
              (report.unverifiedHistoricalSources ?? []).isEmpty,
              (report.interruptedImportSources ?? []).isEmpty,
              (report.retiredAwaitingSemanticProof ?? []).isEmpty else { return .ambiguous }
        return .verified
    }

    /// Use the established retirement names only. An extra old file matching
    /// the account scan is unresolved evidence, not permission to ignore it.
    private static func retirementNames(base: URL, sourceId: Int) -> Set<String>? {
        let names: [String]
        if BearyLegacyRetirement.absent(base) { names = [] }
        else if let listed = try? FileManager.default.contentsOfDirectory(atPath: base.path) { names = listed }
        else { return nil }
        guard !unresolvedLegacyControlIds(fileNames: names,
            defaultKeys: Array(UserDefaults.standard.dictionaryRepresentation().keys)).contains(sourceId) else { return nil }
        let fixed = Set([
            "beary_entry_sync_\(sourceId)", "beary_entry_sync_\(sourceId).staging",
            "beary_entry_sync_\(sourceId).bak", "beary_entry_sync_\(sourceId)_state.json",
            "beary_entry_sync_\(sourceId)_outbox.json", "beary_trash_sync_\(sourceId)",
            "beary_trash_sync_\(sourceId)_state.json", "beary_sync_conflict_snapshots_\(sourceId)",
            "beary_draft_v3_\(sourceId).json", "beary_draft_images_\(sourceId)",
            "beary_diary_books_\(sourceId).json", "beary_diary_book_covers_\(sourceId)",
            "beary_diary_templates_\(sourceId).json", "beary_voice_\(sourceId)",
            "beary_entry_attachments_\(sourceId)", "beary_draft_attachments_\(sourceId)",
            "beary_own_media_\(sourceId)", "beary_mine_search_\(sourceId).sqlite3",
            "beary_mine_search_\(sourceId).sqlite3-wal", "beary_mine_search_\(sourceId).sqlite3-shm",
            "beary_mine_search_\(sourceId).sqlite3-journal"
        ])
        let prefixes = ["beary_edit_checkpoint_\(sourceId)_", "beary_snapshot_cache_\(sourceId)_"]
        let selected = Set(names.filter { name in fixed.contains(name) || prefixes.contains(where: { name.hasPrefix($0) }) })
        let discovered = Set(names.filter { name in legacyScanPrefixes.contains(where: { legacyId(name, prefix: $0) == sourceId }) })
        guard discovered.isSubset(of: selected) else { return nil }
        return selected
    }

    /// Old physical defaults remain read-only migration inputs. Fingerprint
    /// them rather than repeatedly applying unchanged stale records at launch.
    private static func retirementDefaults(sourceId: Int) -> [String: String]? {
        let known = Set(legacyDefaultPrefixes.map { $0 + String(sourceId) })
        let keys = Array(UserDefaults.standard.dictionaryRepresentation().keys)
        guard !unresolvedLegacyControlIds(fileNames: [], defaultKeys: keys).contains(sourceId) else { return nil }
        let matching = keys.filter { key in
            legacyDefaultPrefixes.contains { legacyId(key, prefix: $0) == sourceId }
        }
        guard Set(matching).isSubset(of: known) else { return nil }
        var result: [String: String] = [:]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        for prefix in legacyDefaultPrefixes {
            let key = prefix + String(sourceId)
            guard let raw = UserDefaults.standard.object(forKey: key) else {
                result[key] = "absent"
                continue
            }
            let data: Data
            if prefix == "beary.v2.profileAssets." {
                guard let stored = raw as? Data else { return nil }
                data = stored
            } else {
                guard let table = raw as? [String: Int], let encoded = try? encoder.encode(table) else { return nil }
                data = encoded
            }
            result[key] = "sha256:" + SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
        return result
    }

    private static func hasUnknownHistoricalBackup(base: URL, sourceId: Int, admitted: String?) -> Bool {
        if BearyLegacyRetirement.absent(base) { return false }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: base.path) else { return true }
        return names.contains { name in
            guard name != admitted, legacyId(name, prefix: singleBucketBackupPrefix) == sourceId else { return false }
            // The exclusive receipt publication moves its only staged file
            // out of the stage directory. A crash after that success may
            // leave a truly empty stage. With an admitted receipt path, this
            // empty directory is not a separate historical backup.
            if admitted != nil, name.hasPrefix(singleBucketBackupPrefix + String(sourceId) + "_stage-") {
                let url = base.appendingPathComponent(name)
                if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                   attrs[.type] as? FileAttributeType == .typeDirectory,
                   let children = try? FileManager.default.contentsOfDirectory(atPath: url.path), children.isEmpty {
                    return false
                }
            }
            return true
        }
    }

    /// Only the byte-proven media paths from the existing migration proof
    /// qualify here. Other historical metadata/voice/book/outbox semantics
    /// still lack independent preservation receipts; they remain recoverable.
    private static func retirementExpiryAllowed(base: URL, sourceId: Int, names: Set<String>) -> Bool {
        guard retirementNames(base: base, sourceId: sourceId) != nil,
              let defaults = retirementDefaults(sourceId: sourceId),
              defaults.values.allSatisfy({ $0 == "absent" }) else { return false }
        let verified = Set(["beary_own_media_\(sourceId)", "beary_entry_attachments_\(sourceId)",
                            "beary_draft_attachments_\(sourceId)", "beary_draft_images_\(sourceId)"])
        guard names.allSatisfy({ verified.contains($0) || $0.hasPrefix("beary_snapshot_cache_\(sourceId)_") }),
              BearyLegacyRetirement.absent(base.appendingPathComponent("beary_book_sync_\(sourceId).json")),
              BearyLegacyRetirement.absent(base.appendingPathComponent("beary_draft_sync_\(sourceId).json")),
              UserDefaults.standard.object(forKey: "beary.tombstone.pending.\(sourceId)") == nil else { return false }
        return true
    }

    private static func cleanupExpiredSingleBucketBackups(base: URL, sourceIds: [Int]) {
        let cutoff = Int64(Date().addingTimeInterval(-30 * 24 * 3600).timeIntervalSince1970 * 1000)
        for id in sourceIds {
            guard let plan = BearyLegacyRetirement.load(base: base, sourceId: id),
                  !hasUnknownHistoricalBackup(base: base, sourceId: id, admitted: plan.backupName),
                  retirementExpiryAllowed(base: base, sourceId: id, names: Set(plan.members.keys)),
                  BearyLegacyRetirement.canExpire(base: base, plan: plan, cutoffMs: cutoff,
                      currentNames: { retirementNames(base: base, sourceId: id) },
                      currentDefaults: { retirementDefaults(sourceId: id) }) else { continue }
            // Preserve the existing 30-day policy only for a proven complete
            // backup. The separate receipt remains to block stale replay.
            do {
                try FileManager.default.removeItem(at: base.appendingPathComponent(plan.backupName))
            } catch { continue }
            _ = BearyLegacyRetirement.compactMissingBackup(base: base, plan: plan,
                currentNames: { retirementNames(base: base, sourceId: id) },
                currentDefaults: { retirementDefaults(sourceId: id) })
        }
    }

    private static func runPreparedLegacyImport(base: URL, plan: BearyLegacyRetirement.Plan,
                                                report: inout SingleBucketMigrationReport,
                                                freshlyPrepared: Bool) -> Bool {
        let sourceId = plan.sourceId
        let currentNames = { retirementNames(base: base, sourceId: sourceId) }
        let currentDefaults = { retirementDefaults(sourceId: sourceId) }
        guard (freshlyPrepared || mergeLegacyProvedMedia(from: sourceId, phase: .prepare)),
              let started = BearyLegacyRetirement.beginImport(base: base, plan: plan,
                  currentNames: currentNames, currentDefaults: currentDefaults,
                  freshlyPrepared: freshlyPrepared) else { return false }
        let result = mergeLegacyBucket(from: sourceId)
        report.mergedEntryCount += result.mergedEntryCount
        guard result.fullySucceeded, let evidence = result.legacyMediaEvidence,
              legacyMediaEvidence(from: sourceId) == evidence,
              mergeLegacyProvedMedia(from: sourceId, phase: .receipt),
              legacyMediaEvidence(from: sourceId) == evidence,
              let admitted = BearyLegacyRetirement.admitVerifiedImport(base: base, plan: started,
                  currentNames: currentNames, currentDefaults: currentDefaults) else { return false }
        return BearyLegacyRetirement.finish(base: base, plan: admitted,
            currentNames: currentNames, currentDefaults: currentDefaults)
    }

    /// Former backup names without a durable receipt are not proof of
    /// retirement. Resume exact plans first; never reimport a partial batch.
    @discardableResult
    static func migrateLegacyBucketsToSingleBucket() -> SingleBucketMigrationReport {
        // 冷启单桶迁移扫描量测：含稳态无存量桶时的全量扫描成本，
        // 早退路径 defer 同样收尾。
        let interval = BearyPerf.begin(BearyPerf.Name.launchSingleBucketMigration)
        defer { BearyPerf.end(interval) }
        var report = singleBucketMigrationReport() ?? SingleBucketMigrationReport()
        let oldDone = UserDefaults.standard.bool(forKey: singleBucketDoneKey)
        let reportedBefore = Set(report.sourceAccountIds).union(report.unverifiedHistoricalSources ?? [])
        guard !BearyLegacyRetirement.clearPending(),
              let base = BearyPaths.restoredStoreRoot, let sourceIds = strictLegacyAccountIds(base: base) else {
            report.scanIncomplete = true
            UserDefaults.standard.set(false, forKey: singleBucketDoneKey)
            saveSingleBucketReport(report)
            return report
        }
        if !sourceIds.isEmpty && BearyLegacyRetirement.absent(base) {
            do { try FileManager.ensureDirectory(at: base) }
            catch {
                report.scanIncomplete = true
                UserDefaults.standard.set(false, forKey: singleBucketDoneKey)
                saveSingleBucketReport(report)
                return report
            }
        }
        report.scanIncomplete = false
        var failed: [Int] = []
        var retained: [Int] = []
        var interrupted: [Int] = []
        var unverifiedHistory = Set(report.unverifiedHistoricalSources ?? [])
        for priorId in reportedBefore where !sourceIds.contains(priorId) {
            // A legacy success report without its old source or a durable
            // receipt is historical evidence only, never a fresh success.
            unverifiedHistory.insert(priorId)
            report.sourceAccountIds.removeAll { $0 == priorId }
            failed.append(priorId)
        }
        for sourceId in sourceIds {
            let receiptURL = BearyLegacyRetirement.receiptURL(base: base, sourceId: sourceId)
            let currentNames = { retirementNames(base: base, sourceId: sourceId) }
            let currentDefaults = { retirementDefaults(sourceId: sourceId) }
            var verified = false
            if !BearyLegacyRetirement.clearPending() {
                if let prior = BearyLegacyRetirement.load(base: base, sourceId: sourceId) {
                    if !hasUnknownHistoricalBackup(base: base, sourceId: sourceId, admitted: prior.backupName) {
                        if !prior.importStarted {
                            verified = runPreparedLegacyImport(base: base, plan: prior,
                                report: &report, freshlyPrepared: false)
                        } else if prior.admittedForRetirement {
                            verified = BearyLegacyRetirement.finish(base: base, plan: prior,
                                currentNames: currentNames, currentDefaults: currentDefaults)
                        }
                    }
                } else if BearyLegacyRetirement.absent(receiptURL),
                          oldDone || reportedBefore.contains(sourceId) {
                    // Old builds could set done after a partial move. Never
                    // manufacture a new receipt by replaying its old inputs.
                    unverifiedHistory.insert(sourceId)
                } else if BearyLegacyRetirement.absent(receiptURL),
                          !hasUnknownHistoricalBackup(base: base, sourceId: sourceId, admitted: nil),
                          let names = currentNames(), let defaults = currentDefaults(),
                          mergeLegacyProvedMedia(from: sourceId, phase: .prepare),
                          let plan = BearyLegacyRetirement.prepare(base: base, sourceId: sourceId, names: names,
                              defaults: defaults, expiryAllowed: retirementExpiryAllowed(base: base,
                                  sourceId: sourceId, names: names), currentNames: currentNames) {
                    verified = runPreparedLegacyImport(base: base, plan: plan,
                        report: &report, freshlyPrepared: true)
                }
            }
            if verified { unverifiedHistory.remove(sourceId) }
            if let pending = BearyLegacyRetirement.load(base: base, sourceId: sourceId),
               pending.importStarted && !pending.admittedForRetirement { interrupted.append(sourceId) }
            if verified, let receipt = BearyLegacyRetirement.load(base: base, sourceId: sourceId),
               receipt.expiryAllowed, retirementExpiryAllowed(base: base, sourceId: sourceId,
                                                               names: Set(receipt.members.keys)) {
                if !report.sourceAccountIds.contains(sourceId) { report.sourceAccountIds.append(sourceId) }
            } else {
                if verified { retained.append(sourceId) }
                report.sourceAccountIds.removeAll { $0 == sourceId }
                failed.append(sourceId)
            }
        }
        report.interruptedImportSources = interrupted
        report.retiredAwaitingSemanticProof = retained
        report.unverifiedHistoricalSources = unverifiedHistory.sorted()
        report.failedSourceAccountIds = Array(Set(failed).union(unverifiedHistory)).sorted()
        if report.failedSourceAccountIds.isEmpty { report.completedAtMs = Int64(Date.nowMs) }
        UserDefaults.standard.set(report.failedSourceAccountIds.isEmpty, forKey: singleBucketDoneKey)
        saveSingleBucketReport(report)
        if !BearyLegacyRetirement.clearPending() {
            cleanupExpiredSingleBucketBackups(base: base, sourceIds: sourceIds)
            healLocalBucketCompletion(accountId: localBucketAccountId)
        }
        return report
    }

    private static func saveSingleBucketReport(_ report: SingleBucketMigrationReport) {
        guard BearyStoreSchema.mayWrite(
            defaultsData: UserDefaults.standard.data(forKey: singleBucketReportKey)),
              let data = BearyStoreSchema.encodeObject(report, encoder: JSONEncoder()) else { return }
        UserDefaults.standard.set(data, forKey: singleBucketReportKey)
    }

    /// 单个存量账号桶并入单桶。任一步失败整桶判负、源保留重试。
    static func mergeLegacyBucket(from sourceAccountId: Int) -> LocalBucketMergeOutcome {
        var outcome = LocalBucketMergeOutcome()
        if sourceAccountId == localBucketAccountId { return outcome }
        guard !BearyLegacyRetirement.clearPending(),
              let sourceDir = legacyAccountDir(accountId: sourceAccountId),
              let targetDir = accountDir(accountId: localBucketAccountId) else {
            outcome.aborted = true
            return outcome
        }
        // Known media collisions fail before publishing any old diary or
        // draft metadata. Actual copies remain in the original sidecar phase.
        guard let mediaEvidence = legacyMediaEvidence(from: sourceAccountId),
              mergeLegacyProvedMedia(from: sourceAccountId, phase: .prepare),
              legacyMediaEvidence(from: sourceAccountId) == mediaEvidence else {
            outcome.sidecarsFailed = true
            outcome.aborted = true
            return outcome
        }
        // 源日枚举：活盘与 .bak 并集。
        var sourceDayKeySet = Set(dayKeys(in: sourceDir))
        if let backup = legacyBackupDir(accountId: sourceAccountId) {
            sourceDayKeySet.formUnion(dayKeys(in: backup))
        }
        let sourceDayKeys = sourceDayKeySet.sorted()
        // 目标全量索引；任一目标日读不出即中止（fail-closed）。
        var targetDays: [String: [Entry]] = [:]
        var targetIndex: [String: (dayKey: String, entry: Entry)] = [:]
        if !sourceDayKeys.isEmpty {
            for dayKey in dayKeys(in: targetDir) {
                guard let entries = loadDay(accountId: localBucketAccountId, dayKey: dayKey) else {
                    outcome.aborted = true
                    return outcome
                }
                targetDays[dayKey] = entries
                for entry in entries {
                    if let id = entry.id { targetIndex[id] = (dayKey, entry) }
                }
            }
        }
        var dirtyTargetDays = Set<String>()
        var failedSourceDays = Set<String>()
        var sourceEntryIds = Set<String>()
        for sourceDayKey in sourceDayKeys {
            guard !BearyLegacyRetirement.clearPending() else {
                outcome.aborted = true
                return outcome
            }
            guard let sourceEntries = loadDayFile(dayKey: sourceDayKey, directory: sourceDir)
                    ?? loadDayFile(dayKey: sourceDayKey, directory: legacyBackupDir(accountId: sourceAccountId)) else {
                failedSourceDays.insert(sourceDayKey)
                continue
            }
            for sourceEntry in sourceEntries {
                guard let id = sourceEntry.id, !id.isEmpty else {
                    failedSourceDays.insert(sourceDayKey)
                    continue
                }
                if Entry.sampleEntryIds.contains(id) { continue }
                sourceEntryIds.insert(id)
                var incoming = sourceEntry
                incoming.isMine = true
                incoming.localOrigin = true
                if let existing = targetIndex[id] {
                    let incomingStamp = max(incoming.updatedAt ?? 0, incoming.createdAt ?? 0)
                    let existingStamp = max(existing.entry.updatedAt ?? 0, existing.entry.createdAt ?? 0)
                    let sameContent = contentFingerprint(incoming) == contentFingerprint(existing.entry)
                    if sameContent {
                        // 同内容留一条；隐私标记取或，防暗格/上锁被洗掉。
                        var kept = existing.entry
                        kept.archived = (existing.entry.isArchived || incoming.isArchived) ? 1 : existing.entry.archived
                        kept.faceLocked = (existing.entry.isFaceLocked || incoming.isFaceLocked) ? 1 : existing.entry.faceLocked
                        kept.deviceOnly = (existing.entry.deviceOnly ?? false) || (incoming.deviceOnly ?? false)
                        if kept.archived != existing.entry.archived
                            || kept.faceLocked != existing.entry.faceLocked
                            || kept.deviceOnly != existing.entry.deviceOnly {
                            if var dayEntries = targetDays[existing.dayKey],
                               let index = dayEntries.firstIndex(where: { $0.id == id }) {
                                dayEntries[index] = kept
                                targetDays[existing.dayKey] = dayEntries
                            }
                            targetIndex[id] = (existing.dayKey, kept)
                            dirtyTargetDays.insert(existing.dayKey)
                        }
                        continue
                    }
                    let incomingWins = BearySyncTieBreak.candidateWins(
                        candidateStamp: incomingStamp,
                        candidateKey: [contentFingerprint(incoming)],
                        existingStamp: existingStamp,
                        existingKey: [contentFingerprint(existing.entry)])
                    var winner = incomingWins ? incoming : existing.entry
                    let loser = incomingWins ? existing.entry : incoming
                    let loserMasked = !loser.isContentVisible || loser.isDeviceOnly
                        || !winner.isContentVisible || winner.isDeviceOnly
                    if !loserMasked,
                       !BearySyncConflictSnapshotStore.saveConflictSnapshot(
                           accountId: localBucketAccountId, entryId: id,
                           content: loser.content ?? "", title: loser.title) {
                        failedSourceDays.insert(sourceDayKey)
                        continue
                    }
                    winner.archived = (winner.isArchived || loser.isArchived) ? 1 : winner.archived
                    winner.faceLocked = (winner.isFaceLocked || loser.isFaceLocked) ? 1 : winner.faceLocked
                    winner.deviceOnly = (winner.deviceOnly ?? false) || (loser.deviceOnly ?? false)
                    winner.isMine = true
                    winner.localOrigin = true
                    // 胜者按自己的 createdAt/tz 落日桶：改过日期的
                    // 胜者不能留在输家的日文件里。
                    let winnerDayKey = winner.createdAt.flatMap {
                        BearyBeijingDay.dayKey(ofMs: $0, tzName: winner.tzName)
                    } ?? existing.dayKey
                    if var dayEntries = targetDays[existing.dayKey],
                       let index = dayEntries.firstIndex(where: { $0.id == id }) {
                        if winnerDayKey == existing.dayKey {
                            dayEntries[index] = winner
                        } else {
                            dayEntries.remove(at: index)
                            targetDays[winnerDayKey, default: []].append(winner)
                            dirtyTargetDays.insert(winnerDayKey)
                        }
                        targetDays[existing.dayKey] = dayEntries
                    }
                    targetIndex[id] = (winnerDayKey, winner)
                    dirtyTargetDays.insert(existing.dayKey)
                    if incomingWins { outcome.mergedEntryCount += 1 }
                } else {
                    guard let createdAt = incoming.createdAt,
                          let dayKey = BearyBeijingDay.dayKey(ofMs: createdAt, tzName: incoming.tzName) else {
                        failedSourceDays.insert(sourceDayKey)
                        continue
                    }
                    targetDays[dayKey, default: []].append(incoming)
                    targetIndex[id] = (dayKey, incoming)
                    dirtyTargetDays.insert(dayKey)
                    outcome.mergedEntryCount += 1
                }
            }
        }
        for dayKey in dirtyTargetDays.sorted() {
            var entries = targetDays[dayKey] ?? []
            entries.sort { (a, b) in
                if a.createdAt != b.createdAt { return (a.createdAt ?? 0) > (b.createdAt ?? 0) }
                return (a.id ?? "") > (b.id ?? "")
            }
            guard !BearyLegacyRetirement.clearPending() else {
                outcome.aborted = true
                return outcome
            }
            if !saveDay(accountId: localBucketAccountId, dayKey: dayKey, entries: entries) {
                failedSourceDays.formUnion(sourceDayKeys)
            }
        }
        outcome.failedDayKeys = sourceDayKeys.filter { failedSourceDays.contains($0) }
        // 校验：源每篇在单桶或回收站可达（同 id 输家已进冲突副本，
        // 正文篇恒在单桶）。缺一篇即判负保留源。
        if outcome.failedDayKeys.isEmpty && !sourceEntryIds.isEmpty {
            let present = Set((loadReadableEntries(accountId: localBucketAccountId, requireCompletionMarker: false) ?? [])
                .compactMap { $0.id })
            if !sourceEntryIds.isSubset(of: present) {
                outcome.failedDayKeys = sourceDayKeys
            }
        }
        // Recheck at actual publication; a partial/failed copy cannot settle
        // the historical bucket, even if diary records were already merged.
        guard !BearyLegacyRetirement.clearPending(),
              legacyMediaEvidence(from: sourceAccountId) == mediaEvidence,
              mergeLegacyProvedMedia(from: sourceAccountId, phase: .publish),
              legacyMediaEvidence(from: sourceAccountId) == mediaEvidence else {
            outcome.sidecarsFailed = true
            return outcome
        }
        // 附属数据并集。
        let booksOk = BearyDiaryBookStore.mergeLegacyBucket(from: sourceAccountId, excludingEntryIds: Entry.sampleEntryIds)
        let attachmentsOk = BearyDiaryAttachmentStore.mergeLegacyBucket(from: sourceAccountId, excludingEntryIds: Entry.sampleEntryIds, phase: .receipt)
        let bookmarksOk = BearyBookmarkSyncStore.mergeLegacyBookmarks(from: sourceAccountId)
        let trashOk = BearyTrashSyncStore.mergeLegacyTrash(from: sourceAccountId)
        let templatesOk = BearyDiaryTemplateStore.mergeLegacyTemplates(from: sourceAccountId)
        let snapshotsOk = BearySyncConflictSnapshotStore.mergeLegacySnapshots(from: sourceAccountId)
        let checkpointsOk = mergeLegacyEditCheckpoints(from: sourceAccountId)
        let voiceOk = mergeLegacyVoiceSidecars(from: sourceAccountId)
        let draftsOk = BearyDraftStore.mergeLegacyDraftBucket(from: sourceAccountId, mediaPhase: .receipt)
        let profileOk = BearyProfileAssetsStore.mergeLegacySet(from: sourceAccountId)
        let ownMediaOk = mergeLegacyOwnMedia(from: sourceAccountId, phase: .receipt)
        let snapshotCacheOk = mergeLegacySnapshotCache(from: sourceAccountId, phase: .receipt)
        let draftImagesOk = BearyDraftStore.mergeLegacyDraftImages(from: sourceAccountId, phase: .receipt)
        outcome.sidecarsFailed = !(booksOk && attachmentsOk && bookmarksOk && trashOk
            && templatesOk && snapshotsOk && checkpointsOk && voiceOk && draftsOk
            && profileOk && ownMediaOk && snapshotCacheOk && draftImagesOk
            && legacyMediaEvidence(from: sourceAccountId) == mediaEvidence)
        if !outcome.sidecarsFailed { outcome.legacyMediaEvidence = mediaEvidence }
        return outcome
    }

    private static func mergeLegacyVoiceSidecars(from sourceAccountId: Int) -> Bool {
        guard let base = BearyPaths.restoredStoreRoot else { return false }
        let sourceDir = base.appendingPathComponent("beary_voice_\(sourceAccountId)", isDirectory: true)
        guard FileManager.default.fileExists(atPath: sourceDir.path) else { return true }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: sourceDir.path) else { return false }
        let targetDir = base.appendingPathComponent("beary_voice_\(localBucketAccountId)", isDirectory: true)
        var ok = true
        for name in names {
            let stem = (name as NSString).deletingPathExtension
            if Entry.sampleEntryIds.contains(stem) { continue }
            let source = sourceDir.appendingPathComponent(name)
            var destination = targetDir.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: destination.path) {
                // 同名同字节去重；同名不同字节不能静默丢源语音：
                // 另存 legacy 副本保留（播放仍按原名取胜者那份），
                // 副本已在且同字节即重试幂等，副本被占且不同字节
                // 则判负保留源，不放行退役。
                let sourceData = try? Data(contentsOf: source)
                if let sourceData,
                   (try? Data(contentsOf: destination)) == sourceData { continue }
                let ext = (name as NSString).pathExtension
                let altName = ext.isEmpty
                    ? "\(stem)-legacy-\(sourceAccountId)"
                    : "\(stem)-legacy-\(sourceAccountId).\(ext)"
                destination = targetDir.appendingPathComponent(altName)
                if FileManager.default.fileExists(atPath: destination.path) {
                    if let sourceData,
                       (try? Data(contentsOf: destination)) == sourceData { continue }
                    ok = false
                    continue
                }
            }
            do {
                try FileManager.ensureDirectory(at: targetDir)
                try FileManager.default.copyItem(at: source, to: destination)
            } catch { ok = false }
        }
        return ok
    }

    private static func legacyMediaEvidence(from sourceAccountId: Int) -> BearyLegacyMediaProof.SourceEvidence? {
        guard let base = BearyPaths.restoredStoreRoot else { return nil }
        return BearyLegacyMediaProof.sourceEvidence(base: base, sourceAccountId: sourceAccountId,
                                                    excludingEntryIds: Entry.sampleEntryIds)
    }

    private static func mergeLegacyProvedMedia(from sourceAccountId: Int, phase: BearyLegacyMediaProof.Phase) -> Bool {
        BearyDiaryAttachmentStore.mergeLegacyBucket(from: sourceAccountId, excludingEntryIds: Entry.sampleEntryIds,
                                                    phase: phase)
            && BearyDraftStore.mergeLegacyDraftImages(from: sourceAccountId, phase: phase)
            && mergeLegacyOwnMedia(from: sourceAccountId, phase: phase)
            && mergeLegacySnapshotCache(from: sourceAccountId, phase: phase)
    }

    private static func mergeLegacyOwnMedia(from sourceAccountId: Int, phase: BearyLegacyMediaProof.Phase) -> Bool {
        guard let base = BearyPaths.restoredStoreRoot else { return false }
        return BearyLegacyMediaProof.transferChildren(
            from: base.appendingPathComponent("beary_own_media_\(sourceAccountId)", isDirectory: true),
            to: base.appendingPathComponent("beary_own_media_\(localBucketAccountId)", isDirectory: true),
            kind: .regular, phase: phase)
    }

    private static func mergeLegacySnapshotCache(from sourceAccountId: Int, phase: BearyLegacyMediaProof.Phase) -> Bool {
        guard let base = BearyPaths.restoredStoreRoot else { return false }
        return BearyLegacyMediaProof.transferPrefixedFiles(in: base,
            from: "beary_snapshot_cache_\(sourceAccountId)_",
            to: "beary_snapshot_cache_\(localBucketAccountId)_", phase: phase)
    }

    private static func mergeLegacyEditCheckpoints(from sourceAccountId: Int) -> Bool {
        guard let base = BearyPaths.restoredStoreRoot else { return false }
        let prefix = "beary_edit_checkpoint_\(sourceAccountId)_"
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: base.path) else { return true }
        var ok = true
        for name in names where name.hasPrefix(prefix) && name.hasSuffix(".json") {
            let sourceURL = base.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: sourceURL),
                  var checkpoint = try? JSONDecoder().decode(BearyDraftStore.BearyEditCheckpoint.self, from: data) else {
                ok = false
                continue
            }
            if Entry.sampleEntryIds.contains(checkpoint.entryId) { continue }
            let targetName = "beary_edit_checkpoint_\(localBucketAccountId)_" + String(name.dropFirst(prefix.count))
            let targetURL = base.appendingPathComponent(targetName)
            if FileManager.default.fileExists(atPath: targetURL.path) {
                guard let targetData = try? Data(contentsOf: targetURL),
                      let existing = try? JSONDecoder().decode(BearyDraftStore.BearyEditCheckpoint.self, from: targetData) else {
                    ok = false
                    continue
                }
                if checkpoint.updatedAt <= existing.updatedAt { continue }
                // 输家正文存冲突副本（暗格/上锁/deviceOnly 不存）。
                let entry = loadReadableEntries(accountId: localBucketAccountId, byIds: [checkpoint.entryId])?
                    .first(where: { $0.id == checkpoint.entryId })
                let masked = entry?.isContentVisible == false || entry?.isDeviceOnly == true
                if !masked && existing.content != checkpoint.content,
                   !BearySyncConflictSnapshotStore.saveConflictSnapshot(
                       accountId: localBucketAccountId, entryId: checkpoint.entryId,
                       content: existing.content, title: existing.title) {
                    ok = false
                    continue
                }
            }
            checkpoint.accountId = localBucketAccountId
            guard BearyStoreSchema.mayWrite(to: targetURL),
                  let encoded = BearyStoreSchema.encodeObject(checkpoint, encoder: JSONEncoder()) else {
                ok = false
                continue
            }
            do {
                try encoded.writeAtomically(to: targetURL)
            } catch { ok = false }
        }
        return ok
    }


}

/// 同步冲突快照（本地）：拉取时服务端版更新、且本机有未提交编辑（编辑检查点）时，
/// 输掉的本地版先存这里、再被服务端版覆盖——与服务端快照同模型
/// （BearyEntrySnapshot：只含文字 content/title，不含照片），列表／对比／
/// 恢复到编辑器复用同一模型；服务端没有新建快照的端点（PUT 只在编辑时自动存
/// 旧版、且有 1 小时编辑时限），故冲突快照只落本机、不走服务端。
/// 目录：Application Support / beary_sync_conflict_snapshots_<uid>/<safeEntryId>.json，
/// 每篇一个文件、数组按 created_at 倒序；只在冲突时写，纯快进不写。
/// 保留口径：每篇最多保留 maxSnapshotsPerEntry 条（超了丢最旧的），不按 7 天清——
/// 它是本机未提交编辑的唯一持久副本，清掉即丢；可见箱在整理负一屏「冲突副本」
/// （BearyConflictSnapshotsViewController 读 loadAllConflictSnapshots，可打开／
/// 恢复／删单条），退出登录清整桶（见 SessionManager）。
enum BearySyncConflictSnapshotStore {
    /// Active diary merges only. The caller retains its own loser/recovery policy.
    static func allowsDiarySnapshot(_ lhs: Entry, _ rhs: Entry) -> Bool {
        lhs.isContentVisible && rhs.isContentVisible && !lhs.isDeviceOnly && !rhs.isDeviceOnly
    }

    static let directoryPrefix = "beary_sync_conflict_snapshots"

    /// 每篇最多保留的冲突快照条数：只防单篇无限攒，不按天清（见本 enum 头注）。
    private static let maxSnapshotsPerEntry = 10

    /// 全部读写走同一串行队列：后台同步 save／clear 与可见箱 delete 并发时
    /// 读改写不互相覆盖、不复活已删文件（Muse 核对 P0-4）。
    private static let queue = DispatchQueue(label: "beary.sync.conflict-snapshots")

    private static func decodeSnapshots(_ data: Data, beside url: URL? = nil) -> [BearyEntrySnapshot] {
        // D23：信封／裸数组兼容＋逐条容错，坏条原始 JSON 隔离保留。
        guard let decoded = BearyStoreSchema.decodeArray(
            BearyEntrySnapshot.self, from: data, decoder: BearyJSON.decoder) else { return [] }
        if !decoded.badRawItems.isEmpty, let url {
            BearyStoreSchema.quarantineBadItems(decoded.badRawItems, beside: url)
        }
        return decoded.items
    }

    private static func directoryURL(accountId: Int) -> URL? {
        legacyDirectoryURL(accountId: BearyEntrySyncStore.localBucketAccountId)
    }

    static func legacyDirectoryURL(accountId: Int) -> URL? {
        guard let base = BearyPaths.restoredStoreRoot else { return nil }
        return base.appendingPathComponent("\(directoryPrefix)_\(accountId)", isDirectory: true)
    }

    /// 快照文件名：entryId 只留字母/数字/-/_，其余字符换成 "-"，防路径穿越
    /// （与 BearyDraftStore.editCheckpointFileURL 同款消毒口径）。
    private static func fileURL(accountId: Int, entryId: String) -> URL? {
        guard let dir = directoryURL(accountId: accountId), !entryId.isEmpty else { return nil }
        let safeEntryId = entryId.sanitizedFileStem(replacingWith: "-")
        let url = dir.appendingPathComponent("\(safeEntryId).json")
        let dirPath = dir.standardized.path
        let filePath = url.standardized.path
        guard filePath.hasPrefix(dirPath + "/") else { return nil }
        return url
    }

    /// 存一条冲突快照（createdAt 取当前时刻毫秒，与服务端快照同单位）：
    /// 追加到该篇数组、按 created_at 倒序；与最新一条文字完全相同时不重复存
    /// （重复合并同一页幂等）；超上限丢最旧；写盘失败返 false。
    @discardableResult
    static func saveConflictSnapshot(accountId: Int, entryId: String, content: String, title: String?) -> Bool {
        queue.sync { saveConflictSnapshotLocked(accountId: accountId, entryId: entryId, content: content, title: title) }
    }

    /// Restore must not sacrifice the current version after a salvage-only
    /// read, an unverified write, or an owner/privacy change. Keep the
    /// established conflict writer and its exact queue for this receipt.
    static func saveVerifiedConflictSnapshot(accountId: Int, entryId: String, content: String,
                                             title: String?, didWrite: () -> Void, mayCommit: () -> Bool) -> Bool {
        queue.sync {
            guard mayCommit(), let url = fileURL(accountId: accountId, entryId: entryId),
                  let before = strictConflictSnapshots(at: url, entryId: entryId), mayCommit(),
                  saveConflictSnapshotLocked(accountId: accountId, entryId: entryId,
                      content: content, title: title, verifiedExisting: before, mayCommit: mayCommit),
                  let after = strictConflictSnapshots(at: url, entryId: entryId) else { return false }
            let verified = after.contains { $0.entryId == entryId && $0.content == content && $0.title == title }
            guard verified else { return false }
            // The existing writer also succeeds on a deduplicated backup.
            if !before.contains(where: { $0.content == content && $0.title == title }) { didWrite() }
            guard mayCommit() else { return false }
            return true
        }
    }

    private static func strictConflictSnapshots(at url: URL, entryId: String) -> [BearyEntrySnapshot]? {
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular else { return nil }
            let data = try Data(contentsOf: url)
            guard let rows = BearyStoreSchema.decodeArrayForCompleteExport(BearyEntrySnapshot.self,
                from: data, decoder: BearyJSON.decoder), rows.allSatisfy({ $0.entryId == entryId }) else { return nil }
            return rows.sorted { ($0.createdAt ?? 0) > ($1.createdAt ?? 0) }
        } catch let error as NSError where error.domain == NSCocoaErrorDomain
            && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
            return []
        } catch { return nil }
    }

    struct BackupConflictProjection {
        let texts: [BearyBackupPackage.ConflictText]
        fileprivate let stamps: [URL: BearyEditorPreparedFile.Stamp]
        func currentCheck() -> () -> Bool {
            let captured = stamps
            return {
                captured.allSatisfy {
                    BearyEditorPreparedFile.safeRestorePath($0.key) &&
                        BearyEditorPreparedFile.stamp($0.key) == $0.value
                }
            }
        }
        func isCurrent() -> Bool { currentCheck()() }
    }

    /// The caller supplies ONLY the strictly admitted live ordinary parents.
    /// Read those files by exact identity; never enumerate or decode hidden,
    /// deleted, sample or orphan conflict bodies through the display reader.
    static func completeBackupConflicts(accountId: Int, parents: Set<String>,
                                        current: () -> Bool) -> BackupConflictProjection? {
        queue.sync {
            backupConflictProjection(parents: parents, current: current) {
                fileURL(accountId: accountId, entryId: $0)
            }
        }
    }

    private static func backupConflictProjection(parents: Set<String>, current: () -> Bool,
                                                  resolve: (String) -> URL?) -> BackupConflictProjection? {
        guard current() else { return nil }
        var records: [BearyBackupPackage.ConflictText] = []
        var stamps: [URL: BearyEditorPreparedFile.Stamp] = [:]
        var bytes = 0
        for id in parents.sorted() {
            guard current(), let url = resolve(id),
                  BearyEditorPreparedFile.safeRestorePath(url),
                  let before = BearyEditorPreparedFile.stamp(url),
                  withinBackupConflictFileLimit(before),
                  let snapshots = strictConflictSnapshots(at: url, entryId: id),
                  snapshots.count <= maxSnapshotsPerEntry,
                  BearyEditorPreparedFile.stamp(url) == before else { return nil }
            stamps[url] = before
            for snapshot in snapshots {
                guard let text = backupText(snapshot, entryId: id) else { return nil }
                let size = text.entryId.utf8.count + (text.title?.utf8.count ?? 0) + text.content.utf8.count
                guard size <= BearyBackupPackage.maxConflictBytes - bytes,
                      records.count < BearyBackupPackage.maxConflictTexts else { return nil }
                bytes += size
                records.append(text)
            }
        }
        let result = BackupConflictProjection(texts: records, stamps: stamps)
        guard current(), result.isCurrent(), BearyBackupPackage.validConflictTexts(records) else { return nil }
        return result
    }

    #if DEBUG
    /// Real strict reader, exercised against a unique synthetic directory;
    /// no test accesses the user's bucket or the presentation-only reader.
    static func syntheticBackupConflictProjection(in directory: URL, parents: Set<String>) -> BackupConflictProjection? {
        queue.sync {
            guard directory.lastPathComponent.hasPrefix("beary-conflict-backup-fixture-"),
                  BearyEditorPreparedFile.safeRestorePath(directory) else { return nil }
            return backupConflictProjection(parents: parents, current: { true }) { id in
                directory.appendingPathComponent(id.sanitizedFileStem(replacingWith: "-") + ".json")
            }
        }
    }
    #endif

    private static func withinBackupConflictFileLimit(_ stamp: BearyEditorPreparedFile.Stamp) -> Bool {
        if stamp == .absent { return true }
        // JSON escaping can expand each UTF-8 byte up to six bytes; bound
        // physical reads before Data(contentsOf:), in addition to text caps.
        if case let .present(_, _, mode, bytes, _, _, _, _) = stamp {
            return mode & UInt16(S_IFMT) == UInt16(S_IFREG) && bytes >= 0 &&
                bytes <= Int64(BearyBackupPackage.maxConflictRecordBytes * maxSnapshotsPerEntry * 6 + 64 * 1024)
        }
        return false
    }

    private static func backupText(_ row: BearyEntrySnapshot, entryId: String) -> BearyBackupPackage.ConflictText? {
        guard row.entryId == entryId, let stamp = row.createdAt, let content = row.content else { return nil }
        let text = BearyBackupPackage.ConflictText(entryId: entryId, title: row.title,
            content: content, createdAt: stamp)
        return BearyBackupPackage.validConflictTexts([text]) ? text : nil
    }

    /// Restore exclusively to the local conflict list. No normal snapshot
    /// cache, diary update, media import, sync or deletion.
    static func restoreBackupConflictTexts(_ incoming: [BearyBackupPackage.ConflictText],
                                           accountId: Int, entryId: String,
                                           current: () -> Bool) -> (added: Int, duplicates: Int)? {
        queue.sync {
            guard current(), let url = fileURL(accountId: accountId, entryId: entryId),
                  BearyEditorPreparedFile.safeRestorePath(url),
                  let stamp = BearyEditorPreparedFile.stamp(url),
                  withinBackupConflictFileLimit(stamp),
                  let existing = strictConflictSnapshots(at: url, entryId: entryId) else { return nil }
            let verified = existing.compactMap { backupText($0, entryId: entryId) }
            guard verified.count == existing.count,
                  let merge = BearyBackupPackage.mergeConflictTexts(incoming, existing: verified, entryId: entryId),
                  current(), BearyEditorPreparedFile.stamp(url) == stamp else { return nil }
            if merge.added.isEmpty { return (0, merge.duplicates) }
            let rows = (existing + merge.added.map {
                BearyEntrySnapshot(id: nil, entryId: entryId, content: $0.content,
                                   title: $0.title, createdAt: $0.createdAt, starred: 0)
            }).sorted { ($0.createdAt ?? 0) > ($1.createdAt ?? 0) }
            guard rows.count <= maxSnapshotsPerEntry, BearyStoreSchema.mayWrite(to: url),
                  let data = BearyStoreSchema.encodeArray(rows, encoder: BearyJSON.encoder) else { return nil }
            do {
                try FileManager.ensureDirectory(at: url.deletingLastPathComponent())
                guard current(), BearyEditorPreparedFile.safeRestorePath(url),
                      BearyEditorPreparedFile.stamp(url) == stamp else { return nil }
                try data.writeAtomically(to: url)
                guard current(), strictConflictSnapshots(at: url, entryId: entryId) == rows else { return nil }
                return (merge.added.count, merge.duplicates)
            } catch { return nil }
        }
    }

    private static func saveConflictSnapshotLocked(accountId: Int, entryId: String, content: String, title: String?,
                                                    verifiedExisting: [BearyEntrySnapshot]? = nil,
                                                    mayCommit: () -> Bool = { true }) -> Bool {
        guard let url = fileURL(accountId: accountId, entryId: entryId) else { return false }
        var snapshots = verifiedExisting ?? loadConflictSnapshotsLocked(accountId: accountId, entryId: entryId)
        guard mayCommit() else { return false }
        // 指纹去重（MCP 止血）：与任一已有快照正文＋标题相同即
        // 不重复存——双改冲突每轮合并都会再判一次，只比最新一条
        // 时两版轮流存会互相顶掉、把上限挤满。
        if snapshots.contains(where: { $0.content == content && $0.title == title }) { return true }
        let snapshot = BearyEntrySnapshot(id: nil, entryId: entryId, content: content, title: title,
                                          createdAt: Date.nowMs, starred: 0)
        snapshots.insert(snapshot, at: 0)
        if snapshots.count > maxSnapshotsPerEntry {
            snapshots.removeLast(snapshots.count - maxSnapshotsPerEntry)
        }
        guard BearyStoreSchema.mayWrite(to: url),
              let data = BearyStoreSchema.encodeArray(snapshots, encoder: BearyJSON.encoder) else { return false }
        do {
            try FileManager.ensureDirectory(at: url.deletingLastPathComponent())
            guard mayCommit() else { return false }
            try data.writeAtomically(to: url)
            return true
        } catch {
            return false
        }
    }

    /// 读某篇的冲突快照（created_at 倒序，与服务端列表同序）；无文件/损坏返空数组。
    static func loadConflictSnapshots(accountId: Int, entryId: String) -> [BearyEntrySnapshot] {
        queue.sync { loadConflictSnapshotsLocked(accountId: accountId, entryId: entryId) }
    }

    private static func loadConflictSnapshotsLocked(accountId: Int, entryId: String) -> [BearyEntrySnapshot] {
        guard let url = fileURL(accountId: accountId, entryId: entryId),
              let data = try? Data(contentsOf: url) else { return [] }
        return decodeSnapshots(data, beside: url).sorted { ($0.createdAt ?? 0) > ($1.createdAt ?? 0) }
    }

    /// 读该账号全部冲突副本（枚举目录每篇一文件，合并后 created_at 倒序；
    /// 可见箱列表与负一屏入口计数共用）。目录不存在／文件损坏返空／跳过该文件。
    static func loadAllConflictSnapshots(accountId: Int) -> [BearyEntrySnapshot] {
        queue.sync {
            guard let dir = directoryURL(accountId: accountId),
                  let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return [] }
            var all: [BearyEntrySnapshot] = []
            for name in names where name.hasSuffix(".json") {
                guard let data = try? Data(contentsOf: dir.appendingPathComponent(name)) else { continue }
                all.append(contentsOf: decodeSnapshots(data, beside: dir.appendingPathComponent(name)))
            }
            return all.sorted { ($0.createdAt ?? 0) > ($1.createdAt ?? 0) }
        }
    }

    /// 删单条冲突副本（entryId＋createdAt＋content＋title 精确匹配、仅删唯一匹配；
    /// 删空删文件）。仅严格读证实已不存在才幂等成功，读写或回验失败均保留重试入口。
    @discardableResult
    static func deleteConflictSnapshot(accountId: Int, snapshot: BearyEntrySnapshot) -> Bool {
        queue.sync {
            guard let entryId = snapshot.entryId, !entryId.isEmpty,
                  let url = fileURL(accountId: accountId, entryId: entryId) else { return false }
            // The presentation reader salvages partial rows and maps I/O errors to [].
            // Never rewrite that projection or treat it as proof of absence.
            guard var snapshots = strictConflictSnapshots(at: url, entryId: entryId) else { return false }
            func matches(_ row: BearyEntrySnapshot) -> Bool {
                row.createdAt == snapshot.createdAt && row.content == snapshot.content && row.title == snapshot.title
            }
            guard let index = snapshots.firstIndex(where: matches) else { return true }
            snapshots.remove(at: index)
            // Indistinguishable duplicates cannot produce a single-delete receipt.
            guard !snapshots.contains(where: matches) else { return false }
            guard BearyStoreSchema.mayWrite(to: url) else { return false }
            do {
                if snapshots.isEmpty {
                    try FileManager.default.removeItem(at: url)
                } else {
                    guard let data = BearyStoreSchema.encodeArray(
                        snapshots, encoder: BearyJSON.encoder) else { return false }
                    try data.writeAtomically(to: url)
                }
                return strictConflictSnapshots(at: url, entryId: entryId) == snapshots
            } catch {
                return false
            }
        }
    }

    /// 清掉某篇的全部冲突快照（文件不存在也算成功；与列表层“清空快照”同清）。
    @discardableResult
    static func clearConflictSnapshots(accountId: Int, entryId: String) -> Bool {
        queue.sync { clearConflictSnapshotsLocked(accountId: accountId, entryId: entryId) }
    }

    private static func clearConflictSnapshotsLocked(accountId: Int, entryId: String) -> Bool {
        guard let url = fileURL(accountId: accountId, entryId: entryId) else { return false }
        guard BearyStoreSchema.mayWrite(to: url) else { return false }
        guard FileManager.default.fileExists(atPath: url.path) else { return true }
        do {
            try FileManager.default.removeItem(at: url)
            return true
        } catch {
            return false
        }
    }

    /// 清整桶（退出登录／单测 setUp-tearDown；与 BearyEntrySyncStore.purgeAccount 同款 void 口径）。
    static func purgeAccount(accountId: Int) {
        queue.sync {
            if let dir = directoryURL(accountId: accountId) {
                try? FileManager.default.removeItem(at: dir)
            }
        }
    }

    /// 游客冲突快照并入账号桶：逐篇文件数组并集（content＋
    /// title＋createdAt 去重），倒序写回。并入不按每篇上限
    /// 截断——上限是防无限攒的，下一次 saveConflictSnapshot
    /// 时自然收敛，并入当下截断会真丢输家版。示例篇快照
    /// 不并。任一文件解不出保留源并计失败，成功删源文件。
    /// 单桶迁移：存量账号冲突副本并入单桶，源不删。
    @discardableResult
    static func mergeLegacySnapshots(from sourceAccountId: Int) -> Bool {
        if sourceAccountId == BearyEntrySyncStore.localBucketAccountId { return true }
        guard let sourceDir = legacyDirectoryURL(accountId: sourceAccountId) else { return false }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: sourceDir.path) else { return true }
        var ok = true
        for name in names where name.hasSuffix(".json") {
            let sourceURL = sourceDir.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: sourceURL),
                  let sourceSnapshots = BearyStoreSchema.decodeArray(
                    BearyEntrySnapshot.self, from: data, decoder: BearyJSON.decoder)?.items else {
                ok = false
                continue
            }
            let entryId = sourceSnapshots.first?.entryId ?? name.droppingJSONSuffix
            if Entry.sampleEntryIds.contains(entryId) { continue }
            var merged = loadConflictSnapshots(accountId: BearyEntrySyncStore.localBucketAccountId, entryId: entryId)
            for snapshot in sourceSnapshots {
                let duplicate = merged.contains {
                    $0.content == snapshot.content && $0.title == snapshot.title && $0.createdAt == snapshot.createdAt
                }
                if !duplicate { merged.append(snapshot) }
            }
            merged.sort { ($0.createdAt ?? 0) > ($1.createdAt ?? 0) }
            guard let targetURL = fileURL(accountId: BearyEntrySyncStore.localBucketAccountId, entryId: entryId),
                  BearyStoreSchema.mayWrite(to: targetURL),
                  let encoded = BearyStoreSchema.encodeArray(merged, encoder: BearyJSON.encoder) else {
                ok = false
                continue
            }
            do {
                try FileManager.ensureDirectory(at: targetURL.deletingLastPathComponent())
                try encoded.writeAtomically(to: targetURL)
            } catch {
                ok = false
            }
        }
        return ok
    }

    @discardableResult
    static func mergeGuestSnapshots(into targetAccountId: Int) -> Bool {
        let guestAccountId = BearyEntrySyncStore.localBucketAccountId
        if targetAccountId == guestAccountId { return true }
        guard targetAccountId != guestAccountId,
              let guestDir = directoryURL(accountId: guestAccountId) else { return false }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: guestDir.path) else {
            return true
        }
        var ok = true
        for name in names where name.hasSuffix(".json") {
            let sourceURL = guestDir.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: sourceURL),
                  let guestSnapshots = BearyStoreSchema.decodeArray(
                    BearyEntrySnapshot.self, from: data, decoder: BearyJSON.decoder)?.items else {
                ok = false
                continue
            }
            let entryId = guestSnapshots.first?.entryId
                ?? name.droppingJSONSuffix
            if Entry.sampleEntryIds.contains(entryId) {
                continue
            }
            var merged = loadConflictSnapshots(accountId: targetAccountId, entryId: entryId)
            for snapshot in guestSnapshots {
                let duplicate = merged.contains {
                    $0.content == snapshot.content && $0.title == snapshot.title
                        && $0.createdAt == snapshot.createdAt
                }
                if !duplicate {
                    merged.append(snapshot)
                }
            }
            merged.sort { ($0.createdAt ?? 0) > ($1.createdAt ?? 0) }
            guard let targetURL = fileURL(accountId: targetAccountId, entryId: entryId),
                  BearyStoreSchema.mayWrite(to: targetURL),
                  let encoded = BearyStoreSchema.encodeArray(merged, encoder: BearyJSON.encoder) else {
                ok = false
                continue
            }
            do {
                try FileManager.ensureDirectory(at: targetURL.deletingLastPathComponent())
                try encoded.writeAtomically(to: targetURL)
            } catch {
                ok = false
                continue
            }
            // 单桶后 guest 即活桶，不清源。
        }
        return ok
    }
}

/// 回收站落盘：与日记桶平行、绝不混写。
/// 目录：Application Support / beary_trash_sync_<uid>/，单文件 trash.json（[TrashItem]，服务端序 deleted_at DESC, id DESC）。
/// 空数组文件是有意义的“已同步、回收站为空”，只有文件缺失/损坏才回网络；空了不删文件。
// Backup-only deny list. No sync API accepts this state as authority to delete a row.
// Only the local, verified trash writer can produce a first-hand purge receipt.
enum BearyDiaryBackupMarkers {
    private static let lock = NSLock()
    private static let prefix = "beary.diaryBackupMarkers.v1."
    private static func key(_ owner: Int) -> String { prefix + String(owner) }
    private struct Record: Codable, Equatable {
        var known = Set<String>()
        var local: [String: String] = [:]
        var inbound = Set<String>()
        var valid: Bool {
            guard Set(local.keys).isSubset(of: known) else { return false }
            let all = known.union(inbound)
            return all.isEmpty || BearyBackupPackage.validDiaryMarkers(Array(all))
        }
    }

    private static func readLocked(_ owner: Int) -> Record? {
        guard let raw = UserDefaults.standard.object(forKey: key(owner)) else { return Record() }
        guard let data = raw as? Data, let record = try? JSONDecoder().decode(Record.self, from: data),
              record.valid else { return nil }
        return record
    }

    private static func update(_ owner: Int, change: (inout Record) -> Void) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard var record = readLocked(owner) else { return false }
        let before = record
        change(&record)
        if before == record { return true }
        guard record.valid, let bytes = try? JSONEncoder().encode(record) else { return false }
        let defaults = UserDefaults.standard
        let name = key(owner)
        let prior = defaults.object(forKey: name)
        defaults.set(bytes, forKey: name)
        guard defaults.synchronize(), readLocked(owner) == record else {
            if let prior { defaults.set(prior, forKey: name) }
            else { defaults.removeObject(forKey: name) }
            _ = defaults.synchronize()
            return false
        }
        return true
    }

    // The receipt is bound to the exact committed purge, not just a
    // reusable diary ID. Backup bookkeeping cannot veto a permanent delete.
    fileprivate static func recordLocal(_ id: String, owner: Int, eligible: Bool) {
        let digest = BearyBackupPackage.diaryDigest(id)
        let stamp = eligible ? BearyTombstoneStore.backupPurgeStamps(owner)?[id] : nil
        _ = update(owner) { record in
            guard record.known.contains(digest) else { return }
            if let stamp {
                record.local[digest] = BearyBackupPackage.diaryDigest(stamp)
            } else {
                record.local.removeValue(forKey: digest)
                record.known.remove(digest)
            }
        }
    }

    static func rememberExported(_ hashes: Set<String>, owner: Int) -> Bool {
        guard !hashes.isEmpty else { return true }
        return update(owner) { $0.known.formUnion(hashes) }
    }

    static func rememberImported(_ hashes: [String], owner: Int, present: Set<String>, admitted: Set<String>) -> Bool {
        guard hashes.isEmpty || BearyBackupPackage.validDiaryMarkers(hashes) else { return false }
        let protected = Set(present.map(BearyBackupPackage.diaryDigest))
        let restored = Set(admitted.map(BearyBackupPackage.diaryDigest))
        return update(owner) { record in
            record.known.formUnion(restored)
            record.inbound.formUnion(Set(hashes).subtracting(protected))
        }
    }

    static func snapshot(owner: Int) -> (local: [String: String], inbound: Set<String>)? {
        lock.lock()
        defer { lock.unlock() }
        guard let value = readLocked(owner) else { return nil }
        return (value.local, value.inbound)
    }

    static func clearLocalData() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let defaults = UserDefaults.standard
        for name in defaults.dictionaryRepresentation().keys where name.hasPrefix(prefix) {
            defaults.removeObject(forKey: name)
        }
        return defaults.synchronize() && !defaults.dictionaryRepresentation().keys.contains { $0.hasPrefix(prefix) }
    }
}

enum BearyTrashSyncStore {
    // Voice recovery needs the adopted media and the original owner, not only IDs.
    static func strictVoiceTrashItems(accountId: Int, expectedSequence: Int, expectedPublication: Int) -> [TrashItem]? {
        trashFileLock.lock()
        defer { trashFileLock.unlock() }
        guard currentWriteSequence() == expectedSequence,
              BearyPeoplePublicationFence.shared.current() == expectedPublication,
              let rows = completeExportItems(accountId: accountId),
              currentWriteSequence() == expectedSequence,
              BearyPeoplePublicationFence.shared.current() == expectedPublication else { return nil }
        return rows
    }

    static let directoryPrefix = "beary_trash_sync"
    static let localBucketAccountId = -1

    /// 复用 coder（B-P1-4）：plain（默认）共享实例——旧版落盘与单测 legacy JSON
    /// 均为驼峰键，不可经 snake coder 重写（snake 口径已走 BearyJSON）；
    /// 锁只包住编解码调用本身，不跨 IO。
    private static let coderLock = NSLock()
    private static let sharedPlainEncoder = JSONEncoder()
    private static let sharedPlainDecoder = JSONDecoder()

    private static func encodePlain<T: Encodable>(_ value: T) -> Data? {
        coderLock.lock()
        defer { coderLock.unlock() }
        return try? sharedPlainEncoder.encode(value)
    }

    private static func decodePlain<T: Decodable>(_ type: T.Type, from data: Data) -> T? {
        coderLock.lock()
        defer { coderLock.unlock() }
        return try? sharedPlainDecoder.decode(type, from: data)
    }

    /// schema 信封编解码同样走锁内共享 coder（R2 G-10：此前多处
    /// 直接把 sharedPlainEncoder/Decoder 交给 encodeObject 等，
    /// 绕过 coderLock 并发用同一非线程安全实例）。锁只包编解码，
    /// 不跨 IO；调用方无人已持 coderLock（encodePlain 无调用方）。
    private static func encodeObjectPlain<T: Encodable>(_ value: T) -> Data? {
        coderLock.lock()
        defer { coderLock.unlock() }
        return BearyStoreSchema.encodeObject(value, encoder: sharedPlainEncoder)
    }

    private static func encodeArrayPlain<T: Encodable>(_ items: [T]) -> Data? {
        coderLock.lock()
        defer { coderLock.unlock() }
        return BearyStoreSchema.encodeArray(items, encoder: sharedPlainEncoder)
    }

    private static func decodeArrayPlain<T: Decodable>(
        _ type: T.Type, from data: Data
    ) -> BearyStoreSchema.DecodedArray<T>? {
        coderLock.lock()
        defer { coderLock.unlock() }
        return BearyStoreSchema.decodeArray(type, from: data, decoder: sharedPlainDecoder)
    }

    static func accountDir(accountId: Int) -> URL? {
        legacyAccountDir(accountId: localBucketAccountId)
    }

    /// 存量账号桶目录（迁移/测试播种用，日常读写不走这里）。
    static func legacyAccountDir(accountId: Int) -> URL? {
        guard let base = BearyPaths.restoredStoreRoot else { return nil }
        return base.appendingPathComponent("\(directoryPrefix)_\(accountId)", isDirectory: true)
    }

    static func legacyBackupDir(accountId: Int) -> URL? {
        guard let base = BearyPaths.restoredStoreRoot else { return nil }
        return base.appendingPathComponent("\(directoryPrefix)_\(accountId).bak", isDirectory: true)
    }

    static func fileURL(accountId: Int) -> URL? {
        guard let dir = accountDir(accountId: accountId) else { return nil }
        return dir.appendingPathComponent("trash.json")
    }

    /// 上一份完整版本：replaceItemAt 换盘时留下的旧 trash.json。
    static func backupFileURL(accountId: Int) -> URL? {
        guard let dir = accountDir(accountId: accountId) else { return nil }
        return dir.appendingPathComponent("trash.json.bak")
    }

    /// 同步状态文件（BearySyncStateRecord）：与回收站目录平行的单文件，不进桶目录。
    static func stateFileURL(accountId: Int) -> URL? {
        guard let base = BearyPaths.restoredStoreRoot else { return nil }
        return base.appendingPathComponent("\(directoryPrefix)_\(localBucketAccountId)_state.json")
    }

    private static func loadAllFile(url: URL?) -> [TrashItem]? {
        guard let url = url, let data = try? Data(contentsOf: url) else { return nil }
        // D23：逐条容错同日文件（坏条隔离、全坏回 nil 走 .bak）。
        guard let decoded = BearyStoreSchema.decodeArray(
            TrashItem.self, from: data, decoder: BearyJSON.decoder) else { return nil }
        if !decoded.badRawItems.isEmpty {
            BearyStoreSchema.quarantineBadItems(decoded.badRawItems, beside: url)
            if decoded.items.isEmpty { return nil }
        }
        return decoded.items.map { item in
            var item = item
            item.entrySnapshot?.isMine = true
            return item
        }
    }

    /// 读整桶：命中返回数组（含空数组），缺失/损坏返回 nil（调用方走网络）。
    /// r17-C2：主文件缺失/损坏时回落到上一份完整版本（.bak）；空数组文件
    /// 仍是「已同步、回收站为空」，只有主备都无才算未同步。
    static func loadAll(accountId: Int) -> [TrashItem]? {
        if let items = loadAllFile(url: fileURL(accountId: accountId)) {
            return items
        }
        return loadAllFile(url: backupFileURL(accountId: accountId))
    }

    /// Backup must not silently export an older or partially decoded trash bucket.
    static func completeExportItems(accountId: Int) -> [TrashItem]? {
        rawPurgeItems(accountId: accountId)?.map {
            var item = $0
            item.entrySnapshot?.isMine = true
            return item
        }
    }

    static func ownsPurgeItem(_ item: TrashItem, account: Int, peer: Bool) -> Bool {
        guard let snapshot = item.entrySnapshot,
              BearyEntrySyncStore.ownsPurgeRow(snapshot, id: item.id, account: account) else { return false }
        return !peer || (item.isSyncable && snapshot.isSyncable)
    }

    /// The primary trash read stops once a primary exists. The song
    /// bucket also needs a positive local owner row and the absence of
    /// competing ownership in the rollback copy. Read errors retain the
    /// pending terminal proof instead of discarding it.
    private static func songPurgeTrashEvidenceLocked(items: [TrashItem], accountId: Int, entryID: String, peer: Bool,
                                                    liveCreatedAt: Int? = nil) -> BearyEntrySyncStore.SongPurgeEvidence {
        // The caller already owns trashFileLock and has the strict primary rows.
        guard let backup = backupFileURL(accountId: accountId) else { return .retry }
        func belongs(_ rows: [TrashItem]) -> Bool {
            let matching = rows.filter { $0.id == entryID }
            return matching.count <= 1 && matching.allSatisfy { item in
                guard ownsPurgeItem(item, account: accountId, peer: peer) else { return false }
                return liveCreatedAt.map { item.entrySnapshot?.createdAt == $0 } ?? true
            }
        }
        if liveCreatedAt != nil {
            guard !items.contains(where: { $0.id == entryID }) else { return .ambiguous }
        } else {
            guard items.contains(where: { $0.id == entryID }), belongs(items) else { return .ambiguous }
        }
        let trashDir = backup.deletingLastPathComponent()
        do {
            guard try FileManager.default.attributesOfItem(atPath: trashDir.path)[.type] as? FileAttributeType == .typeDirectory else { return .ambiguous }
        } catch let error as NSError where liveCreatedAt != nil && error.domain == NSCocoaErrorDomain
            && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
            // The strict raw trash read already proved primary and rollback absent.
            return .verified
        } catch { return .retry }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: trashDir.path) else { return .retry }
        guard !names.contains(where: {
            $0.hasPrefix("trash.json.bad-") || $0.hasPrefix("trash.json.corrupt-") ||
            $0.hasPrefix("trash.json.bak.") || $0.hasPrefix("trash.json.tmp.")
        }) else { return .ambiguous }
        do {
            guard try FileManager.default.attributesOfItem(atPath: backup.path)[.type] as? FileAttributeType == .typeRegular else { return .ambiguous }
        } catch let error as NSError where error.domain == NSCocoaErrorDomain
            && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
            return .verified
        } catch { return .retry }
        guard backup.isFileURL, let data = FileManager.default.contents(atPath: backup.path) else { return .retry }
        guard let rows = BearyStoreSchema.decodeArrayForCompleteExport(
            TrashItem.self, from: data, decoder: BearyJSON.decoder), belongs(rows) else { return .ambiguous }
        return .verified
    }

    // Establish only a signed continuation, never delete a song while
    // the actual live row still exists. The same locked trash proof is
    // checked again when the serialized writer confirms primary absence.
    static func prepareLivePeerSongCleanup(_ row: Entry, accountId: Int, authorized: () -> Bool) -> Bool {
        trashFileLock.lock()
        defer { trashFileLock.unlock() }
        guard let id = row.id, row.isSyncable,
              BearyEntrySyncStore.ownsPurgeRow(row, id: id, account: accountId), authorized(),
              let items = rawPurgeItems(accountId: accountId),
              !items.contains(where: { $0.id == id }) else { return false }
        guard let createdAt = row.createdAt, createdAt > 0 else { return true } // Historical ambiguity.
        switch BearyPublishedSongStore.purgeRecordEvidence(entryID: id) {
        case .absent: return true
        case .unreadable, .present:
            let namespace = BearyEntrySyncStore.songPurgeNamespaceEvidence()
            if namespace == .retry { return false }
            guard namespace == .verified else { return true }
            switch songPurgeTrashEvidenceLocked(items: items, accountId: accountId, entryID: id,
                                               peer: true, liveCreatedAt: createdAt) {
            case .ambiguous: return true
            case .retry: return false
            case .verified:
                return BearyTombstoneStore.rememberLiveSongCleanup(id, account: accountId,
                    createdAt: createdAt, authorized: authorized)
            }
        }
    }

    static func rawPurgeItems(accountId: Int) -> [TrashItem]? {
        guard let url = fileURL(accountId: accountId),
              let backup = backupFileURL(accountId: accountId) else { return nil }
        func read(_ source: URL) throws -> [TrashItem]? {
            do {
                guard try FileManager.default.attributesOfItem(atPath: source.path)[.type] as? FileAttributeType == .typeRegular else { throw CocoaError(.fileReadCorruptFile) }
                guard let data = try? Data(contentsOf: source) else { throw CocoaError(.fileReadCorruptFile) }
                guard let items = BearyStoreSchema.decodeArrayForCompleteExport(
                    TrashItem.self, from: data, decoder: BearyJSON.decoder) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                return items
            } catch let error as NSError
                where error.domain == NSCocoaErrorDomain
                    && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
                return nil
            }
        }
        do {
            if let items = try read(url) { return items }
            // Old backup without primary is recoverable, but not proof of a complete current bucket.
            guard try read(backup) == nil else { return nil }
            do {
                let names = try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
                let recoveryEvidence = names.contains {
                    $0.hasPrefix("trash.json.bad-") || $0.hasPrefix("trash.json.corrupt-")
                        || $0.hasPrefix("trash.json.bak.") || $0.hasPrefix("trash.json.tmp.")
                }
                return recoveryEvidence ? nil : []
            } catch let error as NSError
                where error.domain == NSCocoaErrorDomain
                    && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
                return []
            }
        } catch { return nil }
    }

    /// C-P1-6：桶保存时间——trash.json 不存时间戳，取文件 mtime 作
    /// 「上次数据」标注的基准；主文件缺失时回落 .bak 的 mtime（与
    /// loadAll 的回落口径一致）；主备皆无返回 nil（调用方不显标注）。
    static func lastSavedAt(accountId: Int) -> Date? {
        if let url = fileURL(accountId: accountId),
           let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let date = attrs[.modificationDate] as? Date {
            return date
        }
        if let backupURL = backupFileURL(accountId: accountId),
           let attrs = try? FileManager.default.attributesOfItem(atPath: backupURL.path),
           let date = attrs[.modificationDate] as? Date {
            return date
        }
        return nil
    }

    /// 仍有可读数据（主文件或 .bak 能解码，含空数组）——中断时状态记 partial 的前提。
    static func hasReadableData(accountId: Int) -> Bool {
        return loadAll(accountId: accountId) != nil
    }

    /// 可读条数（状态文件里的 itemCount）。
    static func readableItemCount(accountId: Int) -> Int {
        return loadAll(accountId: accountId)?.count ?? 0
    }

    /// 一次解码复用：可读条数，nil = 无可读数据。markTrashPartial 单次调用，
    /// 免得 hasReadableData 与 readableItemCount 各解整份 trash.json 一遍。
    static func readableDataSummary(accountId: Int) -> Int? {
        return loadAll(accountId: accountId)?.count
    }

    /// 5-26 回收站写盘代际（与日记腿同款守卫的计数端）：任何 trash.json 写
    /// （删帖进桶、恢复/彻底删除清桶、回收站页静默刷新对齐）都先 +1；
    /// 全量回收站同步开始时记基线，提交前比对——拉取开始后发生过写盘
    /// 即旧快照已过期，跳过本次提交保旧盘，下次 kick 重跑。
    /// 计数放桶上而不用同步实例的队列：删帖进桶 prependDeleted 是桶的静态
    /// 入口，锁内计数保证进桶写与同步队列提交读之间不丢代际；静默刷新写盘同样记代际（其数据更新鲜，跳过旧快照提交
    /// 是正确的保守选择，下次 kick 再对齐）。
    private static let writeSequenceLock = NSLock()
    private static var writeSequence = 0
    static func noteTrashWrite() {
        writeSequenceLock.lock()
        BearyPeoplePublicationFence.shared.retirePreparedRow()
        writeSequence += 1
        writeSequenceLock.unlock()
        DispatchQueue.main.async {
            BearyBroadcast.post(name: .bearyPeoplePrivacySourcesDidChange)
        }
    }
    static func currentWriteSequence() -> Int {
        writeSequenceLock.lock()
        defer { writeSequenceLock.unlock() }
        return writeSequence
    }

    /// 回收站文件写互斥（审计新一轮 #4）：trash.json 的全部写盘
    /// （分批合并、收尾、删帖进桶、恢复/彻底删除清桶、静默刷新对齐、
    /// 整目录清）共用同一把锁，锁内完成“检查代际 → 读 → 合并 → 写”
    /// 全程。只锁计数器拦不住：锁外的代际预检与写盘之间，主线程删帖
    /// 进桶会读到旧快照再写回，刚进桶的条目被同步侧旧快照覆盖。
    /// 锁序固定为 trashFileLock → writeSequenceLock（写盘记代际与
    /// 锁内读代际均经后者），反向不持锁，不会死锁；各写入口互不
    /// 嵌套（读-改-写直接调 writeTrashFile，不经 saveAll）。
    private static let trashFileLock = NSLock()

    /// The strict trash read runs inside its write lock; a sequence sampled
    /// while a writer is in progress must not authorize the previous file.
    fileprivate static func strictPeopleTrashIds(accountId: Int, expectedSequence: Int, expectedPublication: Int,
                                                rows: inout [TrashItem]) -> Set<String>? {
        trashFileLock.lock()
        defer { trashFileLock.unlock() }
        guard currentWriteSequence() == expectedSequence,
              BearyPeoplePublicationFence.shared.current() == expectedPublication,
              let items = completeExportItems(accountId: accountId),
              BearyPeoplePublicationFence.shared.current() == expectedPublication,
              items.allSatisfy({ !$0.id.isEmpty && ($0.entrySnapshot?.id == nil || $0.entrySnapshot?.id == $0.id) })
        else { return nil }
        rows = items
        return Set(items.map { $0.id })
    }

    static func strictPeopleTrashIds(accountId: Int, expectedSequence: Int, expectedPublication: Int) -> Set<String>? {
        var rows = [TrashItem]()
        return strictPeopleTrashIds(accountId: accountId, expectedSequence: expectedSequence,
                                    expectedPublication: expectedPublication, rows: &rows)
    }

    /// 同步提交写盘结果：done 已写盘；stale 拉取开始后有本地回收站
    /// 写盘，本次提交跳过（调用方按过期放弃、不记失败态）；failed
    /// 写盘失败（回读校验不一致等）。
    enum TrashCommitOutcome: Equatable {
        case done
        case stale
        case failed
    }

    /// 写回收站全量文件并回读校验 id 序列。noteWrite=true 时先记一次写盘代际
    /// （外部写盘口径，与原来 saveAll 一致）；分批合并的中间写不记代际——
    /// 否则收尾的提交守卫会被自己的写触发（第四轮增量 01）。
    /// 调用方须已持 trashFileLock（见上）；本函数自身不加锁。
    private static func writeTrashFile(accountId: Int, items: [TrashItem], noteWrite: Bool) -> Bool {
        BearyPeoplePublicationFence.shared.begin()
        defer { BearyPeoplePublicationFence.shared.end() }
        if noteWrite { noteTrashWrite() }
        guard let url = fileURL(accountId: accountId),
              BearyStoreSchema.mayWrite(to: url),
              let data = BearyStoreSchema.encodeArray(items, encoder: BearyJSON.encoder) else { return false }
        do {
            try FileManager.ensureDirectory(at: url.deletingLastPathComponent())
            try data.writeAtomically(to: url)
        } catch {
            return false
        }
        guard let roundTripped = loadAll(accountId: accountId),
              roundTripped.map({ $0.id }) == items.map({ $0.id }) else { return false }
        return true
    }

    /// r17-C2 原子发布体（调用方须已持 trashFileLock；本函数自身不加锁）：
    /// 新内容先写唯一 tmp 文件并回读解码校验，再用 replaceItemAt 换上
    /// （旧版留 .bak，即上一份完整版本）；任一步失败返回 false、旧
    /// trash.json 原样不动。tmp 文件名带 UUID。
    /// 审计新一轮 #4：与直接写盘的 writeTrashFile 分开——分批合并的
    /// 中间写仍走直接写盘；提交/进桶/清桶走这里（与原来 saveAll 同款）。
    typealias RestorePublisher = (URL, URL, [TrashItem]) -> Bool

    static func withRestoreLock(_ work: () -> Bool) -> Bool {
        trashFileLock.lock()
        defer { trashFileLock.unlock() }
        return work()
    }

    private static func publishTrashFileAtomically(accountId: Int, items: [TrashItem], restore: RestorePublisher? = nil, authorized: () -> Bool = { true }) -> Bool {
        BearyPeoplePublicationFence.shared.begin()
        defer { BearyPeoplePublicationFence.shared.end() }
        guard let url = fileURL(accountId: accountId),
              BearyStoreSchema.mayWrite(to: url),
              let data = BearyStoreSchema.encodeArray(items, encoder: BearyJSON.encoder) else { return false }
        let dir = url.deletingLastPathComponent()
        let tmpURL = restore == nil ? dir.appendingPathComponent("trash.json.tmp.\(UUID().uuidString)")
            : BearyPaths.temporary.appendingPathComponent("restore-trash-" + UUID().uuidString)
        do {
            try FileManager.ensureDirectory(at: dir)
            try data.writeAtomically(to: tmpURL)
        } catch {
            try? FileManager.default.removeItem(at: tmpURL)
            return false
        }
        // 写盘校验：回读 tmp 解码成功才发布。
        guard let checkData = try? Data(contentsOf: tmpURL),
              BearyStoreSchema.decodeArray(
                TrashItem.self, from: checkData, decoder: BearyJSON.decoder) != nil else {
            try? FileManager.default.removeItem(at: tmpURL)
            return false
        }
        if let restore {
            defer { try? FileManager.default.removeItem(at: tmpURL) }
            return checkData == data && restore(tmpURL, url, items)
        }
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                // 旧版留 .bak（上一份完整版本）；先清旧 .bak，replaceItemAt 的
                // 备份名已存在时行为不保证，显式清掉再换。
                if let backupURL = backupFileURL(accountId: accountId) {
                    guard authorized() else { throw CancellationError() }
                try? FileManager.default.removeItem(at: backupURL)
                }
                guard authorized() else { throw CancellationError() }
                _ = try FileManager.default.replaceItemAt(url, withItemAt: tmpURL, backupItemName: "trash.json.bak", options: [])
            } else {
                guard authorized() else { throw CancellationError() }
                try FileManager.default.moveItem(at: tmpURL, to: url)
            }
        } catch {
            try? FileManager.default.removeItem(at: tmpURL)
            return false
        }
        // 终态校验：发布后的主文件须能解码且 id 序列与写入一致，否则返回
        // false 供调用方记 partial（第四轮审计 02 的回读口径，C2 换盘版同款）。
        guard let published = loadAllFile(url: url),
              published.map({ $0.id }) == items.map({ $0.id }) else { return false }
        return true
    }

    // Never turn a conflicting disk row into an owned row via a refresh.
    private static func refreshSource(_ account: Int, incoming: [TrashItem]) -> [TrashItem]? {
        guard let raw = rawPurgeItems(accountId: account) else { return nil }
        let bound = Set(incoming.filter { ownsPurgeItem($0, account: account, peer: false) }.map { $0.id })
        for item in raw where bound.contains(item.id) {
            if let prior = item.entrySnapshot,
               prior.id != item.id || prior.isMine == false || (prior.authorId != nil && prior.authorId != account) {
                return nil
            }
        }
        return raw
    }

    /// 整桶写（全量同步提交与静默刷新对齐均走这里：服务端派生数据，整批覆盖）。
    /// 先记写盘代际（见 noteTrashWrite）：全量同步自身的提交写也在提交
    /// 守卫比对之后发生，不影响本次判定。
    /// r17-C2：发布走 tmp → 校验 → 原子替换：新内容先写唯一 tmp 文件并回读
    /// 解码校验，再用 replaceItemAt 换上（旧版留 .bak，即上一份完整版本）；
    /// 任一步失败返回 false、旧 trash.json 原样不动，调用方不记已同步、
    /// 状态记 partial，下次 kick 重跑。tmp 文件名带 UUID——主线程删帖进桶与
    /// 同步队列提交可能并发写盘，各自 tmp 互不干扰。
    /// 返回 false 仅当应写未写成；调用方失败时记日志（静默刷新/同步处）。
    @discardableResult
    static func saveAll(accountId: Int, items: [TrashItem], unchangedSince baseline: Int? = nil,
                        restore: RestorePublisher? = nil) -> Bool {
        // D24：整桶写入前钳未来时间戳（含本地存量条目）。
        let items = items.map { BearyClockClamp.trashItem($0) }
        trashFileLock.lock()
        defer { trashFileLock.unlock() }
        if let baseline, baseline != currentWriteSequence() { return false }
        noteTrashWrite()
        // 整桶覆盖多来自服务端／同步回包（不带暗格／上锁／只留本机标记）：
        // 覆盖前把本地标记按 id 带回来，否则一次静默刷新就把遮罩洗掉；
        // 只留本机条目远端根本没有，入参里缺席时保留本地条目整条，
        // 否则整桶覆盖会把只留本机篇的回收站记录直接抹掉。
        guard let source = refreshSource(accountId, incoming: items) else { return false }
        let existing = source.map { BearyClockClamp.trashItem($0) }
        var localById: [String: TrashItem] = [:]
        for item in existing { localById[item.id] = item }
        var merged = items.map { item -> TrashItem in
            guard let local = localById[item.id] else { return item }
            var copy = item
            if local.isVaulted { copy.isVaulted = true }
            if local.isFaceLocked { copy.isFaceLocked = true }
            if local.isDeviceOnly { copy.isDeviceOnly = true }
            if local.isLocalOrigin { copy.isLocalOrigin = true }
            // 快照保值：入参版没带快照（旧版对端）时沿用本地，
            // 不把全字段恢复依据洗掉（摆设审计第 6 条）。
            if copy.entrySnapshot == nil || (copy.projectedLegacySnapshot && local.entrySnapshot != nil) { copy.entrySnapshot = local.entrySnapshot }
            return copy
        }
        let incomingIds = Set(items.map { $0.id })
        for item in existing where item.isLocalOnly
            && !incomingIds.contains(item.id) {
            merged.append(item)
        }
        merged.sort { ($0.deletedAt ?? 0) > ($1.deletedAt ?? 0) }
        // purge 墓碑拦回桶（与 mergeTrashPage 同口径）：整桶覆盖多来自
        // 服务端残留列表，已彻底删除（含一键清空）的篇不许被刷新
        // 写回 trash.json，本地清空标记压过服务端列表。
        let purgedIds = BearyTombstoneStore.ids(.purge, accountId: accountId)
        if purgedIds.isEmpty == false {
            merged.removeAll { purgedIds.contains($0.id) }
        }
        return publishTrashFileAtomically(accountId: accountId, items: merged, restore: restore)
    }

    /// 第四轮增量 01：回收站分批持久化——把一页回收站条目按 id 并入 trash.json
    /// （服务端为准、同 id 覆盖），只做 additive 合并、不记写盘代际；失效条目
    /// 由收尾的 finalizeTrash 清理。写盘失败返回 false。
    /// 审计新一轮 #4：本入口不验代际（单测与直接调用沿用旧口径）；同步提交
    /// 走下面的 unchangedSince 版，代际检查与读-改-写同锁。
    @discardableResult
    static func mergeTrashPage(accountId: Int, items: [TrashItem]) -> Bool {
        mergeTrashPage(accountId: accountId, items: items, unchangedSince: nil) == .done
    }

    /// 分批合并（同步提交版）：锁内先验代际——baseline 与当前写盘代际
    /// 不一致时不读不写、直接报 stale，调用方按过期放弃本次同步；
    /// 一致时锁内完成读 → 合并 → 写，锁外的删帖进桶插不进来。
    /// baseline 为 nil 时不拦截（无基线记录时只走正常提交）。
    @discardableResult
    static func mergeTrashPage(accountId: Int, items: [TrashItem], unchangedSince baseline: Int?) -> TrashCommitOutcome {
        // D24：合并前钳未来时间戳（合并算法不动）。
        let items = items.map { BearyClockClamp.trashItem($0) }
        trashFileLock.lock()
        defer { trashFileLock.unlock() }
        if let baseline = baseline, baseline != currentWriteSequence() { return .stale }
        guard let source = refreshSource(accountId, incoming: items) else { return .failed }
        let existing = source.map { BearyClockClamp.trashItem($0) }
        var byId: [String: TrashItem] = [:]
        for item in existing { byId[item.id] = item }
        // 彻底删除墓碑拦回桶：远端 trash 旧副本拉回时不重新进桶。
        let purgedIds = BearyTombstoneStore.ids(.purge, accountId: accountId)
        for item in items {
            if purgedIds.contains(item.id) { continue }
            // 只留本机条目不进同步腿：同步回包里若出现带此标记的条目
            // （对端旧版推的），不接收、不落盘。
            if item.isDeviceOnly { continue }
            // 暗格／上锁遮罩是纯本地标记（服务端 trash 列表不带）：服务端
            // 版覆盖时把本地值带回来，否则一次回收站同步就把遮罩洗掉、
            // 暗格／上锁内容漏出来。只留本机标记同理带回（本地条目被
            // 远端同 id 版覆盖时仍按只留本机处理、不再出境）。
            var merged = item
            if let local = byId[item.id] {
                if local.isVaulted { merged.isVaulted = true }
                if local.isFaceLocked { merged.isFaceLocked = true }
                if local.isDeviceOnly { merged.isDeviceOnly = true }
                if local.isLocalOrigin { merged.isLocalOrigin = true }
                if merged.entrySnapshot == nil || (merged.projectedLegacySnapshot && local.entrySnapshot != nil) {
                    merged.entrySnapshot = local.entrySnapshot
                }
            }
            byId[item.id] = merged
        }
        var merged = Array(byId.values)
        merged.sort { ($0.deletedAt ?? 0) > ($1.deletedAt ?? 0) }
        return writeTrashFile(accountId: accountId, items: merged, noteWrite: false) ? .done : .failed
    }

    /// 收尾：把 trash.json 重写为本次同步拉到的精确集合（清掉已恢复/已过期
    /// 的旧条目）；集合为空时写空数组文件（“已同步、回收站为空”）。
    /// 写盘失败或文件里缺拉到的 id 时返回 false（编排层据此不记已同步、下次重跑）。
    /// 审计新一轮 #4：本入口不验代际（单测沿用旧口径）；同步提交走下面的
    /// unchangedSince 版——收尾是过滤型写盘，锁外代际预检拦不住的窗口
    /// 会把同步途中删帖进桶的条目滤掉，须锁内验代际。
    @discardableResult
    static func finalizeTrash(accountId: Int, seenIds: Set<String>) -> Bool {
        finalizeTrash(accountId: accountId, seenIds: seenIds, unchangedSince: nil) == .done
    }

    /// 收尾（同步提交版）：与 mergeTrashPage 同款锁内验代际；一致时锁内
    /// 完成读 → 过滤 → 写。baseline 为 nil 时不拦截。
    @discardableResult
    static func finalizeTrash(accountId: Int, seenIds: Set<String>, unchangedSince baseline: Int?) -> TrashCommitOutcome {
        trashFileLock.lock()
        defer { trashFileLock.unlock() }
        if let baseline = baseline, baseline != currentWriteSequence() { return .stale }
        guard let existing = rawPurgeItems(accountId: accountId) else { return .failed }
        let filtered = existing.filter { seenIds.contains($0.id) }
        guard filtered.count == seenIds.count else { return .failed }
        noteTrashWrite()
        return publishTrashFileAtomically(accountId: accountId, items: filtered) ? .done : .failed
    }

    // MARK: - 回收站分批同步进度（第四轮增量 01：可恢复分页游标）

    /// 回收站分批进度文件名（放回收站桶内，与 trash.json 平行）。
    private static let trashProgressFileName = "beary_trash_sync_progress.json"

    private static func trashProgressURL(accountId: Int) -> URL? {
        accountDir(accountId: accountId)?.appendingPathComponent(trashProgressFileName)
    }

    /// 读回收站分批进度（无文件/损坏返回 nil——损坏按从头重跑处理，不拦同步）。
    static func loadTrashProgress(accountId: Int) -> TrashSyncProgress? {
        guard let url = trashProgressURL(accountId: accountId),
              let data = try? Data(contentsOf: url) else { return nil }
        return decodePlain(TrashSyncProgress.self, from: data)
    }

    /// 存回收站分批进度（写失败返回 false；编排层只记日志、不因此失败同步）。
    @discardableResult
    static func saveTrashProgress(accountId: Int, progress: TrashSyncProgress) -> Bool {
        guard let url = trashProgressURL(accountId: accountId),
              BearyStoreSchema.mayWrite(to: url),
              let data = encodeObjectPlain(progress) else { return false }
        do {
            try FileManager.ensureDirectory(at: url.deletingLastPathComponent())
            try data.writeAtomically(to: url)
            return true
        } catch { return false }
    }

    static func clearTrashProgress(accountId: Int) {
        guard let url = trashProgressURL(accountId: accountId),
              BearyStoreSchema.mayWrite(to: url) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// 游客回收站并入账号桶：并集，游客条目置 isLocalOrigin
    /// （服务端没有这篇，防云端收尾清掉、恢复走本地）；同 id
    /// 冲突 deletedAt 新者胜、同戳目标胜，输家文字不同且非
    /// 暗格／上锁时存冲突快照，隐私标记取或、快照胜者缺失
    /// 时用输家的。示例篇不并。任一侧文件在却解不出即失败
    /// 保留源（不拿空集覆盖）；写盘成功才清游客源桶。
    /// 锁内读-改-写与全部回收站写盘同锁。
    /// 单桶迁移：存量账号回收站并入单桶，源不删。同 id deletedAt 新者胜，
    /// 输家非暗格/上锁且文字不同存冲突副本，隐私标记取或。
    @discardableResult
    static func mergeLegacyTrash(from sourceAccountId: Int) -> Bool {
        if sourceAccountId == localBucketAccountId { return true }
        trashFileLock.lock()
        defer { trashFileLock.unlock() }
        guard let sourceDir = legacyAccountDir(accountId: sourceAccountId) else { return false }
        let sourceURL = sourceDir.appendingPathComponent("trash.json")
        let sourceBackupURL = sourceDir.appendingPathComponent("trash.json.bak")
        guard FileManager.default.fileExists(atPath: sourceURL.path)
                || FileManager.default.fileExists(atPath: sourceBackupURL.path) else { return true }
        guard let sourceItems = loadAllFile(url: sourceURL) ?? loadAllFile(url: sourceBackupURL) else { return false }
        let incoming = sourceItems.filter {
            !Entry.sampleEntryIds.contains($0.id) && !$0.id.isEmpty
        }
        if incoming.isEmpty { return true }
        if let targetURL = fileURL(accountId: localBucketAccountId),
           FileManager.default.fileExists(atPath: targetURL.path),
           loadAll(accountId: localBucketAccountId) == nil {
            return false
        }
        var merged = loadAll(accountId: localBucketAccountId) ?? []
        for sourceItem in incoming {
            var incomingItem = sourceItem
            incomingItem.isLocalOrigin = true
            guard let index = merged.firstIndex(where: { $0.id == incomingItem.id }) else {
                merged.append(incomingItem)
                continue
            }
            let existing = merged[index]
            let textDiffers = (incomingItem.content ?? "") != (existing.content ?? "")
                || (incomingItem.title ?? "") != (existing.title ?? "")
            let incomingWins = (incomingItem.deletedAt ?? 0) > (existing.deletedAt ?? 0)
            var winner = incomingWins ? incomingItem : existing
            let loser = incomingWins ? existing : incomingItem
            if textDiffers && loser.isContentVisible && winner.isContentVisible
                && !BearySyncConflictSnapshotStore.saveConflictSnapshot(
                    accountId: localBucketAccountId, entryId: incomingItem.id,
                    content: loser.content ?? "", title: loser.title) {
                return false
            }
            winner.isVaulted = existing.isVaulted || incomingItem.isVaulted
            winner.isFaceLocked = existing.isFaceLocked || incomingItem.isFaceLocked
            winner.isDeviceOnly = existing.isDeviceOnly || incomingItem.isDeviceOnly
            if winner.entrySnapshot == nil { winner.entrySnapshot = loser.entrySnapshot }
            merged[index] = winner
        }
        merged.sort { ($0.deletedAt ?? 0) > ($1.deletedAt ?? 0) }
        noteTrashWrite()
        return publishTrashFileAtomically(accountId: localBucketAccountId, items: merged)
    }

    @discardableResult
    static func mergeGuestTrash(into targetAccountId: Int) -> Bool {
        let guestAccountId = BearyEntrySyncStore.localBucketAccountId
        if targetAccountId == guestAccountId { return true }
        guard targetAccountId != guestAccountId else { return false }
        trashFileLock.lock()
        defer { trashFileLock.unlock() }
        guard let guestURL = fileURL(accountId: guestAccountId),
              FileManager.default.fileExists(atPath: guestURL.path)
                || (backupFileURL(accountId: guestAccountId).map {
                    FileManager.default.fileExists(atPath: $0.path) } ?? false) else {
            return true
        }
        guard let guestItems = loadAll(accountId: guestAccountId) else { return false }
        let incoming = guestItems.filter {
            !Entry.sampleEntryIds.contains($0.id) && !$0.id.isEmpty
        }
        if incoming.isEmpty {
            purgeGuestTrashSource(guestAccountId: guestAccountId)
            return true
        }
        if let targetURL = fileURL(accountId: targetAccountId),
           FileManager.default.fileExists(atPath: targetURL.path),
           loadAll(accountId: targetAccountId) == nil {
            return false
        }
        var merged = loadAll(accountId: targetAccountId) ?? []
        for guestItem in incoming {
            var incomingItem = guestItem
            incomingItem.isLocalOrigin = true
            guard let index = merged.firstIndex(where: { $0.id == incomingItem.id }) else {
                merged.append(incomingItem)
                continue
            }
            let existing = merged[index]
            let textDiffers = (incomingItem.content ?? "") != (existing.content ?? "")
                || (incomingItem.title ?? "") != (existing.title ?? "")
            let incomingWins = (incomingItem.deletedAt ?? 0) > (existing.deletedAt ?? 0)
            var winner = incomingWins ? incomingItem : existing
            let loser = incomingWins ? existing : incomingItem
            if textDiffers && loser.isContentVisible && winner.isContentVisible
                && !BearySyncConflictSnapshotStore.saveConflictSnapshot(
                    accountId: targetAccountId, entryId: incomingItem.id,
                    content: loser.content ?? "", title: loser.title) {
                return false
            }
            winner.isVaulted = existing.isVaulted || incomingItem.isVaulted
            winner.isFaceLocked = existing.isFaceLocked || incomingItem.isFaceLocked
            winner.isDeviceOnly = existing.isDeviceOnly || incomingItem.isDeviceOnly
            // isLocalOrigin 不取或：账号服务端版胜出时它仍是服务端
            // 条目，恢复走服务端；游客版已存冲突快照不丢。
            if winner.entrySnapshot == nil {
                winner.entrySnapshot = loser.entrySnapshot
            }
            merged[index] = winner
        }
        merged.sort { ($0.deletedAt ?? 0) > ($1.deletedAt ?? 0) }
        noteTrashWrite()
        guard publishTrashFileAtomically(accountId: targetAccountId, items: merged) else {
            return false
        }
        purgeGuestTrashSource(guestAccountId: guestAccountId)
        return true
    }

    /// 清游客回收站源桶（调用方须已持 trashFileLock；只删桶
    /// 目录与状态文件，不走 purgeAccount 免得重入锁）。
    private static func purgeGuestTrashSource(guestAccountId: Int) {
        // 单桶后 guest 即活桶，清源等于删活回收站；保留空实现。
    }

    /// 恢复/彻底删除：按 id 清桶（桶不存在时不建桶；空桶保留空数组文件）。
    /// 审计 P2-22：退出/注销时清该账号全部回收站落盘（整目录删 + 状态文件）。
    /// 审计新一轮 #4：整目录清同样进写锁——与在途的合并/进桶写盘串行，
    /// 不与写盘途中的 createDirectory/write 撞车。
    static func purgeAccount(accountId: Int) {
        trashFileLock.lock()
        defer { trashFileLock.unlock() }
        BearyPeoplePublicationFence.shared.begin()
        defer { BearyPeoplePublicationFence.shared.end() }
        if let dir = accountDir(accountId: accountId) {
            try? FileManager.default.removeItem(at: dir)
        }
        if let stateURL = stateFileURL(accountId: accountId) {
            try? FileManager.default.removeItem(at: stateURL)
        }
    }

    /// 恢复/彻底删除：按 id 清桶。返回值：true = 桶状态已正确（无桶可清时
    /// 同样 true，不是失败）；false = 应写未写成。
    @discardableResult
    static func removeItem(accountId: Int, entryId: String, purgePeer: Bool? = nil, authorized: () -> Bool = { false }, retireVerifiedSong: Bool = false, songCurrent: () -> Bool = { false }, didWrite: () -> Void = {}) -> Bool {
        trashFileLock.lock()
        defer { trashFileLock.unlock() }
        // 仅当前完整主桶或确实无桶可确认为已清；旧备份/坏条/未知 schema 均失败。
        guard var items = rawPurgeItems(accountId: accountId) else { return false }
        if let peer = purgePeer {
            guard authorized(), items.allSatisfy({ $0.id != entryId || ownsPurgeItem($0, account: accountId, peer: peer) }) else { return false }
            let hasTrashOwner = items.contains(where: { $0.id == entryId })
            var liveCreatedAt: Int?
            if retireVerifiedSong {
                // An absent row or a plain old pending cleanup is still no
                // song deletion grant. Only a verified live continuation is.
                switch BearyTombstoneStore.liveSongCleanupProof(entryId, account: accountId) {
                case .absent: break
                case .invalid: return false
                case .verified(let date):
                    if hasTrashOwner {
                        guard items.filter({ $0.id == entryId }).count == 1,
                              items.first(where: { $0.id == entryId })?.entrySnapshot?.createdAt == date else { return false }
                    } else { liveCreatedAt = date }
                }
            }
            if retireVerifiedSong, hasTrashOwner || liveCreatedAt != nil {
                // The shared verified terminal cleanup is opting in. It has
                // already established primary/staging/backup absence under
                // the diary writer; keep the current trash proof locked here.
                // Recheck tombstone authorization outside the song lock;
                // only the original owner/clear admission is lent inside it.
                let evidence = BearyPublishedSongStore.purgeRecordEvidence(entryID: entryId)
                switch evidence {
                case .absent: break
                case .unreadable, .present:
                    let namespace = BearyEntrySyncStore.songPurgeNamespaceEvidence()
                    if namespace == .retry { return false }
                    if namespace == .verified {
                        if case .unreadable = evidence { return false }
                        switch songPurgeTrashEvidenceLocked(items: items, accountId: accountId, entryID: entryId,
                                                           peer: peer, liveCreatedAt: liveCreatedAt) {
                        case .ambiguous: break // Preserve unresolved historical ownership.
                        case .retry: return false
                        case .verified:
                            guard authorized(), BearyPublishedSongStore.retireForVerifiedTerminalPurge(
                                entryID: entryId, owner: accountId, isCurrent: songCurrent), authorized() else { return false }
                        }
                    }
                }
            }
        }
        let beforeCount = items.count
        items.removeAll { $0.id == entryId }
        guard items.count != beforeCount else { return true }
        noteTrashWrite()
        guard publishTrashFileAtomically(accountId: accountId, items: items, authorized: { purgePeer == nil || authorized() }) else { return false }
        didWrite()
        return true
    }

    /// Verify the current target before registering a purge. Keep the same
    /// lock order as refresh and merge (trash file -> tombstone table).
    static func registerTerminalPurge(accountId: Int, expected: TrashItem, authorized: () -> Bool) -> Bool {
        trashFileLock.lock()
        defer { trashFileLock.unlock() }
        guard !expected.id.isEmpty, let items = rawPurgeItems(accountId: accountId),
              let url = fileURL(accountId: accountId), BearyStoreSchema.mayWrite(to: url) else { return false }
        let matched = items.filter { $0.id == expected.id }
        guard matched.count == 1, let current = matched.first,
              ownsPurgeItem(current, account: accountId, peer: false),
              current.deletedAt == expected.deletedAt,
              current.isSyncable == expected.isSyncable else { return false }
        // Register irrevocable intent only. Keep the trash row until both
        // directories have receipts. Never take metaLock under table locks.
        let eligible = current.isContentVisible && !current.isDeviceOnly && !current.isSample
            && current.isSyncable && current.entrySnapshot.map { row in
                row.id == current.id && row.isSyncable && BearyDiaryBookStore.ordinaryExportAllows(row)
            } == true
        guard BearyTombstoneStore.withVerifiedPurge(accountId: accountId, entryId: current.id,
                localOnly: !current.isSyncable, retainCleanup: true, authorized: authorized,
                removeTrash: { .registered }) else { return false }
        // Only this originating local action knows the row and its privacy.
        // Never infer permission from resumed cleanup or from a peer.
        BearyDiaryBackupMarkers.recordLocal(current.id, owner: accountId, eligible: eligible)
        return true
    }

    enum PeerTrashPurgeOutcome { case committed, protected, failed }

    /// An authenticated peer may purge an existing syncable item or an
    /// authoritatively absent ID. Absence must not be inferred from damaged
    /// data, and an old device-local tombstone may not be promoted.
    // Lock order matches verified purge. Never authorize the first live write
    // from a missing trash row, even when resuming an interrupted install.
    static func confirmDAVDelete(_ item:TrashItem,account:Int,revision:Int,authorized:() -> Bool) -> Bool {
        guard authorized(),trashFileLock.try() else { return false };defer { trashFileLock.unlock() }
        guard let found = completeExportItems(accountId:account)?.filter({ $0.id == item.id }),found.count == 1 else { return false }
        do { guard try DAVGeneration.encode(found[0]) == DAVGeneration.encode(item) else { return false } } catch { return false }
        return BearyTombstoneStore.establishDAVDelete(account:account,id:item.id,revision:revision,authorized:authorized)
    }
    // Compensation is restricted to the exact retained trash preimage.
    // No live write and no marker change are permitted here.
    static func compensateDAVTrash(_ proof:BearyEntrySyncStore.DAVRestore,entry:Entry,
                                   authorized:() -> Bool) -> Bool {
        let account = proof.marker.account,id = proof.marker.id
        guard let journal = proof.journal,journal.matches(proof.expected,entry),
              journal.phase == .prepared || journal.phase == .day || journal.phase == .trash,
              proof.matches(account:account,id:id),authorized(),trashFileLock.try() else { return false }
        defer { trashFileLock.unlock() }
        guard proof.source.current(),var items = completeExportItems(accountId:account),
              let url = fileURL(accountId:account) else { return false }
        return BearyTombstoneStore.withDAVDelete(proof.marker,revision:proof.source.tombstones,
            finish:false,authorized:authorized) {
            guard authorized(),proof.source.current(),let actual = BearyEntrySyncStore.strictSyncOwners(accountId:account),
                  actual.count == journal.beforeCount,actual.allSatisfy({ $0.id != id }) else { return false }
            let found = items.filter { $0.id == id }
            if found.isEmpty {
                items.append(proof.expected)
                noteTrashWrite()
                guard authorized(),publishTrashFileAtomically(accountId:account,items:items,authorized:authorized) else { return false }
            }
            guard DAVRestoreJournal.syncFile(url),let read = completeExportItems(accountId:account),
                  read.filter({ $0.id == id }).count == 1,let saved = read.first(where:{ $0.id == id }),
                  journal.matches(saved,entry),authorized() else { return false }
            return journal.resetAfterCompensation(authorized:authorized)
        }
    }
    static func withDAVRestore(_ proof:BearyEntrySyncStore.DAVRestore,finish:Bool,
                               authorized:() -> Bool,action:() -> Bool) -> Bool {
        let account = proof.marker.account,id = proof.marker.id
        guard proof.matches(account:account,id:id),authorized(),trashFileLock.try() else { return false }
        defer { trashFileLock.unlock() }
        guard currentWriteSequence() == proof.source.trash,
              let items = completeExportItems(accountId:account) else { return false }
        let matches = items.filter { $0.id == id }
        guard matches.count <= 1,finish || matches.count == 1 else { return false }
        if let item = matches.first {
            do { guard try DAVGeneration.encode(item) == DAVGeneration.encode(proof.expected) else { return false } }
            catch { return false }
        }
        return BearyTombstoneStore.withDAVDelete(proof.marker,revision:proof.source.tombstones,
            finish:finish,allowCompleted:matches.isEmpty,journal:proof.journal,authorized:authorized) {
            guard currentWriteSequence() == proof.source.trash,authorized(),action() else { return false }
            guard finish else { return true }
            if matches.isEmpty {
                guard proof.journal != nil else { return true }
                guard let url = fileURL(accountId:account) else { return false }
                return DAVRestoreJournal.syncFile(url)
            }
            let kept = items.filter { $0.id != id }
            guard authorized() else { return false }
            noteTrashWrite()
            guard publishTrashFileAtomically(accountId:account,items:kept,authorized:authorized) else { return false }
            #if DEBUG
            if proof.journal?.stop?(.trashRename) == true { return false }
            #endif
            guard let url = fileURL(accountId:account),DAVRestoreJournal.syncFile(url),
                  let read = completeExportItems(accountId:account) else { return false }
            do { return try DAVGeneration.encode(read) == DAVGeneration.encode(kept) && authorized() }
            catch { return false }
        }
    }
    static func compareDAVTrash(account:Int,id:String,prior:TrashItem?,next:TrashItem?,
                                authorized:() -> Bool) -> Bool {
        let baseline = currentWriteSequence()
        guard authorized() else { return false }
        trashFileLock.lock();defer { trashFileLock.unlock() }
        guard currentWriteSequence() == baseline,var rows = completeExportItems(accountId:account),
              rows.filter({ $0.id == id }).count <= 1 else { return false }
        do {
            let actual = try DAVGeneration.encode(rows.first { $0.id == id })
            if try actual == DAVGeneration.encode(next) { return authorized() }
            guard try actual == DAVGeneration.encode(prior) else { return false }
            func ordinary(_ t:TrashItem) -> Bool {
                t.id == id && t.isContentExposable && t.isSyncable && t.entrySnapshot?.isDeviceOnly != true &&
                    t.entrySnapshot?.isArchived != true && t.entrySnapshot?.isFaceLocked != true
            }
            guard prior.map(ordinary) ?? true else { return false }
            if let next,!ordinary(next) {
                guard var hidden = prior else { return false }
                hidden.isDeviceOnly = true;hidden.isVaulted = true
                hidden.entrySnapshot?.deviceOnly = true;hidden.entrySnapshot?.archived = 1
                guard try DAVGeneration.encode(hidden) == DAVGeneration.encode(next) else { return false }
            }
            rows.removeAll { $0.id == id }
            if let next { rows.append(next) }
            guard authorized(),baseline == currentWriteSequence() else { return false }
            noteTrashWrite()
            guard publishTrashFileAtomically(accountId:account,items:rows,authorized:authorized),
                  let read = completeExportItems(accountId:account),try DAVGeneration.encode(read) == DAVGeneration.encode(rows) else { return false }
            return authorized()
        } catch { return false }
    }

    static func purgePeerItem(accountId: Int, entryId: String, authorized: () -> Bool) -> PeerTrashPurgeOutcome {
        trashFileLock.lock()
        defer { trashFileLock.unlock() }
        guard !entryId.isEmpty, let items = rawPurgeItems(accountId: accountId),
              let url = fileURL(accountId: accountId), BearyStoreSchema.mayWrite(to: url) else { return .failed }
        let matched = items.filter { $0.id == entryId }
        guard matched.count <= 1 else { return .failed }
        if let item = matched.first, !ownsPurgeItem(item, account: accountId, peer: true) {
            return .protected
        }
        // Keep the last raw owner proof until the attachment receipt exists.
        let registered = BearyTombstoneStore.withVerifiedPurge(
            accountId: accountId, entryId: entryId, localOnly: false,
            allowLocalOnlyUpgrade: false, retainCleanup: true, authorized: authorized) { .registered }
        return registered ? .committed : .failed
    }

    /// 本地过期清理（Plus 阶段3对表第7项）：回收站保留期免费 30 天、
    /// Plus 90 天（天数由调用方按 BearyPlusGate 门控传入，本文件不依赖
    /// SessionManager/门控以便编进单测 target）。只清本地桶里已超保留期
    /// 的条目：deletedAt 缺失的条目无过期证据、保留不动；deviceOnlyOnly
    /// 为 true 时只清只留本机条目（登录桶的服务端条目真删归服务端，
    /// 本地清理不动，免得静默刷新把服务端仍保留的条目捞回造成闪烁）；
    /// 游客桶传 false（本地即权威，整桶按保留期清）。到期界与倒计时
    /// 显示同口径：nowMs >= deletedAt + 保留天数即过期（还剩 0 天）。
    /// 返回清理后的整桶（无桶回 nil，与 loadAll 同口径）；无过期条目
    /// 不写盘；写盘失败回原桶（不谎报已清，下次加载重试）。
    /// 不走 saveAll——它会把只留本机条目从旧盘并回，过期条目清不掉。
    /// （到期判定见 isExpiredLocalItem，唯一出处。）
    /// 到期判定唯一出处（回收站页与同步 kick 共用，防两处口径漂移）：
    /// 受保护（Plus 降档 31–90 天待确认）不清；deviceOnlyOnly 时只清
    /// 只留本机／本地独有（登录桶服务端条目真删归同步路）；deletedAt
    /// 缺失无过期证据不清；nowMs >= deletedAt + 保留期即到期。
    static func isExpiredLocalItem(_ item: TrashItem, retentionDays: Int,
                                   deviceOnlyOnly: Bool, nowMs: Int,
                                   protectedIds: Set<String> = []) -> Bool {
        if protectedIds.contains(item.id) { return false }
        // Eligibility for local expiry follows the local retention tier;
        // whether the resulting purge propagates is separately isSyncable.
        if deviceOnlyOnly && !item.isLocalOnly { return false }
        guard let deletedAt = item.deletedAt else { return false }
        // D24：保留期对未来删除时间按现在计。
        let start = BearyClockClamp.retentionStartMs(
            deletedAtMs: Int64(deletedAt), nowMs: Int64(nowMs))
        return Int64(nowMs) >= start + Int64(retentionDays * 24 * 3600 * 1000)
    }

    /// 本地过期清理整桶版（判定走 isExpiredLocalItem）。
    static func purgeExpiredLocalItems(accountId: Int, retentionDays: Int, deviceOnlyOnly: Bool, nowMs: Int, protectedIds: Set<String> = []) -> [TrashItem]? {
        trashFileLock.lock()
        defer { trashFileLock.unlock() }
        guard let items = loadAll(accountId: accountId) else { return nil }
        // D24：存量未来时间戳先粘性钳制并写回（本机快时钟删的、
        // 旧版存入的未来条目也收敛，不靠每次评估取 min 滑动）。
        let normalized = items.map {
            BearyClockClamp.trashItem($0, nowMs: Int64(nowMs))
        }
        let kept = normalized.filter { item in
            !isExpiredLocalItem(item, retentionDays: retentionDays,
                                deviceOnlyOnly: deviceOnlyOnly,
                                nowMs: nowMs, protectedIds: protectedIds)
        }
        let timestampsChanged = zip(normalized, items).contains {
            $0.createdAt != $1.createdAt || $0.publishAt != $1.publishAt
                || $0.deletedAt != $1.deletedAt
                || $0.entrySnapshot?.createdAt != $1.entrySnapshot?.createdAt
                || $0.entrySnapshot?.publishAt != $1.entrySnapshot?.publishAt
                || $0.entrySnapshot?.updatedAt != $1.entrySnapshot?.updatedAt
                || $0.entrySnapshot?.publishedAt != $1.entrySnapshot?.publishedAt
                || $0.entrySnapshot?.pinnedAt != $1.entrySnapshot?.pinnedAt
                || $0.entrySnapshot?.archivedAt != $1.entrySnapshot?.archivedAt
                || $0.entrySnapshot?.faceLockedAt != $1.entrySnapshot?.faceLockedAt
                || $0.entrySnapshot?.editDeadline != $1.entrySnapshot?.editDeadline
                || $0.entrySnapshot?.quote?.createdAt
                    != $1.entrySnapshot?.quote?.createdAt
                || $0.entrySnapshot?.quote?.publishedAt
                    != $1.entrySnapshot?.quote?.publishedAt
        }
        guard kept.count != normalized.count || timestampsChanged
        else { return normalized }
        noteTrashWrite()
        return publishTrashFileAtomically(accountId: accountId, items: kept) ? kept : items
    }

    static func hasStoredTrashFiles(accountId: Int) -> Bool {
        guard let primary = fileURL(accountId: accountId),
              let backup = backupFileURL(accountId: accountId) else { return true }
        return [primary, backup].contains { url in
            do {
                _ = try FileManager.default.attributesOfItem(atPath: url.path)
                return true
            } catch let error as NSError
                where error.domain == NSCocoaErrorDomain
                    && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
                return false
            } catch { return true }
        }
    }

    /// 删帖进桶：新删的 deletedAt 最大，按服务端序插到头部。
    /// 桶不存在时不建半截桶（进回收站页走网络首拉，登录同步会建整桶）；下次静默刷新用服务端值纠正残差。
    /// 返回值：true = 桶状态已正确（无桶可写时同样 true，不是失败）；false = 应写未写成。
    /// 审计新一轮 #4：读-改-写进写锁——与同步队列的分批合并/收尾互斥，
    /// 合并侧再读不到进桶前的旧快照。26-25：调用方经 runTrashDiskWrite
    /// 投到同步队列，不再主线程同步调；代际仍由本入口在锁内记一次。
    /// createBucketIfMissing：游客本地桶专用——本地即权威、桶不存在
    /// 就是回收站为空，删第一篇时建桶；登录桶不建半截桶（服务端
    /// 回收站全量未知，建了会让回收站页误以为本地已完整）。
    /// forceLocalSnapshot：游客篇服务端无此 id，完整 Entry 快照随条
    /// 进桶，恢复走本地还原（不标 deviceOnly，免得登录合并时被
    /// 当只留本机篇排除在外）。
    /// retentionDays：门控保留天数（免费 30／Plus 90），由调用方按
    /// BearyPlusGate.trashRetentionDays 传入作 daysLeft 快照，不再写死 30。
    @discardableResult
    static func prependDeleted(accountId: Int, entry: Entry, retentionDays: Int, createBucketIfMissing: Bool = false, forceLocalSnapshot: Bool = false) -> Bool {
        trashFileLock.lock()
        defer { trashFileLock.unlock() }
        guard let entryId = entry.id else { return true }
        // 进桶也是写前完整性证明，不能以旧备份/部分坏条作新主桶的依据。
        guard var items = completeExportItems(accountId: accountId) else { return false }
        if !hasStoredTrashFiles(accountId: accountId), !createBucketIfMissing { return true }
        items.removeAll { $0.id == entryId }
        let nowMs = Date.nowMs
        // R16-3：原 Entry 的标题/图片 keys/可见性一并进桶——此前 memberwise init
        // 不接收这三个字段，本地删帖进桶的条目从构造时就没有标题与图片数，
        // 即便编码补齐也无从恢复；质保三轮 T3-C1：published 取 isPublic
        //（nil 按私密 0，fail-closed），恢复文案走 visibility。
        // 隐私标记透传：传入副本可能是服务端回包（archived 有、faceLocked／
        // deviceOnly 为 nil），再查一次本机日文件取真实标记；完整 Entry
        // 快照一律进桶（摆设审计第 6 条：同机与跨设备恢复都靠它还原
        // 全字段，只留本机条目整条不进同步腿、快照不出境）。
        let stored = (BearyEntrySyncStore.loadEntries(accountId: accountId, byIds: [entryId])
            ?? BearyEntrySyncStore.loadReadableEntries(accountId: accountId, byIds: [entryId]))?
            .first(where: { $0.id == entryId })
        let deviceOnly = entry.isDeviceOnly || (stored?.isDeviceOnly ?? false)
        // 本地独有篇进回收站打 isLocalOrigin：服务端没有这篇，
        // 不打标记会被云端回收站收尾当已恢复清掉（游客并入篇
        // 删除后同此洞）；快照一并存，本地恢复靠它还原全字段。
        let localOrigin = entry.isLocalOrigin || (stored?.isLocalOrigin ?? false)
        let item = TrashItem(id: entryId, content: entry.content, createdAt: entry.createdAt, publishAt: entry.publishAt, deletedAt: nowMs, daysLeft: retentionDays, published: entry.isPublic == true ? 1 : 0, visibility: entry.visibility, title: entry.title, imageKeys: entry.images, tzName: entry.tzName, isVaulted: entry.isArchived || (stored?.isArchived ?? false), isFaceLocked: entry.isFaceLocked || (stored?.isFaceLocked ?? false), isDeviceOnly: deviceOnly, isLocalOrigin: localOrigin, entrySnapshot: stored ?? entry)
        items.insert(item, at: 0)
        noteTrashWrite()
        return publishTrashFileAtomically(accountId: accountId, items: items)
    }
}


extension BearyEntrySyncStore {
    // DAV uses the same single-day CAS as the inbox writer. No day lock is held over network I/O.
    // Keep the original JSON object of every unaffected row. Re-encoding
    // the whole day from Entry alone could strip unrecognized peer fields.
    static func davDayBytes(_ previous:Data?,rows:[Entry],id:String) -> Data? {
        guard let normalized = BearyStoreSchema.encodeArray(rows,encoder:BearyJSON.encoder) else { return nil }
        guard let previous else { return normalized }
        func items(_ value:Any) -> [[String:Any]]? {
            (value as? [[String:Any]]) ?? (value as? [String:Any])?["items"] as? [[String:Any]]
        }
        guard let raw = try? JSONSerialization.jsonObject(with:previous),let before = items(raw),
              let prior = BearyStoreSchema.decodeArrayForCompleteExport(Entry.self,from:previous,decoder:BearyJSON.decoder),
              let encoded = try? JSONSerialization.jsonObject(with:normalized),let next = items(encoded),
              before.count == prior.count,next.count == rows.count,
              sameModels(prior.filter { $0.id != id },rows.filter { $0.id != id }) else { return nil }
        var kept = [String:[String:Any]]()
        for (i,e) in prior.enumerated() where e.id != id {
            guard let key = e.id,kept.updateValue(before[i],forKey:key) == nil else { return nil }
        }
        var result = next
        for (i,e) in rows.enumerated() where e.id != id {
            guard let key = e.id,let original = kept.removeValue(forKey:key) else { return nil }
            result[i] = original
        }
        guard kept.isEmpty else { return nil }
        let output:Any
        if var envelope = raw as? [String:Any] { envelope["items"] = result;output = envelope }
        else { output = result }
        guard let data = try? JSONSerialization.data(withJSONObject:output,options:[.sortedKeys]),
              let read = BearyStoreSchema.decodeArrayForCompleteExport(Entry.self,from:data,decoder:BearyJSON.decoder),
              sameModels(read,rows) else { return nil }
        return data
    }
    static func davPatch(_ bytes: Data?, row: Entry, adding: Bool) -> Data? {
        guard let id = row.id, let data = bytes ?? BearyStoreSchema.encodeArray([Entry](),encoder:BearyJSON.encoder),
              let original = BearyStoreSchema.decodeArrayForCompleteExport(Entry.self,from:data,decoder:BearyJSON.decoder),
              let raw = try? JSONSerialization.jsonObject(with:data),
              var items = (raw as? [[String:Any]]) ?? (raw as? [String:Any])?["items"] as? [[String:Any]],
              items.count == original.count, let encoded = try? BearyJSON.encoder.encode(row),
              let fields = try? JSONSerialization.jsonObject(with:encoded) as? [String:Any] else { return nil }
        let matches = original.indices.filter { original[$0].id == id }
        if adding {
            guard matches.isEmpty else { return nil }
            items.append(fields)
        } else {
            guard matches.count == 1, let i = matches.first else { return nil }
            for key in ["content","title","updated_at"] { items[i][key] = fields[key] }
        }
        let value: Any
        if var envelope = raw as? [String:Any] { envelope["items"] = items; value = envelope }
        else { value = items }
        guard let patched = try? JSONSerialization.data(withJSONObject:value),
              let decoded = BearyStoreSchema.decodeArrayForCompleteExport(Entry.self,from:patched,decoder:BearyJSON.decoder),
              let saved = decoded.first(where: { $0.id == id }), saved.content == row.content,
              saved.title == row.title, saved.updatedAt == row.updatedAt else { return nil }
        return patched
    }
}
